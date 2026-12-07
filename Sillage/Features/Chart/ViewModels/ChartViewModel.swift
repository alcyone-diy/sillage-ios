//
//  ChartViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import SwiftUI
import Observation
import OSLog

/// Represents a camera movement instruction to be consumed by the UI layer.
enum CameraMoveEvent {
  case center(coordinate: CLLocationCoordinate2D, zoom: Double?, heading: Measurement<UnitAngle>?)
  case fitBounds(bounds: GeographicBoundingBox, padding: UIEdgeInsets, animated: Bool)
  case positionAtScreenFraction(coordinate: CLLocationCoordinate2D, yFraction: CGFloat, xFraction: CGFloat)
}

/// The central state manager for the chart interface.
/// It handles location updates, chart source switching, and coordinates camera movements.
@Observable
@MainActor
final class ChartViewModel {
  
  // MARK: - Core State
  
  private static let anchorVisualVesselThrottleDistance = Measurement<UnitLength>(value: 3.0, unit: .meters)
  
  var trackingMode: ChartTrackingMode = .free
  var currentVisibleBounds: GeographicBoundingBox?

  // MARK: - Bridged Cartography & GeoGarage State

  var currentChartSource: ChartSource? {
    chartCatalogService.currentChartSource
  }

  var availableGeoGarageLayers: [GeoGarageLayer] {
    geoGarageSessionService.availableLayers
  }

  var isOpenSeaMapOverlayEnabled: Bool {
    get { chartCatalogService.isOpenSeaMapOverlayEnabled }
    set { chartCatalogService.isOpenSeaMapOverlayEnabled = newValue }
  }

  // MARK: - Action Card State

  private var _isActionConfirmationCardActiveOverride: Bool = false

  /// Indicates whether a `MarineActionConfirmationCard` is actively presented on screen.
  /// Dynamically derived from underlying feature overlay states to eliminate `.onAppear` / `.onDisappear` side-effects.
  /// Bottom edge of the telemetry HUD in screen coordinates, measured by `MainView`. Camera framings use it
  /// so framed content stays clear of the HUD whatever its height (1 or 2 rows). `nil` until measured.
  var hudBottomEdge: CGFloat?

  var isActionConfirmationCardActive: Bool {
    get {
      return anchorViewModel.isAdjustingAnchor ||
             anchorViewModel.isPreparingDropAnchor ||
             waypointAdjustmentSession != nil ||
             routeBuilderViewModel.isActive ||
             _isActionConfirmationCardActiveOverride
    }
    set {
      _isActionConfirmationCardActiveOverride = newValue
    }
  }

  // MARK: - Chart Camera State

  var centerCoordinate: CLLocationCoordinate2D = AppConstants.defaultMapCenter
  var zoomLevel: Double = 10.0
  var chartDirection: Measurement<UnitAngle> = Measurement(value: 0.0, unit: UnitAngle.degrees)
  var isMapMoving: Bool = false

  // MARK: - Navigation & Telemetry
  
  var currentCoordinate: CLLocationCoordinate2D?
  var horizontalAccuracy: Measurement<UnitLength>?
  var smoothedSOG: Measurement<UnitSpeed>?
  var smoothedCOG: Measurement<UnitAngle>?
  var courseState: CourseState? = nil
  var gpsState: GPSState? = nil
  
  var isDataStale: Bool {
    guard let state = gpsState else { return true }
    return state == .stale || state == .lost
  }
  
  // MARK: - Chart Visual States (Annotations)
  
  var vesselVisualState: VesselVisualState?
  var headingVectorData: HeadingVectorData?
  var gpsAccuracyVisualState: GpsAccuracyVisualState?
  var savedTrackVisualState: SavedTrackVisualState?
  var goToWaypointVisualState: WaypointVisualState?
  var visibleWaypointVisualStates: [WaypointVisualState] = []
  var draftWaypointID: String? {
    waypointService.draftWaypoint?.id
  }
  var bearingLineVisualState: BearingLineVisualState?
  var anchorVisualState: AnchorVisualState?
  var offlineMaskVisualState: OfflineMaskVisualState?
  var offlineRegionScreenLabels: [OfflineRegionScreenLabel] = []
  var highlightedOfflineRegion: HighlightedOfflineRegion? {
    chartCatalogService.highlightedOfflineRegion
  }
  var displayedTrackSessionID: String? {
    didSet {
      preferencesService.displayedTrackSessionID = displayedTrackSessionID
    }
  }

  // MARK: - Magnetic Placement

  /// Waypoint the screen-centered crosshair is attached to while a route point is being placed. Set by the map layer
  /// (`MagneticPlacementController`) from the same snap engine as the callout and the measure tool.
  var magneticAimWaypointID: String?

  /// Whether a crosshair that places route points is on screen: route creation, or a point insertion.
  var isMagneticPlacementActive: Bool {
    routeBuilderViewModel.isActive || waypointAdjustmentSession?.snapsToWaypoints == true
  }

  /// The attached waypoint as a domain entity. Always `nil` outside a placement session, whatever the identifier still
  /// holds: a position adjustment (a waypoint being moved, the anchor) must never see a leftover attachment.
  var magneticAimWaypoint: Waypoint? {
    guard isMagneticPlacementActive, let magneticAimWaypointID else { return nil }
    return waypoint(id: magneticAimWaypointID)
  }

  /// A saved waypoint by id. Snap candidates also include the target of the route being sailed, which is not a waypoint
  /// and must never be a placement target.
  func waypoint(id: String) -> Waypoint? {
    waypointService.currentWaypoints.first { $0.id == id }
  }

  // MARK: - Map Scale

  var mapScale: Measurement<UnitLength>? = nil

  // MARK: - Services & Tasks

  let chartCatalogService: ChartCatalogService
  let geoGarageSessionService: GeoGarageSessionService
  private let instrumentDampingService: InstrumentDampingService<ContinuousClock>
  private let preferencesService: PreferencesServiceProtocol
  private let waypointService: WaypointService
  private let activeNavigationService: ActiveNavigationService
  private let activeRouteService: ActiveRouteService
  private let trackService: TrackService
  private let trackRecordingService: TrackRecordingService
  private let anchorService: AnchorService
  let anchorViewModel: AnchorViewModel
  let calloutViewModel = MapCalloutViewModel()
  let measureToolViewModel = MeasureToolViewModel()
  let routeBuilderViewModel = RouteBuilderViewModel()
  @ObservationIgnored private var lastPositionedDraftID: String?
  @ObservationIgnored private var lastPositionedDraftCoordinate: CLLocationCoordinate2D?
  
  // MARK: - Waypoint Position Adjustment State
  /// Generic on-chart position picking session (crosshair + confirmation card). It started with waypoint position
  /// adjustment and is also used to place a route point, hence the configurable `title`.
  public struct WaypointPositionAdjustmentSession {
    /// What happens when the crosshair is confirmed. The case also says what the crosshair does while aiming.
    public enum Confirmation {
      /// A plain position (a waypoint being moved, the anchor): the crosshair never snaps to other waypoints.
      case position(@MainActor (CLLocationCoordinate2D) -> Void)
      /// A route point: the crosshair is pulled onto nearby waypoints, and the waypoint it is attached to (if any) is
      /// handed over with the exact position, so the point can be linked to it.
      case routePoint(@MainActor (CLLocationCoordinate2D, Waypoint?) -> Void)
    }

    public let initialCoordinate: CLLocationCoordinate2D?
    public let title: LocalizedStringKey
    public let onCancel: @MainActor () -> Void
    public let confirmation: Confirmation

    public var snapsToWaypoints: Bool {
      if case .routePoint = confirmation { return true }
      return false
    }

    public init(
      initialCoordinate: CLLocationCoordinate2D?,
      title: LocalizedStringKey = "Drag map to adjust waypoint position",
      onCancel: @MainActor @escaping () -> Void,
      confirmation: Confirmation
    ) {
      self.initialCoordinate = initialCoordinate
      self.title = title
      self.onCancel = onCancel
      self.confirmation = confirmation
    }
  }

  public var waypointAdjustmentSession: WaypointPositionAdjustmentSession?
  
  /// TaskCancellable wrappers ensure that async tasks are automatically cancelled
  /// when the ViewModel is deallocated, adhering to Swift 6 strict concurrency rules
  /// without requiring a non-isolated `deinit`.
  // Internal bookkeeping is never read by views: opt out of observation tracking.
  @ObservationIgnored private var instrumentTask: TaskCancellable?
  @ObservationIgnored private var highlightRequestsTask: TaskCancellable?
  @ObservationIgnored private var cameraDefaultsTask: TaskCancellable?
  @ObservationIgnored private var navigationActivationTask: TaskCancellable?
  @ObservationIgnored private var anchorObservationTask: TaskCancellable?
  @ObservationIgnored private var finalizedTrackSessionsTask: TaskCancellable?
  @ObservationIgnored private var centerCoordinateThrottleTask: TaskCancellable?
  @ObservationIgnored private var mapScaleThrottleTask: TaskCancellable?
  @ObservationIgnored private var pendingCenterCoordinate: CLLocationCoordinate2D?
  @ObservationIgnored private var pendingScaleAndZoom: (metersPerPoint: Double, zoomLevel: Double)?

  @ObservationIgnored private var maskCalculationTask: TaskCancellable?
  @ObservationIgnored private var displayedTrackObservationTask: TaskCancellable?
  /// Bumped on every saved-track load so a slower, older load can never overwrite a newer one.
  @ObservationIgnored private var savedTrackLoadGeneration: UInt64 = 0

  // MARK: - Lifecycle State

  @ObservationIgnored private var isStarted = false
  /// `withObservationTracking` cannot be cancelled directly; every loop captures the generation it was started in
  /// and bails out when `stop()` / `start()` has bumped it, preventing duplicate parallel loops after a restart.
  @ObservationIgnored private var observationGeneration: UInt64 = 0
  
  // MARK: - Throttled Camera Updates
  
  /// Technical Design Choice: Trailing Edge Throttling & Battery Preservation
  /// Stores the latest incoming `newCenter` in `pendingCenterCoordinate` and throttles updates using `AppConstants.Map.regionThrottleInterval` (100ms).
  /// Upon Task wake-up, reads `pendingCenterCoordinate` to ensure the freshest geographic position is applied, preventing stale data lag during continuous map gestures.
  func throttledUpdateCenterCoordinate(_ newCenter: CLLocationCoordinate2D) {
    self.pendingCenterCoordinate = newCenter
    
    guard centerCoordinateThrottleTask == nil else { return }
    let task = Task { @MainActor [weak self] in
      try? await Task.sleep(for: AppConstants.Map.regionThrottleInterval)
      guard let self = self, !Task.isCancelled else { return }
      if let latest = self.pendingCenterCoordinate {
        self.performCenterCoordinateUpdate(latest)
      }
      self.centerCoordinateThrottleTask = nil
    }
    self.centerCoordinateThrottleTask = TaskCancellable(task)
  }

  /// Forces an immediate update of centerCoordinate from the mapView.
  /// Called when map region animation or gesture completes. Clears pending state.
  func updateCenterCoordinateImmediately(_ newCenter: CLLocationCoordinate2D) {
    centerCoordinateThrottleTask?.cancel()
    centerCoordinateThrottleTask = nil
    pendingCenterCoordinate = nil
    performCenterCoordinateUpdate(newCenter, force: true)
  }

  private func performCenterCoordinateUpdate(_ newCenter: CLLocationCoordinate2D, force: Bool = false) {
    if force {
      self.centerCoordinate = newCenter
      return
    }
    let deltaDistance = self.centerCoordinate.distance(to: newCenter)
    if deltaDistance >= AppConstants.Map.coordinateUpdateThreshold {
      self.centerCoordinate = newCenter
    }
  }

  /// Technical Design Choice: Trailing Edge Throttling & Battery Preservation
  /// Stores the latest incoming scale/zoom in `pendingScaleAndZoom` and throttles updates using `AppConstants.Map.regionThrottleInterval` (100ms).
  /// Upon Task wake-up, reads `pendingScaleAndZoom` to ensure the freshest map scale and zoom level are applied.
  func throttledUpdateMapScaleAndZoom(metersPerPoint: Double, zoomLevel: Double) {
    self.pendingScaleAndZoom = (metersPerPoint, zoomLevel)
    
    guard mapScaleThrottleTask == nil else { return }
    let task = Task { @MainActor [weak self] in
      try? await Task.sleep(for: AppConstants.Map.regionThrottleInterval)
      guard let self = self, !Task.isCancelled else { return }
      if let latest = self.pendingScaleAndZoom {
        self.performMapScaleAndZoomUpdate(metersPerPoint: latest.metersPerPoint, zoomLevel: latest.zoomLevel)
      }
      self.mapScaleThrottleTask = nil
    }
    self.mapScaleThrottleTask = TaskCancellable(task)
  }

  /// Forces an immediate update of map scale and zoom level.
  /// Called when map region animation or gesture completes. Clears pending state.
  func updateMapScaleAndZoomImmediately(metersPerPoint: Double, zoomLevel: Double) {
    mapScaleThrottleTask?.cancel()
    mapScaleThrottleTask = nil
    pendingScaleAndZoom = nil
    performMapScaleAndZoomUpdate(metersPerPoint: metersPerPoint, zoomLevel: zoomLevel)
  }

  private func performMapScaleAndZoomUpdate(metersPerPoint: Double, zoomLevel: Double) {
    let newScale = Measurement(value: metersPerPoint, unit: UnitLength.meters)
    if self.mapScale != newScale {
      self.mapScale = newScale
    }
    if self.zoomLevel != zoomLevel {
      self.zoomLevel = zoomLevel
    }
  }
  
  // MARK: - Measure Tool

  var isCoordinateVisible: ((CLLocationCoordinate2D) -> Bool)?

  /// Technical Design Choice: Distance & Bearing Measurement Activation
  /// Activates the 2-point measurement tool starting from the given coordinate (e.g. callout target).
  /// Computes an initial end point positioned at a fixed screen distance from point A, independent of the map's zoom level.
  func startMeasuring(from coordinate: CLLocationCoordinate2D) {
    chartInteractedByUser()
    let initialEnd = computeInitialMeasureEndCoordinate(from: coordinate)
    measureToolViewModel.start(at: coordinate, initialEnd: initialEnd)
  }

  /// Computes an initial end coordinate positioned at a fixed screen distance from the start point,
  /// guaranteeing that the distance between Pin A and Pin B on the screen is strictly independent of the map zoom level.
  func computeInitialMeasureEndCoordinate(from coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    // 1. Retrieve current map scale (meters per point), or fallback to standard MapLibre Web Mercator (512pt) calculation for current zoom
    let mppMeters: Double
    if let mapScale {
      mppMeters = mapScale.converted(to: .meters).value
    } else {
      let latRadians = Measurement(value: coordinate.latitude, unit: UnitAngle.degrees).converted(to: .radians).value
      let calculatedMpp = AppConstants.Map.earthEquatorialMetersPerPointAtZoomZero * cos(latRadians) / pow(2.0, zoomLevel)
      mppMeters = max(calculatedMpp, 0.05)
    }

    // 2. Physical ground distance corresponding to the fixed screen distance in points
    let groundDistance = Measurement(
      value: AppConstants.Map.measureInitialPinScreenDistance * mppMeters,
      unit: UnitLength.meters
    )

    // 3. Orient towards the upper right of the screen (45°), normalized in [0, 360) and taking chart rotation into account
    let screenBearing = Measurement(value: 45.0, unit: UnitAngle.degrees)
    let rawBearing = screenBearing + chartDirection
    let geographicBearing = Measurement(value: rawBearing.normalizedDegrees, unit: UnitAngle.degrees)

    // 4. Project coordinates using Rhumb line (preserving constant bearing on Mercator chart) or Great Circle
    if let projectedCoord = coordinate.rhumbCoordinate(atDistance: groundDistance, bearing: geographicBearing) ??
                            coordinate.greatCircleCoordinate(atDistance: groundDistance, bearing: geographicBearing) {
      return projectedCoord
    }

    // Fallback in extreme degenerate conditions
    return CLLocationCoordinate2D(
      latitude: coordinate.latitude + 0.001,
      longitude: coordinate.longitude + 0.001
    )
  }

  // MARK: - Camera Multicast Stream
  
  @ObservationIgnored private var cameraMoveContinuations: [UUID: AsyncStream<CameraMoveEvent>.Continuation] = [:]
  
  /// Exposes a multicast stream for camera events.
  /// Multiple UI components (like MapLibreView) can subscribe to this stream to react to pan/zoom commands.
  var cameraMoveStream: AsyncStream<CameraMoveEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: CameraMoveEvent.self)
    let id = UUID()
    cameraMoveContinuations[id] = continuation
    
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.cameraMoveContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  /// Broadcasts a camera command to every registered UI subscriber.
  private func emitCameraMove(_ event: CameraMoveEvent) {
    for continuation in cameraMoveContinuations.values {
      continuation.yield(event)
    }
  }

  // MARK: - Initialization
  
  init(
    instrumentDampingService: InstrumentDampingService<ContinuousClock>,
    preferencesService: PreferencesServiceProtocol,
    chartCatalogService: ChartCatalogService,
    geoGarageSessionService: GeoGarageSessionService,
    anchorService: AnchorService,
    anchorViewModel: AnchorViewModel,
    trackService: TrackService,
    trackRecordingService: TrackRecordingService,
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService,
    activeRouteService: ActiveRouteService
  ) {
    self.instrumentDampingService = instrumentDampingService
    self.preferencesService = preferencesService
    self.chartCatalogService = chartCatalogService
    self.geoGarageSessionService = geoGarageSessionService
    self.anchorService = anchorService
    self.anchorViewModel = anchorViewModel
    self.waypointService = waypointService
    self.activeNavigationService = activeNavigationService
    self.activeRouteService = activeRouteService
    self.trackService = trackService
    self.trackRecordingService = trackRecordingService
    self.trackingMode = self.preferencesService.lastMapTrackingMode ?? .free

    // Pure init: only synchronous in-memory state (no Task, no observation, no stream subscription).
    // Camera state is restored here so the first rendered frame is already correct (zero flicker).
    if let initialCameraDefaults = chartCatalogService.latestCameraDefaults {
      applyCameraDefaultsIfNeeded(initialCameraDefaults)
    }
    loadSavedCameraState()
  }

  // MARK: - Lifecycle

  /// Starts every stream and observation loop. Idempotent; call once from the app bootstrap.
  func start() {
    guard !isStarted else { return }
    isStarted = true
    observationGeneration &+= 1
    let generation = observationGeneration

    setupCatalogStreams()
    setupInstrumentTask()
    setupWaypointService(generation: generation)
    setupAnchorService(generation: generation)
    setupTrackRecordingService()
    observePreferences(generation: generation)
    if let displayedTrackSessionID {
      setupDisplayedTrackObservation(sessionID: displayedTrackSessionID)
    }
  }

  /// Cancels every task and invalidates pending observation loops.
  /// Camera subscribers (`cameraMoveStream`) are owned by the UI and stay registered across a restart.
  func stop() {
    observationGeneration &+= 1
    savedTrackLoadGeneration &+= 1
    isStarted = false
    instrumentTask?.cancel()
    instrumentTask = nil
    highlightRequestsTask?.cancel()
    highlightRequestsTask = nil
    cameraDefaultsTask?.cancel()
    cameraDefaultsTask = nil
    navigationActivationTask?.cancel()
    navigationActivationTask = nil
    anchorObservationTask?.cancel()
    anchorObservationTask = nil
    finalizedTrackSessionsTask?.cancel()
    finalizedTrackSessionsTask = nil
    displayedTrackObservationTask?.cancel()
    displayedTrackObservationTask = nil
    maskCalculationTask?.cancel()
    maskCalculationTask = nil
    centerCoordinateThrottleTask?.cancel()
    centerCoordinateThrottleTask = nil
    mapScaleThrottleTask?.cancel()
    mapScaleThrottleTask = nil
  }

  // MARK: - Data Observation & Management

  private func setupCatalogStreams() {
    // Streams are obtained synchronously (before the Task starts) so nothing emitted right after `start()` is missed.
    let highlightRequestsStream = chartCatalogService.highlightRequestsStream
    highlightRequestsTask = TaskCancellable(Task { @MainActor [weak self] in
      for await region in highlightRequestsStream {
        guard !Task.isCancelled, let self else { break }
        self.fitBounds(region.bounds)
      }
    })

    let cameraDefaultsStream = chartCatalogService.cameraDefaultsStream
    cameraDefaultsTask = TaskCancellable(Task { @MainActor [weak self] in
      for await defaults in cameraDefaultsStream {
        guard !Task.isCancelled, let self else { break }
        self.applyCameraDefaultsIfNeeded(defaults)
      }
    })
  }
  
  private func setupWaypointService(generation: UInt64) {
    // Initial handling (restores GoTo visual state without overriding saved camera or tracking mode)
    handleWaypointsChange(
      waypoints: waypointService.currentWaypoints,
      draftWaypoint: waypointService.draftWaypoint
    )
    syncActiveGoToVisualState()

    observeActiveNavigation(generation: generation)
    setupNavigationActivationTask()
    observeWaypointsList(generation: generation)
  }

  private func observeActiveNavigation(generation: UInt64) {
    let activeNavigationService = self.activeNavigationService
    let activeRouteService = self.activeRouteService
    withObservationTracking {
      _ = activeNavigationService.activeLeg
      // Progress changes (auto-advance, Next/Previous, Direct To, reverse) move the target the boat is steering to.
      _ = activeRouteService.activeRoute
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.syncActiveGoToVisualState()
        self.observeActiveNavigation(generation: generation)
      }
    }
  }

  private func setupNavigationActivationTask() {
    let activationStream = activeNavigationService.navigationActivationStream
    navigationActivationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await waypoint in activationStream {
        guard !Task.isCancelled, let self else { break }
        self.handleExplicitNavigationActivation(waypoint: waypoint)
      }
    })
  }

  private func observeWaypointsList(generation: UInt64) {
    let waypointService = self.waypointService
    withObservationTracking {
      _ = waypointService.currentWaypoints
      _ = waypointService.draftWaypoint
      _ = waypointService.editPreview
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.handleWaypointsChange(
          waypoints: self.waypointService.currentWaypoints,
          draftWaypoint: self.waypointService.draftWaypoint
        )
        self.observeWaypointsList(generation: generation)
      }
    }
  }
  
  /// Observes finalized track sessions via the typed multicast stream of `TrackRecordingService`.
  /// Automatically loads and renders newly saved tracks onto the chart in a decoupled, data-driven manner.
  private func setupTrackRecordingService() {
    finalizedTrackSessionsTask?.cancel()
    // Subscribe synchronously so a session finalized right after `start()` is never missed.
    let stream = trackRecordingService.finalizedSessionsStream
    self.finalizedTrackSessionsTask = TaskCancellable(Task { @MainActor [weak self] in
      for await sessionID in stream {
        guard !Task.isCancelled, let self else { break }
        do {
          try await self.loadAndDisplaySavedTrack(
            sessionID: sessionID,
            edgePadding: MarineTheme.Spacing.large,
            centerOnTrack: false
          )
        } catch {
          Logger.chart.error("Failed to auto-display saved track \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
    })
  }
  
  private func syncActiveGoToVisualState() {
    // A route target takes the same visual path as a Go To target (marker + bearing line from the boat).
    if let resolved = activeRouteService.resolved {
      self.goToWaypointVisualState = routeTargetVisualState(for: resolved)
      self.updateBearingLine(state: self.instrumentDampingService.state)
      return
    }
    guard let leg = activeNavigationService.activeLeg else {
      self.goToWaypointVisualState = nil
      self.updateBearingLine(state: self.instrumentDampingService.state)
      return
    }
    self.goToWaypointVisualState = resolvedVisualState(for: leg.waypoint)
    self.updateBearingLine(state: self.instrumentDampingService.state)
  }

  private func routeTargetVisualState(for resolved: ResolvedActiveRoute) -> WaypointVisualState {
    WaypointVisualState(
      id: resolved.target.id,
      name: resolved.target.displayName(ordinal: resolved.targetPosition),
      coordinate: resolved.target.coordinate,
      colorHex: resolved.route.validDisplayColorHex,
      isDraft: false
    )
  }

  /// Frames the boat and the waypoint it is heading for after the user starts a route (never on cold-start
  /// restoration, so the saved camera and tracking mode stay intact).
  func frameActiveRouteLeg() {
    guard let resolved = activeRouteService.resolved else { return }
    let target = resolved.target.coordinate
    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free

    if let boatCoordinate = liveVesselCoordinate(from: instrumentDampingService.state) {
      emitCameraMove(.fitBounds(
        bounds: GeographicBoundingBox.enclosing(target, boatCoordinate),
        padding: MarineTheme.navigationTargetFramingPadding(hudBottomEdge: hudBottomEdge),
        animated: true
      ))
    } else {
      emitCameraMove(.center(coordinate: target, zoom: nil, heading: nil))
    }
  }

  /// Frames the viewport onto the newly activated GoTo leg when triggered by an explicit user command.
  /// Cold-start restoration bypasses this path so the user's saved camera position and tracking mode stay intact.
  private func handleExplicitNavigationActivation(waypoint: Waypoint) {
    let visualState = resolvedVisualState(for: waypoint)
    self.goToWaypointVisualState = visualState
    self.updateBearingLine(state: self.instrumentDampingService.state)
    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free

    let event: CameraMoveEvent
    if let boatCoordinate = liveVesselCoordinate(from: instrumentDampingService.state) {
      let bounds = GeographicBoundingBox.enclosing(visualState.coordinate, boatCoordinate)
      event = CameraMoveEvent.fitBounds(
        bounds: bounds,
        padding: MarineTheme.navigationTargetFramingPadding(hudBottomEdge: hudBottomEdge),
        animated: true
      )
    } else {
      event = CameraMoveEvent.center(coordinate: visualState.coordinate, zoom: nil, heading: nil)
    }

    emitCameraMove(event)
  }
  
  /// Refreshes all waypoint annotations and GoTo targets from the service,
  /// factoring in any active waypoint currently undergoing draft or position adjustment.
  public func refreshWaypoints() {
    handleWaypointsChange(
      waypoints: waypointService.currentWaypoints,
      draftWaypoint: waypointService.draftWaypoint
    )
  }

  /// Resolves the current visual state for a waypoint, merging any in-flight edit
  /// published as a `WaypointEditPreview` prior to database persistence.
  private func resolvedVisualState(for waypoint: Waypoint) -> WaypointVisualState {
    if let preview = waypointService.editPreview, preview.waypointID == waypoint.id {
      return WaypointVisualState(
        id: waypoint.id,
        name: preview.name,
        coordinate: preview.coordinate,
        colorHex: preview.colorHex ?? waypoint.validDisplayColorHex,
        isDraft: false
      )
    }
    return WaypointVisualState(
      id: waypoint.id,
      name: waypoint.name,
      coordinate: waypoint.coordinate,
      colorHex: waypoint.validDisplayColorHex,
      isDraft: false
    )
  }

  private func handleWaypointsChange(waypoints: [Waypoint], draftWaypoint: Waypoint? = nil) {
    var states = waypoints.compactMap { waypoint -> WaypointVisualState? in
      let isVisible: Bool
      if let preview = waypointService.editPreview, preview.waypointID == waypoint.id {
        isVisible = preview.isVisible
      } else {
        isVisible = waypoint.isVisible
      }
      guard isVisible else { return nil }
      return resolvedVisualState(for: waypoint)
    }
    
    if let draftWaypoint, draftWaypoint.isVisible {
      if !states.contains(where: { $0.id == draftWaypoint.id }) {
        states.append(
          WaypointVisualState(
            id: draftWaypoint.id,
            name: draftWaypoint.name,
            coordinate: draftWaypoint.coordinate,
            colorHex: draftWaypoint.validDisplayColorHex,
            isDraft: true
          )
        )
      }
    }
    
    self.visibleWaypointVisualStates = states
    
    if let draftWaypoint {
      let coordinateChanged: Bool
      if let lastCoord = lastPositionedDraftCoordinate {
        coordinateChanged = (lastCoord.latitude != draftWaypoint.coordinate.latitude ||
                             lastCoord.longitude != draftWaypoint.coordinate.longitude)
      } else {
        coordinateChanged = true
      }
      
      if draftWaypoint.id != lastPositionedDraftID || coordinateChanged {
        lastPositionedDraftID = draftWaypoint.id
        lastPositionedDraftCoordinate = draftWaypoint.coordinate
        positionCoordinateAtScreenFraction(draftWaypoint.coordinate, yFraction: AppConstants.Map.aimingCrosshairYFraction)
      }
    } else {
      lastPositionedDraftID = nil
      lastPositionedDraftCoordinate = nil
    }
    
    syncActiveGoToVisualState()
  }

  // MARK: - Anchor Observation
  
  private func setupAnchorService(generation: UInt64) {
    // Subscribe synchronously so no anchor state change is missed between `start()` and the first Task tick.
    let stateUpdates = anchorService.stateUpdates
    anchorObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      // Process initial state safely without persistent strong capture
      self?.handleAnchorStateChange()

      for await _ in stateUpdates {
        guard !Task.isCancelled else { break }
        self?.handleAnchorStateChange()
      }
    })
    
    observeAnchorSetupMode(generation: generation)
  }

  private func observeAnchorSetupMode(generation: UInt64) {
    let anchorViewModel = self.anchorViewModel
    withObservationTracking {
      _ = anchorViewModel.isDisplayingSetupVisuals
      _ = anchorViewModel.configuredRadius
      _ = anchorViewModel.anchorCoordinate
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.handleAnchorStateChange()
        self.observeAnchorSetupMode(generation: generation)
      }
    }
  }
  
  private func handleAnchorStateChange(vesselCoord: CLLocationCoordinate2D? = nil) {
    let status = anchorService.status
    let currentVesselCoord = vesselCoord ?? currentCoordinate ?? instrumentDampingService.state?.coordinate
    
    if status == .inactive {
      if anchorViewModel.isDisplayingSetupVisuals, let coord = currentVesselCoord {
        anchorVisualState = AnchorVisualState(
          status: .setup,
          pointCoordinate: coord,
          radius: anchorViewModel.configuredRadius,
          vesselCoordinate: nil
        )
      } else {
        anchorVisualState = nil
      }
      return
    }
    
    guard let watch = anchorService.activeWatch, let targetCoordinate = watch.coordinate else {
      anchorVisualState = nil
      return
    }
    let visualStatus: AnchorVisualStatus
    switch status {
    case .dropped: visualStatus = .dropped
    case .droppedPendingPosition: visualStatus = .setup
    case .armed:   visualStatus = .armed
    case .dragging: visualStatus = .dragging
    case .inactive: return
    }
    
    let throttledVesselCoord: CLLocationCoordinate2D? = {
      guard let newCoord = currentVesselCoord else { return nil }
      if let oldCoord = anchorVisualState?.vesselCoordinate {
        if let delta = newCoord.geodesicDistance(to: oldCoord),
           delta < Self.anchorVisualVesselThrottleDistance {
          return oldCoord
        }
      }
      return newCoord
    }()
    
    let swingCoords = watch.swingHistory.map(\.coordinate)
    
    anchorVisualState = AnchorVisualState(
      status: visualStatus,
      pointCoordinate: targetCoordinate,
      radius: watch.radius,
      vesselCoordinate: throttledVesselCoord,
      swingCoordinates: swingCoords
    )
  }

  
  // MARK: - Location Handling
  
  // MARK: - Instrument & Positioning Services
  

  // ARCHITECTURE: Single Source of Truth & Memory Safety
  // The ViewModel subscribes strictly to the Domain Service (InstrumentDampingService)
  // rather than listening to the hardware sensors directly.
  // We use `[weak self]` in an unstructured Task loop to prevent retain cycles,
  // iterating safely over the `AsyncStream` instead of relying on Combine.
  private func setupInstrumentTask() {
    let stream = instrumentDampingService.observeState()
    instrumentTask = TaskCancellable(Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled, let self = self else { break }
        self.handleInstrumentState(state)
      }
    })
  }
  
  private func handleInstrumentState(_ state: InstrumentState) {
    // Extracted directly from InstrumentState as the single source of truth
    self.currentCoordinate = state.coordinate
    self.horizontalAccuracy = state.horizontalAccuracy
    
    // The consolidated stream (InstrumentDampingService) acts as the single source of truth
    self.gpsState = state.gpsState
    
    self.smoothedSOG = state.smoothedSOG
    self.smoothedCOG = state.smoothedCOG
    self.courseState = state.courseState
    
    // Batched map refresh invoked after all data is safely assigned
    refreshMapFeatures(state: state)
  }
  
  private func refreshMapFeatures(state: InstrumentState? = nil) {
    let safeState = state ?? instrumentDampingService.state
    
    updateBearingLine(state: safeState)
    updateVesselFeature(state: safeState)
    updateHeadingVector(state: safeState)
    updateAccuracyFeature(state: safeState)
    handleAnchorStateChange(vesselCoord: safeState?.coordinate)
    
    /// Technical Design Choice: Camera Lock Suspension
    /// Auto-centering on incoming GPS updates is suspended in two cases:
    /// 1. While manual anchor position adjustment is active, to avoid pulling the camera while aiming with the crosshair.
    /// 2. While the user is actively touching/panning the map (`isMapMoving`), preventing GPS fixes from fighting
    ///    the user's touch within the tolerance margin. Once the gesture finishes, centering resumes deterministically.
    if trackingMode != .free, !isMapMoving, !anchorViewModel.isAdjustingAnchor, waypointAdjustmentSession == nil, let coordinate = safeState?.coordinate {
      let heading = (trackingMode == .courseUp) ? safeState?.smoothedCOG : nil
      let event = CameraMoveEvent.center(coordinate: coordinate, zoom: nil, heading: heading)
      emitCameraMove(event)
    }

  }

  private func updateVesselFeature(state: InstrumentState?) {
    guard let coordinate = state?.coordinate else {
      self.vesselVisualState = nil
      return
    }
    self.vesselVisualState = VesselVisualState(
      coordinate: coordinate,
      course: state?.smoothedCOG,
      isStale: (self.gpsState == .lost || self.gpsState == .stale),
      isDegraded: (self.gpsState == .degraded)
    )
  }

  private func updateHeadingVector(state: InstrumentState?) {
    guard preferencesService.isCOGVectorEnabled,
          let sog = state?.smoothedSOG,
          let cog = state?.smoothedCOG,
          let startCoordinate = state?.coordinate else {
      self.headingVectorData = nil
      return
    }
    
    let timeHorizonSeconds = preferencesService.cogVectorTimeHorizon.converted(to: .seconds).value
    let generateTicks = preferencesService.isCOGVectorTicksEnabled
    
    self.headingVectorData = HeadingVectorPredictor.predict(
      startCoordinate: startCoordinate,
      sog: sog,
      cog: cog,
      timeHorizonSeconds: timeHorizonSeconds,
      generateTicks: generateTicks
    )
  }

  private func updateAccuracyFeature(state: InstrumentState?) {
    guard let accuracy = state?.horizontalAccuracy,
          let coordinate = state?.coordinate,
          let accuracyCoords = coordinate.circularPolygon(radius: accuracy) else {
      self.gpsAccuracyVisualState = nil
      return
    }
    self.gpsAccuracyVisualState = GpsAccuracyVisualState(coordinates: accuracyCoords)
  }
  
  // MARK: - Chart State Management

  /// Changes the active chart source via `ChartCatalogService` and applies default camera bounds if no camera state was saved.
  func switchChartSource(to source: ChartSource) {
    chartCatalogService.selectChartSource(source)
    if let defaults = chartCatalogService.latestCameraDefaults, defaults.source == source {
      applyCameraDefaultsIfNeeded(defaults)
    }
  }

  /// Applies default chart position settings only if the user hasn't previously saved a camera state.
  private func applyCameraDefaultsIfNeeded(_ defaults: ChartSourceCameraDefaults) {
    guard preferencesService.savedLatitude == nil else { return }
    self.zoomLevel = defaults.defaultZoom
    let fallbackCenter: CLLocationCoordinate2D?
    switch defaults.source {
    case .localMBTiles:
      fallbackCenter = defaults.defaultCenter
    case .remoteGeoGarage, .openSeaMap:
      fallbackCenter = defaults.defaultCenter ?? liveVesselCoordinate(from: instrumentDampingService.state)
    }
    if let center = fallbackCenter {
      self.centerCoordinate = center
    }
  }

  /// Asynchronously computes the offline mask visual state on a detached background task
  /// by filtering downloaded packages for the active layer and performing topological union merging.
  /// Punches unmasked holes for both saved offline regions and the currently active selection area,
  /// guaranteeing that the active selection area is never dimmed.
  func updateOfflineMaskState(
    isSelectionActive: Bool,
    activeLayerID: String?,
    selectedBounds: GeographicBoundingBox?,
    downloads: [OfflineChartDownload]
  ) {
    maskCalculationTask?.cancel()
    maskCalculationTask = nil

    guard isSelectionActive else {
      self.offlineMaskVisualState = nil
      self.offlineRegionScreenLabels = []
      return
    }

    let targetLayer: String?
    if let id = activeLayerID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      targetLayer = id
    } else if case .remoteGeoGarage(_, let layerID) = currentChartSource, !layerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      targetLayer = layerID
    } else {
      targetLayer = availableGeoGarageLayers.first?.layer
    }

    let availableLayers = self.availableGeoGarageLayers

    let task = Task.detached(priority: .userInitiated) { [weak self] in
      if Task.isCancelled { return }

      let matchingDownloads: [OfflineChartDownload]
      if let targetLayer = targetLayer?.trimmingCharacters(in: .whitespacesAndNewlines), !targetLayer.isEmpty {
        let targetLower = targetLayer.lowercased()
        var validTargetIdentifiers: Set<String> = [targetLower]
        if let matchingLayer = availableLayers.first(where: {
          $0.layer.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == targetLower ||
          $0.brandName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == targetLower
        }) {
          validTargetIdentifiers.insert(matchingLayer.layer.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
          validTargetIdentifiers.insert(matchingLayer.brandName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
        }

        matchingDownloads = downloads.filter { download in
          let downloadLayerID = download.layerID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
          let downloadLayerName = download.layerName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

          // Strict equality only: substring matching made "layer1" match "layer10".
          return validTargetIdentifiers.contains(downloadLayerID) || validTargetIdentifiers.contains(downloadLayerName)
        }
      } else {
        matchingDownloads = []
      }

      if Task.isCancelled { return }

      var regionLabels: [OfflineRegionLabelInfo] = []
      var savedBoxes: [GeographicBoundingBox] = []
      savedBoxes.reserveCapacity(matchingDownloads.count)
      regionLabels.reserveCapacity(matchingDownloads.count)

      for download in matchingDownloads {
        guard let box = GeographicBoundingBox(wkt: download.boundsWKT) else {
          continue
        }
        savedBoxes.append(box)

        // Strict validation: Reject empty or whitespace-only names to prevent dummy values/empty labels
        let effectiveName: String?
        if let custom = download.customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
          effectiveName = custom
        } else {
          let layerNameTrimmed = download.layerName.trimmingCharacters(in: .whitespacesAndNewlines)
          effectiveName = layerNameTrimmed.isEmpty ? nil : layerNameTrimmed
        }

        if let validName = effectiveName {
          regionLabels.append(
            OfflineRegionLabelInfo(
              id: download.id.uuidString,
              name: validName,
              coordinate: box.center
            )
          )
        }
      }

      let savedPolygons = savedBoxes.map { $0.polygonCoordinates }

      var allBoxes = savedBoxes
      if let selectedBounds {
        allBoxes.append(selectedBounds)
      }
      let maskHoles = GeographicBoundingBox.mergeIntoNonIntersectingPolygons(allBoxes)

      if Task.isCancelled { return }

      let visualState = OfflineMaskVisualState(
        isActive: true,
        maskHoles: maskHoles,
        savedOfflinePolygons: savedPolygons,
        regionLabels: regionLabels
      )

      await MainActor.run { [weak self] in
        guard let self, !Task.isCancelled else { return }
        self.offlineMaskVisualState = visualState
      }
    }
    self.maskCalculationTask = TaskCancellable(task)
  }

  /// Synchronously updates the projected screen coordinates of offline region labels from the MapLibre viewport.
  /// Runs on the `@MainActor` during the camera render loop (`mapViewRegionIsChanging`) for zero-drift tracking.
  func updateOfflineRegionScreenPositions(projection: (CLLocationCoordinate2D) -> CGPoint, bounds: CGRect) {
    guard let state = offlineMaskVisualState, state.isActive, !state.regionLabels.isEmpty else {
      if !offlineRegionScreenLabels.isEmpty {
        offlineRegionScreenLabels = []
      }
      return
    }

    // Add margin so labels don't abruptly pop in/out at screen edges
    let extendedBounds = bounds.insetBy(dx: -50, dy: -50)

    self.offlineRegionScreenLabels = state.regionLabels.map { label in
      let point = projection(label.coordinate)
      let isVisible = extendedBounds.contains(point)
      return OfflineRegionScreenLabel(
        id: label.id,
        name: label.name,
        screenPoint: point,
        isVisible: isVisible
      )
    }
  }
  
  // MARK: - User Interactions
  
  /// Called when the user manually pans or zooms the chart, breaking any active tracking lock.
  func chartInteractedByUser() {
    guard trackingMode != .free else { return }
    
    preferencesService.savedTrackingMode = trackingMode
    preferencesService.lastMapTrackingMode = .free
    trackingMode = .free
  }
  
  /// Cycles through available camera tracking modes (Free -> North Up <-> Course Up).
  func toggleTrackingMode() {
    switch trackingMode {
    case .free:
      trackingMode = preferencesService.savedTrackingMode ?? .northUp
    case .northUp:
      trackingMode = .courseUp
      preferencesService.savedTrackingMode = .courseUp
    case .courseUp:
      trackingMode = .northUp
      preferencesService.savedTrackingMode = .northUp
    }
    
    preferencesService.lastMapTrackingMode = trackingMode
    
    if trackingMode != .free, let coordinate = instrumentDampingService.state?.coordinate {
      let heading = (trackingMode == .courseUp) ? instrumentDampingService.state?.smoothedCOG : nil
      let event = CameraMoveEvent.center(coordinate: coordinate, zoom: nil, heading: heading)
      emitCameraMove(event)
    }
  }
  
  /// Forces the chart camera to jump to the user's last known location while preserving the current map zoom level (`zoom: nil`).
  func centerOnUserLocation() {
    guard let coordinate = instrumentDampingService.state?.coordinate else {
      Logger.chart.warning("Cannot center: coordinate is nil. Waiting for a valid GPS fix from PositioningService.")
      return
    }
    
    let heading = (trackingMode == .courseUp) ? instrumentDampingService.state?.smoothedCOG : nil
    let event = CameraMoveEvent.center(coordinate: coordinate, zoom: nil, heading: heading)
    emitCameraMove(event)
  }
  
  /// Technical Design Choice: Camera Centering for Anchor Adjustment Mode
  /// Sets `trackingMode` to `.free` and centers the chart camera on `coordinate` in all cases,
  /// while preserving the current map zoom level intact (`zoom: nil`).
  func centerOnAnchor(coordinate: CLLocationCoordinate2D) {
    centerCamera(on: coordinate)
  }

  /// Centers the chart camera on the specified coordinate while strictly preserving the current zoom level.
  func centerCamera(on coordinate: CLLocationCoordinate2D) {
    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free
    let event = CameraMoveEvent.center(coordinate: coordinate, zoom: nil, heading: nil)
    emitCameraMove(event)
  }

  /// Positions the chart camera such that the specified coordinate appears at the desired viewport fractions
  /// (e.g. yFraction: AppConstants.Map.aimingCrosshairYFraction places the coordinate comfortably above bottom sheets).
  ///
  /// Why `lastMapTrackingMode` is intentionally NOT persisted here: this is also triggered automatically by a
  /// waypoint draft preview, which must not overwrite the user's saved tracking mode.
  func positionCoordinateAtScreenFraction(_ coordinate: CLLocationCoordinate2D, yFraction: CGFloat = AppConstants.Map.aimingCrosshairYFraction, xFraction: CGFloat = 0.5) {
    self.trackingMode = .free
    let event = CameraMoveEvent.positionAtScreenFraction(coordinate: coordinate, yFraction: yFraction, xFraction: xFraction)
    emitCameraMove(event)
  }

  // MARK: - Waypoint Position Adjustment Actions

  /// Starts the on-map position adjustment. The editor stays decoupled: it passes its current coordinate
  /// and receives the picked one through `onConfirm` (full `CLLocationDegrees` precision, no rounding here).
  public func startWaypointPositionAdjustment(
    initialCoordinate: CLLocationCoordinate2D?,
    title: LocalizedStringKey = "Drag map to adjust waypoint position",
    onCancel: @MainActor @escaping () -> Void,
    onConfirm: @MainActor @escaping (CLLocationCoordinate2D) -> Void
  ) {
    let targetCoordinate = initialCoordinate ?? centerCoordinate
    centerCamera(on: targetCoordinate)
    magneticAimWaypointID = nil
    self.waypointAdjustmentSession = WaypointPositionAdjustmentSession(
      initialCoordinate: targetCoordinate,
      title: title,
      onCancel: onCancel,
      confirmation: .position(onConfirm)
    )
  }

  /// Starts an on-map session to place a route point. Unlike a plain position adjustment, the crosshair is pulled onto
  /// nearby waypoints so a point can land exactly on one (and be linked to it).
  public func startRoutePointPlacement(
    initialCoordinate: CLLocationCoordinate2D?,
    title: LocalizedStringKey,
    onCancel: @MainActor @escaping () -> Void,
    onConfirm: @MainActor @escaping (CLLocationCoordinate2D, Waypoint?) -> Void
  ) {
    let targetCoordinate = initialCoordinate ?? centerCoordinate
    centerCamera(on: targetCoordinate)
    magneticAimWaypointID = nil
    self.waypointAdjustmentSession = WaypointPositionAdjustmentSession(
      initialCoordinate: targetCoordinate,
      title: title,
      onCancel: onCancel,
      confirmation: .routePoint(onConfirm)
    )
  }

  public func cancelWaypointPositionAdjustment() {
    let session = waypointAdjustmentSession
    waypointAdjustmentSession = nil
    magneticAimWaypointID = nil
    session?.onCancel()
  }

  public func confirmWaypointPositionAdjustment(to coordinate: CLLocationCoordinate2D, snappedTo waypoint: Waypoint? = nil) {
    let session = waypointAdjustmentSession
    waypointAdjustmentSession = nil
    magneticAimWaypointID = nil
    switch session?.confirmation {
    case .position(let confirm):
      confirm(coordinate)
    case .routePoint(let confirm):
      confirm(coordinate, waypoint)
    case nil:
      break
    }
    refreshWaypoints()
  }

  // MARK: - Route Building

  /// Starts the on-chart route creation session. Free camera mode is forced so the vessel-follow logic can never
  /// move the map under the crosshair while the user is placing points.
  func startRouteBuilding(
    routeService: RouteService,
    onCancel: @MainActor @escaping () -> Void,
    onSaved: @MainActor @escaping (Route) -> Void
  ) {
    trackingMode = .free
    magneticAimWaypointID = nil
    routeBuilderViewModel.start(routeService: routeService, onCancel: onCancel, onSaved: onSaved)
  }

  /// Returns whether a coordinate is currently visible in the visible map area.
  func isCoordinateVisibleOnMap(_ coordinate: CLLocationCoordinate2D) -> Bool {
    if let isVisible = isCoordinateVisible?(coordinate) {
      return isVisible
    }
    return currentVisibleBounds?.contains(coordinate) ?? false
  }

  /// Centers the map camera on the specified measure pin if it is not currently visible on the chart.
  /// Strictly preserves the current map zoom level.
  func centerOnMeasurePinIfNeeded(_ pin: ActiveMeasurePin) {
    let coordinate: CLLocationCoordinate2D?
    switch pin {
    case .start:
      coordinate = measureToolViewModel.startCoordinate
    case .end:
      coordinate = measureToolViewModel.endCoordinate
    }
    guard let coordinate else { return }

    if !isCoordinateVisibleOnMap(coordinate) {
      Logger.navigation.info("Measure pin \(pin == .start ? "A" : "B", privacy: .public) is off-screen. Re-centering map camera on pin coordinate.")
      centerCamera(on: coordinate)
    }
  }

  /// Smoothly centers and fits the map camera to the specified geographic bounding box.
  /// Sets `trackingMode` to `.free` to allow arbitrary map framing.
  func fitBounds(
    _ bounds: GeographicBoundingBox,
    padding: UIEdgeInsets? = nil,
    animated: Bool = true
  ) {
    let resolvedPadding = padding ?? UIEdgeInsets(
      top: MarineTheme.Spacing.extraLarge,
      left: MarineTheme.Spacing.extraLarge,
      bottom: MarineTheme.Spacing.extraLarge,
      right: MarineTheme.Spacing.extraLarge
    )
    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free
    let event = CameraMoveEvent.fitBounds(bounds: bounds, padding: resolvedPadding, animated: animated)
    emitCameraMove(event)
  }

  /// Highlights a specific offline chart package boundary in the catalog and frames the viewport to its bounds.
  func highlightOfflineRegion(id: UUID, name: String, bounds: GeographicBoundingBox, layerID: String?) {
    chartCatalogService.highlightOfflineRegion(id: id, name: name, bounds: bounds, layerID: layerID)
  }

  /// Clears the active offline chart highlight and removes its frame from the map.
  func clearOfflineRegionHighlight() {
    chartCatalogService.clearOfflineRegionHighlight()
  }

  // MARK: - Saved Tracks
  
  func loadAndDisplaySavedTrack(
    sessionID: String,
    edgePadding: CGFloat? = nil,
    centerOnTrack: Bool = true
  ) async throws {
    let resolvedPadding = edgePadding ?? MarineTheme.Spacing.large
    // Only the most recently requested load may publish its result (two awaits below can interleave calls).
    savedTrackLoadGeneration &+= 1
    let generation = savedTrackLoadGeneration
    // Switch to free tracking mode when viewing a saved track
    if centerOnTrack {
      trackingMode = .free
      preferencesService.lastMapTrackingMode = .free
    }

    let points = try await trackService.fetchTrackPoints(for: sessionID)
    guard generation == savedTrackLoadGeneration else { return }
    guard !points.isEmpty else {
      clearSavedTrack()
      return
    }
    
    let (visualState, bounds) = await Task.detached(priority: .userInitiated) {
      Self.processTrackData(points)
    }.value

    guard generation == savedTrackLoadGeneration else { return }
    guard let visualState = visualState else {
      clearSavedTrack()
      return
    }
    
    self.savedTrackVisualState = visualState
    self.displayedTrackSessionID = sessionID
    setupDisplayedTrackObservation(sessionID: sessionID)
    
    if centerOnTrack {
      if let bounds = bounds {
        let event = CameraMoveEvent.fitBounds(bounds: bounds, padding: UIEdgeInsets(top: resolvedPadding, left: resolvedPadding, bottom: resolvedPadding, right: resolvedPadding), animated: true)
        emitCameraMove(event)
      } else if let firstPoint = points.first {
        let center = firstPoint.coordinate
        let event = CameraMoveEvent.center(coordinate: center, zoom: 10.0, heading: nil)
        emitCameraMove(event)
      }
    }
  }
  
  private func setupDisplayedTrackObservation(sessionID: String) {
    displayedTrackObservationTask?.cancel()
    // The stream is captured up front and `self` is only bound per element: a long-lived strong `self`
    // across the `for await` would keep the ViewModel alive for as long as the database stream stays open.
    let sessionStream = trackService.observeTrackSession(id: sessionID)
    displayedTrackObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await session in sessionStream {
        guard !Task.isCancelled, let self else { break }
        if session == nil {
          Logger.chart.info("Displayed track \(sessionID, privacy: .public) was deleted, clearing from chart")
          self.clearSavedTrack()
          break
        }
      }
    })
  }

  func clearSavedTrack() {
    // Invalidate any in-flight load so it cannot re-display a track the user just cleared.
    savedTrackLoadGeneration &+= 1
    displayedTrackObservationTask?.cancel()
    displayedTrackObservationTask = nil
    self.savedTrackVisualState = nil
    self.displayedTrackSessionID = nil
  }
  
  nonisolated private static func processTrackData(_ points: [TrackPoint]) -> (SavedTrackVisualState?, GeographicBoundingBox?) {
    guard points.count >= 2 else { return (nil, nil) }
    
    let strideCount = max(1, points.count / 10000)
    
    var minLat = 90.0, maxLat = -90.0
    var minLon = 180.0, maxLon = -180.0
    
    var segments: [[CLLocationCoordinate2D]] = []
    var currentSegment: [CLLocationCoordinate2D] = []
    var currentSegmentIndex: Int?
    var lastLon: Double?
    var crossesAntimeridian = false
    
    for (index, point) in points.enumerated() {
      if index % strideCount != 0 && index != 0 && index != points.count - 1 {
        continue
      }
      
      let lat = point.coordinate.latitude
      let lon = point.coordinate.longitude
      
      if lat < minLat { minLat = lat }
      if lat > maxLat { maxLat = lat }
      if lon < minLon { minLon = lon }
      if lon > maxLon { maxLon = lon }
      
      if let lLon = lastLon, abs(lon - lLon) > 180 {
        crossesAntimeridian = true
      }
      lastLon = lon
      
      if let currentIdx = currentSegmentIndex, currentIdx != point.segmentIndex {
        if currentSegment.count >= 2 {
          segments.append(currentSegment)
        }
        currentSegment = []
      }
      currentSegmentIndex = point.segmentIndex
      currentSegment.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
    }
    
    if currentSegment.count >= 2 {
      segments.append(currentSegment)
    }
    
    guard !segments.isEmpty else { return (nil, nil) }
    
    let bounds: GeographicBoundingBox?
    if crossesAntimeridian {
      bounds = nil
    } else {
      bounds = GeographicBoundingBox(
        southWest: CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
        northEast: CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon)
      )
    }
    
    return (SavedTrackVisualState(segments: segments), bounds)
  }

  // MARK: - Persistence
  
  func saveCameraState() {
    preferencesService.saveCameraState(coordinate: centerCoordinate, zoom: zoomLevel, direction: chartDirection.converted(to: .degrees).value)
  }
  
  func loadSavedCameraState() {
    if let state = preferencesService.loadCameraState() {
      self.centerCoordinate = state.coordinate
      self.zoomLevel = state.zoom
      self.chartDirection = Measurement(value: state.direction, unit: UnitAngle.degrees)
    }
  }

  // MARK: - Preferences Observation
  
  private func observePreferences(generation: UInt64) {
    withObservationTracking {
      _ = preferencesService.isCOGVectorEnabled
      _ = preferencesService.cogVectorTimeHorizon
      _ = preferencesService.isCOGVectorTicksEnabled
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.updateHeadingVector(state: self.instrumentDampingService.state)
        self.observePreferences(generation: generation)
      }
    }
  }
  
  /// Returns the vessel coordinate strictly when GPS state is `.active` or `.degraded`.
  /// Rejects `.lost` and `.stale` states so camera framing and bearing lines never anchor onto a dead cached position.
  private func liveVesselCoordinate(from state: InstrumentState?) -> CLLocationCoordinate2D? {
    guard let state,
          state.gpsState == .active || state.gpsState == .degraded,
          let coordinate = state.coordinate,
          CLLocationCoordinate2DIsValid(coordinate) else {
      return nil
    }
    return coordinate
  }

  private func updateBearingLine(state: InstrumentState?) {
    guard let current = liveVesselCoordinate(from: state),
          let waypoint = goToWaypointVisualState?.coordinate else {
      bearingLineVisualState = nil
      return
    }
    bearingLineVisualState = BearingLineVisualState(
      coordinates: [current, waypoint],
      colorHex: goToWaypointVisualState?.colorHex
    )
  }
}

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
  case center(coordinate: CLLocationCoordinate2D, zoom: Double?, heading: Measurement<UnitAngle>?, isAutoFollow: Bool = false)
  case fitBounds(bounds: GeographicBoundingBox, padding: UIEdgeInsets, animated: Bool)
  case positionAtScreenFraction(coordinate: CLLocationCoordinate2D, yFraction: CGFloat, xFraction: CGFloat)
}

/// Minimal chart coordination interface for collaborators (such as `OfflineSelectionViewModel`)
/// that need visible bounds, HUD top clearance, camera framing, and transient tool preemption
/// without coupling to the concrete `ChartViewModel`.
@MainActor
protocol ChartCameraControlling: AnyObject {
  var currentVisibleBounds: GeographicBoundingBox? { get }
  var hudBottomEdge: CGFloat? { get }
  func fitBounds(
    _ bounds: GeographicBoundingBox,
    padding: UIEdgeInsets?,
    animated: Bool
  )
  func dismissTransientTools()
  /// Synchronizes offline region selection mode so chart camera rules (auto-follow suspension,
  /// Course-Up inset clearing, and one-shot Locate recentering) apply without coupling to `OfflineSelectionViewModel`.
  func setOfflineSelectionActive(_ isActive: Bool)
}

/// Owns the interactive chart viewport state, camera commands, 100 ms trailing-edge gesture throttling,
/// camera persistence, vessel tracking modes, and on-chart tool sessions (callout, measure, route builder,
/// position picker). Pure domain-to-visual-state projections live in `ChartOverlayViewModel` and
/// `SavedTrackDisplayViewModel`.
@Observable
@MainActor
final class ChartViewModel: ChartCameraControlling {

  // MARK: - Viewport & Camera State

  var trackingMode: ChartTrackingMode = .free

  private var storedCurrentVisibleBounds: GeographicBoundingBox?
  var currentVisibleBounds: GeographicBoundingBox? {
    get { storedCurrentVisibleBounds }
    set {
      guard storedCurrentVisibleBounds != newValue else { return }
      storedCurrentVisibleBounds = newValue
    }
  }

  /// Bottom edge of the telemetry HUD in screen coordinates, measured by `MainView`. Camera framings use it
  /// so framed content stays clear of the HUD whatever its height (1 or 2 rows). `nil` until measured.
  var hudBottomEdge: CGFloat?

  var centerCoordinate: CLLocationCoordinate2D = AppConstants.defaultMapCenter
  var zoomLevel: Double = 10.0

  private var storedChartDirection: Measurement<UnitAngle> = Measurement(value: 0.0, unit: UnitAngle.degrees)
  var chartDirection: Measurement<UnitAngle> {
    get { storedChartDirection }
    set {
      guard storedChartDirection != newValue else { return }
      storedChartDirection = newValue
    }
  }

  var isMapMoving: Bool = false
  var mapScale: Measurement<UnitLength>? = nil

  #if DEBUG
  /// True once MapLibre has mounted the base raster source and completed a fully rendered frame or idle state.
  /// Kept `@ObservationIgnored` so 60 Hz frame callbacks never trigger SwiftUI view invalidations.
  @ObservationIgnored private(set) var debugIsMapFullyRendered: Bool = false

  func debugReportMapRenderState(hasBaseRaster: Bool, fullyRendered: Bool, isIdle: Bool) {
    guard hasBaseRaster else {
      debugIsMapFullyRendered = false
      return
    }
    debugIsMapFullyRendered = fullyRendered || isIdle
  }
  #endif

  // MARK: - Interaction State & Tool ViewModels

  /// Interaction-only projection of `AnchorSetupPreview` so radius tweaks never invalidate views
  /// reading `interactionState` (`MainView`), while mode transitions still trigger immediate updates.
  private enum AnchorInteractionPhase: Equatable {
    case none
    case adjusting
    case preparingDrop

    init(preview: AnchorSetupPreview?) {
      if preview?.isAdjustingAnchor == true {
        self = .adjusting
      } else if preview?.isPreparingDropAnchor == true {
        self = .preparingDrop
      } else {
        self = .none
      }
    }
  }

  /// Mirrors only the interaction phase of `anchorService.setupPreview` inside `@Observable` tracking so SwiftUI views
  /// reading `interactionState` invalidate on mode transitions without tracking radius changes or 1 Hz GPS fixes.
  private var observedAnchorInteractionPhase: AnchorInteractionPhase = .none

  /// Mirrors `OfflineSelectionViewModel.isSelectionModeActive` through `ChartCameraControlling` so chart camera
  /// commands (`toggleTrackingMode`, GPS auto-follow, stale stream filtering) respect offline region selection.
  private var isOfflineSelectionActive: Bool = false

  /// Active chart interaction mode derived from chart-owned sessions, anchor setup preview,
  /// and offline selection state synchronized through `ChartCameraControlling`.
  var interactionState: ChartInteractionState {
    interactionState(isOfflineSelectionActive: isOfflineSelectionActive)
  }

  /// Resolves the chart interaction mode for an explicit offline-selection flag (used internally by
  /// `interactionState` and directly by unit tests exercising priority resolution).
  func interactionState(isOfflineSelectionActive: Bool) -> ChartInteractionState {
    _ = observedAnchorInteractionPhase
    let preview = anchorService.setupPreview
    return ChartInteractionState.resolve(
      isAdjustingAnchor: preview?.isAdjustingAnchor == true,
      isPreparingDropAnchor: preview?.isPreparingDropAnchor == true,
      isPickingPosition: waypointAdjustmentSession != nil,
      positionPickerSnapsToWaypoints: waypointAdjustmentSession?.snapsToWaypoints == true,
      isBuildingRoute: routeBuilderViewModel.isActive,
      isOfflineSelectionActive: isOfflineSelectionActive,
      isMeasuring: measureToolViewModel.isActive,
      isCalloutVisible: calloutViewModel.isCalloutVisible
    )
  }

  let calloutViewModel: MapCalloutViewModel
  let measureToolViewModel = MeasureToolViewModel()
  let routeBuilderViewModel = RouteBuilderViewModel()

  public private(set) var waypointAdjustmentSession: WaypointPositionAdjustmentSession?

  /// Waypoint the screen-centered crosshair is attached to while a route point is being placed. Set by the map layer
  /// (`MagneticPlacementController`) from the same snap engine as the callout and the measure tool.
  /// Kept as its own `@Observable` property (outside `interactionState`) so 120 Hz snap changes only invalidate
  /// isolated HUD subviews and never re-evaluate `MainView.body`.
  var magneticAimWaypointID: String?

  /// The attached waypoint as a domain entity. Always `nil` outside a placement session, whatever the identifier still
  /// holds: a position adjustment (a waypoint being moved, the anchor) must never see a leftover attachment.
  var magneticAimWaypoint: Waypoint? {
    guard interactionState.isMagneticPlacementActive, let magneticAimWaypointID else { return nil }
    return waypoint(id: magneticAimWaypointID)
  }

  /// A saved waypoint by id. Snap candidates also include the target of the route being sailed, which is not a waypoint
  /// and must never be a placement target.
  func waypoint(id: String) -> Waypoint? {
    waypointService.currentWaypoints.first { $0.id == id }
  }

  // MARK: - Services

  private let chartCatalogService: ChartCatalogService
  private let instrumentDampingService: any InstrumentStateProviding
  private let preferencesService: PreferencesServiceProtocol
  private let waypointService: WaypointService
  private let activeNavigationService: ActiveNavigationService
  private let anchorService: AnchorService
  @ObservationIgnored private let clock: any Clock<Duration>

  // MARK: - Lifecycle & Tasks

  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var isPausedForBackground = false
  /// `withObservationTracking` cannot be cancelled directly; every loop captures the generation it was started in
  /// and bails out when `stop()` / `start()` has bumped it, preventing duplicate parallel loops after a restart.
  @ObservationIgnored private var observationGeneration: UInt64 = 0

  @ObservationIgnored private var lastPositionedDraftID: String?
  @ObservationIgnored private var lastPositionedDraftCoordinate: CLLocationCoordinate2D?

  @ObservationIgnored private var instrumentTask: TaskCancellable?
  @ObservationIgnored private var highlightRequestsTask: TaskCancellable?
  @ObservationIgnored private var cameraDefaultsTask: TaskCancellable?
  @ObservationIgnored private var navigationActivationTask: TaskCancellable?
  @ObservationIgnored private var anchorObservationTask: TaskCancellable?
  @ObservationIgnored private var centerCoordinateThrottleTask: TaskCancellable?
  @ObservationIgnored private var mapScaleThrottleTask: TaskCancellable?
  @ObservationIgnored private var cameraSaveThrottleTask: TaskCancellable?
  @ObservationIgnored private var hasPendingCameraSave = false
  @ObservationIgnored private var pendingCenterCoordinate: CLLocationCoordinate2D?
  @ObservationIgnored private var pendingScaleAndZoom: (metersPerPoint: Double, zoomLevel: Double)?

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
    instrumentDampingService: any InstrumentStateProviding,
    preferencesService: PreferencesServiceProtocol,
    chartCatalogService: ChartCatalogService,
    anchorService: AnchorService,
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService,
    magneticDeclinationService: MagneticDeclinationService,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.calloutViewModel = MapCalloutViewModel(
      magneticDeclinationService: magneticDeclinationService
    )
    self.instrumentDampingService = instrumentDampingService
    self.preferencesService = preferencesService
    self.chartCatalogService = chartCatalogService
    self.anchorService = anchorService
    self.waypointService = waypointService
    self.activeNavigationService = activeNavigationService
    self.clock = clock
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
    setupNavigationActivationTask()
    setupDraftWaypointObservation(generation: generation)
    if !isPausedForBackground {
      setupInstrumentTask(replayCurrent: true)
      setupAnchorInteractionObservation()
    }
  }

  /// Cancels every task and invalidates pending observation loops.
  /// Camera subscribers (`cameraMoveStream`) are owned by the UI and stay registered across a restart.
  func stop() {
    observationGeneration &+= 1
    isStarted = false
    isPausedForBackground = false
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
    centerCoordinateThrottleTask?.cancel()
    centerCoordinateThrottleTask = nil
    mapScaleThrottleTask?.cancel()
    mapScaleThrottleTask = nil
    cameraSaveThrottleTask?.cancel()
    cameraSaveThrottleTask = nil
    hasPendingCameraSave = false
  }

  /// Suspends background-redundant 1 Hz auto-follow camera updates and anchor-preview observation
  /// while the app is in `.background` (screen off).
  /// Why: avoids emitting MapLibre camera moves and waking `@MainActor` at 1 Hz when no chart frame
  /// can be rendered, while keeping domain instrument and navigation services running uninterrupted.
  func pauseForBackground() {
    flushPendingCameraSaveIfNeeded()
    guard !isPausedForBackground else { return }
    isPausedForBackground = true
    guard isStarted else { return }
    instrumentTask?.cancel()
    instrumentTask = nil
    anchorObservationTask?.cancel()
    anchorObservationTask = nil
  }

  /// Resumes auto-follow camera tracking and anchor-preview observation upon returning to `.active`,
  /// immediately syncing the camera to the latest vessel position before the first visible frame.
  func resumeFromBackground() {
    guard isPausedForBackground else { return }
    isPausedForBackground = false
    guard isStarted else { return }
    if let currentState = instrumentDampingService.state {
      handleInstrumentStateForAutoFollow(currentState)
    }
    setupInstrumentTask(replayCurrent: false)
    setupAnchorInteractionObservation()
  }

  // MARK: - Throttled Camera Updates

  /// Trailing-edge throttling (100 ms) prevents high-frequency map gestures from flooding SwiftUI updates
  /// while ensuring the freshest geographic position is always applied upon wake-up.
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
      if self.centerCoordinate.latitude != newCenter.latitude || self.centerCoordinate.longitude != newCenter.longitude {
        self.centerCoordinate = newCenter
      }
      return
    }
    let deltaDistance = self.centerCoordinate.distance(to: newCenter)
    if deltaDistance >= AppConstants.Map.coordinateUpdateThreshold {
      self.centerCoordinate = newCenter
    }
  }

  /// Trailing-edge throttling (100 ms) for scale and zoom updates during active gestures.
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

  // MARK: - Stream & Observation Setup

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

  private func setupInstrumentTask(replayCurrent: Bool) {
    let stream = instrumentDampingService.observeState(replayCurrent: replayCurrent)
    instrumentTask = TaskCancellable(Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled, let self, !self.isPausedForBackground else { break }
        self.handleInstrumentStateForAutoFollow(state)
      }
    })
  }

  private func handleInstrumentStateForAutoFollow(_ state: InstrumentState) {
    guard !isPausedForBackground else { return }
    // Auto-centering on incoming GPS updates is suspended in two cases:
    // 1. While a centered crosshair aiming or north-up offline-selection mode is active (`interactionState.suspendsCameraAutoFollow`),
    //    so incoming fixes never pull or rotate the chart away from the active tool.
    // 2. While the user is actively touching/panning the map (`isMapMoving`), preventing GPS fixes from fighting
    //    the user's touch within the tolerance margin. Once the gesture finishes, centering resumes deterministically.
    if trackingMode != .free, !isMapMoving, !interactionState.suspendsCameraAutoFollow, let coordinate = state.coordinate {
      let heading = (trackingMode == .courseUp) ? state.liveCourseOverGround : nil
      if cameraMoveContinuations.isEmpty {
        // No MapLibreView mounted yet (e.g. cold background wake-up before foreground presentation):
        // update the viewport snapshot directly so `applyInitialViewportCamera` and `restoreCameraAfterStyleLoad`
        // open immediately at the vessel's latest position without a jump or style-load overwrite.
        if centerCoordinate.latitude != coordinate.latitude || centerCoordinate.longitude != coordinate.longitude {
          centerCoordinate = coordinate
        }
        if let heading {
          chartDirection = heading
        }
      } else {
        emitCameraMove(.center(coordinate: coordinate, zoom: nil, heading: heading, isAutoFollow: true))
      }
    }
  }

  private func setupNavigationActivationTask() {
    let activationStream = activeNavigationService.navigationActivationStream
    navigationActivationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await activation in activationStream {
        guard !Task.isCancelled, let self else { break }
        self.handleExplicitNavigationActivation(activation)
      }
    })
  }

  private func setupDraftWaypointObservation(generation: UInt64) {
    handleDraftWaypointChange(waypointService.draftWaypoint)
    observeDraftWaypoint(generation: generation)
  }

  private func observeDraftWaypoint(generation: UInt64) {
    let waypointService = self.waypointService
    withObservationTracking {
      _ = waypointService.draftWaypoint
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.handleDraftWaypointChange(self.waypointService.draftWaypoint)
        self.observeDraftWaypoint(generation: generation)
      }
    }
  }

  private func handleDraftWaypointChange(_ draftWaypoint: Waypoint?) {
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
  }

  private func setupAnchorInteractionObservation() {
    syncAnchorInteractionPhase(preview: anchorService.setupPreview)

    // Subscribe synchronously without replaying the snapshot we already synced above.
    let stateUpdates = anchorService.observeStateUpdates(replayCurrent: false)
    anchorObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await state in stateUpdates {
        guard !Task.isCancelled, let self, !self.isPausedForBackground else { break }
        self.syncAnchorInteractionPhase(preview: state.setupPreview)
      }
    })
  }

  private func syncAnchorInteractionPhase(preview: AnchorSetupPreview?) {
    // Consume the buffered snapshot rather than re-reading live `anchorService.setupPreview` so rapid
    // transitions through `.none` (e.g. `.adjusting -> nil -> .adjusting`) never skip preemption.
    let interactionPhase = AnchorInteractionPhase(preview: preview)
    if observedAnchorInteractionPhase != interactionPhase {
      observedAnchorInteractionPhase = interactionPhase
      if interactionPhase != .none {
        dismissTransientTools()
      }
      if interactionPhase == .adjusting, trackingMode != .free {
        trackingMode = .free
      }
    }
  }

  // MARK: - Default Camera

  /// Applies default chart position settings only if the user hasn't previously saved a camera state.
  private func applyCameraDefaultsIfNeeded(_ defaults: ChartSourceCameraDefaults) {
    guard preferencesService.savedLatitude == nil else { return }
    self.zoomLevel = defaults.defaultZoom
    let fallbackCenter: CLLocationCoordinate2D?
    switch defaults.source {
    case .localMBTiles:
      fallbackCenter = defaults.defaultCenter
    case .remoteGeoGarage, .openSeaMap:
      fallbackCenter = defaults.defaultCenter ?? instrumentDampingService.state?.liveCoordinate
    }
    if let center = fallbackCenter {
      self.centerCoordinate = center
    }
  }

  // MARK: - User Interactions & Camera Framing

  /// Called when the user manually pans or zooms the chart, breaking any active tracking lock.
  func chartInteractedByUser() {
    guard trackingMode != .free else { return }

    preferencesService.savedTrackingMode = trackingMode
    preferencesService.lastMapTrackingMode = .free
    trackingMode = .free
  }

  /// Cycles through available camera tracking modes (Free -> North Up <-> Course Up).
  ///
  /// While an aiming crosshair or north-up offline-selection mode is active (`interactionState.suspendsCameraAutoFollow`),
  /// tracking stays `.free` and tapping Locate performs a one-shot recenter on the vessel instead of engaging Course Up
  /// (whose top look-ahead `contentInset` and heading rotation conflict with crosshair alignment and north-up projections).
  func toggleTrackingMode() {
    if interactionState.suspendsCameraAutoFollow {
      if trackingMode != .free {
        trackingMode = .free
      }
      centerOnUserLocation()
      return
    }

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
      let heading = (trackingMode == .courseUp) ? instrumentDampingService.state?.liveCourseOverGround : nil
      emitCameraMove(.center(coordinate: coordinate, zoom: nil, heading: heading))
    }
  }

  /// Forces the chart camera to jump to the user's last known location while preserving the current map zoom level (`zoom: nil`).
  func centerOnUserLocation() {
    guard let coordinate = instrumentDampingService.state?.coordinate else {
      Logger.chart.warning("Cannot center: coordinate is nil. Waiting for a valid GPS fix from PositioningService.")
      return
    }

    let heading = (trackingMode == .courseUp && !interactionState.suspendsCameraAutoFollow)
      ? instrumentDampingService.state?.liveCourseOverGround
      : nil
    emitCameraMove(.center(coordinate: coordinate, zoom: nil, heading: heading))
  }

  /// Centers the chart camera on the specified coordinate. Preserves the current zoom level when `zoom` is `nil`.
  func centerCamera(on coordinate: CLLocationCoordinate2D, zoom: Double? = nil) {
    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free
    emitCameraMove(.center(coordinate: coordinate, zoom: zoom, heading: nil))
  }

  /// Positions the chart camera such that the specified coordinate appears at the desired viewport fractions
  /// (e.g. yFraction: AppConstants.Map.aimingCrosshairYFraction places the coordinate comfortably above bottom sheets).
  ///
  /// Why `lastMapTrackingMode` is intentionally NOT persisted here: this is also triggered automatically by a
  /// waypoint draft preview, which must not overwrite the user's saved tracking mode.
  func positionCoordinateAtScreenFraction(
    _ coordinate: CLLocationCoordinate2D,
    yFraction: CGFloat = AppConstants.Map.aimingCrosshairYFraction,
    xFraction: CGFloat = 0.5
  ) {
    self.trackingMode = .free
    emitCameraMove(.positionAtScreenFraction(coordinate: coordinate, yFraction: yFraction, xFraction: xFraction))
  }

  /// Frames the viewport onto the newly activated Go To or route leg when triggered by an explicit user command.
  /// Cold-start restoration bypasses this path so the user's saved camera position and tracking mode stay intact.
  private func handleExplicitNavigationActivation(_ activation: ActiveNavigationActivation) {
    let targetCoordinate: CLLocationCoordinate2D
    switch activation {
    case .goTo(let waypoint):
      // Always frame the persisted target coordinate (never an unsaved edit preview), matching ChartOverlayViewModel
      // and live telemetry (`SAFETY_INVARIANTS.md` §4).
      targetCoordinate = waypoint.coordinate
    case .route(let resolved):
      targetCoordinate = resolved.target.coordinate
    }

    self.trackingMode = .free
    self.preferencesService.lastMapTrackingMode = .free

    if let boatCoordinate = instrumentDampingService.state?.liveCoordinate {
      let bounds = GeographicBoundingBox.enclosing(targetCoordinate, boatCoordinate)
      emitCameraMove(.fitBounds(
        bounds: bounds,
        padding: MarineTheme.navigationTargetFramingPadding(hudBottomEdge: hudBottomEdge),
        animated: true
      ))
    } else {
      emitCameraMove(.center(coordinate: targetCoordinate, zoom: nil, heading: nil))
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
    emitCameraMove(.fitBounds(bounds: bounds, padding: resolvedPadding, animated: animated))
  }

  /// Frames a `ChartFramingTarget` on the chart, fitting its bounding box or centering on a fallback coordinate
  /// (e.g. for tracks crossing the ±180° anti-meridian where a bounding box would span the full globe).
  func frame(
    _ target: ChartFramingTarget,
    edgePadding: CGFloat = MarineTheme.Spacing.large
  ) {
    switch target {
    case .bounds(let bounds):
      let insets = UIEdgeInsets(top: edgePadding, left: edgePadding, bottom: edgePadding, right: edgePadding)
      fitBounds(bounds, padding: insets, animated: true)
    case .center(let coordinate):
      centerCamera(on: coordinate, zoom: 10.0)
    }
  }

  // MARK: - Transient Tool Preemption

  /// Dismisses transient inspection tools (callout and measure tool) so entering a higher-priority
  /// modal chart mode never leaves them active underneath or lets them reappear on exit.
  func dismissTransientTools() {
    calloutViewModel.dismissIfNeeded()
    if measureToolViewModel.isActive {
      measureToolViewModel.stop()
    }
  }

  /// Synchronizes offline region selection mode into `ChartViewModel`, forcing `.free` on entry
  /// (without overwriting `savedTrackingMode`) so Course Up cannot rotate the chart or apply look-ahead insets.
  func setOfflineSelectionActive(_ isActive: Bool) {
    if isOfflineSelectionActive != isActive {
      isOfflineSelectionActive = isActive
    }
    if isActive, trackingMode != .free {
      trackingMode = .free
    }
  }

  // MARK: - Measure Tool

  @ObservationIgnored var isCoordinateVisible: ((CLLocationCoordinate2D) -> Bool)?
  @ObservationIgnored var onRestoreCalloutRequested: (@MainActor () -> Void)? = nil

  /// Activates the 2-point measurement tool starting from `coordinate`, computing an initial end point
  /// positioned at a fixed screen distance independent of the map's zoom level.
  func startMeasuring(from coordinate: CLLocationCoordinate2D) {
    // Preserve an open callout underneath so the pushed measure sheet's Back button returns to it;
    // clear only transient aiming/centering state so no GPU aiming pin stays visible while measuring.
    if calloutViewModel.isCalloutVisible {
      calloutViewModel.suspendForMeasure()
    }
    chartInteractedByUser()
    let initialEnd = MeasureToolGeometry.initialEndCoordinate(
      from: coordinate,
      mapScale: mapScale,
      zoomLevel: zoomLevel,
      chartDirection: chartDirection,
      screenDistancePoints: Double(AppConstants.Map.measureInitialPinScreenDistance)
    )
    measureToolViewModel.start(at: coordinate, initialEnd: initialEnd)
  }

  /// Exits the 2-point measurement tool. When opened from an active callout, requests restoring
  /// the callout aiming reticle (and recentering the chart onto the callout target if moved).
  func stopMeasuring() {
    guard measureToolViewModel.isActive else { return }
    measureToolViewModel.stop()
    if calloutViewModel.isCalloutVisible {
      // Release vessel auto-follow if the user tapped Locate while measuring so incoming GPS fixes
      // do not pull the camera away from the restored callout target (and course-up inset resets).
      chartInteractedByUser()
      onRestoreCalloutRequested?()
    }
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

  // MARK: - Waypoint Position Adjustment Actions

  /// Starts the on-map position adjustment. The editor stays decoupled: it passes its current coordinate
  /// and receives the picked one through `onConfirm` (full `CLLocationDegrees` precision, no rounding here).
  public func startWaypointPositionAdjustment(
    initialCoordinate: CLLocationCoordinate2D?,
    title: LocalizedStringKey = "Drag map to adjust waypoint position",
    onCancel: @MainActor @escaping () -> Void,
    onConfirm: @MainActor @escaping (CLLocationCoordinate2D) -> Void
  ) {
    dismissTransientTools()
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
    dismissTransientTools()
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
  }

  // MARK: - Route Building

  /// Starts the on-chart route creation session. Free camera mode is forced so the vessel-follow logic can never
  /// move the map under the crosshair while the user is placing points.
  func startRouteBuilding(
    routeService: RouteService,
    onCancel: @MainActor @escaping () -> Void,
    onSaved: @MainActor @escaping (Route) -> Void
  ) {
    dismissTransientTools()
    trackingMode = .free
    magneticAimWaypointID = nil
    routeBuilderViewModel.start(routeService: routeService, onCancel: onCancel, onSaved: onSaved)
  }

  // MARK: - Persistence

  /// Immediately persists the current camera state and clears any pending throttled auto-follow save.
  func saveCameraState() {
    cameraSaveThrottleTask?.cancel()
    cameraSaveThrottleTask = nil
    hasPendingCameraSave = false
    preferencesService.saveCameraState(
      coordinate: centerCoordinate,
      zoom: zoomLevel,
      direction: chartDirection.converted(to: .degrees).value
    )
  }

  /// Trailing-edge throttle coalescing continuous auto-follow camera saves into a single `UserDefaults`
  /// write per `AppConstants.Map.autoFollowCameraSaveInterval` window so 1 Hz tracking does not flood `cfprefsd`.
  /// Flushes immediately if already backgrounded, and is flushed on user gestures, `.background`, and termination.
  func scheduleThrottledCameraSave() {
    if isPausedForBackground {
      saveCameraState()
      return
    }
    hasPendingCameraSave = true
    guard cameraSaveThrottleTask == nil else { return }
    let clock = self.clock
    let task = Task { @MainActor [weak self] in
      try? await clock.sleep(for: AppConstants.Map.autoFollowCameraSaveInterval)
      guard let self, !Task.isCancelled else { return }
      self.cameraSaveThrottleTask = nil
      guard self.hasPendingCameraSave else { return }
      self.saveCameraState()
    }
    cameraSaveThrottleTask = TaskCancellable(task)
  }

  /// Persists any pending throttled auto-follow camera state immediately (used on `.background` and termination).
  func flushPendingCameraSaveIfNeeded() {
    guard hasPendingCameraSave else { return }
    saveCameraState()
  }

  func loadSavedCameraState() {
    if let state = preferencesService.loadCameraState() {
      self.centerCoordinate = state.coordinate
      self.zoomLevel = state.zoom
      self.chartDirection = Measurement(value: state.direction, unit: UnitAngle.degrees)
    }
  }
}

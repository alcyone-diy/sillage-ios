//
//  ChartOverlayViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import Observation
import OSLog

/// Reactive projection of domain services into pure `*VisualState` value objects consumed by
/// `MapLibreView.makeStyleSnapshot` and waypoint snapping.
/// Has zero knowledge of the chart camera, zoom, gestures, or interaction modes.
@Observable
@MainActor
final class ChartOverlayViewModel {

  /// O(1) boundary fingerprint of `AnchorWatch.swingHistory` so 1 Hz GPS fixes while anchored
  /// reuse the already-mapped `[CLLocationCoordinate2D]` without re-mapping up to 1,000 points.
  private struct SwingHistoryFingerprint: Equatable {
    let count: Int
    let firstTimestamp: Date?
    let lastTimestamp: Date?
    let firstCoordinate: CLLocationCoordinate2D?
    let lastCoordinate: CLLocationCoordinate2D?
  }

  // MARK: - Navigation & Telemetry Visual States

  /// Stored alongside the other instrument projections so `MapLibreView.makeStyleSnapshot` never
  /// observes `InstrumentDampingService.state` directly (which would cause a double `updateUIView`
  /// per GPS fix and keep mutating after `stop()`).
  private(set) var isDataStale: Bool = true
  private(set) var vesselVisualState: VesselVisualState?
  private(set) var headingVectorData: HeadingVectorData?
  private(set) var gpsAccuracyVisualState: GpsAccuracyVisualState?
  /// Active navigation target projected for the chart (marker, bearing line, and magnetic snapping),
  /// distinguishing saved Go To waypoints from active route points by type.
  private(set) var activeTargetVisualState: ActiveTargetVisualState?
  /// Identifier of the route currently being sailed, projected from `ActiveNavigationService` so
  /// `MapLibreView` observes only route activation changes rather than every route progress mutation.
  private(set) var activeRouteID: String?
  private(set) var visibleWaypointVisualStates: [WaypointVisualState] = []
  private(set) var draftWaypointID: String?
  /// Pre-projected visible saved routes plus any in-progress draft route so `MapLibreView.makeStyleSnapshot`
  /// passes a cached value array for O(1) snapshot diffing instead of rebuilding every `updateUIView`.
  private(set) var routeVisualStates: [RouteVisualState] = []
  private(set) var bearingLineVisualState: BearingLineVisualState?
  private(set) var anchorVisualState: AnchorVisualState?

  // MARK: - Dependencies

  private let instrumentDampingService: any InstrumentStateProviding
  private let preferencesService: PreferencesServiceProtocol
  private let anchorService: AnchorService
  private let waypointService: WaypointService
  private let routeService: RouteService
  private let routeBuilderViewModel: RouteBuilderViewModel
  private let activeNavigationService: ActiveNavigationService

  // MARK: - Lifecycle & Tasks

  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var isPausedForBackground = false
  /// `withObservationTracking` cannot be cancelled directly; every loop captures the generation it was started in
  /// and bails out when `stop()` / `start()` / `pauseForBackground()` has bumped it, preventing duplicate parallel loops after a restart.
  @ObservationIgnored private var observationGeneration: UInt64 = 0
  @ObservationIgnored private var cachedSwingFingerprint: SwingHistoryFingerprint?
  @ObservationIgnored private var cachedSwingCoordinates: [CLLocationCoordinate2D] = []

  @ObservationIgnored private var instrumentTask: TaskCancellable?
  @ObservationIgnored private var anchorObservationTask: TaskCancellable?

  // MARK: - Initialization

  /// Pure initializer: no `Task`, no observation, no stream subscription, no I/O.
  /// Call `start()` once from the app bootstrap to begin projecting domain updates.
  init(
    instrumentDampingService: any InstrumentStateProviding,
    preferencesService: PreferencesServiceProtocol,
    anchorService: AnchorService,
    waypointService: WaypointService,
    routeService: RouteService,
    routeBuilderViewModel: RouteBuilderViewModel,
    activeNavigationService: ActiveNavigationService
  ) {
    self.instrumentDampingService = instrumentDampingService
    self.preferencesService = preferencesService
    self.anchorService = anchorService
    self.waypointService = waypointService
    self.routeService = routeService
    self.routeBuilderViewModel = routeBuilderViewModel
    self.activeNavigationService = activeNavigationService
  }

  // MARK: - Lifecycle

  /// Starts every stream and observation loop, hydrating all current domain state synchronously
  /// so the first rendered frame is already populated. Idempotent; call once from the app bootstrap.
  func start() {
    guard !isStarted else { return }
    isStarted = true
    guard !isPausedForBackground else { return }
    startSubscriptions()
  }

  /// Cancels every task and invalidates pending observation loops.
  func stop() {
    isStarted = false
    isPausedForBackground = false
    cancelSubscriptions()
  }

  /// Suspends chart-only visual projections while the app is in `.background` (screen off).
  /// Why: avoids rebuilding MapLibre geometries (64-pt GPS accuracy polygon, 1,000-pt anchor swing history)
  /// at 1 Hz for an unrendered screen while domain services (instruments, anchor watch, alarms, Live Activity)
  /// continue running uninterrupted.
  func pauseForBackground() {
    guard !isPausedForBackground else { return }
    isPausedForBackground = true
    guard isStarted else { return }
    cancelSubscriptions()
  }

  /// Resumes chart visual projections upon returning to `.active`, performing an immediate synchronous
  /// refresh of all projected states so the first visible frame is up to date with zero stale-frame flash.
  func resumeFromBackground() {
    guard isPausedForBackground else { return }
    isPausedForBackground = false
    guard isStarted else { return }
    startSubscriptions()
  }

  private func startSubscriptions() {
    observationGeneration &+= 1
    let generation = observationGeneration

    setupWaypointService(generation: generation)
    setupRoutes(generation: generation)
    setupInstrumentTask()
    setupAnchorService()
    observePreferences(generation: generation)
  }

  private func cancelSubscriptions() {
    observationGeneration &+= 1
    instrumentTask?.cancel()
    instrumentTask = nil
    anchorObservationTask?.cancel()
    anchorObservationTask = nil
  }

  // MARK: - Waypoint & Navigation Projection

  private func setupWaypointService(generation: UInt64) {
    handleWaypointsChange(
      waypoints: waypointService.currentWaypoints,
      draftWaypoint: waypointService.draftWaypoint,
      syncRoutes: false
    )

    observeActiveNavigation(generation: generation)
    observeWaypointsList(generation: generation)
  }

  private func setupRoutes(generation: UInt64) {
    syncRouteVisualStates()
    observeRoutes(generation: generation)
  }

  private func observeRoutes(generation: UInt64) {
    let routeService = self.routeService
    let routeBuilder = self.routeBuilderViewModel
    withObservationTracking {
      _ = routeService.currentRoutes
      _ = routeBuilder.isActive
      _ = routeBuilder.points
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, !self.isPausedForBackground, self.observationGeneration == generation else { return }
        self.syncRouteVisualStates()
        self.observeRoutes(generation: generation)
      }
    }
  }

  private func syncRouteVisualStates() {
    let draftPoints = routeBuilderViewModel.isActive ? routeBuilderViewModel.points : []
    let nextStates = RouteVisualState.makeStates(
      routes: routeService.currentRoutes,
      draftPoints: draftPoints,
      activeRouteID: activeRouteID
    )
    if routeVisualStates != nextStates {
      routeVisualStates = nextStates
    }
  }

  private func observeActiveNavigation(generation: UInt64) {
    let activeNavigationService = self.activeNavigationService
    withObservationTracking {
      _ = activeNavigationService.activeNavigation
      // Route edits (e.g. recoloring/renaming an active route) update `resolvedRoute` without replacing `activeNavigation`.
      _ = activeNavigationService.resolvedRoute
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, !self.isPausedForBackground, self.observationGeneration == generation else { return }
        self.syncActiveTargetVisualState()
        self.observeActiveNavigation(generation: generation)
      }
    }
  }

  private func observeWaypointsList(generation: UInt64) {
    let waypointService = self.waypointService
    withObservationTracking {
      _ = waypointService.currentWaypoints
      _ = waypointService.draftWaypoint
      _ = waypointService.editPreview
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted, !self.isPausedForBackground, self.observationGeneration == generation else { return }
        self.handleWaypointsChange(
          waypoints: self.waypointService.currentWaypoints,
          draftWaypoint: self.waypointService.draftWaypoint
        )
        self.observeWaypointsList(generation: generation)
      }
    }
  }

  private func syncActiveTargetVisualState(syncRoutes: Bool = true) {
    // Both Go To and active route targets share the same visual path (marker + bearing line from the boat).
    let nextTarget: ActiveTargetVisualState?
    let nextActiveRouteID: String?
    switch activeNavigationService.activeNavigation {
    case .route(let progress):
      nextActiveRouteID = progress.routeID
      nextTarget = activeNavigationService.resolvedRoute.map { .routePoint(routeTargetVisualState(for: $0)) }
    case .goTo(let leg):
      nextActiveRouteID = nil
      nextTarget = .goToWaypoint(resolvedVisualState(for: leg.waypoint))
    case nil:
      nextActiveRouteID = nil
      nextTarget = nil
    }
    if activeTargetVisualState != nextTarget {
      activeTargetVisualState = nextTarget
    }
    if activeRouteID != nextActiveRouteID {
      activeRouteID = nextActiveRouteID
      if syncRoutes {
        syncRouteVisualStates()
      }
    }
    if waypointService.editPreview != nil {
      // Re-resolve visible waypoints so a waypoint locked mid-edit (e.g. iPad floating panel) immediately snaps back
      // to its persisted coordinate on the chart while keeping live metadata previews.
      handleWaypointsChange(
        waypoints: waypointService.currentWaypoints,
        draftWaypoint: waypointService.draftWaypoint,
        syncRoutes: false,
        syncActiveTarget: false
      )
    }
    updateBearingLine(state: instrumentDampingService.state)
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

  /// Resolves the current visual state for a waypoint, merging any in-flight edit
  /// published as a `WaypointEditPreview` prior to database persistence.
  private func resolvedVisualState(for waypoint: Waypoint) -> WaypointVisualState {
    if let preview = waypointService.editPreview, preview.waypointID == waypoint.id {
      // Pin active navigation targets and active-route waypoints to their persisted coordinate so the chart marker
      // and bearing line never diverge from live telemetry (`SAFETY_INVARIANTS.md` §4).
      let isPositionLocked =
        activeNavigationService.goToWaypointID == waypoint.id
        || routeService.isWaypointInLockedRoute(waypoint.id)
      return WaypointVisualState(
        id: waypoint.id,
        name: preview.name,
        coordinate: isPositionLocked ? waypoint.coordinate : preview.coordinate,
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

  private func handleWaypointsChange(
    waypoints: [Waypoint],
    draftWaypoint: Waypoint? = nil,
    syncRoutes: Bool = true,
    syncActiveTarget: Bool = true
  ) {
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

    if visibleWaypointVisualStates != states {
      visibleWaypointVisualStates = states
    }
    let nextDraftID = draftWaypoint?.id
    if draftWaypointID != nextDraftID {
      draftWaypointID = nextDraftID
    }
    if syncActiveTarget {
      syncActiveTargetVisualState(syncRoutes: syncRoutes)
    }
  }

  // MARK: - Anchor Projection

  private func setupAnchorService() {
    handleAnchorStateChange()

    // Subscribe synchronously without replaying the snapshot we already hydrated synchronously above.
    let stateUpdates = anchorService.observeStateUpdates(replayCurrent: false)
    anchorObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await _ in stateUpdates {
        guard !Task.isCancelled, let self, !self.isPausedForBackground else { break }
        self.handleAnchorStateChange()
      }
    })
  }

  private func resolveSwingCoordinates(for history: [AnchorSwingPoint]) -> (coordinates: [CLLocationCoordinate2D], changed: Bool) {
    let fingerprint = SwingHistoryFingerprint(
      count: history.count,
      firstTimestamp: history.first?.timestamp,
      lastTimestamp: history.last?.timestamp,
      firstCoordinate: history.first?.coordinate,
      lastCoordinate: history.last?.coordinate
    )
    if fingerprint == cachedSwingFingerprint {
      return (cachedSwingCoordinates, false)
    }
    cachedSwingFingerprint = fingerprint
    cachedSwingCoordinates = history.map(\.coordinate)
    return (cachedSwingCoordinates, true)
  }

  private func handleAnchorStateChange(vesselCoord: CLLocationCoordinate2D? = nil) {
    let status = anchorService.status

    if status == .inactive {
      cachedSwingFingerprint = nil
      cachedSwingCoordinates = []
      let currentVesselCoord = vesselCoord ?? instrumentDampingService.state?.coordinate
      let nextVisualState: AnchorVisualState?
      if let preview = anchorService.setupPreview, let coord = currentVesselCoord {
        nextVisualState = AnchorVisualState(
          status: .setup,
          pointCoordinate: coord,
          radius: preview.radius
        )
      } else {
        nextVisualState = nil
      }
      if anchorVisualState != nextVisualState {
        anchorVisualState = nextVisualState
      }
      return
    }

    guard let watch = anchorService.activeWatch, let targetCoordinate = watch.coordinate else {
      cachedSwingFingerprint = nil
      cachedSwingCoordinates = []
      if anchorVisualState != nil {
        anchorVisualState = nil
      }
      return
    }

    let visualStatus: AnchorVisualStatus
    switch status {
    case .dropped: visualStatus = .dropped
    case .droppedPendingPosition: visualStatus = .setup
    case .armed: visualStatus = .armed
    case .dragging: visualStatus = .dragging
    case .inactive: return
    }

    let (swingCoordinates, swingChanged) = resolveSwingCoordinates(for: watch.swingHistory)

    // O(1) fast-path: when anchored, 1 Hz GPS updates emit `AnchorState` (distance changes) even though
    // the anchor visual overlay did not change; avoid comparing up to 1,000 swing coordinates on every tick.
    if let existing = anchorVisualState,
       !swingChanged,
       existing.status == visualStatus,
       existing.pointCoordinate == targetCoordinate,
       existing.radius == watch.radius,
       existing.swingCoordinates.count == swingCoordinates.count {
      return
    }

    let nextVisualState = AnchorVisualState(
      status: visualStatus,
      pointCoordinate: targetCoordinate,
      radius: watch.radius,
      swingCoordinates: swingCoordinates
    )
    if anchorVisualState != nextVisualState {
      anchorVisualState = nextVisualState
    }
  }

  // MARK: - Instrument & Telemetry Projection

  private func setupInstrumentTask() {
    // Hydrate synchronously when an initial instrument state already exists so the first rendered frame
    // matches waypoints and anchor hydration; skip replaying that exact snapshot on the stream to avoid
    // rebuilding the 64-pt accuracy polygon and anchor swing array twice.
    if let currentState = instrumentDampingService.state {
      refreshInstrumentVisualStates(state: currentState)
    } else if !isDataStale {
      isDataStale = true
    }

    let stream = instrumentDampingService.observeState(replayCurrent: false)
    instrumentTask = TaskCancellable(Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled, let self, !self.isPausedForBackground else { break }
        self.refreshInstrumentVisualStates(state: state)
      }
    })
  }

  private func refreshInstrumentVisualStates(state: InstrumentState) {
    let nextIsStale = (state.gpsState == .stale || state.gpsState == .lost)
    if isDataStale != nextIsStale {
      isDataStale = nextIsStale
    }
    updateBearingLine(state: state)
    updateVesselFeature(state: state)
    updateHeadingVector(state: state)
    updateAccuracyFeature(state: state)
    // Only the pre-drop setup preview tracks live vessel position; dropped/armed/dragging anchor overlays
    // are driven exclusively by `AnchorService` state updates (anchor point, radius, status, swing trail).
    if anchorService.status == .inactive && (anchorService.setupPreview != nil || anchorVisualState != nil) {
      handleAnchorStateChange(vesselCoord: state.coordinate)
    }
  }

  private func updateVesselFeature(state: InstrumentState?) {
    let nextState: VesselVisualState?
    if let state, let coordinate = state.coordinate {
      nextState = VesselVisualState(
        coordinate: coordinate,
        course: state.liveCourseOverGround,
        isStale: (state.gpsState == .lost || state.gpsState == .stale),
        isDegraded: (state.gpsState == .degraded)
      )
    } else {
      nextState = nil
    }
    if vesselVisualState != nextState {
      vesselVisualState = nextState
    }
  }

  private func updateHeadingVector(state: InstrumentState?) {
    let nextData: HeadingVectorData?
    if preferencesService.isCOGVectorEnabled,
       let sog = state?.liveSpeedOverGround,
       let cog = state?.liveCourseOverGround,
       let startCoordinate = state?.liveCoordinate {
      let timeHorizonSeconds = preferencesService.cogVectorTimeHorizon.duration.value
      let generateTicks = preferencesService.isCOGVectorTicksEnabled
      nextData = HeadingVectorPredictor.predict(
        startCoordinate: startCoordinate,
        sog: sog,
        cog: cog,
        timeHorizonSeconds: timeHorizonSeconds,
        generateTicks: generateTicks
      )
    } else {
      nextData = nil
    }
    if headingVectorData != nextData {
      headingVectorData = nextData
    }
  }

  private func updateAccuracyFeature(state: InstrumentState?) {
    let nextState: GpsAccuracyVisualState?
    if let accuracy = state?.horizontalAccuracy,
       let coordinate = state?.coordinate,
       let accuracyCoords = coordinate.circularPolygon(radius: accuracy) {
      nextState = GpsAccuracyVisualState(coordinates: accuracyCoords)
    } else {
      nextState = nil
    }
    if gpsAccuracyVisualState != nextState {
      gpsAccuracyVisualState = nextState
    }
  }

  private func updateBearingLine(state: InstrumentState?) {
    let nextState: BearingLineVisualState?
    if let current = state?.liveCoordinate,
       let target = activeTargetVisualState?.visualState {
      nextState = BearingLineVisualState(
        coordinates: [current, target.coordinate],
        colorHex: target.colorHex
      )
    } else {
      nextState = nil
    }
    if bearingLineVisualState != nextState {
      bearingLineVisualState = nextState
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
        guard let self, self.isStarted, !self.isPausedForBackground, self.observationGeneration == generation else { return }
        self.updateHeadingVector(state: self.instrumentDampingService.state)
        self.observePreferences(generation: generation)
      }
    }
  }
}

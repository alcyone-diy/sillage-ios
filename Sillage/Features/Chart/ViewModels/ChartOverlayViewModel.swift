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

  private static let anchorVisualVesselThrottleDistance = Measurement<UnitLength>(value: 3.0, unit: .meters)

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
  private(set) var bearingLineVisualState: BearingLineVisualState?
  private(set) var anchorVisualState: AnchorVisualState?

  // MARK: - Dependencies

  private let instrumentDampingService: InstrumentDampingService<ContinuousClock>
  private let preferencesService: PreferencesServiceProtocol
  private let anchorService: AnchorService
  private let waypointService: WaypointService
  private let activeNavigationService: ActiveNavigationService

  // MARK: - Lifecycle & Tasks

  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var isPausedForBackground = false
  /// `withObservationTracking` cannot be cancelled directly; every loop captures the generation it was started in
  /// and bails out when `stop()` / `start()` / `pauseForBackground()` has bumped it, preventing duplicate parallel loops after a restart.
  @ObservationIgnored private var observationGeneration: UInt64 = 0

  @ObservationIgnored private var instrumentTask: TaskCancellable?
  @ObservationIgnored private var anchorObservationTask: TaskCancellable?

  // MARK: - Initialization

  /// Pure initializer: no `Task`, no observation, no stream subscription, no I/O.
  /// Call `start()` once from the app bootstrap to begin projecting domain updates.
  init(
    instrumentDampingService: InstrumentDampingService<ContinuousClock>,
    preferencesService: PreferencesServiceProtocol,
    anchorService: AnchorService,
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService
  ) {
    self.instrumentDampingService = instrumentDampingService
    self.preferencesService = preferencesService
    self.anchorService = anchorService
    self.waypointService = waypointService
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
    setupInstrumentTask()
    setupAnchorService(hydrate: instrumentDampingService.state == nil)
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
      draftWaypoint: waypointService.draftWaypoint
    )

    observeActiveNavigation(generation: generation)
    observeWaypointsList(generation: generation)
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

  private func syncActiveTargetVisualState() {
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

    if visibleWaypointVisualStates != states {
      visibleWaypointVisualStates = states
    }
    let nextDraftID = draftWaypoint?.id
    if draftWaypointID != nextDraftID {
      draftWaypointID = nextDraftID
    }
    syncActiveTargetVisualState()
  }

  // MARK: - Anchor Projection

  private func setupAnchorService(hydrate: Bool) {
    if hydrate {
      handleAnchorStateChange()
    }

    // Subscribe synchronously without replaying the snapshot we already hydrated synchronously above.
    let stateUpdates = anchorService.observeStateUpdates(replayCurrent: false)
    anchorObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await _ in stateUpdates {
        guard !Task.isCancelled, let self, !self.isPausedForBackground else { break }
        self.handleAnchorStateChange()
      }
    })
  }

  private func handleAnchorStateChange(vesselCoord: CLLocationCoordinate2D? = nil) {
    let status = anchorService.status
    let currentVesselCoord = vesselCoord ?? instrumentDampingService.state?.coordinate

    let nextVisualState: AnchorVisualState?
    if status == .inactive {
      if let preview = anchorService.setupPreview, let coord = currentVesselCoord {
        nextVisualState = AnchorVisualState(
          status: .setup,
          pointCoordinate: coord,
          radius: preview.radius,
          vesselCoordinate: nil
        )
      } else {
        nextVisualState = nil
      }
    } else if let watch = anchorService.activeWatch, let targetCoordinate = watch.coordinate {
      let visualStatus: AnchorVisualStatus
      switch status {
      case .dropped: visualStatus = .dropped
      case .droppedPendingPosition: visualStatus = .setup
      case .armed: visualStatus = .armed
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

      nextVisualState = AnchorVisualState(
        status: visualStatus,
        pointCoordinate: targetCoordinate,
        radius: watch.radius,
        vesselCoordinate: throttledVesselCoord,
        swingCoordinates: watch.swingHistory.map(\.coordinate)
      )
    } else {
      nextVisualState = nil
    }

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
    handleAnchorStateChange(vesselCoord: state.coordinate)
  }

  private func updateVesselFeature(state: InstrumentState?) {
    let nextState: VesselVisualState?
    if let state, let coordinate = state.coordinate {
      nextState = VesselVisualState(
        coordinate: coordinate,
        course: state.smoothedCOG,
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
       let sog = state?.smoothedSOG,
       let cog = state?.smoothedCOG,
       let startCoordinate = state?.coordinate {
      let timeHorizonSeconds = preferencesService.cogVectorTimeHorizon.converted(to: .seconds).value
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

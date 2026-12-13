//
//  ActiveRouteService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import GRDB
import Observation
import OSLog

/// Why a route could not be started or its progress could not be changed.
public enum ActiveRouteError: LocalizedError, Equatable, Sendable {
  case routeNotFound
  case invalidStartIndex
  case failedToCancelGoTo

  public var errorDescription: String? {
    switch self {
    case .routeNotFound:
      return String(localized: "Route not found in the database.")
    case .invalidStartIndex:
      return String(localized: "The route cannot be started from that point.")
    case .failedToCancelGoTo:
      return String(localized: "The current Go To could not be cancelled, so the route was not started.")
    }
  }
}

/// Something the user must be told about, whatever screen is showing (sound, haptic and banner).
public enum ActiveRouteEvent: Sendable, Equatable {
  /// The boat reached a waypoint and the route moved on to the next one.
  case waypointReached(reached: RoutePoint, reachedPosition: Int, next: RoutePoint, nextPosition: Int, pointCount: Int)
  /// The boat reached the last waypoint: the route is finished and no longer active.
  case routeCompleted(routeName: String)
}

/// Domain orchestrator of the route being sailed: progress (direction, target waypoint, leg origin), real-time leg
/// metrics and auto-advance at the arrival radius.
///
/// Only one navigation can be active: the Go To leg of `ActiveNavigationService` is cancelled when a route starts, and
/// a Go To cannot be started while a route is being sailed (`ActiveNavigationService.isRouteInProgress`).
@MainActor
@Observable
public final class ActiveRouteService {

  // MARK: - Observable Domain State

  public private(set) var activeRoute: ActiveRoute? {
    didSet { updatePositioningHeartbeat() }
  }
  public private(set) var metrics: ActiveLegMetrics = .empty

  public var activeRouteID: String? { activeRoute?.routeID }

  /// The active progress resolved against the live route; `nil` when no route is active.
  public var resolved: ResolvedActiveRoute? {
    guard let activeRoute, let route = routeService.route(id: activeRoute.routeID) else { return nil }
    return activeRoute.resolved(in: route)
  }

  public var bearingToWaypoint: Measurement<UnitAngle>? { metrics.bearingToWaypoint }
  public var rangeToWaypoint: Measurement<UnitLength>? { metrics.rangeToWaypoint }
  public var crossTrackError: Measurement<UnitLength>? { metrics.crossTrackError }
  public var timeToGo: Measurement<UnitDuration>? { metrics.timeToGo }
  public var velocityMadeGood: Measurement<UnitSpeed>? { metrics.velocityMadeGood }

  // MARK: - Events

  /// Emits a passage or the final arrival. Never fires for manual `Next Waypoint` / `Direct To` commands.
  public var events: AsyncStream<ActiveRouteEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: ActiveRouteEvent.self)
    let id = UUID()
    eventContinuations[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.eventContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  // MARK: - Private Dependencies & State

  private let databaseManager: DatabaseManager
  private let routeService: RouteService
  private let activeNavigationService: ActiveNavigationService
  @ObservationIgnored private let currentInstrumentStateProvider: @MainActor () -> InstrumentState?
  @ObservationIgnored private let observeInstrumentStateProvider: @MainActor () -> AsyncStream<InstrumentState>
  @ObservationIgnored private let arrivalRadiusProvider: @MainActor () -> Measurement<UnitLength>
  @ObservationIgnored private let dateProvider: @Sendable () -> Date
  /// Asks for (or releases) an unfiltered positioning stream while a route is active.
  /// Why: arrival and leg metrics must never rely on a frozen position, and the stale-GPS watchdog is only
  /// reliable on an unfiltered stream (a stationary vessel is otherwise silent under a distance filter).
  @ObservationIgnored private let setPositioningHeartbeat: @MainActor (Bool) -> Void
  @ObservationIgnored private var isPositioningHeartbeatRequested = false

  @ObservationIgnored private var eventContinuations: [UUID: AsyncStream<ActiveRouteEvent>.Continuation] = [:]
  @ObservationIgnored private var instrumentObservationTask: TaskCancellable?
  /// Writes are chained so two quick progress changes can never reach SQLite out of order.
  @ObservationIgnored private var persistenceTask: Task<Void, Never>?
  @ObservationIgnored private var latestObservedInstrumentState: InstrumentState?
  @ObservationIgnored private var isStarted = false

  // MARK: - Pure Initializers

  /// Pure initializer (no I/O, no tasks). Call `start()` during `AppEnvironment.bootstrap()`.
  public init(
    databaseManager: DatabaseManager,
    routeService: RouteService,
    activeNavigationService: ActiveNavigationService,
    currentInstrumentState: @escaping @MainActor () -> InstrumentState?,
    observeInstrumentState: @escaping @MainActor () -> AsyncStream<InstrumentState>,
    arrivalRadius: @escaping @MainActor () -> Measurement<UnitLength> = { ActiveLegEvaluator.defaultArrivalRadius },
    setPositioningHeartbeat: @escaping @MainActor (Bool) -> Void = { _ in },
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.setPositioningHeartbeat = setPositioningHeartbeat
    self.databaseManager = databaseManager
    self.routeService = routeService
    self.activeNavigationService = activeNavigationService
    self.currentInstrumentStateProvider = currentInstrumentState
    self.observeInstrumentStateProvider = observeInstrumentState
    self.arrivalRadiusProvider = arrivalRadius
    self.dateProvider = dateProvider
  }

  /// Convenience pure initializer binding directly to `InstrumentDampingService`.
  convenience init<C: Clock & Sendable>(
    databaseManager: DatabaseManager,
    routeService: RouteService,
    activeNavigationService: ActiveNavigationService,
    instrumentDampingService: InstrumentDampingService<C>,
    arrivalRadius: @escaping @MainActor () -> Measurement<UnitLength> = { ActiveLegEvaluator.defaultArrivalRadius },
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) where C.Duration == Duration {
    self.init(
      databaseManager: databaseManager,
      routeService: routeService,
      activeNavigationService: activeNavigationService,
      currentInstrumentState: { [weak instrumentDampingService] in
        instrumentDampingService?.state
      },
      observeInstrumentState: { [weak instrumentDampingService] in
        guard let instrumentDampingService else {
          return AsyncStream { $0.finish() }
        }
        return instrumentDampingService.observeState()
      },
      arrivalRadius: arrivalRadius,
      setPositioningHeartbeat: { [weak instrumentDampingService] requested in
        instrumentDampingService?.setHeartbeatRequested(requested, for: "ActiveRoute")
      },
      dateProvider: dateProvider
    )
  }

  // MARK: - Lifecycle

  /// Restores the persisted progress (the route must have been loaded by `RouteService.start()` first) and starts
  /// observing the instruments.
  public func start() async {
    guard !isStarted else { return }
    isStarted = true

    do {
      let persisted = try await databaseManager.reader.read { db in
        try ActiveRouteRecord.fetchOne(db, key: ActiveRouteRecord.singletonID)?.toDomain()
      }
      if let persisted {
        if routeService.route(id: persisted.routeID).flatMap({ persisted.resolved(in: $0) }) != nil {
          setActiveRoute(persisted, persist: false)
          applyInstrumentState(resolveCurrentInstrumentState())
        } else {
          // The route or the point no longer exists: a dangling progress must never steer the boat.
          Logger.navigation.warning("Discarding an active route progress that no longer matches its route.")
          enqueuePersistence(nil)
        }
      }
    } catch {
      Logger.navigation.error("Failed to hydrate the active route: \(error.localizedDescription, privacy: .public)")
    }

    startInstrumentObservation()
  }

  public func stop() {
    instrumentObservationTask?.cancel()
    instrumentObservationTask = nil
    if isPositioningHeartbeatRequested {
      isPositioningHeartbeatRequested = false
      setPositioningHeartbeat(false)
    }
    for continuation in eventContinuations.values {
      continuation.finish()
    }
    eventContinuations.removeAll()
    isStarted = false
  }

  /// Waits for every queued progress write; lets tests (and a clean shutdown) observe the persisted state.
  public func flushPersistence() async {
    await persistenceTask?.value
  }

  // MARK: - Commands

  /// Starts sailing `routeID` toward the point at `startIndex` (in travel order), directly from the boat.
  /// Replaces any active route and cancels any Go To: the caller is responsible for asking the user first.
  public func start(
    routeID: String,
    direction: RouteDirection,
    startIndex: Int
  ) async throws(ActiveRouteError) {
    try validateStart(routeID: routeID, startIndex: startIndex)

    do {
      // Only one navigation at a time: drop the Go To leg before the route takes over.
      if activeNavigationService.activeLeg != nil {
        try await activeNavigationService.setDestination(waypointID: nil)
      }
    } catch {
      // Never run both: a Go To that could not be cancelled would keep steering next to the route.
      Logger.navigation.error("Failed to cancel the Go To before starting a route: \(error.localizedDescription, privacy: .public)")
      throw .failedToCancelGoTo
    }

    // The route may have been deleted or shortened while the Go To was being cancelled.
    try validateStart(routeID: routeID, startIndex: startIndex)

    let progress = ActiveRoute.started(
      routeID: routeID,
      direction: direction,
      startIndex: startIndex,
      activatedAt: dateProvider()
    )
    setActiveRoute(progress)
    applyInstrumentState(resolveCurrentInstrumentState())
    Logger.navigation.info("Started route \(routeID, privacy: .public) (\(direction.rawValue, privacy: .public), target \(startIndex, privacy: .public)).")
  }

  private func validateStart(routeID: String, startIndex: Int) throws(ActiveRouteError) {
    guard let route = routeService.route(id: routeID) else { throw .routeNotFound }
    guard (0..<route.points.count).contains(startIndex) else { throw .invalidStartIndex }
  }

  /// Ends the active route without any alert.
  public func stopRoute() {
    guard activeRoute != nil else { return }
    setActiveRoute(nil)
    Logger.navigation.info("Active route stopped.")
  }

  /// Skips to the next waypoint. `false` when already on the last one (use `stopRoute()` to end the route).
  @discardableResult
  public func nextWaypoint() -> Bool {
    guard let resolved, let next = resolved.progress.advanced(pointCount: resolved.pointCount) else { return false }
    setActiveRoute(next)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Goes back to the previous waypoint. `false` when already on the first one.
  @discardableResult
  public func previousWaypoint() -> Bool {
    guard let progress = activeRoute, let previous = progress.retreated() else { return false }
    setActiveRoute(previous)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Heads straight for the point at `index` (in travel order), directly from the boat.
  @discardableResult
  public func directTo(index: Int) -> Bool {
    guard let resolved, let next = resolved.progress.directTo(targetIndex: index, pointCount: resolved.pointCount) else {
      return false
    }
    setActiveRoute(next)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Sails the route the other way, back toward the point that was just left.
  @discardableResult
  public func reverse() -> Bool {
    guard let resolved else { return false }
    setActiveRoute(resolved.progress.turnedBack(pointCount: resolved.pointCount))
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  // MARK: - State

  private func updatePositioningHeartbeat() {
    let needed = activeRoute != nil
    guard needed != isPositioningHeartbeatRequested else { return }
    isPositioningHeartbeatRequested = needed
    setPositioningHeartbeat(needed)
  }

  /// Single entry point for every progress change: memory, edit lock and persistence stay in step.
  ///
  /// - Parameter persist: `false` when restoring from SQLite, so the row just read is not written back on every launch.
  private func setActiveRoute(_ progress: ActiveRoute?, persist: Bool = true) {
    activeRoute = progress
    routeService.setLockedRoute(id: progress?.routeID)
    activeNavigationService.setRouteInProgress(progress != nil)
    if persist {
      enqueuePersistence(progress)
    }
    if progress == nil {
      metrics = .empty
    }
  }

  private func enqueuePersistence(_ progress: ActiveRoute?) {
    let previous = persistenceTask
    let databaseManager = self.databaseManager
    persistenceTask = Task {
      await previous?.value
      do {
        try await databaseManager.write { db in
          if let progress {
            try ActiveRouteRecord(domainModel: progress).save(db)
          } else {
            _ = try ActiveRouteRecord.deleteOne(db, key: ActiveRouteRecord.singletonID)
          }
        }
      } catch {
        Logger.database.error("Failed to persist the active route: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private func resolveCurrentInstrumentState() -> InstrumentState? {
    currentInstrumentStateProvider() ?? latestObservedInstrumentState
  }

  // MARK: - Observation

  private func startInstrumentObservation() {
    let stream = observeInstrumentStateProvider()
    instrumentObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled, let self else { break }
        self.latestObservedInstrumentState = state
        self.applyInstrumentState(state)
      }
    })
  }

  // MARK: - Evaluation

  /// Locks a pending direct-leg origin, refreshes the metrics and advances when the waypoint is reached.
  ///
  /// - Parameter allowAdvance: `false` right after an advance, so a short leg cannot trigger a chain of arrivals.
  private func applyInstrumentState(_ state: InstrumentState?, allowAdvance: Bool = true) {
    guard var progress = activeRoute else {
      if metrics != .empty { metrics = .empty }
      return
    }
    guard let route = routeService.route(id: progress.routeID) else {
      // The route disappeared under us (deleted by another path): there is nothing left to steer by.
      Logger.navigation.warning("The active route no longer exists; stopping it.")
      stopRoute()
      return
    }

    if case .boat(nil) = progress.origin,
       let origin = ActiveLegEvaluator.eligibleOriginCoordinate(from: state) {
      progress = progress.lockingBoatOrigin(origin)
      setActiveRoute(progress)
    }

    guard let resolved = progress.resolved(in: route) else {
      stopRoute()
      return
    }

    let evaluated = ActiveLegEvaluator.evaluate(
      destination: resolved.target.coordinate,
      origin: resolved.originCoordinate,
      state: state
    )
    if metrics != evaluated {
      metrics = evaluated
    }

    guard allowAdvance, ActiveLegEvaluator.hasArrived(
      range: evaluated.rangeToWaypoint,
      state: state,
      arrivalRadius: arrivalRadiusProvider()
    ) else {
      return
    }
    handleArrival(at: resolved)
  }

  /// One advance per instrument update: a leg shorter than the arrival radius is skipped on the next update rather
  /// than in a single burst of alerts.
  private func handleArrival(at resolved: ResolvedActiveRoute) {
    if let next = resolved.progress.advanced(pointCount: resolved.pointCount) {
      let nextTarget = resolved.travelPoints[next.targetIndex]
      setActiveRoute(next)
      emit(.waypointReached(
        reached: resolved.target,
        reachedPosition: resolved.targetPosition,
        next: nextTarget,
        nextPosition: next.targetIndex + 1,
        pointCount: resolved.pointCount
      ))
      applyInstrumentState(resolveCurrentInstrumentState(), allowAdvance: false)
    } else {
      let routeName = resolved.route.name
      setActiveRoute(nil)
      emit(.routeCompleted(routeName: routeName))
    }
  }

  private func emit(_ event: ActiveRouteEvent) {
    for continuation in eventContinuations.values {
      continuation.yield(event)
    }
  }
}

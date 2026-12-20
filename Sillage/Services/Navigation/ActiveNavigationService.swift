//
//  ActiveNavigationService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import GRDB
import Observation
import OSLog

/// Why an active navigation command could not be started.
public enum ActiveNavigationError: LocalizedError, Equatable, Sendable {
  case navigationInProgress
  case routeNotFound
  case invalidStartIndex

  public var errorDescription: String? {
    switch self {
    case .navigationInProgress:
      return String(localized: "A navigation is already in progress. Stop it before starting a new one.")
    case .routeNotFound:
      return String(localized: "Route not found in the database.")
    case .invalidStartIndex:
      return String(localized: "The route cannot be started from that point.")
    }
  }
}

/// Something the user must be told about while sailing a route, whatever screen is showing
/// (sound, haptic and banner).
public enum ActiveRouteEvent: Sendable, Equatable {
  /// The boat reached a waypoint and the route moved on to the next one.
  case waypointReached(reached: RoutePoint, reachedPosition: Int, next: RoutePoint, nextPosition: Int, pointCount: Int)
  /// The boat reached the last waypoint: the route is finished and no longer active.
  case routeCompleted(routeName: String)
}

/// Single domain orchestrator owning the vessel's active navigation — either a point-to-point
/// Go To leg (`.goTo`) or a multi-waypoint route (`.route`) — along with its real-time geodesic
/// telemetry (`BTW`, `RNG`, `XTE`, `VMG`, `TTG`), positioning heartbeat, and route auto-advance.
///
/// Exclusivity is structural via `activeNavigation: ActiveNavigation?`: a Go To and a route can
/// never run at the same time, and starting a new Go To or route while another navigation is active
/// is refused unless the caller explicitly confirms replacement (`replacingActiveNavigation: true`).
@MainActor
@Observable
public final class ActiveNavigationService {

  /// Legacy `UserDefaults` key migrated one-shot into SQLite `active_navigation` during bootstrap.
  public static let legacyGoToWaypointDefaultsKey = "goToWaypointID"

  // MARK: - Observable Domain State

  public private(set) var activeNavigation: ActiveNavigation? {
    didSet { updatePositioningHeartbeat() }
  }

  public private(set) var metrics: ActiveLegMetrics = .empty

  public var isActive: Bool { activeNavigation != nil }

  /// Whether starting a Go To toward `waypointID` would replace a navigation already in progress
  /// (either an active route or a Go To toward a different waypoint).
  public func willReplaceNavigation(forGoTo waypointID: String) -> Bool {
    isActive && goToWaypointID != waypointID
  }

  public var activeLeg: ActiveNavigationLeg? {
    guard case .goTo(let leg) = activeNavigation else { return nil }
    return leg
  }

  public var goToWaypointID: String? {
    activeLeg?.waypoint.id
  }

  public var activeRoute: ActiveRoute? {
    guard case .route(let progress) = activeNavigation else { return nil }
    return progress
  }

  public var activeRouteID: String? {
    activeRoute?.routeID
  }

  /// The active route progress resolved against the live route; `nil` when no route is active.
  public var resolvedRoute: ResolvedActiveRoute? {
    guard let activeRoute, let route = routeService.route(id: activeRoute.routeID) else { return nil }
    return activeRoute.resolved(in: route)
  }

  public var bearingToWaypoint: Measurement<UnitAngle>? { metrics.bearingToWaypoint }
  public var rangeToWaypoint: Measurement<UnitLength>? { metrics.rangeToWaypoint }
  public var crossTrackError: Measurement<UnitLength>? { metrics.crossTrackError }
  public var timeToGo: Measurement<UnitDuration>? { metrics.timeToGo }
  public var velocityMadeGood: Measurement<UnitSpeed>? { metrics.velocityMadeGood }

  // MARK: - Multicast Streams

  /// Emits strictly when an explicit user command starts a Go To or route navigation.
  /// Never fires on cold-start restoration, passive edits, or auto-advance, preserving saved camera state on launch.
  public var navigationActivationStream: AsyncStream<ActiveNavigationActivation> {
    let (stream, continuation) = AsyncStream.makeStream(of: ActiveNavigationActivation.self)
    let id = UUID()
    activationContinuations[id] = continuation

    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.activationContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  /// Emits route waypoint passages and final arrivals. Never fires for manual `Next Waypoint` / `Direct To` commands.
  public var routeEvents: AsyncStream<ActiveRouteEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: ActiveRouteEvent.self)
    let id = UUID()
    routeEventContinuations[id] = continuation

    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.routeEventContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  // MARK: - Private Dependencies & State

  private let databaseManager: DatabaseManager
  private let routeService: RouteService
  @ObservationIgnored private let currentInstrumentStateProvider: @MainActor () -> InstrumentState?
  @ObservationIgnored private let observeInstrumentStateProvider: @MainActor () -> AsyncStream<InstrumentState>
  @ObservationIgnored private let arrivalRadiusProvider: @MainActor () -> Measurement<UnitLength>
  @ObservationIgnored private let dateProvider: @Sendable () -> Date
  /// Asks for (or releases) an unfiltered positioning stream while any navigation is active.
  /// Why: leg metrics and route arrival must never rely on a frozen position, and the stale-GPS watchdog is only
  /// reliable on an unfiltered stream (a stationary vessel is otherwise silent under a distance filter).
  @ObservationIgnored private let setPositioningHeartbeat: @MainActor (Bool) -> Void
  @ObservationIgnored private var isPositioningHeartbeatRequested = false

  @ObservationIgnored private var activationContinuations: [UUID: AsyncStream<ActiveNavigationActivation>.Continuation] = [:]
  @ObservationIgnored private var routeEventContinuations: [UUID: AsyncStream<ActiveRouteEvent>.Continuation] = [:]
  @ObservationIgnored private var databaseObservationTask: TaskCancellable?
  @ObservationIgnored private var instrumentObservationTask: TaskCancellable?
  /// Single FIFO chain serializing every SQLite mutation (`setDestination`, `stopGoTo`, `startRoute`, `stopRoute`,
  /// route progress writes, and deferred Go To origin locks) so concurrent transitions and instrument ticks can never
  /// reorder writes. Never cancelled directly and never propagates errors to subsequent queued writes.
  @ObservationIgnored private var persistenceTask: Task<Void, Never>?
  private struct CachedLegBearing {
    let origin: CLLocationCoordinate2D
    let destination: CLLocationCoordinate2D
    let bearing: Measurement<UnitAngle>?
  }

  /// Incremented on every committed `activeNavigation` change so fire-and-forget route persistence tasks queued
  /// before a transition detect they are obsolete when their turn arrives in `persistenceTask`.
  @ObservationIgnored private var navigationGeneration: UInt64 = 0
  /// Caches the static `origin -> destination` bearing across 1 Hz ticks, keyed directly by coordinate pair
  /// so any programmatic route/waypoint mutation invalidates it immediately with zero stale-cache window.
  @ObservationIgnored private var cachedLegBearing: CachedLegBearing?
  @ObservationIgnored private var latestObservedInstrumentState: InstrumentState?
  @ObservationIgnored private var isStarted: Bool = false

  // MARK: - Pure Initializers

  /// Designated pure initializer (zero I/O, zero database queries, zero asynchronous tasks).
  /// Call `start(legacyDefaults:)` during `AppEnvironment.bootstrap()` after `RouteService.start()`
  /// to hydrate persisted state and start streams.
  public init(
    databaseManager: DatabaseManager,
    routeService: RouteService,
    currentInstrumentState: @escaping @MainActor () -> InstrumentState?,
    observeInstrumentState: @escaping @MainActor () -> AsyncStream<InstrumentState>,
    arrivalRadius: @escaping @MainActor () -> Measurement<UnitLength> = { ActiveLegEvaluator.defaultArrivalRadius },
    setPositioningHeartbeat: @escaping @MainActor (Bool) -> Void = { _ in },
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.databaseManager = databaseManager
    self.routeService = routeService
    self.currentInstrumentStateProvider = currentInstrumentState
    self.observeInstrumentStateProvider = observeInstrumentState
    self.arrivalRadiusProvider = arrivalRadius
    self.setPositioningHeartbeat = setPositioningHeartbeat
    self.dateProvider = dateProvider
  }

  /// Convenience pure initializer binding directly to `InstrumentDampingService`.
  convenience init<C: Clock & Sendable>(
    databaseManager: DatabaseManager,
    routeService: RouteService,
    instrumentDampingService: InstrumentDampingService<C>,
    arrivalRadius: @escaping @MainActor () -> Measurement<UnitLength> = { ActiveLegEvaluator.defaultArrivalRadius },
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) where C.Duration == Duration {
    self.init(
      databaseManager: databaseManager,
      routeService: routeService,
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
        instrumentDampingService?.setHeartbeatRequested(requested, for: "ActiveNavigation")
      },
      dateProvider: dateProvider
    )
  }

  // MARK: - Lifecycle

  /// Hydrates any persisted active route or Go To leg from SQLite (including one-shot migration from legacy
  /// `UserDefaults` if present) and starts observing both GRDB Go To waypoint changes and `InstrumentState`.
  ///
  /// Must be called after `RouteService.start()` so a persisted active route can be validated against live routes.
  public func start(legacyDefaults: UserDefaults? = nil) async {
    guard !isStarted else { return }
    isStarted = true

    if let legacyDefaults {
      await migrateLegacyUserDefaultsIfNeeded(defaults: legacyDefaults)
    }

    do {
      let persisted = try await databaseManager.reader.read { db in
        (
          route: try ActiveRouteRecord.fetchOne(db, key: ActiveRouteRecord.singletonID)?.toDomain(),
          goTo: try Self.readActiveGoToLeg(in: db)
        )
      }

      if let persistedRoute = persisted.route {
        if persisted.goTo != nil {
          // Defense in depth: only one navigation may persist; clear any stale Go To row.
          do {
            try await databaseManager.write { db in
              _ = try ActiveNavigationRecord.deleteOne(db, key: ActiveNavigationRecord.singletonID)
            }
          } catch {
            Logger.database.error("Failed to delete stale Go To row while hydrating active route: \(error.localizedDescription, privacy: .public)")
          }
        }
        if routeService.route(id: persistedRoute.routeID).flatMap({ persistedRoute.resolved(in: $0) }) != nil {
          setActiveNavigation(.route(persistedRoute), persistRouteChange: false)
          applyInstrumentState(resolveCurrentInstrumentState())
        } else if !routeService.hasLoadedRoutes {
          // Routes could not be read (transient database error): we cannot tell a deleted route from an unread one,
          // so keep the persisted progress for the next launch instead of erasing it. It is not activated either.
          Logger.navigation.error("Routes not loaded: keeping the persisted active route without activating it.")
        } else {
          // The route or the point no longer exists: a dangling progress must never steer the boat.
          Logger.navigation.warning("Discarding an active route progress that no longer matches its route.")
          enqueueRoutePersistence(nil, generation: navigationGeneration)
        }
      } else if let hydratedLeg = persisted.goTo {
        setActiveNavigation(.goTo(hydratedLeg))
        applyInstrumentState(resolveCurrentInstrumentState())
      }
    } catch {
      Logger.navigation.error("Failed to hydrate active navigation during startup: \(error.localizedDescription, privacy: .public)")
    }

    startGoToDatabaseObservation()
    startInstrumentObservation()
  }

  public func stop() {
    if isPositioningHeartbeatRequested {
      isPositioningHeartbeatRequested = false
      setPositioningHeartbeat(false)
    }
    databaseObservationTask?.cancel()
    databaseObservationTask = nil
    instrumentObservationTask?.cancel()
    instrumentObservationTask = nil

    for continuation in activationContinuations.values {
      continuation.finish()
    }
    activationContinuations.removeAll()

    for continuation in routeEventContinuations.values {
      continuation.finish()
    }
    routeEventContinuations.removeAll()

    isStarted = false
  }

  /// Waits for every queued persistence write; lets tests (and a clean shutdown) observe the persisted state.
  public func flushPersistence() async {
    await persistenceTask?.value
  }

  // MARK: - Go To Commands

  /// Activates point-to-point Go To navigation toward `waypointID`.
  ///
  /// - Parameters:
  ///   - waypointID: Destination waypoint identifier.
  ///   - replacingActiveNavigation: Must be `true` (after explicit user confirmation) to replace an active route
  ///     or a Go To toward a different waypoint; otherwise throws `ActiveNavigationError.navigationInProgress`.
  /// - Throws: `ActiveNavigationError.navigationInProgress`, `WaypointError.notFound`, or a `GRDB.DatabaseError`.
  public func setDestination(
    waypointID: String,
    replacingActiveNavigation: Bool = false
  ) async throws {
    let activatedWaypoint: Waypoint?
    do {
      activatedWaypoint = try await enqueueSerializedOperation { [weak self] in
        guard let self else { return nil }
        if self.willReplaceNavigation(forGoTo: waypointID), !replacingActiveNavigation {
          throw ActiveNavigationError.navigationInProgress
        }

        let snapshotState = self.resolveCurrentInstrumentState()
        let initialOrigin = ActiveLegEvaluator.eligibleOriginCoordinate(from: snapshotState)
        let activatedAt = self.dateProvider()

        let persistedLeg = try await self.databaseManager.write { db -> ActiveNavigationLeg in
          guard let waypointRecord = try WaypointRecord.fetchOne(db, key: waypointID) else {
            throw WaypointError.notFound
          }
          // Always clear `active_route` once the guard above passed so SQLite never holds both rows.
          _ = try ActiveRouteRecord.deleteOne(db, key: ActiveRouteRecord.singletonID)
          let navRecord = ActiveNavigationRecord(
            waypoint_id: waypointID,
            originCoordinate: initialOrigin,
            activatedAt: activatedAt
          )
          try navRecord.save(db)
          return navRecord.toDomain(waypoint: waypointRecord.toDomain())
        }

        // Update state (and bump `navigationGeneration`) inside the serialized task before returning,
        // so any queued fire-and-forget route write waiting on this task sees the new generation and skips.
        self.setActiveNavigation(.goTo(persistedLeg))
        self.applyInstrumentState(self.resolveCurrentInstrumentState())

        Logger.navigation.info("Started GoTo navigation toward waypoint \(waypointID, privacy: .public) (originLocked=\(self.activeLeg?.originCoordinate != nil, privacy: .public)).")
        return persistedLeg.waypoint
      }
    } catch {
      Logger.navigation.error("Failed to start GoTo navigation toward waypoint \(waypointID, privacy: .public): \(error.localizedDescription, privacy: .public)")
      throw error
    }

    if let activatedWaypoint {
      emitActivation(.goTo(activatedWaypoint))
    }
  }

  /// Cancels an active Go To leg. No-op when not navigating a Go To (never stops an active route).
  public func stopGoTo() async throws {
    do {
      try await enqueueSerializedOperation { [weak self] in
        guard let self else { return }
        // Cancelling Go To must never stop an active route.
        guard case .goTo = self.activeNavigation else { return }

        try await self.databaseManager.write { db in
          _ = try ActiveNavigationRecord.deleteOne(db, key: ActiveNavigationRecord.singletonID)
        }
        self.setActiveNavigation(nil)
        Logger.navigation.info("Active GoTo navigation cancelled.")
      }
    } catch {
      Logger.navigation.error("Failed to cancel active GoTo navigation: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  // MARK: - Route Commands

  /// Starts sailing `routeID` toward the point at `startIndex` (in travel order), directly from the boat.
  ///
  /// - Parameters:
  ///   - routeID: Identifier of the saved route to sail.
  ///   - direction: Travel order along the route.
  ///   - startIndex: Zero-based target point index in travel order.
  ///   - replacingActiveNavigation: Must be `true` (after explicit user confirmation) to replace an active route
  ///     or Go To leg; otherwise throws `ActiveNavigationError.navigationInProgress`.
  /// - Throws: `ActiveNavigationError` or a `GRDB.DatabaseError`.
  public func startRoute(
    routeID: String,
    direction: RouteDirection,
    startIndex: Int,
    replacingActiveNavigation: Bool = false
  ) async throws {
    let activatedRoute: ResolvedActiveRoute?
    do {
      activatedRoute = try await enqueueSerializedOperation { [weak self] in
        guard let self else { return nil }
        if self.isActive, !replacingActiveNavigation {
          throw ActiveNavigationError.navigationInProgress
        }

        let snapshotState = self.resolveCurrentInstrumentState()
        let initialOrigin = ActiveLegEvaluator.eligibleOriginCoordinate(from: snapshotState)
        let progress = ActiveRoute(
          routeID: routeID,
          direction: direction,
          targetIndex: startIndex,
          origin: .boat(initialOrigin),
          activatedAt: self.dateProvider()
        )

        // Validate route existence and point count atomically inside the write transaction before modifying
        // either table, so a failed start never drops an already-active Go To or route.
        try await self.databaseManager.write { db in
          guard try RouteRecord.exists(db, key: routeID) else {
            throw ActiveNavigationError.routeNotFound
          }
          let pointCount = try RoutePointRecord
            .filter(RoutePointRecord.Columns.route_id == routeID)
            .fetchCount(db)
          guard (0..<pointCount).contains(startIndex) else {
            throw ActiveNavigationError.invalidStartIndex
          }
          _ = try ActiveNavigationRecord.deleteOne(db, key: ActiveNavigationRecord.singletonID)
          try ActiveRouteRecord(domainModel: progress).save(db)
        }

        // Commit state (and bump `navigationGeneration`) inside the serialized task before returning,
        // so no stale queued write can overwrite the new route.
        self.setActiveNavigation(.route(progress), persistRouteChange: false)
        self.applyInstrumentState(self.resolveCurrentInstrumentState())
        Logger.navigation.info("Started route \(routeID, privacy: .public) (\(direction.rawValue, privacy: .public), target \(startIndex, privacy: .public)).")
        return self.resolvedRoute
      }
    } catch {
      Logger.navigation.error("Failed to start route \(routeID, privacy: .public): \(error.localizedDescription, privacy: .public)")
      throw error
    }

    if let activatedRoute {
      emitActivation(.route(activatedRoute))
    }
  }

  /// Ends the active route without any alert. No-op when not sailing a route (never stops an active Go To).
  public func stopRoute() async throws {
    do {
      try await enqueueSerializedOperation { [weak self] in
        guard let self else { return }
        guard case .route = self.activeNavigation else { return }

        try await self.databaseManager.write { db in
          _ = try ActiveRouteRecord.deleteOne(db, key: ActiveRouteRecord.singletonID)
        }
        self.setActiveNavigation(nil, persistRouteChange: false)
        Logger.navigation.info("Active route stopped.")
      }
    } catch {
      Logger.navigation.error("Failed to stop active route: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  /// Skips to the next waypoint. `false` when not sailing a route or already on the last waypoint.
  @discardableResult
  public func nextWaypoint() -> Bool {
    guard let resolved = resolvedRoute,
          let next = resolved.progress.advanced(pointCount: resolved.pointCount) else {
      return false
    }
    setActiveNavigation(.route(next), persistRouteChange: true)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Goes back to the previous waypoint. `false` when not sailing a route or already on the first waypoint.
  @discardableResult
  public func previousWaypoint() -> Bool {
    guard let progress = activeRoute, let previous = progress.retreated() else { return false }
    setActiveNavigation(.route(previous), persistRouteChange: true)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Heads straight for the route point at `index` (in travel order), directly from the boat.
  @discardableResult
  public func directTo(index: Int) -> Bool {
    guard let resolved = resolvedRoute,
          let next = resolved.progress.directTo(targetIndex: index, pointCount: resolved.pointCount) else {
      return false
    }
    setActiveNavigation(.route(next), persistRouteChange: true)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  /// Sails the active route the other way, back toward the point that was just left.
  @discardableResult
  public func reverse() -> Bool {
    guard let resolved = resolvedRoute else { return false }
    setActiveNavigation(.route(resolved.progress.turnedBack(pointCount: resolved.pointCount)), persistRouteChange: true)
    applyInstrumentState(resolveCurrentInstrumentState())
    return true
  }

  // MARK: - State Transitions

  private func updatePositioningHeartbeat() {
    let needed = activeNavigation != nil
    guard needed != isPositioningHeartbeatRequested else { return }
    isPositioningHeartbeatRequested = needed
    setPositioningHeartbeat(needed)
  }

  /// Single entry point for every navigation state change: memory, generation counter, route edit lock,
  /// metrics reset and route persistence stay in step.
  ///
  /// - Parameter persistRouteChange: `true` for in-place route progress changes (`nextWaypoint`, arrival,
  ///   invalid-route teardown, deferred boat origin lock); `false` when SQLite was already updated atomically
  ///   (`startRoute`, `stopRoute`, `setDestination`, `stopGoTo`) or during cold-start hydration.
  private func setActiveNavigation(_ next: ActiveNavigation?, persistRouteChange: Bool = false) {
    if activeNavigation != next {
      navigationGeneration &+= 1
      activeNavigation = next
      if next == nil {
        cachedLegBearing = nil
      }
    }
    let generation = navigationGeneration
    switch next {
    case .route(let progress):
      routeService.setLockedRoute(id: progress.routeID)
      if persistRouteChange {
        enqueueRoutePersistence(progress, generation: generation)
      }
    case .goTo:
      routeService.setLockedRoute(id: nil)
    case nil:
      routeService.setLockedRoute(id: nil)
      if persistRouteChange {
        enqueueRoutePersistence(nil, generation: generation)
      }
      if metrics != .empty {
        metrics = .empty
      }
    }
  }

  private func resolveCurrentInstrumentState() -> InstrumentState? {
    currentInstrumentStateProvider() ?? latestObservedInstrumentState
  }

  // MARK: - Serialized Persistence

  /// Chains a throwing `@MainActor` operation onto `persistenceTask` so it executes strictly after all earlier writes,
  /// and no subsequent queued write can start until this operation finishes (including its post-write state update).
  /// Errors are returned to the caller without propagating to later tasks in `persistenceTask`.
  private func enqueueSerializedOperation<T: Sendable>(
    _ operation: @escaping @MainActor () async throws -> T
  ) async throws -> T {
    let previous = persistenceTask
    let work = Task<T, Error> { @MainActor in
      await previous?.value
      return try await operation()
    }
    persistenceTask = Task {
      _ = try? await work.value
    }
    return try await work.value
  }

  private func enqueueRoutePersistence(_ progress: ActiveRoute?, generation: UInt64) {
    let previous = persistenceTask
    let databaseManager = self.databaseManager
    persistenceTask = Task { @MainActor [weak self] in
      await previous?.value
      // Skip if a newer navigation transition committed while this task was queued.
      if let self, self.navigationGeneration != generation { return }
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

  private func enqueueGoToOriginPersistence(_ origin: CLLocationCoordinate2D, forWaypointID waypointID: String) {
    let previous = persistenceTask
    let databaseManager = self.databaseManager
    persistenceTask = Task { @MainActor [weak self] in
      await previous?.value
      // Skip if navigation has moved away from this Go To waypoint while queued (renaming the same waypoint stays valid).
      if let self {
        guard case .goTo(let current) = self.activeNavigation, current.waypoint.id == waypointID else { return }
      }
      do {
        try await databaseManager.write { db in
          try db.execute(
            sql: """
              UPDATE active_navigation
              SET origin_latitude_deg = ?, origin_longitude_deg = ?
              WHERE id = ? AND waypoint_id = ? AND origin_latitude_deg IS NULL
              """,
            arguments: [
              origin.latitude,
              origin.longitude,
              ActiveNavigationRecord.singletonID,
              waypointID
            ]
          )
        }
      } catch {
        Logger.database.error("Failed to persist locked GoTo origin coordinate for waypoint \(waypointID, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  nonisolated private static func readActiveGoToLeg(in db: Database) throws -> ActiveNavigationLeg? {
    guard let navRecord = try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID),
          let waypointRecord = try WaypointRecord.fetchOne(db, key: navRecord.waypoint_id) else {
      return nil
    }
    return navRecord.toDomain(waypoint: waypointRecord.toDomain())
  }

  // MARK: - Observation

  private func startGoToDatabaseObservation() {
    let observation = ValueObservation.tracking { db in
      try Self.readActiveGoToLeg(in: db)
    }

    databaseObservationTask = TaskCancellable(Task { [weak self] in
      guard let dbReader = self?.databaseManager.reader else { return }
      do {
        for try await _ in observation.values(in: dbReader) {
          guard !Task.isCancelled, let self else { break }
          await self.reconcileGoToLegWithDatabase()
        }
      } catch is CancellationError {
        return
      } catch {
        Logger.database.error("Active navigation observation failed: \(error.localizedDescription, privacy: .public)")
      }
    })
  }

  /// Treats an observation delivery only as a "the Go To row changed" signal and re-reads the row behind every queued
  /// write. Why: GRDB can read a snapshot before one of this service's own transitions commits and deliver it after;
  /// applying it would clear a fresh Go To (transiently releasing the unfiltered GNSS heartbeat the stale-fix watchdog
  /// relies on) or resurrect a stopped one. Reading inside the serialized chain sees every write queued here, plus
  /// external edits (waypoint renamed, moved or deleted).
  func reconcileGoToLegWithDatabase() async {
    do {
      try await enqueueSerializedOperation { [weak self] in
        guard let self, self.isStarted else { return }
        let currentLeg = try await self.databaseManager.reader.read { db in
          try Self.readActiveGoToLeg(in: db)
        }
        // Re-check after the async read so a stop() interleaved with SQLite never mutates state or re-requests the heartbeat.
        guard self.isStarted else { return }
        self.applyPersistedGoToLeg(currentLeg)
      }
    } catch {
      Logger.database.error("Failed to re-read the active Go To leg: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func applyPersistedGoToLeg(_ persistedLeg: ActiveNavigationLeg?) {
    // An active route owns navigation; the Go To row is cleared atomically when a route starts.
    if case .route = activeNavigation { return }

    guard var leg = persistedLeg else {
      guard case .goTo = activeNavigation else { return }
      setActiveNavigation(nil)
      return
    }

    // Preserve an in-memory origin locked after this read was queued (its write is still pending in `persistenceTask`).
    if leg.originCoordinate == nil,
       let inMemoryLeg = self.activeLeg,
       inMemoryLeg.waypoint.id == leg.waypoint.id,
       let inMemoryOrigin = inMemoryLeg.originCoordinate {
      leg = leg.withOrigin(inMemoryOrigin)
    }

    setActiveNavigation(.goTo(leg))
    applyInstrumentState(resolveCurrentInstrumentState())
  }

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

  // MARK: - Evaluation & Route Arrival

  /// Locks a pending direct-leg origin, refreshes the leg metrics, and advances the route when a waypoint is reached.
  ///
  /// - Parameter allowAdvance: `false` right after an advance, so a short leg cannot trigger a chain of arrivals.
  private func applyInstrumentState(_ state: InstrumentState?, allowAdvance: Bool = true) {
    switch activeNavigation {
    case nil:
      if metrics != .empty { metrics = .empty }

    case .goTo(var leg):
      if leg.originCoordinate == nil,
         let validOrigin = ActiveLegEvaluator.eligibleOriginCoordinate(from: state) {
        leg = leg.withOrigin(validOrigin)
        setActiveNavigation(.goTo(leg))
        enqueueGoToOriginPersistence(validOrigin, forWaypointID: leg.waypoint.id)
        Logger.navigation.info("Locked deferred GoTo origin coordinate on first active GPS fix for waypoint \(leg.waypoint.id, privacy: .public).")
      }

      let originBearing = cachedOriginToDestinationBearing(
        from: leg.originCoordinate,
        to: leg.waypoint.coordinate
      )
      let evaluated = ActiveLegEvaluator.evaluate(
        destination: leg.waypoint.coordinate,
        origin: leg.originCoordinate,
        precomputedOriginToDestinationBearing: originBearing,
        state: state
      )
      if metrics != evaluated {
        metrics = evaluated
      }

    case .route(var progress):
      guard let route = routeService.route(id: progress.routeID) else {
        // The route disappeared under us (deleted by another path): there is nothing left to steer by.
        Logger.navigation.warning("The active route no longer exists; stopping it.")
        clearInvalidActiveRoute()
        return
      }

      if case .boat(nil) = progress.origin,
         let origin = ActiveLegEvaluator.eligibleOriginCoordinate(from: state) {
        progress = progress.lockingBoatOrigin(origin)
        setActiveNavigation(.route(progress), persistRouteChange: true)
      }

      // Resolve leg endpoints in O(1) directly from live `route.points` (no reversed copy, zero stale geometry risk).
      guard let endpoints = progress.resolvedLegEndpoints(in: route) else {
        clearInvalidActiveRoute()
        return
      }

      let originBearing = cachedOriginToDestinationBearing(
        from: endpoints.originCoordinate,
        to: endpoints.target.coordinate
      )
      let evaluated = ActiveLegEvaluator.evaluate(
        destination: endpoints.target.coordinate,
        origin: endpoints.originCoordinate,
        precomputedOriginToDestinationBearing: originBearing,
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
      // Full `ResolvedActiveRoute` is only needed once on waypoint passage.
      guard let resolved = progress.resolved(in: route) else {
        clearInvalidActiveRoute()
        return
      }
      handleRouteArrival(at: resolved)
    }
  }

  private func cachedOriginToDestinationBearing(
    from origin: CLLocationCoordinate2D?,
    to destination: CLLocationCoordinate2D
  ) -> Measurement<UnitAngle>? {
    guard let origin,
          CLLocationCoordinate2DIsValid(origin),
          CLLocationCoordinate2DIsValid(destination) else {
      return nil
    }
    if let cached = cachedLegBearing,
       cached.origin == origin,
       cached.destination == destination {
      return cached.bearing
    }
    let bearing = origin.greatCircleBearing(to: destination)
    cachedLegBearing = CachedLegBearing(origin: origin, destination: destination, bearing: bearing)
    return bearing
  }

  /// One advance per instrument update: a leg shorter than the arrival radius is skipped on the next update rather
  /// than in a single burst of alerts.
  private func handleRouteArrival(at resolved: ResolvedActiveRoute) {
    if let next = resolved.progress.advanced(pointCount: resolved.pointCount) {
      let nextTarget = resolved.travelPoints[next.targetIndex]
      setActiveNavigation(.route(next), persistRouteChange: true)
      emitRouteEvent(.waypointReached(
        reached: resolved.target,
        reachedPosition: resolved.targetPosition,
        next: nextTarget,
        nextPosition: next.targetIndex + 1,
        pointCount: resolved.pointCount
      ))
      applyInstrumentState(resolveCurrentInstrumentState(), allowAdvance: false)
    } else {
      let routeName = resolved.route.name
      setActiveNavigation(nil, persistRouteChange: true)
      emitRouteEvent(.routeCompleted(routeName: routeName))
    }
  }

  /// Synchronous teardown used strictly inside instrument updates when the active route disappeared or became
  /// unresolvable; user-initiated stops go through `stopRoute() async throws`.
  private func clearInvalidActiveRoute() {
    guard case .route = activeNavigation else { return }
    setActiveNavigation(nil, persistRouteChange: true)
  }

  // MARK: - Stream Emission & Legacy Migration

  private func emitActivation(_ activation: ActiveNavigationActivation) {
    for continuation in activationContinuations.values {
      continuation.yield(activation)
    }
  }

  private func emitRouteEvent(_ event: ActiveRouteEvent) {
    for continuation in routeEventContinuations.values {
      continuation.yield(event)
    }
  }

  private func migrateLegacyUserDefaultsIfNeeded(defaults: UserDefaults) async {
    guard let legacyID = defaults.string(forKey: Self.legacyGoToWaypointDefaultsKey),
          !legacyID.isEmpty else {
      return
    }

    let initialOrigin = ActiveLegEvaluator.eligibleOriginCoordinate(from: resolveCurrentInstrumentState())
    let now = dateProvider()

    do {
      try await databaseManager.write { db in
        let hasExistingNavigation = try ActiveNavigationRecord.exists(db, key: ActiveNavigationRecord.singletonID)
          || ActiveRouteRecord.exists(db, key: ActiveRouteRecord.singletonID)
        guard !hasExistingNavigation, try WaypointRecord.exists(db, key: legacyID) else {
          return
        }
        let migratedRecord = ActiveNavigationRecord(
          waypoint_id: legacyID,
          originCoordinate: initialOrigin,
          activatedAt: now
        )
        try migratedRecord.insert(db)
      }
      defaults.removeObject(forKey: Self.legacyGoToWaypointDefaultsKey)
      Logger.navigation.info("Migrated legacy UserDefaults goToWaypointID (\(legacyID, privacy: .public)) into SQLite active_navigation.")
    } catch {
      Logger.database.error("Failed to migrate legacy goToWaypointID to SQLite: \(error.localizedDescription, privacy: .public)")
    }
  }
}

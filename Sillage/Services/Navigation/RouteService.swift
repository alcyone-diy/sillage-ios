//
//  RouteService.swift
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

/// Domain orchestrator owning the saved routes (CRUD + live observation of the `route` / `route_point` tables).
///
/// Pure initializer: call `start()` during `AppEnvironment.bootstrap()` to hydrate state and begin observing.
@MainActor
@Observable
public final class RouteService {

  public private(set) var currentRoutes: [Route] = []

  /// The route being sailed, if any. Its geometry cannot be edited or deleted: the boat is steering by it. Set by
  /// `ActiveNavigationService`, which owns the navigation state.
  public private(set) var lockedRouteID: String?

  /// Edit failure raised from a flow whose ViewModel may no longer exist when it fails (placing a point on the chart
  /// suspends the panel, which on iPhone tears the detail screen down). The service has the app's lifetime, so the
  /// screen reads it back when it reappears and consumes it with `dismissPendingEditError()`.
  public private(set) var pendingEditError: (any Error)?

  private let databaseManager: DatabaseManager
  @ObservationIgnored private let dateProvider: @Sendable () -> Date
  /// Drives the write synchronization timeout; injected so tests control it instead of depending on wall time.
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private var observationTask: TaskCancellable?
  @ObservationIgnored private var isStarted = false
  /// `true` while the GRDB observation is alive; writes only wait for it in that case.
  @ObservationIgnored private var isObserving = false
  /// Bumped on every observation delivery; lets a database re-read detect that the observation overtook it.
  @ObservationIgnored private var deliveryCount = 0
  /// `true` once `currentRoutes` reflects the database (an observation delivery or a successful reload); reset by
  /// `stop()`. An empty list before that (failed first read) must not be taken as "the route was deleted".
  /// Kept separate from `deliveryCount`, which only counts observation deliveries to detect races in
  /// `reloadFromDatabase()` and must not be bumped elsewhere.
  public private(set) var hasLoadedRoutes = false
  /// Callers waiting for the next observation delivery, keyed so that a delivery and a timeout racing each other can
  /// never resume the same continuation twice (whoever removes the entry first is the only one allowed to resume it).
  @ObservationIgnored private var deliveryWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  /// Synchronizations whose timeout fired; checked by `synchronize` after each wake-up.
  @ObservationIgnored private var expiredSynchronizations: Set<UUID> = []

  public init(
    databaseManager: DatabaseManager,
    dateProvider: @escaping @Sendable () -> Date = { Date() },
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.databaseManager = databaseManager
    self.dateProvider = dateProvider
    self.clock = clock
  }

  // MARK: - Lifecycle

  /// Hydrates `currentRoutes` from SQLite, then keeps it in sync with any change on routes, points or linked waypoints.
  ///
  /// Returns once the observation has delivered its first value (rather than doing a separate read): this guarantees
  /// no stale "initial" emission can land after a later write and overwrite fresher state.
  public func start() async {
    guard !isStarted else { return }
    isStarted = true
    isObserving = true

    let observation = ValueObservation.tracking { db in
      try RouteRecord.fetchDomainRoutes(db)
    }
    let reader = databaseManager.reader
    let (firstValueSignal, firstValueContinuation) = AsyncStream.makeStream(of: Void.self)

    observationTask = TaskCancellable(Task { [weak self] in
      // Always release `start()` and any waiting writer, even if the observation fails or is cancelled.
      defer {
        firstValueContinuation.finish()
        self?.observationDidEnd()
      }
      do {
        for try await routes in observation.values(in: reader) {
          guard !Task.isCancelled else { break }
          self?.receive(routes)
          firstValueContinuation.finish()
        }
      } catch is CancellationError {
        return
      } catch {
        Logger.database.error("Route observation failed: \(error.localizedDescription, privacy: .public)")
      }
    })

    for await _ in firstValueSignal { }
  }

  public func stop() {
    observationTask?.cancel()
    observationTask = nil
    isStarted = false
    hasLoadedRoutes = false
    observationDidEnd()
  }

  public func dismissPendingEditError() {
    pendingEditError = nil
  }

  /// Publishes an edit failure for the screen to show (see `pendingEditError`). Also logged.
  public func publishEditError(_ error: any Error) {
    Logger.navigation.error("Route edit failed: \(error.localizedDescription, privacy: .public)")
    pendingEditError = error
  }

  public func setLockedRoute(id: String?) {
    guard lockedRouteID != id else { return }
    lockedRouteID = id
  }

  // MARK: - Queries

  public func route(id: String) -> Route? {
    currentRoutes.first { $0.id == id }
  }

  /// Whether the waypoint is a point of the route being sailed. Moving it would shift a mark the boat is steering to.
  public func isWaypointInLockedRoute(_ waypointID: String) -> Bool {
    guard let lockedRouteID, let route = route(id: lockedRouteID) else { return false }
    return route.points.contains { $0.waypointID == waypointID }
  }

  /// Routes containing at least one point linked to `waypointID` (in-memory, so safe to call from `body`).
  public func routes(using waypointID: String) -> [Route] {
    currentRoutes.filter { route in route.points.contains { $0.waypointID == waypointID } }
  }

  /// Next free default name ("Route 1", "Route 2", …), never reusing a number that already exists.
  public func nextDefaultName() -> String {
    let baseName = String(localized: "Route")
    var highest = 0
    for route in currentRoutes {
      guard route.name.hasPrefix("\(baseName) "),
            let number = Int(route.name.dropFirst(baseName.count + 1)) else { continue }
      highest = max(highest, number)
    }
    return "\(baseName) \(max(currentRoutes.count, highest) + 1)"
  }

  // MARK: - Commands

  /// Validates and persists a new route atomically (header + ordered points).
  ///
  /// - Throws: `RouteError` when the points violate the route invariants, or a `GRDB.DatabaseError` on I/O failure.
  @discardableResult
  public func createRoute(name: String? = nil, points: [RoutePoint]) async throws -> Route {
    try Route.validate(points: points)

    let now = dateProvider()
    let route = Route(
      name: Self.trimmedNonEmpty(name) ?? nextDefaultName(),
      points: points,
      createdAt: now
    )
    try await databaseManager.write { db in
      try RouteRecord.insert(route, in: db)
    }
    await synchronize { currentRoutes.contains { $0.id == route.id } }
    Logger.database.info("Created route \(route.id, privacy: .public) with \(route.points.count, privacy: .public) points")
    return route
  }

  public func renameRoute(id: String, to name: String) async throws {
    guard let newName = Self.trimmedNonEmpty(name) else { return }
    let now = dateProvider()
    try await updateHeader(id: id) { record in
      record.name = newName
      record.updated_at_unix = now.timeIntervalSince1970
    }
  }

  public func setRouteVisibility(id: String, isVisible: Bool) async throws {
    let lockedID = self.lockedRouteID
    let updated = try await databaseManager.write { db -> Route? in
      guard var record = try RouteRecord.fetchOne(db, key: id) else { return nil }
      if record.is_visible != isVisible {
        if try id == lockedID || Self.isActiveRoute(id, in: db) {
          throw RouteError.routeIsActive
        }
        record.is_visible = isVisible
        try record.update(db)
      }
      return try RouteRecord.fetchDomainRoute(db, id: id)
    }
    guard let updated else { throw RouteError.notFound }
    await synchronize {
      guard let live = route(id: id) else { return false }
      return live.name == updated.name && live.isVisible == updated.isVisible
    }
  }

  /// Replaces the whole ordered point list of a route atomically (reorder, insert, remove, reverse).
  ///
  /// The new list is validated like a new route: a one-point route or two identical consecutive points is rejected
  /// and nothing changes.
  ///
  /// - Throws: `RouteError.notFound`, a `RouteError` validation failure, or a `GRDB.DatabaseError` on I/O failure.
  public func replacePoints(routeID: String, with points: [RoutePoint]) async throws {
    guard route(id: routeID) != nil else { throw RouteError.notFound }
    guard routeID != lockedRouteID else { throw RouteError.routeIsActive }
    try Route.validate(points: points)

    let now = dateProvider()
    let persisted = try await databaseManager.write { db -> Bool in
      if try Self.isActiveRoute(routeID, in: db) {
        throw RouteError.routeIsActive
      }
      guard var header = try RouteRecord.fetchOne(db, key: routeID) else { return false }
      header.updated_at_unix = now.timeIntervalSince1970
      try header.update(db)
      // Delete first: `(route_id, sort_order)` is unique, so rows cannot be rewritten in place while reordering.
      try RoutePointRecord.filter(RoutePointRecord.Columns.route_id == routeID).deleteAll(db)
      for (index, point) in points.enumerated() {
        try RoutePointRecord(domainModel: point, routeID: routeID, sortOrder: index).insert(db)
      }
      return true
    }
    guard persisted else { throw RouteError.notFound }

    await synchronize { route(id: routeID)?.points == points }
  }

  /// Inserts a new free point at `index` (`0...count`) of the route as it is *now* (not as it was when the user started
  /// aiming), so a point placed on the chart is never applied to a stale copy.
  ///
  /// - Throws: `RouteError.notFound`, `RouteError.invalidPointIndex` for an out-of-range index,
  ///   `RouteError.invalidCoordinate` for an invalid position, or any validation / I/O error of `replacePoints`.
  public func insertPoint(at coordinate: CLLocationCoordinate2D, index: Int, inRoute routeID: String) async throws {
    try await insertPoint(RoutePoint(coordinate: coordinate), index: index, inRoute: routeID)
  }

  /// Inserts a prepared point, e.g. one linked to the waypoint the crosshair was attached to.
  public func insertPoint(_ point: RoutePoint, index: Int, inRoute routeID: String) async throws {
    guard let current = route(id: routeID) else { throw RouteError.notFound }
    guard CLLocationCoordinate2DIsValid(point.coordinate) else { throw RouteError.invalidCoordinate }
    guard let edited = RoutePointEditing.inserting(point, at: index, into: current.points) else {
      throw RouteError.invalidPointIndex
    }
    try await replacePoints(routeID: routeID, with: edited)
  }

  /// Creates an independent copy of a route: new identifiers for the route and every point (point ids are global
  /// primary keys), same positions, waypoint links and color.
  @discardableResult
  public func duplicateRoute(id: String) async throws -> Route {
    guard let source = route(id: id) else { throw RouteError.notFound }

    let now = dateProvider()
    let copy = Route(
      name: String(localized: "\(source.name) copy"),
      colorHex: source.colorHex,
      isVisible: true,
      points: source.points.map {
        RoutePoint(name: $0.name, coordinate: $0.coordinate, waypointID: $0.waypointID)
      },
      createdAt: now
    )
    try await databaseManager.write { db in
      try RouteRecord.insert(copy, in: db)
    }
    await synchronize { currentRoutes.contains { $0.id == copy.id } }
    Logger.database.info("Duplicated route \(id, privacy: .public) as \(copy.id, privacy: .public)")
    return copy
  }

  public func deleteRoute(id: String) async throws {
    guard id != lockedRouteID else { throw RouteError.routeIsActive }
    let deleted = try await databaseManager.write { db in
      if try Self.isActiveRoute(id, in: db) {
        throw RouteError.routeIsActive
      }
      return try RouteRecord.deleteOne(db, key: id)
    }
    guard deleted else { throw RouteError.notFound }
    await synchronize { !currentRoutes.contains { $0.id == id } }
    Logger.database.info("Deleted route \(id, privacy: .public)")
  }

  // MARK: - Private

  nonisolated private static func isActiveRoute(_ routeID: String, in db: Database) throws -> Bool {
    try ActiveRouteRecord.fetchOne(db, key: ActiveRouteRecord.singletonID)?.route_id == routeID
  }

  private func updateHeader(
    id: String,
    mutation: @escaping @Sendable (inout RouteRecord) -> Void
  ) async throws {
    let updated = try await databaseManager.write { db -> Route? in
      guard var record = try RouteRecord.fetchOne(db, key: id) else { return nil }
      mutation(&record)
      try record.update(db)
      return try RouteRecord.fetchDomainRoute(db, id: id)
    }
    guard let updated else { throw RouteError.notFound }
    await synchronize {
      guard let live = route(id: id) else { return false }
      return live.name == updated.name && live.isVisible == updated.isVisible
    }
  }

  // MARK: - Observation Synchronization

  /// Number of callers currently suspended waiting for an observation delivery (internal for deterministic tests).
  var pendingDeliveryWaiterCount: Int { deliveryWaiters.count }

  /// Makes `currentRoutes` reflect a write that just committed, without ever applying a local snapshot: the
  /// database (through the observation) stays the single source of truth.
  ///
  /// GRDB may coalesce quick transactions, so a caller's own intermediate state can legitimately never be delivered
  /// (another write superseded it). The wait therefore ends when:
  /// - `condition` holds (the delivery reflects the write), or
  /// - a delivery did not reflect it but the observation has caught up with the database (the write was superseded), or
  /// - the timeout expires, in which case the database is re-read.
  ///
  /// Event-driven (no polling): waiters are resumed by `receive(_:)`, by the timeout, or when the observation ends.
  /// Internal so tests can drive timeout expiration and waiter release deterministically via the injected clock.
  func synchronize(timeout: Duration = .seconds(2), until condition: () -> Bool) async {
    guard isObserving else {
      await reloadFromDatabase()
      return
    }
    if condition() { return }
    // One timeout for the whole synchronization: it marks the wait expired and wakes the pending waiter.
    let id = UUID()
    let clock = self.clock
    let timeoutTask = Task { [weak self] in
      try? await clock.sleep(for: timeout)
      guard !Task.isCancelled else { return }
      self?.expireSynchronization(id)
    }
    defer {
      timeoutTask.cancel()
      expiredSynchronizations.remove(id)
    }
    while !condition() {
      guard isObserving else {
        await reloadFromDatabase()
        return
      }
      if expiredSynchronizations.contains(id) {
        Logger.database.warning("Route observation did not reflect a write in time; re-reading the database.")
        await reloadFromDatabase()
        return
      }
      await waitForNextDelivery(id)
      guard isObserving else {
        await reloadFromDatabase()
        return
      }
      if condition() { return }
      // On timeout, skip the caught-up check and let the top of the loop log and reload once instead of reading twice.
      if expiredSynchronizations.contains(id) { continue }
      // The delivery may predate our write (keep waiting) or a later write may have superseded ours (stop waiting).
      if await isObservationCaughtUp() { return }
    }
  }

  /// Suspends until the next observation delivery, the synchronization timeout, or the end of the observation —
  /// whichever comes first. Caller cancellation is deliberately not handled: the write is already committed, so a
  /// cancelled caller merely waits out the (bounded, 2 s) timeout, and a correct cancellation handler would need to
  /// cover the cancelled-before-registration race for no functional gain.
  private func waitForNextDelivery(_ id: UUID) async {
    guard isObserving, !expiredSynchronizations.contains(id) else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      deliveryWaiters[id] = continuation
    }
  }

  private func expireSynchronization(_ id: UUID) {
    expiredSynchronizations.insert(id)
    resumeWaiter(id)
  }

  /// Removing the entry *before* resuming is what makes a simultaneous timeout and delivery safe: only the one that
  /// finds the entry may resume it.
  private func resumeWaiter(_ id: UUID) {
    deliveryWaiters.removeValue(forKey: id)?.resume()
  }

  private func resumeAllWaiters() {
    for id in Array(deliveryWaiters.keys) {
      resumeWaiter(id)
    }
  }

  private func receive(_ routes: [Route]) {
    currentRoutes = routes
    hasLoadedRoutes = true
    deliveryCount &+= 1
    resumeAllWaiters()
  }

  private func observationDidEnd() {
    isObserving = false
    resumeAllWaiters()
  }

  private func isObservationCaughtUp() async -> Bool {
    guard let fresh = try? await databaseManager.reader.read({ db in try RouteRecord.fetchDomainRoutes(db) }) else {
      return false
    }
    return fresh == currentRoutes
  }

  /// Re-reads the database and adopts the result, unless the observation delivered in the meantime (it is then at
  /// least as fresh, and adopting an older read would regress the state).
  private func reloadFromDatabase() async {
    let deliveriesBefore = deliveryCount
    do {
      let fresh = try await databaseManager.reader.read { db in try RouteRecord.fetchDomainRoutes(db) }
      guard deliveryCount == deliveriesBefore else { return }
      currentRoutes = fresh
      hasLoadedRoutes = true
    } catch {
      Logger.database.error("Failed to reload routes: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func trimmedNonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}

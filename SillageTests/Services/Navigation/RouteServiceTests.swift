//
//  RouteServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import GRDB
import Testing
@testable import Sillage

@MainActor
@Suite("Route Service & Persistence Tests")
struct RouteServiceTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)
  private static let oleron = CLLocationCoordinate2D(latitude: 45.9325, longitude: -1.3090)

  private func makeSUT() async throws -> (service: RouteService, waypoints: WaypointService, db: DatabaseManager) {
    let db = try DatabaseManager.inMemory()
    let service = RouteService(databaseManager: db)
    await service.start()
    return (service, WaypointService(databaseManager: db), db)
  }

  /// Point IDs are global primary keys, so each route needs its own fresh set.
  private func threePoints() -> [RoutePoint] {
    [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(coordinate: Self.ileDeRe),
      RoutePoint(coordinate: Self.oleron)
    ]
  }

  // MARK: - Create

  @Test("Creating a route persists it with its points in order and survives a re-read")
  func createPersistsOrderedPoints() async throws {
    let (service, _, db) = try await makeSUT()

    let points = [
      RoutePoint(id: "p1", coordinate: Self.laRochelle),
      RoutePoint(id: "p2", coordinate: Self.ileDeRe),
      RoutePoint(id: "p3", coordinate: Self.oleron)
    ]
    let route = try await service.createRoute(name: "  Tour de l'île  ", points: points)
    #expect(route.name == "Tour de l'île")
    #expect(service.currentRoutes.map(\.id) == [route.id])

    let fetched = try await db.reader.read { db in
      try RouteRecord.fetchDomainRoute(db, id: route.id)
    }
    let stored = try #require(fetched)
    #expect(stored.points.map(\.id) == ["p1", "p2", "p3"])
    #expect(stored.points[1].coordinate == Self.ileDeRe)
    #expect(stored.isVisible)
  }

  @Test("A route with fewer than 2 points is rejected and nothing is stored")
  func createRejectsTooFewPoints() async throws {
    let (service, _, db) = try await makeSUT()
    let singlePoint = [RoutePoint(coordinate: Self.laRochelle)]

    await #expect(throws: RouteError.tooFewPoints) {
      try await service.createRoute(points: singlePoint)
    }

    let count = try await db.reader.read { try RouteRecord.fetchCount($0) }
    #expect(count == 0)
    #expect(service.currentRoutes.isEmpty)
  }

  @Test("Default names increment and never reuse an existing number")
  func defaultNamesIncrement() async throws {
    let (service, _, _) = try await makeSUT()
    let first = try await service.createRoute(points: threePoints())
    let second = try await service.createRoute(points: threePoints())
    #expect(first.name.hasSuffix("1"))
    #expect(second.name.hasSuffix("2"))

    try await service.deleteRoute(id: first.id)
    let third = try await service.createRoute(points: threePoints())
    #expect(third.name.hasSuffix("3"))
  }

  // MARK: - Update & delete

  @Test("Rename trims the name and ignores a blank one")
  func renameTrimsAndRejectsBlank() async throws {
    let (service, _, _) = try await makeSUT()
    let route = try await service.createRoute(name: "Original", points: threePoints())

    try await service.renameRoute(id: route.id, to: "  Renamed  ")
    #expect(service.route(id: route.id)?.name == "Renamed")

    try await service.renameRoute(id: route.id, to: "   ")
    #expect(service.route(id: route.id)?.name == "Renamed")
  }

  @Test("Visibility toggle is persisted")
  func visibilityIsPersisted() async throws {
    let (service, _, db) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())

    try await service.setRouteVisibility(id: route.id, isVisible: false)

    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    #expect(stored?.isVisible == false)
    #expect(service.route(id: route.id)?.isVisible == false)
  }

  @Test("Deleting a route removes its points; deleting an unknown route throws notFound")
  func deleteCascadesToPoints() async throws {
    let (service, _, db) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())

    try await service.deleteRoute(id: route.id)

    let pointCount = try await db.reader.read { try RoutePointRecord.fetchCount($0) }
    #expect(pointCount == 0)
    #expect(service.currentRoutes.isEmpty)

    await #expect(throws: RouteError.notFound) {
      try await service.deleteRoute(id: route.id)
    }
  }

  @Test("Renaming an older route moves it to the top immediately, like the SQL ordering")
  func renameReordersImmediately() async throws {
    let db = try DatabaseManager.inMemory()
    let clock = TestClock()
    let service = RouteService(databaseManager: db, dateProvider: { clock.now() })
    await service.start()

    clock.advance()
    let older = try await service.createRoute(name: "Older", points: threePoints())
    clock.advance()
    let newer = try await service.createRoute(name: "Newer", points: threePoints())
    #expect(service.currentRoutes.map(\.id) == [newer.id, older.id])

    clock.advance()
    try await service.renameRoute(id: older.id, to: "Older (renamed)")

    #expect(service.currentRoutes.map(\.id) == [older.id, newer.id])
  }

  // MARK: - Point editing

  @Test("Replacing the points persists the new order and updates the live state immediately")
  func replacePointsReorders() async throws {
    let (service, _, db) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())
    let reordered = RoutePointEditing.reversed(route.points)

    try await service.replacePoints(routeID: route.id, with: reordered)

    #expect(service.route(id: route.id)?.points.map(\.id) == reordered.map(\.id))
    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    #expect(stored?.points.map(\.id) == reordered.map(\.id))
    #expect(stored?.points.count == 3)
  }

  @Test("An invalid edit is rejected as a whole and leaves the route untouched")
  func replacePointsRejectsInvalidEdits() async throws {
    let (service, _, db) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())
    let singlePoint = [route.points[0]]
    let duplicated = [route.points[0], route.points[0], route.points[2]]

    await #expect(throws: RouteError.tooFewPoints) {
      try await service.replacePoints(routeID: route.id, with: singlePoint)
    }
    await #expect(throws: RouteError.consecutiveDuplicatePoints) {
      try await service.replacePoints(routeID: route.id, with: duplicated)
    }

    #expect(service.route(id: route.id)?.points == route.points)
    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    #expect(stored?.points == route.points)
  }

  @Test("Replacing the points of an unknown route throws notFound")
  func replacePointsUnknownRoute() async throws {
    let (service, _, _) = try await makeSUT()
    let points = threePoints()
    await #expect(throws: RouteError.notFound) {
      try await service.replacePoints(routeID: "missing", with: points)
    }
  }

  @Test("An edit keeps waypoint links and bumps the route to the top of the list")
  func replacePointsKeepsLinksAndReorders() async throws {
    let db = try DatabaseManager.inMemory()
    let clock = TestClock()
    let service = RouteService(databaseManager: db, dateProvider: { clock.now() })
    let waypoints = WaypointService(databaseManager: db)
    await service.start()

    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    clock.advance()
    let older = try await service.createRoute(points: [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint),
      RoutePoint(coordinate: Self.oleron)
    ])
    clock.advance()
    let newer = try await service.createRoute(points: threePoints())
    #expect(service.currentRoutes.map(\.id) == [newer.id, older.id])

    clock.advance()
    try await service.replacePoints(routeID: older.id, with: RoutePointEditing.reversed(older.points))

    #expect(service.currentRoutes.map(\.id) == [older.id, newer.id])
    #expect(service.route(id: older.id)?.points[1].waypointID == "wpt-1")
  }

  @Test("Inserting adds a free point at the index, based on the route as it is now")
  func insertPointUsesCurrentRoute() async throws {
    let (service, _, _) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())
    let inserted = CLLocationCoordinate2D(latitude: 46.05, longitude: -1.02)

    // Another edit lands between "start aiming" and "confirm": the insertion must apply on top of it.
    try await service.replacePoints(routeID: route.id, with: RoutePointEditing.reversed(route.points))
    try await service.insertPoint(at: inserted, index: 1, inRoute: route.id)

    let points = try #require(service.route(id: route.id)?.points)
    #expect(points.count == 4)
    #expect(points[1].coordinate == inserted)
    #expect(points[1].waypointID == nil)
    #expect(points[0].id == route.points[2].id)
  }

  @Test("Inserting a prepared point keeps its waypoint link and name")
  func insertLinkedPoint() async throws {
    let (service, waypoints, _) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: CLLocationCoordinate2D(latitude: 46.05, longitude: -1.02))
    // The link is a foreign key: the waypoint must exist.
    try await waypoints.saveWaypoint(waypoint)

    try await service.insertPoint(RoutePoint(linkedTo: waypoint), index: 1, inRoute: route.id)

    let points = try #require(service.route(id: route.id)?.points)
    #expect(points.count == 4)
    #expect(points[1].waypointID == "wpt-1")
    #expect(points[1].name == "Phare")
    #expect(points[1].coordinate == waypoint.coordinate)
  }

  @Test("Inserting at an invalid index (invalidPointIndex) or position (invalidCoordinate), or into an unknown route, is rejected")
  func insertPointRejectsInvalidInput() async throws {
    let (service, _, _) = try await makeSUT()
    let route = try await service.createRoute(points: threePoints())
    let valid = CLLocationCoordinate2D(latitude: 46.05, longitude: -1.02)
    let invalid = CLLocationCoordinate2D(latitude: 500, longitude: 0)

    await #expect(throws: RouteError.invalidPointIndex) {
      try await service.insertPoint(at: valid, index: 9, inRoute: route.id)
    }
    await #expect(throws: RouteError.invalidPointIndex) {
      try await service.insertPoint(at: valid, index: -1, inRoute: route.id)
    }
    await #expect(throws: RouteError.invalidCoordinate) {
      try await service.insertPoint(at: invalid, index: 1, inRoute: route.id)
    }
    await #expect(throws: RouteError.notFound) {
      try await service.insertPoint(at: valid, index: 1, inRoute: "missing")
    }
    #expect(service.route(id: route.id)?.points.count == 3)
  }

  // MARK: - Concurrent edits

  @Test("Overlapping edits converge to the database state and never leave stale data in memory")
  func overlappingEditsConvergeToDatabaseState() async throws {
    // GRDB may coalesce two quick transactions into one observation delivery: an edit whose own state is never
    // delivered must neither hang nor re-apply its stale snapshot over the newer one. Repeated to catch the race.
    for iteration in 0..<10 {
      let (service, _, db) = try await makeSUT()
      let route = try await service.createRoute(points: threePoints())
      let forward = route.points
      let backward = RoutePointEditing.reversed(route.points)
      let rotated = [route.points[1], route.points[2], route.points[0]]

      async let first: Void = service.replacePoints(routeID: route.id, with: backward)
      async let second: Void = service.replacePoints(routeID: route.id, with: rotated)
      async let third: Void = service.replacePoints(routeID: route.id, with: forward)
      try await first
      try await second
      try await third

      // Whatever order the three writes landed in, memory must equal the database (the single source of truth).
      let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
      try await waitUntil { service.route(id: route.id)?.points == stored?.points }
      #expect(service.route(id: route.id)?.points == stored?.points, "iteration \(iteration)")
      #expect(service.currentRoutes.count == 1)
    }
  }

  @Test("A service that was never started still reflects its own writes by reading the database")
  func unstartedServiceReloadsFromDatabase() async throws {
    let db = try DatabaseManager.inMemory()
    let service = RouteService(databaseManager: db)

    let route = try await service.createRoute(name: "Solo", points: threePoints())
    #expect(service.currentRoutes.map(\.id) == [route.id])

    try await service.renameRoute(id: route.id, to: "Renamed")
    #expect(service.route(id: route.id)?.name == "Renamed")

    try await service.deleteRoute(id: route.id)
    #expect(service.currentRoutes.isEmpty)
  }

  @Test("A write after stop() does not wait for the observation: it reads the state back from the database")
  func writeAfterStopReadsDatabase() async throws {
    let (service, _, _) = try await makeSUT()
    service.stop()
    let route = try await service.createRoute(points: threePoints())
    #expect(service.route(id: route.id) != nil)
  }

  // The synchronization timeout runs on a swift-clocks TestClock that is never advanced: if the caller were only released by the
  // timeout, the write would never return (time limit). Measuring wall time instead failed under full-suite load.
  @Test(
    "Stopping the service while a write is in flight releases the caller without waiting for the timeout",
    .timeLimit(.minutes(1))
  )
  func stopDuringWriteReleasesCaller() async throws {
    let db = try DatabaseManager.inMemory()
    let clock = Clocks.TestClock<Duration>()
    let service = RouteService(databaseManager: db, clock: clock)
    await service.start()
    let points = threePoints()

    let write = Task { try await service.createRoute(points: points) }
    // Depending on scheduling, stop() lands before or while the write waits for its delivery; either way the caller
    // must be released by the end of the observation, not by the timeout.
    await Task.yield()
    service.stop()
    let route = try await write.value

    #expect(service.route(id: route.id) != nil)
  }

  @Test(
    "Stopping the service releases a waiter actively suspended in synchronize without advancing the timeout clock",
    .timeLimit(.minutes(1))
  )
  func stopReleasesSuspendedSynchronizeWaiter() async throws {
    let db = try DatabaseManager.inMemory()
    let clock = Clocks.TestClock<Duration>()
    let service = RouteService(databaseManager: db, clock: clock)
    await service.start()

    let sync = Task {
      await service.synchronize(timeout: .seconds(2)) { false }
    }
    try await waitUntil { service.pendingDeliveryWaiterCount == 1 }
    try await clock.waitForSuspension()

    service.stop()
    await sync.value

    #expect(service.pendingDeliveryWaiterCount == 0)
    try await clock.waitForNoSuspension()
  }

  @Test(
    "Synchronize stays suspended until the injected clock reaches the timeout, then wakes and cleans up",
    .timeLimit(.minutes(1))
  )
  func synchronizeExpiresOnInjectedClockTimeout() async throws {
    let db = try DatabaseManager.inMemory()
    let clock = Clocks.TestClock<Duration>()
    let service = RouteService(databaseManager: db, clock: clock)
    await service.start()
    defer { service.stop() }

    let sync = Task {
      await service.synchronize(timeout: .seconds(2)) { false }
    }
    try await waitUntil { service.pendingDeliveryWaiterCount == 1 }
    try await clock.waitForSuspension()

    // Advancing strictly less than the timeout must leave the waiter suspended.
    await clock.advance(by: .milliseconds(1_900))
    await Task.yield()
    #expect(service.pendingDeliveryWaiterCount == 1)

    // Reaching the timeout wakes the waiter and cancels the timeout task.
    await clock.advance(by: .milliseconds(100))
    await sync.value

    #expect(service.pendingDeliveryWaiterCount == 0)
    try await clock.waitForNoSuspension()
  }

  // MARK: - Duplicate & usage

  @Test("Duplicating creates an independent copy: new ids, same positions and links, own name")
  func duplicateRouteCopiesWithFreshIdentifiers() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)
    let original = try await service.createRoute(name: "Tour", points: [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint),
      RoutePoint(coordinate: Self.oleron)
    ])

    let copy = try await service.duplicateRoute(id: original.id)

    #expect(copy.id != original.id)
    #expect(copy.name.contains("Tour"))
    #expect(Set(copy.points.map(\.id)).isDisjoint(with: Set(original.points.map(\.id))))
    #expect(copy.points.map(\.coordinate) == original.points.map(\.coordinate))
    #expect(copy.points.map(\.waypointID) == original.points.map(\.waypointID))
    #expect(service.currentRoutes.count == 2)

    // Editing the copy never touches the original.
    try await service.replacePoints(routeID: copy.id, with: RoutePointEditing.reversed(copy.points))
    let storedOriginal = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: original.id) }
    #expect(storedOriginal?.points == original.points)
  }

  @Test("Duplicating an unknown route throws notFound")
  func duplicateUnknownRoute() async throws {
    let (service, _, _) = try await makeSUT()
    await #expect(throws: RouteError.notFound) {
      try await service.duplicateRoute(id: "missing")
    }
  }

  @Test("routes(using:) lists only the routes with a point linked to the waypoint")
  func routesUsingWaypoint() async throws {
    let (service, waypoints, _) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let using = try await service.createRoute(name: "Uses", points: [
      RoutePoint(coordinate: Self.laRochelle), RoutePoint(linkedTo: waypoint)
    ])
    try await service.createRoute(name: "Free", points: threePoints())

    #expect(service.routes(using: "wpt-1").map(\.id) == [using.id])
    #expect(service.routes(using: "other").isEmpty)
    #expect(service.usageDescription(forWaypointID: "wpt-1")?.contains("Uses") == true)
    #expect(service.usageDescription(forWaypointID: "other") == nil)
  }

  @Test("Saving a moved waypoint with detachingRoutePoints keeps routes unchanged and drops the link")
  func movingWaypointCanDetachRoutePoints() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Bouée Nord", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)
    let route = try await service.createRoute(points: [
      RoutePoint(coordinate: Self.laRochelle), RoutePoint(linkedTo: waypoint)
    ])

    let moved = Waypoint(id: "wpt-1", name: "Bouée Nord", coordinate: Self.oleron)
    try await waypoints.saveWaypoint(moved, detachingRoutePoints: true)

    let storedWaypoint = try await waypoints.fetchWaypoint(id: "wpt-1")
    #expect(storedWaypoint?.coordinate == Self.oleron)

    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    let point = try #require(stored?.points.last)
    #expect(point.coordinate == Self.ileDeRe)
    #expect(point.name == "Bouée Nord")
    #expect(point.waypointID == nil)
    try await waitUntil { service.route(id: route.id)?.points.last?.waypointID == nil }
  }

  // MARK: - Waypoint link semantics

  @Test("Deleting a linked waypoint detaches the point but keeps its position and name (route never breaks)")
  func deletingWaypointDetachesPoint() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Bouée Nord", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let route = try await service.createRoute(points: [
      RoutePoint(id: "p1", coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint, id: "p2")
    ])

    try await waypoints.deleteWaypoint(id: "wpt-1")

    // The live state (GRDB observation) must reflect the detachment too, not only SQLite.
    try await waitUntil { service.route(id: route.id)?.points.last?.waypointID == nil }
    #expect(service.route(id: route.id)?.points.last?.name == "Bouée Nord")
    #expect(service.route(id: route.id)?.points.last?.coordinate == Self.ileDeRe)

    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    let detached = try #require(stored?.points.last)
    #expect(stored?.points.count == 2)
    #expect(detached.waypointID == nil)
    #expect(detached.name == "Bouée Nord")
    #expect(detached.coordinate == Self.ileDeRe)
  }

  @Test("Saving a moved/renamed waypoint updates the route points linked to it, and only those")
  func movingWaypointUpdatesLinkedPoints() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Bouée Nord", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let route = try await service.createRoute(points: [
      RoutePoint(id: "free", coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint, id: "linked")
    ])

    let moved = Waypoint(id: "wpt-1", name: "Bouée Nord (déplacée)", coordinate: Self.oleron)
    try await waypoints.saveWaypoint(moved)

    // The live state (GRDB observation) must follow the moved waypoint too, not only SQLite.
    try await waitUntil { service.route(id: route.id)?.points.last?.coordinate == Self.oleron }
    #expect(service.route(id: route.id)?.points.last?.name == "Bouée Nord (déplacée)")
    #expect(service.route(id: route.id)?.points.first?.coordinate == Self.laRochelle)

    let stored = try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) }
    let points = try #require(stored?.points)
    #expect(points[0].coordinate == Self.laRochelle)
    #expect(points[0].name == nil)
    #expect(points[1].coordinate == Self.oleron)
    #expect(points[1].name == "Bouée Nord (déplacée)")
    #expect(points[1].waypointID == "wpt-1")
  }

  @Test("Moving a linked waypoint onto an adjacent point of an inactive route rolls back cleanly unless detached")
  func movingLinkedWaypointRejectsCollidingRouteLegUnlessDetached() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-collide", name: "Bouée", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let route = try await service.createRoute(points: [
      RoutePoint(id: "p-start", coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint, id: "p-linked")
    ])

    // Moving the waypoint within < 1 m of `p-start` while propagating to the route must fail and roll back both.
    let colliding = Waypoint(id: waypoint.id, name: "Bouée Collide", coordinate: Self.laRochelle)
    await #expect(throws: RouteError.consecutiveDuplicatePoints) {
      try await waypoints.saveWaypoint(colliding, detachingRoutePoints: false)
    }

    let persistedWaypoint = try #require(try await waypoints.fetchWaypoint(id: waypoint.id))
    #expect(persistedWaypoint.coordinate == Self.ileDeRe)
    #expect(persistedWaypoint.name == "Bouée")

    let persistedRoute = try #require(try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) })
    #expect(persistedRoute.points[1].coordinate == Self.ileDeRe)
    #expect(persistedRoute.points[1].waypointID == waypoint.id)

    // Detaching route points allows moving the waypoint freely while keeping the route valid at its previous position.
    try await waypoints.saveWaypoint(colliding, detachingRoutePoints: true)
    let movedWaypoint = try #require(try await waypoints.fetchWaypoint(id: waypoint.id))
    #expect(movedWaypoint.coordinate == Self.laRochelle)
    let detachedRoute = try #require(try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) })
    #expect(detachedRoute.points[1].coordinate == Self.ileDeRe)
    #expect(detachedRoute.points[1].waypointID == nil)
  }

  @Test("Sub-meter coordinate edit on an inactive route propagates or detaches explicitly without a 1 m deadband")
  func subMeterMoveOnInactiveRoutePropagatesOrDetachesExplicitly() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-submeter", name: "Bouée Fine", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let route = try await service.createRoute(points: [
      RoutePoint(id: "p-start", coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint, id: "p-linked")
    ])

    // 1. Sub-meter shift (~0.22 m) with `detachingRoutePoints: false` propagates to the inactive route.
    let subMeterCoord1 = CLLocationCoordinate2D(
      latitude: Self.ileDeRe.latitude + 0.000002,
      longitude: Self.ileDeRe.longitude
    )
    let moved1 = Waypoint(id: waypoint.id, name: waypoint.name, coordinate: subMeterCoord1)
    try await waypoints.saveWaypoint(moved1, detachingRoutePoints: false)

    try await waitUntil { service.route(id: route.id)?.points.last?.coordinate == subMeterCoord1 }
    #expect(service.route(id: route.id)?.points.last?.waypointID == waypoint.id)

    // 2. Another sub-meter shift (~0.22 m) with `detachingRoutePoints: true` keeps the route at `subMeterCoord1` and detaches.
    let subMeterCoord2 = CLLocationCoordinate2D(
      latitude: subMeterCoord1.latitude + 0.000002,
      longitude: subMeterCoord1.longitude
    )
    let moved2 = Waypoint(id: waypoint.id, name: waypoint.name, coordinate: subMeterCoord2)
    try await waypoints.saveWaypoint(moved2, detachingRoutePoints: true)

    let persistedWaypoint = try #require(try await waypoints.fetchWaypoint(id: waypoint.id))
    #expect(persistedWaypoint.coordinate == subMeterCoord2)
    let storedRoute = try #require(try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) })
    #expect(storedRoute.points[1].coordinate == subMeterCoord1)
    #expect(storedRoute.points[1].waypointID == nil)
  }

  @Test("detachingRoutePoints is ignored when coordinates did not change so linked routes are never silently detached")
  func detachingRoutePointsIgnoredWithoutCoordinateChange() async throws {
    let (service, waypoints, db) = try await makeSUT()
    let waypoint = Waypoint(id: "wpt-nodetach", name: "Bouée Est", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(waypoint)

    let route = try await service.createRoute(points: [
      RoutePoint(id: "p-start", coordinate: Self.laRochelle),
      RoutePoint(linkedTo: waypoint, id: "p-linked")
    ])

    let renamedSameCoord = Waypoint(id: waypoint.id, name: "Bouée Est Renommée", coordinate: Self.ileDeRe)
    try await waypoints.saveWaypoint(renamedSameCoord, detachingRoutePoints: true)

    let storedRoute = try #require(try await db.reader.read { try RouteRecord.fetchDomainRoute($0, id: route.id) })
    #expect(storedRoute.points[1].waypointID == waypoint.id)
    #expect(storedRoute.points[1].coordinate == Self.ileDeRe)
    #expect(storedRoute.points[1].name == "Bouée Est Renommée")
    try await waitUntil { service.route(id: route.id)?.points.last?.name == "Bouée Est Renommée" }
  }

  // MARK: - Schema constraints

  @Test("route_point rejects out-of-range coordinates and duplicate sort orders")
  func schemaConstraints() async throws {
    let (service, _, db) = try await makeSUT()
    let route = try await service.createRoute(points: [
      RoutePoint(id: "p1", coordinate: Self.laRochelle),
      RoutePoint(id: "p2", coordinate: Self.ileDeRe)
    ])
    let routeID = route.id
    let duplicate = RoutePoint(id: "dup", coordinate: Self.oleron)

    await #expect(throws: GRDB.DatabaseError.self) {
      try await db.write { db in
        try db.execute(sql: "UPDATE route_point SET latitude_deg = 123.0 WHERE id = 'p1'")
      }
    }
    await #expect(throws: GRDB.DatabaseError.self) {
      try await db.write { db in
        try RoutePointRecord(domainModel: duplicate, routeID: routeID, sortOrder: 0).insert(db)
      }
    }
  }

  // MARK: - Helpers

  private func waitUntil(timeout: Duration = TestWait.safetyTimeout, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for the live route state to update")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  /// Deterministic, thread-safe test clock (the service's date provider is `@Sendable`).
  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 1_700_000_000

    func now() -> Date {
      lock.lock(); defer { lock.unlock() }
      return Date(timeIntervalSince1970: seconds)
    }

    func advance() {
      lock.lock(); defer { lock.unlock() }
      seconds += 10
    }
  }
}

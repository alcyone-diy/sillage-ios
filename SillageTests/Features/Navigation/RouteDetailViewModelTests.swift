//
//  RouteDetailViewModelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Route Detail ViewModel Tests")
struct RouteDetailViewModelTests {

  private static let a = CLLocationCoordinate2D(latitude: 46.00, longitude: -1.00)
  private static let b = CLLocationCoordinate2D(latitude: 46.10, longitude: -1.00)
  private static let c = CLLocationCoordinate2D(latitude: 46.20, longitude: -1.00)

  private func makeSUT(pointCount: Int = 3) async throws -> (sut: RouteDetailViewModel, service: RouteService, route: Route) {
    let service = RouteService(databaseManager: try DatabaseManager.inMemory())
    await service.start()
    let coordinates = [Self.a, Self.b, Self.c].prefix(pointCount)
    let route = try await service.createRoute(
      name: "Test",
      points: coordinates.enumerated().map { RoutePoint(id: "p\($0.offset + 1)", coordinate: $0.element) }
    )
    return (RouteDetailViewModel(routeID: route.id, routeService: service), service, route)
  }

  private func waitUntil(timeout: Duration = TestWait.safetyTimeout, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for the route to update")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test("Moving points reorders the route")
  func movePoints() async throws {
    let (sut, service, route) = try await makeSUT()
    sut.movePoints(fromOffsets: IndexSet(integer: 0), toOffset: 3)
    try await waitUntil { service.route(id: route.id)?.points.first?.id == "p2" }
    #expect(service.route(id: route.id)?.points.map(\.id) == ["p2", "p3", "p1"])
  }

  @Test("Reversing flips the point order")
  func reverse() async throws {
    let (sut, service, route) = try await makeSUT()
    sut.reverse()
    try await waitUntil { service.route(id: route.id)?.points.first?.id == "p3" }
    #expect(service.route(id: route.id)?.points.map(\.id) == ["p3", "p2", "p1"])
  }

  @Test("Removing is allowed above 2 points and rejected (with an error) at 2")
  func removePointsRespectsMinimum() async throws {
    let (sut, service, route) = try await makeSUT()
    #expect(sut.canRemovePoints)

    sut.removePoints(atOffsets: IndexSet(integer: 1))
    try await waitUntil { service.route(id: route.id)?.points.count == 2 }
    #expect(!sut.canRemovePoints)

    sut.removePoints(atOffsets: IndexSet(integer: 0))
    try await waitUntil { sut.activeError != nil }
    #expect((sut.activeError as? RouteError) == .tooFewPoints)
    #expect(service.route(id: route.id)?.points.count == 2)
  }

  @Test("An edit creating two identical consecutive points is rejected and reported")
  func duplicateConsecutiveEditIsRejected() async throws {
    let service = RouteService(databaseManager: try DatabaseManager.inMemory())
    await service.start()
    let route = try await service.createRoute(points: [
      RoutePoint(id: "a1", coordinate: Self.a),
      RoutePoint(id: "b", coordinate: Self.b),
      RoutePoint(id: "a2", coordinate: Self.a)
    ])
    let sut = RouteDetailViewModel(routeID: route.id, routeService: service)

    // Removing B would leave A, A.
    sut.removePoints(atOffsets: IndexSet(integer: 1))
    try await waitUntil { sut.activeError != nil }

    #expect((sut.activeError as? RouteError) == .consecutiveDuplicatePoints)
    #expect(service.route(id: route.id)?.points.count == 3)
  }

  @Test("The insertion starts at the middle of the split leg, or at the last point when appending")
  func insertionStartCoordinate() async throws {
    let (sut, _, _) = try await makeSUT()

    let middle = try #require(sut.insertionStartCoordinate(at: 1))
    #expect(abs(middle.latitude - 46.05) < 0.001)
    #expect(abs(middle.longitude - -1.0) < 0.001)

    #expect(sut.insertionStartCoordinate(at: 3) == Self.c)
    #expect(sut.insertionStartCoordinate(at: 7) == nil)
  }

  @Test("Duplicating returns an independent copy")
  func duplicate() async throws {
    let (sut, service, route) = try await makeSUT()
    let copy = try #require(await sut.duplicate())
    #expect(copy.id != route.id)
    #expect(service.currentRoutes.count == 2)
  }

  @Test("A second duplication started while one is running is ignored")
  func concurrentDuplicationIsIgnored() async throws {
    let (sut, service, _) = try await makeSUT()

    async let first = sut.duplicate()
    async let second = sut.duplicate()
    let results = await [first, second]

    #expect(results.compactMap { $0 }.count == 1)
    #expect(service.currentRoutes.count == 2)
  }

  // A double tap usually lands after the save but during the pop animation: the guard must still be closed then.
  @Test("A duplication after a successful one is ignored")
  func duplicationAfterSuccessIsIgnored() async throws {
    let (sut, service, _) = try await makeSUT()
    #expect(!sut.isDuplicating)
    #expect(await sut.duplicate() != nil)
    #expect(sut.isDuplicating)

    #expect(await sut.duplicate() == nil)
    #expect(service.currentRoutes.count == 2)
  }

  @Test("A failed duplication reports the error and releases the guard")
  func failedDuplicationReleasesTheGuard() async throws {
    let (sut, service, route) = try await makeSUT()
    try await service.deleteRoute(id: route.id)

    #expect(await sut.duplicate() == nil)

    #expect((sut.activeError as? RouteError) == .notFound)
    #expect(!sut.isDuplicating)
  }

  @Test("An error published by the service is shown by the screen and cleared on dismissal")
  func publishedEditErrorIsDisplayedAndDismissed() async throws {
    let (sut, service, _) = try await makeSUT()
    #expect(sut.displayedError == nil)

    service.publishEditError(RouteError.consecutiveDuplicatePoints)
    #expect((sut.displayedError as? RouteError) == .consecutiveDuplicatePoints)

    sut.dismissError()
    #expect(sut.displayedError == nil)
    #expect(service.pendingEditError == nil)
  }

  @Test("A screen created after the failure (iPhone sheet recreated) still shows the published error")
  func errorSurvivesScreenRecreation() async throws {
    let (_, service, route) = try await makeSUT()
    service.publishEditError(RouteError.consecutiveDuplicatePoints)

    let recreated = RouteDetailViewModel(routeID: route.id, routeService: service)
    #expect((recreated.displayedError as? RouteError) == .consecutiveDuplicatePoints)
  }

  @Test("Locked route reports shown on chart and ignores visibility toggles without overwriting the saved preference")
  func lockedRouteVisibilityIsForcedOnWithoutMutatingPreference() async throws {
    let (sut, service, route) = try await makeSUT()
    try await service.setRouteVisibility(id: route.id, isVisible: false)
    #expect(!sut.isShownOnChart)
    #expect(!sut.isVisibilityLocked)

    service.setLockedRoute(id: route.id)
    #expect(sut.isShownOnChart)
    #expect(sut.isVisibilityLocked)

    // Calling setVisibility while locked must not alter the persisted flag.
    sut.setVisibility(true)
    sut.setVisibility(false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(service.route(id: route.id)?.isVisible == false)

    service.setLockedRoute(id: nil)
    #expect(!sut.isVisibilityLocked)
    #expect(!sut.isShownOnChart)
  }
}

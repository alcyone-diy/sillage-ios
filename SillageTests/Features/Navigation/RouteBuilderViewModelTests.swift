//
//  RouteBuilderViewModelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Route Builder ViewModel Tests")
struct RouteBuilderViewModelTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)
  private static let oleron = CLLocationCoordinate2D(latitude: 45.9325, longitude: -1.3090)

  private final class Probe {
    var cancelCount = 0
    var savedRoutes: [Route] = []
  }

  private func makeStartedSUT() async throws -> (sut: RouteBuilderViewModel, service: RouteService, probe: Probe) {
    let service = RouteService(databaseManager: try DatabaseManager.inMemory())
    await service.start()
    let sut = RouteBuilderViewModel()
    let probe = Probe()
    sut.start(
      routeService: service,
      onCancel: { probe.cancelCount += 1 },
      onSaved: { probe.savedRoutes.append($0) }
    )
    return (sut, service, probe)
  }

  // MARK: - Adding points

  @Test("Adding points builds an ordered draft and enables Finish only from 2 points")
  func addingPointsEnablesFinishAtTwo() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    #expect(sut.isActive)
    #expect(!sut.canFinish)

    sut.addPoint(at: Self.laRochelle)
    #expect(sut.points.count == 1)
    #expect(!sut.canFinish)
    #expect(sut.draftDistance == nil)

    sut.addPoint(at: Self.ileDeRe)
    #expect(sut.points.count == 2)
    #expect(sut.canFinish)
    #expect(sut.draftDistance != nil)
  }

  @Test("A point at the same position as the previous one is rejected")
  func duplicateOfLastPointIsRejected() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    sut.addPoint(at: Self.laRochelle)

    let outcome = sut.addPoint(at: Self.laRochelle)
    #expect(outcome == .duplicateOfLastPoint)
    #expect(sut.points.count == 1)
  }

  @Test("An invalid coordinate is rejected")
  func invalidCoordinateIsRejected() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    let outcome = sut.addPoint(at: CLLocationCoordinate2D(latitude: 500.0, longitude: 0.0))
    #expect(outcome == .invalidCoordinate)
    #expect(sut.points.isEmpty)
  }

  @Test("Undo removes the last point and is disabled when empty")
  func undoRemovesLastPoint() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    #expect(!sut.canUndo)

    sut.addPoint(at: Self.laRochelle)
    sut.addPoint(at: Self.ileDeRe)
    sut.undoLastPoint()

    #expect(sut.points.count == 1)
    #expect(sut.points.first?.coordinate == Self.laRochelle)
  }

  // MARK: - Linking to the attached waypoint

  @Test("A point added while the crosshair is attached is linked to the waypoint and positioned exactly on it")
  func linksToAttachedWaypoint() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: Self.ileDeRe)
    // ~11 m north of the waypoint: the crosshair rest position differs slightly from the waypoint.
    let crosshair = CLLocationCoordinate2D(latitude: Self.ileDeRe.latitude + 0.0001, longitude: Self.ileDeRe.longitude)

    let outcome = sut.addPoint(at: crosshair, linkedTo: waypoint)

    guard case .added(let point) = outcome else {
      Issue.record("Expected the point to be added")
      return
    }
    #expect(point.waypointID == "wpt-1")
    #expect(point.name == "Phare")
    #expect(point.coordinate == Self.ileDeRe)
  }

  @Test("Without an attached waypoint the point is free and keeps the crosshair position")
  func freePointWithoutAttachment() async throws {
    let (sut, _, _) = try await makeStartedSUT()

    let outcome = sut.addPoint(at: Self.laRochelle, linkedTo: nil)

    guard case .added(let point) = outcome else {
      Issue.record("Expected the point to be added")
      return
    }
    #expect(point.waypointID == nil)
    #expect(point.coordinate == Self.laRochelle)
  }

  @Test("Linking twice to the same waypoint in a row is rejected as a duplicate")
  func sameWaypointTwiceIsDuplicate() async throws {
    let (sut, _, _) = try await makeStartedSUT()
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: Self.ileDeRe)

    sut.addPoint(at: Self.ileDeRe, linkedTo: waypoint)
    let outcome = sut.addPoint(at: Self.ileDeRe, linkedTo: waypoint)

    #expect(outcome == .duplicateOfLastPoint)
    #expect(sut.points.count == 1)
  }

  @Test("Adding a point without an active session reports sessionNotReady, not an invalid coordinate")
  func addWithoutSessionIsNotReady() {
    let sut = RouteBuilderViewModel()
    let outcome = sut.addPoint(at: Self.laRochelle)
    #expect(outcome == .sessionNotReady)
    #expect(sut.points.isEmpty)
  }

  // MARK: - Session lifecycle

  @Test("Finish saves the route, ends the session and reports the saved route")
  func finishSavesAndEndsSession() async throws {
    let (sut, service, probe) = try await makeStartedSUT()
    sut.addPoint(at: Self.laRochelle)
    sut.addPoint(at: Self.ileDeRe)

    sut.finish()
    try await waitUntil { !probe.savedRoutes.isEmpty }

    #expect(probe.savedRoutes.count == 1)
    #expect(probe.savedRoutes.first?.points.count == 2)
    #expect(service.currentRoutes.count == 1)
    #expect(!sut.isActive)
    #expect(sut.points.isEmpty)
  }

  @Test("Finish is a no-op below 2 points")
  func finishRequiresTwoPoints() async throws {
    let (sut, service, probe) = try await makeStartedSUT()
    sut.addPoint(at: Self.laRochelle)

    sut.finish()
    try await Task.sleep(for: .milliseconds(100))

    #expect(probe.savedRoutes.isEmpty)
    #expect(service.currentRoutes.isEmpty)
    #expect(sut.isActive)
  }

  @Test("Cancel discards the draft, ends the session and notifies once")
  func cancelDiscardsDraft() async throws {
    let (sut, service, probe) = try await makeStartedSUT()
    sut.addPoint(at: Self.laRochelle)

    sut.cancel()

    #expect(!sut.isActive)
    #expect(sut.points.isEmpty)
    #expect(probe.cancelCount == 1)
    #expect(service.currentRoutes.isEmpty)
  }

  @Test("Starting a second session while one is active is ignored")
  func startWhileActiveIsIgnored() async throws {
    let (sut, service, probe) = try await makeStartedSUT()
    sut.addPoint(at: Self.laRochelle)

    sut.start(routeService: service, onCancel: { probe.cancelCount += 100 }, onSaved: { _ in })

    #expect(sut.points.count == 1)
    sut.cancel()
    #expect(probe.cancelCount == 1)
  }

  // MARK: - Helpers

  private func waitUntil(timeout: Duration = TestWait.safetyTimeout, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for condition")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

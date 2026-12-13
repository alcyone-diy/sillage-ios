//
//  ActiveRouteTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
@testable import Sillage

@Suite("Active route progress")
struct ActiveRouteTests {

  private static let date = Date(timeIntervalSince1970: 1_700_000_000)

  private static func point(_ id: String, longitude: Double) -> RoutePoint {
    RoutePoint(id: id, coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: longitude))
  }

  private static func route() -> Route {
    Route(id: "route-1", name: "Test", points: [
      point("a", longitude: -1.40),
      point("b", longitude: -1.30),
      point("c", longitude: -1.20),
      point("d", longitude: -1.10)
    ])
  }

  private static func progress(target: Int, direction: RouteDirection = .forward) -> ActiveRoute {
    .started(routeID: "route-1", direction: direction, startIndex: target, activatedAt: date)
  }

  // MARK: - Progress transitions

  @Test("A started route heads for the chosen point, directly from the boat")
  func startedIsADirectLeg() {
    let started = Self.progress(target: 1)
    #expect(started.targetIndex == 1)
    #expect(started.origin == .boat(nil))
  }

  @Test("Advancing moves to the next point on the planned line and ends after the last one")
  func advancing() throws {
    let second = try #require(Self.progress(target: 0).advanced(pointCount: 4))
    #expect(second.targetIndex == 1)
    #expect(second.origin == .plannedPreviousPoint)
    #expect(Self.progress(target: 3).advanced(pointCount: 4) == nil)
  }

  @Test("Going back is a direct leg from the boat and stops at the first point")
  func retreating() throws {
    let back = try #require(Self.progress(target: 2).retreated())
    #expect(back.targetIndex == 1)
    #expect(back.origin == .boat(nil))
    #expect(Self.progress(target: 0).retreated() == nil)
  }

  @Test("Direct To only accepts an existing point and is a direct leg")
  func directTo() throws {
    let direct = try #require(Self.progress(target: 0).directTo(targetIndex: 3, pointCount: 4))
    #expect(direct.targetIndex == 3)
    #expect(direct.origin == .boat(nil))
    #expect(Self.progress(target: 0).directTo(targetIndex: 4, pointCount: 4) == nil)
    #expect(Self.progress(target: 0).directTo(targetIndex: -1, pointCount: 4) == nil)
  }

  @Test("Turning back flips the direction and targets the point that was just left")
  func turningBack() {
    // Heading for "c" (index 2 forward): the point behind is "b"; backward order is d, c, b, a, so "b" is index 2.
    let turned = Self.progress(target: 2).turnedBack(pointCount: 4)
    #expect(turned.direction == .backward)
    #expect(turned.targetIndex == 2)
    #expect(turned.origin == .boat(nil))

    // Not having reached any point yet: the first point is still the target once turned around.
    let fromStart = Self.progress(target: 0).turnedBack(pointCount: 4)
    #expect(fromStart.direction == .backward)
    #expect(fromStart.targetIndex == 3)
  }

  @Test("Turning back twice is stable: it keeps flipping between the same two points")
  func turningBackTwice() {
    let once = Self.progress(target: 2).turnedBack(pointCount: 4)
    let twice = once.turnedBack(pointCount: 4)
    #expect(twice.direction == .forward)
    // Backward index 2 is "b"; the point behind it is backward index 1 ("c"), forward index 2.
    #expect(twice.targetIndex == 2)
  }

  @Test("The boat origin is locked once and never overwritten; planned legs ignore it")
  func lockingOrigin() {
    let first = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.35)
    let second = CLLocationCoordinate2D(latitude: 46.1, longitude: -1.35)
    let locked = Self.progress(target: 1).lockingBoatOrigin(first)
    #expect(locked.origin == .boat(first))
    #expect(locked.lockingBoatOrigin(second).origin == .boat(first))

    let planned = ActiveRoute(
      routeID: "route-1", direction: .forward, targetIndex: 1, origin: .plannedPreviousPoint, activatedAt: Self.date
    )
    #expect(planned.lockingBoatOrigin(first).origin == .plannedPreviousPoint)
  }

  // MARK: - Resolution

  @Test("Resolving follows the travel order and measures a planned leg from the previous point")
  func resolving() throws {
    let route = Self.route()
    let forward = try #require(
      ActiveRoute(routeID: "route-1", direction: .forward, targetIndex: 2, origin: .plannedPreviousPoint, activatedAt: Self.date)
        .resolved(in: route)
    )
    #expect(forward.target.id == "c")
    #expect(forward.originCoordinate == route.points[1].coordinate)
    #expect(forward.targetPosition == 3)
    #expect(forward.pointCount == 4)
    #expect(!forward.isLastLeg)

    let backward = try #require(
      ActiveRoute(routeID: "route-1", direction: .backward, targetIndex: 3, origin: .boat(nil), activatedAt: Self.date)
        .resolved(in: route)
    )
    #expect(backward.target.id == "a")
    #expect(backward.originCoordinate == nil)
    #expect(backward.isLastLeg)
  }

  @Test("Resolving fails for another route or an out-of-range target")
  func resolvingFails() {
    let route = Self.route()
    #expect(Self.progress(target: 4).resolved(in: route) == nil)
    #expect(ActiveRoute.started(routeID: "other", direction: .forward, startIndex: 0, activatedAt: Self.date).resolved(in: route) == nil)
  }

  @Test("Resolved active route progress ratio tracks reached waypoints")
  func progressRatio() throws {
    let route = Self.route()

    let first = try #require(Self.progress(target: 0).resolved(in: route))
    #expect(first.progressRatio == 0.0)

    let second = try #require(Self.progress(target: 1).resolved(in: route))
    #expect(second.progressRatio == 0.25)

    let last = try #require(Self.progress(target: 3).resolved(in: route))
    #expect(last.progressRatio == 0.75)
  }
}

//
//  RouteTests.swift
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

@Suite("Route Domain Model Tests")
struct RouteTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)
  private static let oleron = CLLocationCoordinate2D(latitude: 45.9325, longitude: -1.3090)

  // MARK: - Validation

  @Test("A route needs at least 2 points")
  func tooFewPointsAreRejected() {
    #expect(throws: RouteError.tooFewPoints) {
      try Route.validate(points: [])
    }
    #expect(throws: RouteError.tooFewPoints) {
      try Route.validate(points: [RoutePoint(coordinate: Self.laRochelle)])
    }
  }

  @Test("Two distinct points are a valid route")
  func twoPointsAreValid() throws {
    try Route.validate(points: [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(coordinate: Self.ileDeRe)
    ])
  }

  @Test("Consecutive points at the same position are rejected")
  func consecutiveDuplicatesByPositionAreRejected() {
    #expect(throws: RouteError.consecutiveDuplicatePoints) {
      try Route.validate(points: [
        RoutePoint(coordinate: Self.laRochelle),
        RoutePoint(coordinate: Self.laRochelle)
      ])
    }
  }

  @Test("Consecutive points linked to the same waypoint are rejected even if coordinates differ")
  func consecutiveDuplicatesByWaypointAreRejected() {
    #expect(throws: RouteError.consecutiveDuplicatePoints) {
      try Route.validate(points: [
        RoutePoint(coordinate: Self.laRochelle, waypointID: "wpt-1"),
        RoutePoint(coordinate: Self.ileDeRe, waypointID: "wpt-1")
      ])
    }
  }

  @Test("The same place may be revisited when it is not consecutive (A → B → A)")
  func nonConsecutiveRepeatIsAllowed() throws {
    try Route.validate(points: [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(coordinate: Self.ileDeRe),
      RoutePoint(coordinate: Self.laRochelle)
    ])
  }

  @Test("Invalid coordinates are rejected")
  func invalidCoordinateIsRejected() {
    #expect(throws: RouteError.invalidCoordinate) {
      try Route.validate(points: [
        RoutePoint(coordinate: Self.laRochelle),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 200.0, longitude: 0.0))
      ])
    }
  }

  // MARK: - Geometry

  @Test("Legs and total distance follow the ordered points")
  func legsAndTotalDistance() throws {
    let route = Route(
      name: "Test",
      points: [
        RoutePoint(coordinate: Self.laRochelle),
        RoutePoint(coordinate: Self.ileDeRe),
        RoutePoint(coordinate: Self.oleron)
      ]
    )

    let legs = route.legs
    #expect(legs.count == 2)
    #expect(legs[0].fromIndex == 0 && legs[0].toIndex == 1)
    #expect(legs[1].fromIndex == 1 && legs[1].toIndex == 2)

    let first = try #require(legs[0].distance)
    let second = try #require(legs[1].distance)
    let total = try #require(route.totalDistance)
    #expect(abs(total.converted(to: .meters).value - (first + second).converted(to: .meters).value) < 0.001)
    #expect(legs[0].bearing != nil)
  }

  @Test("Static helpers give the same legs and distance as a Route built from the same points")
  func staticHelpersMatchInstanceValues() {
    let points = [
      RoutePoint(coordinate: Self.laRochelle),
      RoutePoint(coordinate: Self.ileDeRe),
      RoutePoint(coordinate: Self.oleron)
    ]
    let route = Route(name: "Test", points: points)
    let legs = Route.legs(for: points)

    #expect(legs == route.legs)
    #expect(Route.totalDistance(for: points) == route.totalDistance)
    #expect(Route.totalDistance(for: legs) == route.totalDistance)
    #expect(Route.totalDistance(for: [points[0]]) == nil)
    #expect(Route.totalDistance(for: [RouteLeg]()) == nil)
    #expect(Route.totalDistance(for: [RouteLeg(fromIndex: 0, distance: nil, bearing: nil)]) == nil)
    #expect(Route.legs(for: []).isEmpty)
  }

  @Test("A route with fewer than 2 points has no legs and no total distance")
  func degenerateRouteHasNoLegs() {
    let route = Route(name: "Draft", points: [RoutePoint(coordinate: Self.laRochelle)])
    #expect(route.legs.isEmpty)
    #expect(route.totalDistance == nil)
  }

  @Test("Bounding box encloses every point")
  func boundingBoxEnclosesAllPoints() throws {
    let route = Route(
      name: "Test",
      points: [
        RoutePoint(coordinate: Self.laRochelle),
        RoutePoint(coordinate: Self.ileDeRe),
        RoutePoint(coordinate: Self.oleron)
      ]
    )
    let box = try #require(route.boundingBox)
    for point in route.points {
      #expect(box.contains(point.coordinate))
    }
    #expect(Route(name: "Empty", points: []).boundingBox == nil)
  }

  @Test("Bounding box crosses the anti-meridian along the shortest arc")
  func boundingBoxCrossesAntiMeridian() throws {
    let route = Route(
      name: "Pacific",
      points: [
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: -17.0, longitude: 179.0)),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: -17.5, longitude: -179.0))
      ]
    )
    let box = try #require(route.boundingBox)
    #expect(box.contains(CLLocationCoordinate2D(latitude: -17.2, longitude: 180.0)))
    #expect(!box.contains(CLLocationCoordinate2D(latitude: -17.2, longitude: 0.0)))
  }

  // MARK: - Point helpers

  @Test("A point linked to a waypoint copies its name and sits exactly on it")
  func linkedPointCopiesWaypoint() {
    let waypoint = Waypoint(id: "wpt-1", name: "Bouée Ouest", coordinate: Self.oleron)
    let point = RoutePoint(linkedTo: waypoint)
    #expect(point.waypointID == "wpt-1")
    #expect(point.name == "Bouée Ouest")
    #expect(point.coordinate == Self.oleron)
  }
}

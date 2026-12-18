//
//  Route.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Domain errors raised when a `Route` violates its structural invariants.
public enum RouteError: LocalizedError, Equatable, Sendable {
  case notFound
  case tooFewPoints
  case consecutiveDuplicatePoints
  case invalidCoordinate
  case invalidPointIndex
  case routeIsActive

  public var errorDescription: String? {
    switch self {
    case .notFound:
      return String(localized: "Route not found in the database.")
    case .tooFewPoints:
      return String(localized: "A route needs at least 2 points.")
    case .consecutiveDuplicatePoints:
      return String(localized: "Two consecutive route points cannot share the same position.")
    case .invalidCoordinate:
      return String(localized: "A route point has an invalid position.")
    case .invalidPointIndex:
      return String(localized: "The point cannot be placed at that position in the route.")
    case .routeIsActive:
      return String(localized: "This route is being sailed. Stop the navigation to change it.")
    }
  }
}

/// One ordered point of a `Route`.
///
/// Why the point owns its coordinate instead of only referencing a `Waypoint`: a tap on open water must not pollute
/// the waypoint list, and deleting a linked waypoint must never break a route (the link is simply dropped while the
/// position and name are kept — same model as GPX `<rtept>`).
public struct RoutePoint: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  /// Display name; `nil` for a free point (the UI falls back to its ordinal). Copied from the waypoint when linked.
  public let name: String?
  public let coordinate: CLLocationCoordinate2D
  /// Optional live link to a saved `Waypoint`. While linked, the point follows the waypoint's position and name.
  public let waypointID: String?

  public init(
    id: String = UUID().uuidString,
    name: String? = nil,
    coordinate: CLLocationCoordinate2D,
    waypointID: String? = nil
  ) {
    self.id = id
    self.name = name
    self.coordinate = coordinate
    self.waypointID = waypointID
  }

  /// Builds a point linked to (and positioned exactly on) an existing waypoint.
  public init(linkedTo waypoint: Waypoint, id: String = UUID().uuidString) {
    self.init(id: id, name: waypoint.name, coordinate: waypoint.coordinate, waypointID: waypoint.id)
  }

  /// Whether two points designate the same place (same linked waypoint, or closer than `Route.minimumLegLength`).
  public func isSameLocation(as other: RoutePoint) -> Bool {
    if let lhs = waypointID, let rhs = other.waypointID, lhs == rhs {
      return true
    }
    guard let distance = coordinate.geodesicDistance(to: other.coordinate) else {
      return false
    }
    return distance < Route.minimumLegLength
  }
}

/// A straight leg between two consecutive points of a route.
public struct RouteLeg: Sendable, Equatable, Identifiable {
  /// Index of the departure point in `Route.points`; the arrival point is `fromIndex + 1`.
  public let fromIndex: Int
  public let distance: Measurement<UnitLength>?
  public let bearing: Measurement<UnitAngle>?

  public var id: Int { fromIndex }
  public var toIndex: Int { fromIndex + 1 }

  public init(fromIndex: Int, distance: Measurement<UnitLength>?, bearing: Measurement<UnitAngle>?) {
    self.fromIndex = fromIndex
    self.distance = distance
    self.bearing = bearing
  }
}

/// A manually planned route: an ordered list of at least 2 `RoutePoint`.
/// Distinct from weather routing (Phase 5), which computes a route automatically.
public struct Route: Identifiable, Sendable, Equatable, Hashable {
  public static let defaultColorHex = "#AF52DE"
  public static let minimumPointCount = 2
  /// Two consecutive points closer than this are considered identical (zero-length leg, indeterminate bearing).
  nonisolated public static let minimumLegLength = Measurement<UnitLength>(value: 1.0, unit: .meters)

  public let id: String
  public let name: String
  public let colorHex: String?
  public let isVisible: Bool
  public let points: [RoutePoint]
  public let createdAt: Date
  public let updatedAt: Date

  public init(
    id: String = UUID().uuidString,
    name: String,
    colorHex: String? = nil,
    isVisible: Bool = true,
    points: [RoutePoint],
    createdAt: Date = Date(),
    updatedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.colorHex = colorHex
    self.isVisible = isVisible
    self.points = points
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
  }

  /// Great-circle legs between consecutive points (consistent with the Go To engine: BRG, RNG and XTE are great-circle).
  public var legs: [RouteLeg] {
    Self.legs(for: points)
  }

  /// Sum of all leg distances; `nil` when the route is too short or any leg distance cannot be computed.
  public var totalDistance: Measurement<UnitLength>? {
    Self.totalDistance(for: points)
  }

  /// Legs of an ordered point list, without needing a full `Route` (e.g. the in-progress draft).
  public static func legs(for points: [RoutePoint]) -> [RouteLeg] {
    guard points.count >= 2 else { return [] }
    return (0..<(points.count - 1)).map { index in
      let origin = points[index].coordinate
      let destination = points[index + 1].coordinate
      return RouteLeg(
        fromIndex: index,
        distance: origin.geodesicDistance(to: destination),
        bearing: origin.greatCircleBearing(to: destination)
      )
    }
  }

  /// Total length of an ordered point list; `nil` when it has no leg or any leg distance cannot be computed.
  /// Sums geodesic distances directly without allocating `RouteLeg` values or computing unused bearings.
  public static func totalDistance(for points: [RoutePoint]) -> Measurement<UnitLength>? {
    guard points.count >= 2 else { return nil }
    var total = Measurement<UnitLength>(value: 0, unit: .meters)
    for index in 0..<(points.count - 1) {
      guard let distance = points[index].coordinate.geodesicDistance(to: points[index + 1].coordinate) else {
        return nil
      }
      total = total + distance
    }
    return total
  }

  /// Sums the distances of already-computed legs; `nil` when empty or any leg distance is unavailable.
  public static func totalDistance(for legs: [RouteLeg]) -> Measurement<UnitLength>? {
    guard !legs.isEmpty else { return nil }
    var total = Measurement<UnitLength>(value: 0, unit: .meters)
    for leg in legs {
      guard let distance = leg.distance else { return nil }
      total = total + distance
    }
    return total
  }

  /// Smallest box enclosing every point (anti-meridian safe), used to frame the route on the chart.
  public var boundingBox: GeographicBoundingBox? {
    guard let first = points.first else { return nil }
    var box = GeographicBoundingBox(coordinate: first.coordinate)
    for point in points.dropFirst() {
      box.expand(toInclude: point.coordinate)
    }
    return box
  }

  /// Checks the structural invariants required to save a route (and, later, to start it).
  public static func validate(points: [RoutePoint]) throws(RouteError) {
    guard points.count >= minimumPointCount else {
      throw .tooFewPoints
    }
    guard points.allSatisfy({ CLLocationCoordinate2DIsValid($0.coordinate) }) else {
      throw .invalidCoordinate
    }
    for (previous, next) in zip(points, points.dropFirst()) where previous.isSameLocation(as: next) {
      throw .consecutiveDuplicatePoints
    }
  }
}

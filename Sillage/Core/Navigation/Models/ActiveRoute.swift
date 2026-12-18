//
//  ActiveRoute.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Direction in which a route is sailed.
public enum RouteDirection: String, Sendable, Equatable, CaseIterable {
  /// First point to last point.
  case forward
  /// Last point to first point.
  case backward

  public var toggled: RouteDirection {
    self == .forward ? .backward : .forward
  }
}

/// Where the cross-track error of the active leg is measured from.
public enum ActiveRouteLegOrigin: Sendable, Equatable {
  /// The planned line `previous point → target`. Used after an auto-advance, so a boat that turned at the edge of the
  /// arrival radius is still measured against the line that was actually planned.
  case plannedPreviousPoint
  /// A direct leg from the boat. The coordinate is locked on the first active GPS fix (`nil` until then), exactly like
  /// the Go To origin, so XTE never restarts from zero after an app restart.
  case boat(CLLocationCoordinate2D?)
}

/// The progress of the one route currently being sailed.
///
/// The route geometry is *not* copied here: it is locked against edits while the route is active, so the live route is
/// always the planned one. Only the progress (direction, target, leg origin) is state.
public struct ActiveRoute: Sendable, Equatable {
  public let routeID: String
  public let direction: RouteDirection
  /// Index, in travel order, of the point being approached.
  public let targetIndex: Int
  public let origin: ActiveRouteLegOrigin
  public let activatedAt: Date

  nonisolated public init(
    routeID: String,
    direction: RouteDirection,
    targetIndex: Int,
    origin: ActiveRouteLegOrigin,
    activatedAt: Date
  ) {
    self.routeID = routeID
    self.direction = direction
    self.targetIndex = targetIndex
    self.origin = origin
    self.activatedAt = activatedAt
  }

  /// Starts a route toward the point at `startIndex` (in travel order). The first leg is a direct leg from the boat.
  nonisolated public static func started(
    routeID: String,
    direction: RouteDirection,
    startIndex: Int,
    activatedAt: Date
  ) -> ActiveRoute {
    ActiveRoute(
      routeID: routeID,
      direction: direction,
      targetIndex: startIndex,
      origin: .boat(nil),
      activatedAt: activatedAt
    )
  }

  /// Moves on to the following point; `nil` when the target was the last point (the route is finished).
  nonisolated public func advanced(pointCount: Int) -> ActiveRoute? {
    let next = targetIndex + 1
    guard next < pointCount else { return nil }
    return with(targetIndex: next, origin: .plannedPreviousPoint)
  }

  /// Goes back to the previous point, directly from the boat; `nil` when already on the first point.
  nonisolated public func retreated() -> ActiveRoute? {
    guard targetIndex > 0 else { return nil }
    return with(targetIndex: targetIndex - 1, origin: .boat(nil))
  }

  /// Heads straight to another point of the route, directly from the boat.
  nonisolated public func directTo(targetIndex: Int, pointCount: Int) -> ActiveRoute? {
    guard (0..<pointCount).contains(targetIndex) else { return nil }
    return with(targetIndex: targetIndex, origin: .boat(nil))
  }

  /// "Turn back": sails the same route the other way, toward the point that was just left (or the first point if the
  /// boat had not reached any yet), directly from the boat.
  nonisolated public func turnedBack(pointCount: Int) -> ActiveRoute {
    // The point behind the boat, in the current travel order. Its index mirrors to `count - 1 - index` once reversed.
    let pointBehind = max(targetIndex - 1, 0)
    return ActiveRoute(
      routeID: routeID,
      direction: direction.toggled,
      targetIndex: pointCount - 1 - pointBehind,
      origin: .boat(nil),
      activatedAt: activatedAt
    )
  }

  /// Locks the boat origin of a direct leg, once. Planned legs and already-locked origins are left untouched.
  nonisolated public func lockingBoatOrigin(_ coordinate: CLLocationCoordinate2D) -> ActiveRoute {
    guard case .boat(nil) = origin else { return self }
    return with(targetIndex: targetIndex, origin: .boat(coordinate))
  }

  nonisolated private func with(targetIndex: Int, origin: ActiveRouteLegOrigin) -> ActiveRoute {
    ActiveRoute(
      routeID: routeID,
      direction: direction,
      targetIndex: targetIndex,
      origin: origin,
      activatedAt: activatedAt
    )
  }
}

/// The active leg resolved against its route: what the boat is heading to and what XTE is measured against.
public struct ResolvedActiveRoute: Sendable, Equatable {
  public let route: Route
  public let progress: ActiveRoute
  /// The point being approached.
  public let target: RoutePoint
  /// Start of the line XTE is measured from; `nil` while a direct leg waits for its first GPS fix.
  public let originCoordinate: CLLocationCoordinate2D?
  /// Points in travel order.
  public let travelPoints: [RoutePoint]

  /// 1-based position of the target waypoint in travel order.
  public var targetPosition: Int { progress.targetIndex + 1 }
  public var pointCount: Int { travelPoints.count }
  public var isLastLeg: Bool { progress.targetIndex == travelPoints.count - 1 }

  /// Proportion of waypoints already reached (0.0 on the first leg, up to `(pointCount - 1) / pointCount` on the last).
  public var progressRatio: Double {
    guard pointCount > 0 else { return 0.0 }
    return Double(progress.targetIndex) / Double(pointCount)
  }
}

extension Route {
  /// Points in the order they are sailed.
  nonisolated public func travelPoints(direction: RouteDirection) -> [RoutePoint] {
    direction == .forward ? points : points.reversed()
  }
}

extension ActiveRoute {
  /// Resolves the progress against `route`; `nil` when the route does not match or the target index is out of range.
  nonisolated public func resolved(in route: Route) -> ResolvedActiveRoute? {
    guard route.id == routeID else { return nil }
    let travelPoints = route.travelPoints(direction: direction)
    guard travelPoints.indices.contains(targetIndex) else { return nil }

    let originCoordinate: CLLocationCoordinate2D?
    switch origin {
    case .plannedPreviousPoint:
      originCoordinate = targetIndex > 0 ? travelPoints[targetIndex - 1].coordinate : nil
    case .boat(let locked):
      originCoordinate = locked
    }

    return ResolvedActiveRoute(
      route: route,
      progress: self,
      target: travelPoints[targetIndex],
      originCoordinate: originCoordinate,
      travelPoints: travelPoints
    )
  }

  /// Resolves only the active leg endpoints (`target`, `originCoordinate`) in O(1) directly from `route.points`
  /// without allocating a reversed `travelPoints` copy, so 1 Hz evaluations always observe live route geometry.
  nonisolated internal func resolvedLegEndpoints(
    in route: Route
  ) -> (target: RoutePoint, originCoordinate: CLLocationCoordinate2D?)? {
    guard route.id == routeID else { return nil }
    let count = route.points.count
    guard targetIndex >= 0, targetIndex < count else { return nil }

    let targetPointIndex = direction == .forward ? targetIndex : (count - 1 - targetIndex)
    let target = route.points[targetPointIndex]

    let originCoordinate: CLLocationCoordinate2D?
    switch origin {
    case .plannedPreviousPoint:
      if targetIndex > 0 {
        let previousPointIndex = direction == .forward ? (targetIndex - 1) : (count - targetIndex)
        originCoordinate = route.points[previousPointIndex].coordinate
      } else {
        originCoordinate = nil
      }
    case .boat(let locked):
      originCoordinate = locked
    }

    return (target: target, originCoordinate: originCoordinate)
  }
}

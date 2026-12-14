//
//  WaypointMagneticSnap.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-22.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation

/// Identifies a magnetically snapped chart target without string-prefixing or dual-ID drift.
/// Both cases attract the aiming reticle and measure pins identically, while only `.waypoint`
/// exposes saved-waypoint actions (Go To, Show Details) in the chart callout.
enum MagneticSnapTarget: Equatable, Hashable, Sendable {
  case waypoint(String)
  case routePoint(String)

  /// Saved waypoint identifier when targeting a saved waypoint, or `nil` for a route point.
  var waypointID: String? {
    if case .waypoint(let id) = self { return id }
    return nil
  }
}

/// Projected chart target candidate (saved waypoint or displayed route point) evaluated for magnetic snapping.
struct WaypointSnapCandidate: Equatable, Sendable {
  let target: MagneticSnapTarget
  let coordinate: CLLocationCoordinate2D
  let screenPoint: CGPoint

  init(
    target: MagneticSnapTarget,
    coordinate: CLLocationCoordinate2D,
    screenPoint: CGPoint
  ) {
    self.target = target
    self.coordinate = coordinate
    self.screenPoint = screenPoint
  }

  /// Convenience initializer for a saved waypoint candidate.
  init(
    id: String,
    coordinate: CLLocationCoordinate2D,
    screenPoint: CGPoint
  ) {
    self.init(target: .waypoint(id), coordinate: coordinate, screenPoint: screenPoint)
  }
}

/// Magnetic snap outcome describing the locked target and visual pull offset from the nominal reticle position.
struct WaypointSnapResult: Equatable, Sendable {
  let target: MagneticSnapTarget
  let coordinate: CLLocationCoordinate2D
  let visualOffset: CGSize

  init(
    target: MagneticSnapTarget,
    coordinate: CLLocationCoordinate2D,
    visualOffset: CGSize
  ) {
    self.target = target
    self.coordinate = coordinate
    self.visualOffset = visualOffset
  }

  /// Saved waypoint identifier when snapped to a waypoint, or `nil` when snapped to a route point.
  var resolvedWaypointID: String? {
    target.waypointID
  }

  /// Below this distance (in points) the target is considered to be under the reticle already.
  static let alignmentTolerance: CGFloat = 1.0

  var isAligned: Bool {
    hypot(visualOffset.width, visualOffset.height) < Self.alignmentTolerance
  }
}

/// Pure screen-space evaluator and candidate builder for light magnetic reticle snapping to visible waypoints
/// and displayed route points.
enum WaypointMagneticSnap {

  /// Returns whether `coordinate` lies within the visible geographic bounds expanded by a 10% safety margin,
  /// handling viewports that cross the ±180° antimeridian.
  static func isCoordinateNearVisibleBounds(
    _ coordinate: CLLocationCoordinate2D,
    southWest: CLLocationCoordinate2D,
    northEast: CLLocationCoordinate2D
  ) -> Bool {
    let latSpan = max(northEast.latitude - southWest.latitude, 0.0)
    let latMargin = latSpan * 0.1
    guard coordinate.latitude >= southWest.latitude - latMargin &&
          coordinate.latitude <= northEast.latitude + latMargin else {
      return false
    }

    if southWest.longitude <= northEast.longitude {
      let lonSpan = northEast.longitude - southWest.longitude
      let lonMargin = lonSpan * 0.1
      return coordinate.longitude >= southWest.longitude - lonMargin &&
             coordinate.longitude <= northEast.longitude + lonMargin
    } else {
      // Viewport crosses the antimeridian: accept either side
      return coordinate.longitude >= southWest.longitude ||
             coordinate.longitude <= northEast.longitude
    }
  }

  /// Builds projected snap candidates from visible waypoints, optional GoTo waypoint, and optional displayed routes,
  /// excluding active drafts and deduplicating targets.
  ///
  /// Waypoints are inserted before route points so that when a route point is linked to (or coincident with) a visible
  /// saved waypoint, the saved waypoint wins and preserves its waypoint actions in the chart callout.
  /// When `isGoToTargetRoutePoint` is `true`, `goToWaypoint` represents the active route's target point rather than a
  /// saved Go To waypoint and is skipped so it is never misclassified as `.waypoint` (the active route's points are
  /// emitted from `routes` instead).
  static func makeCandidates(
    visibleWaypoints: [WaypointVisualState],
    goToWaypoint: WaypointVisualState?,
    isGoToTargetRoutePoint: Bool = false,
    routes: [Route] = [],
    activeRouteID: String? = nil,
    draftWaypointID: String?,
    southWest: CLLocationCoordinate2D,
    northEast: CLLocationCoordinate2D,
    project: (CLLocationCoordinate2D) -> CGPoint
  ) -> [WaypointSnapCandidate] {
    var candidates: [WaypointSnapCandidate] = []
    var seenTargets: Set<MagneticSnapTarget> = []

    for wp in visibleWaypoints where !wp.isDraft && wp.id != draftWaypointID {
      guard isCoordinateNearVisibleBounds(wp.coordinate, southWest: southWest, northEast: northEast) else {
        continue
      }
      let target = MagneticSnapTarget.waypoint(wp.id)
      guard seenTargets.insert(target).inserted else { continue }
      candidates.append(
        WaypointSnapCandidate(
          target: target,
          coordinate: wp.coordinate,
          screenPoint: project(wp.coordinate)
        )
      )
    }

    if !isGoToTargetRoutePoint,
       let goTo = goToWaypoint,
       !goTo.isDraft,
       goTo.id != draftWaypointID,
       isCoordinateNearVisibleBounds(goTo.coordinate, southWest: southWest, northEast: northEast) {
      let target = MagneticSnapTarget.waypoint(goTo.id)
      if seenTargets.insert(target).inserted {
        candidates.append(
          WaypointSnapCandidate(
            target: target,
            coordinate: goTo.coordinate,
            screenPoint: project(goTo.coordinate)
          )
        )
      }
    }

    // Match `RouteVisualState.makeStates`: a saved route is displayed on the chart when visible or actively being sailed.
    for route in routes where route.isVisible || route.id == activeRouteID {
      for point in route.points {
        // When a route point is linked to a waypoint already present in `seenTargets` (visible or active Go To),
        // the saved waypoint candidate at the exact same coordinate already covers it.
        if let linkedWaypointID = point.waypointID, seenTargets.contains(.waypoint(linkedWaypointID)) {
          continue
        }
        guard CLLocationCoordinate2DIsValid(point.coordinate),
              isCoordinateNearVisibleBounds(point.coordinate, southWest: southWest, northEast: northEast) else {
          continue
        }
        let target = MagneticSnapTarget.routePoint(point.id)
        guard seenTargets.insert(target).inserted else { continue }
        candidates.append(
          WaypointSnapCandidate(
            target: target,
            coordinate: point.coordinate,
            screenPoint: project(point.coordinate)
          )
        )
      }
    }

    return candidates
  }

  /// Screen radius (in points) within which a target attaches: the single source for every aiming reticle.
  static func attachRadius(isGloveMode: Bool) -> CGFloat {
    isGloveMode
      ? AppConstants.Map.waypointMagneticSnapGloveRadius
      : AppConstants.Map.waypointMagneticSnapRadius
  }

  /// Radius beyond which an attached target is released.
  static func detachRadius(isGloveMode: Bool) -> CGFloat {
    attachRadius(isGloveMode: isGloveMode) + AppConstants.Map.waypointMagneticDetachHysteresis
  }

  /// `evaluate` with the app-wide radii and hysteresis, so no caller restates them.
  static func evaluate(
    reticlePoint: CGPoint,
    candidates: [WaypointSnapCandidate],
    currentlySnappedTarget: MagneticSnapTarget?,
    isGloveMode: Bool
  ) -> WaypointSnapResult? {
    evaluate(
      reticlePoint: reticlePoint,
      candidates: candidates,
      currentlySnappedTarget: currentlySnappedTarget,
      attachRadius: attachRadius(isGloveMode: isGloveMode),
      detachHysteresis: AppConstants.Map.waypointMagneticDetachHysteresis
    )
  }

  /// Whether an already attached target stays attached while it remains within `detachRadius`, without ever acquiring a
  /// neighboring one. Used while the map moves in a way that must not change what is attached (a zoom).
  nonisolated static func evaluateRetention(
    reticlePoint: CGPoint,
    targetScreenPoint: CGPoint,
    target: MagneticSnapTarget,
    coordinate: CLLocationCoordinate2D,
    detachRadius: CGFloat
  ) -> WaypointSnapResult? {
    let offset = CGSize(
      width: targetScreenPoint.x - reticlePoint.x,
      height: targetScreenPoint.y - reticlePoint.y
    )
    guard hypot(offset.width, offset.height) <= detachRadius else { return nil }
    return WaypointSnapResult(
      target: target,
      coordinate: coordinate,
      visualOffset: offset
    )
  }

  /// What a crosshair may report when the map moves by itself or by a zoom, or when a session starts: it must never
  /// *pull* the map nor attach something new from a distance. It keeps the target it is already attached to (within
  /// the detach radius), and attaches one only if it is already exactly on it.
  ///
  /// Why: a session that opens on a computed position (the middle of a short leg) must not be snapped onto a nearby
  /// endpoint before the user has touched the map, and a zoom must not make the map jump.
  static func evaluateHolding(
    reticlePoint: CGPoint,
    candidates: [WaypointSnapCandidate],
    attachedTarget: MagneticSnapTarget?,
    isGloveMode: Bool
  ) -> WaypointSnapResult? {
    if let attachedTarget,
       let attached = candidates.first(where: { $0.target == attachedTarget }),
       let held = evaluateRetention(
        reticlePoint: reticlePoint,
        targetScreenPoint: attached.screenPoint,
        target: attached.target,
        coordinate: attached.coordinate,
        detachRadius: detachRadius(isGloveMode: isGloveMode)
       ) {
      return held
    }
    return evaluate(
      reticlePoint: reticlePoint,
      candidates: candidates,
      currentlySnappedTarget: nil,
      attachRadius: WaypointSnapResult.alignmentTolerance,
      detachHysteresis: 0
    )
  }

  /// Evaluates whether the reticle at `reticlePoint` should magnetically attach to or stay locked on a target.
  /// Hysteresis prevents rapid attach/detach oscillation at the boundary in rough marine conditions.
  static func evaluate(
    reticlePoint: CGPoint,
    candidates: [WaypointSnapCandidate],
    currentlySnappedTarget: MagneticSnapTarget?,
    attachRadius: CGFloat,
    detachHysteresis: CGFloat
  ) -> WaypointSnapResult? {
    guard !candidates.isEmpty, attachRadius >= 0 else { return nil }

    let hysteresis = max(0, detachHysteresis)
    let detachRadius = attachRadius + hysteresis

    var closestWithinAttach: (candidate: WaypointSnapCandidate, distance: CGFloat)? = nil
    var currentCandidate: (candidate: WaypointSnapCandidate, distance: CGFloat)? = nil

    for candidate in candidates {
      let dist = hypot(candidate.screenPoint.x - reticlePoint.x, candidate.screenPoint.y - reticlePoint.y)

      if candidate.target == currentlySnappedTarget {
        currentCandidate = (candidate, dist)
      }

      if dist <= attachRadius {
        if let existing = closestWithinAttach {
          if dist < existing.distance {
            closestWithinAttach = (candidate, dist)
          }
        } else {
          closestWithinAttach = (candidate, dist)
        }
      }
    }

    // While locked within the detach hysteresis margin, only transfer lock to a different target
    // if it is decisively closer by at least `hysteresis`, preventing ping-pong oscillation in dense harbors.
    if let current = currentCandidate, current.distance <= detachRadius {
      if let best = closestWithinAttach,
         best.candidate.target != current.candidate.target,
         best.distance + hysteresis < current.distance {
        return makeResult(for: best.candidate, from: reticlePoint)
      }
      return makeResult(for: current.candidate, from: reticlePoint)
    }

    if let best = closestWithinAttach {
      return makeResult(for: best.candidate, from: reticlePoint)
    }

    return nil
  }

  private static func makeResult(
    for candidate: WaypointSnapCandidate,
    from reticlePoint: CGPoint
  ) -> WaypointSnapResult {
    WaypointSnapResult(
      target: candidate.target,
      coordinate: candidate.coordinate,
      visualOffset: CGSize(
        width: candidate.screenPoint.x - reticlePoint.x,
        height: candidate.screenPoint.y - reticlePoint.y
      )
    )
  }
}

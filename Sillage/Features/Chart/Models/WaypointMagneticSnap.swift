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

/// Lightweight value container of chart snap sources passed into zero-allocation 120 Hz magnetic evaluation.
struct WaypointSnapSource: Sendable {
  let visibleWaypoints: [WaypointVisualState]
  let activeTarget: ActiveTargetVisualState?
  let routes: [Route]
  let activeRouteID: String?
  let draftWaypointID: String?

  static let empty = WaypointSnapSource(
    visibleWaypoints: [],
    activeTarget: nil,
    routes: [],
    activeRouteID: nil,
    draftWaypointID: nil
  )

  var isEmpty: Bool {
    visibleWaypoints.isEmpty && activeTarget == nil && routes.isEmpty
  }

  init(
    visibleWaypoints: [WaypointVisualState],
    activeTarget: ActiveTargetVisualState? = nil,
    routes: [Route] = [],
    activeRouteID: String? = nil,
    draftWaypointID: String? = nil
  ) {
    self.visibleWaypoints = visibleWaypoints
    self.activeTarget = activeTarget
    self.routes = routes
    self.activeRouteID = activeRouteID
    self.draftWaypointID = draftWaypointID
  }
}

/// Pure zero-allocation screen-space evaluator for light magnetic reticle snapping to visible waypoints
/// and displayed route points at 120 Hz.
enum WaypointMagneticSnap {

  /// Geographic pre-filter derived from the 4 screen corners of the reticle search rectangle
  /// (`reticlePoint ± searchRadius`). Rotation-safe (`courseUp`) and fail-open across the `±180°`
  /// antimeridian or whenever any unprojected corner is invalid.
  struct SearchBounds: Equatable, Sendable {
    let minLatitude: CLLocationDegrees
    let maxLatitude: CLLocationDegrees
    let minLongitude: CLLocationDegrees
    let maxLongitude: CLLocationDegrees
    /// When `true`, longitude filtering is bypassed (fail-open near `±180°` or at world-level zoom).
    let isLongitudeUnbounded: Bool
    /// When `true`, all coordinates pass the pre-filter (fail-open on invalid corner unprojections).
    let isUnbounded: Bool

    static let unbounded = SearchBounds(
      minLatitude: -90,
      maxLatitude: 90,
      minLongitude: -180,
      maxLongitude: 180,
      isLongitudeUnbounded: true,
      isUnbounded: true
    )

    /// Computes the geographic bounding box enclosing all 4 corners of `reticleRect` expanded by `searchRadius`.
    static func around(
      reticlePoint: CGPoint,
      searchRadius: CGFloat,
      unproject: (CGPoint) -> CLLocationCoordinate2D
    ) -> SearchBounds {
      let radius = max(0, searchRadius)
      guard reticlePoint.x.isFinite, reticlePoint.y.isFinite, radius.isFinite else {
        return .unbounded
      }

      // Unproject all 4 corners (not just 2 opposite corners) so rotated `courseUp` maps never
      // collapse the latitude or longitude envelope, plus `reticlePoint` to detect >180° wrapped spans.
      let center = unproject(reticlePoint)
      let topLeft = unproject(CGPoint(x: reticlePoint.x - radius, y: reticlePoint.y - radius))
      let topRight = unproject(CGPoint(x: reticlePoint.x + radius, y: reticlePoint.y - radius))
      let bottomRight = unproject(CGPoint(x: reticlePoint.x + radius, y: reticlePoint.y + radius))
      let bottomLeft = unproject(CGPoint(x: reticlePoint.x - radius, y: reticlePoint.y + radius))

      guard CLLocationCoordinate2DIsValid(center),
            CLLocationCoordinate2DIsValid(topLeft),
            CLLocationCoordinate2DIsValid(topRight),
            CLLocationCoordinate2DIsValid(bottomRight),
            CLLocationCoordinate2DIsValid(bottomLeft) else {
        return .unbounded
      }

      let rawMinLat = min(min(topLeft.latitude, topRight.latitude), min(bottomRight.latitude, bottomLeft.latitude))
      let rawMaxLat = max(max(topLeft.latitude, topRight.latitude), max(bottomRight.latitude, bottomLeft.latitude))
      let rawMinLon = min(min(topLeft.longitude, topRight.longitude), min(bottomRight.longitude, bottomLeft.longitude))
      let rawMaxLon = max(max(topLeft.longitude, topRight.longitude), max(bottomRight.longitude, bottomLeft.longitude))

      let latSpan = rawMaxLat - rawMinLat
      let lonSpan = rawMaxLon - rawMinLon
      let latMargin = max(latSpan * 0.1, 1e-6)
      let lonMargin = max(lonSpan * 0.1, 1e-6)

      let minLat = rawMinLat - latMargin
      let maxLat = rawMaxLat + latMargin
      let minLon = rawMinLon - lonMargin
      let maxLon = rawMaxLon + lonMargin

      // Fail-open on longitude near/across ±180°, or when a >180° wrapped span inverts [rawMinLon, rawMaxLon]
      // onto the complement hemisphere (detected by `center.longitude` falling outside the corner interval).
      let isCenterOutsideLongitudeSpan = center.longitude < rawMinLon || center.longitude > rawMaxLon
      let isLongitudeUnbounded = isCenterOutsideLongitudeSpan
        || lonSpan >= 180.0
        || minLon <= -180.0
        || maxLon >= 180.0

      return SearchBounds(
        minLatitude: minLat,
        maxLatitude: maxLat,
        minLongitude: minLon,
        maxLongitude: maxLon,
        isLongitudeUnbounded: isLongitudeUnbounded,
        isUnbounded: false
      )
    }

    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
      if isUnbounded { return true }
      guard coordinate.latitude >= minLatitude && coordinate.latitude <= maxLatitude else {
        return false
      }
      if isLongitudeUnbounded { return true }
      return coordinate.longitude >= minLongitude && coordinate.longitude <= maxLongitude
    }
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

  /// Zero-allocation 120 Hz overload using a 4-corner reticle geographic pre-filter with app-wide radii and hysteresis.
  static func evaluate(
    reticlePoint: CGPoint,
    source: WaypointSnapSource,
    currentlySnappedTarget: MagneticSnapTarget?,
    isGloveMode: Bool,
    project: (CLLocationCoordinate2D) -> CGPoint,
    unproject: (CGPoint) -> CLLocationCoordinate2D
  ) -> WaypointSnapResult? {
    evaluate(
      reticlePoint: reticlePoint,
      source: source,
      currentlySnappedTarget: currentlySnappedTarget,
      attachRadius: attachRadius(isGloveMode: isGloveMode),
      detachHysteresis: AppConstants.Map.waypointMagneticDetachHysteresis,
      project: project,
      unproject: unproject
    )
  }

  /// Zero-allocation 120 Hz streaming evaluator: unprojects the 4 corners of `reticleRect` expanded by
  /// `attachRadius + detachHysteresis` to cull out-of-range targets in O(1) before projecting, without
  /// allocating intermediate `Set` or `Array` collections.
  ///
  /// Waypoints are evaluated before route points so that when a route point is linked to (or coincident with)
  /// a visible saved waypoint, the saved waypoint wins and preserves its waypoint actions in the chart callout.
  /// Only `.goToWaypoint` active targets are emitted as `.waypoint`; `.routePoint` targets are covered by `routes`.
  static func evaluate(
    reticlePoint: CGPoint,
    source: WaypointSnapSource,
    currentlySnappedTarget: MagneticSnapTarget?,
    attachRadius: CGFloat,
    detachHysteresis: CGFloat,
    project: (CLLocationCoordinate2D) -> CGPoint,
    unproject: (CGPoint) -> CLLocationCoordinate2D
  ) -> WaypointSnapResult? {
    guard !source.isEmpty, attachRadius >= 0 else { return nil }

    let hysteresis = max(0, detachHysteresis)
    let detachRadius = attachRadius + hysteresis
    let searchBounds = SearchBounds.around(
      reticlePoint: reticlePoint,
      searchRadius: detachRadius,
      unproject: unproject
    )

    var closestWithinAttach: (
      target: MagneticSnapTarget,
      coordinate: CLLocationCoordinate2D,
      screenPoint: CGPoint,
      distance: CGFloat
    )?
    var currentCandidate: (
      target: MagneticSnapTarget,
      coordinate: CLLocationCoordinate2D,
      screenPoint: CGPoint,
      distance: CGFloat
    )?

    func considerProjected(target: MagneticSnapTarget, coordinate: CLLocationCoordinate2D) {
      let screenPoint = project(coordinate)
      let dist = hypot(screenPoint.x - reticlePoint.x, screenPoint.y - reticlePoint.y)

      if target == currentlySnappedTarget, currentCandidate == nil {
        currentCandidate = (target, coordinate, screenPoint, dist)
      }

      if dist <= attachRadius {
        if let existing = closestWithinAttach {
          if dist < existing.distance {
            closestWithinAttach = (target, coordinate, screenPoint, dist)
          }
        } else {
          closestWithinAttach = (target, coordinate, screenPoint, dist)
        }
      }
    }

    let eligibleGoTo: WaypointVisualState? = {
      guard case .goToWaypoint(let goTo) = source.activeTarget,
            !goTo.isDraft,
            goTo.id != source.draftWaypointID else {
        return nil
      }
      return goTo
    }()
    var matchedGoToInVisible = false

    for wp in source.visibleWaypoints where !wp.isDraft && wp.id != source.draftWaypointID {
      guard searchBounds.contains(wp.coordinate) else { continue }
      if let goTo = eligibleGoTo, wp.id == goTo.id {
        matchedGoToInVisible = true
      }
      considerProjected(target: .waypoint(wp.id), coordinate: wp.coordinate)
    }

    if let goTo = eligibleGoTo,
       !matchedGoToInVisible,
       searchBounds.contains(goTo.coordinate) {
      considerProjected(target: .waypoint(goTo.id), coordinate: goTo.coordinate)
    }

    // Match `RouteVisualState.makeStates`: a saved route is displayed on the chart when visible or actively being sailed.
    for route in source.routes where route.isVisible || route.id == source.activeRouteID {
      for point in route.points {
        guard CLLocationCoordinate2DIsValid(point.coordinate),
              searchBounds.contains(point.coordinate) else {
          continue
        }
        // Only check linked-waypoint shadowing for the few points inside the tiny reticle search box.
        if let linkedWaypointID = point.waypointID,
           isLinkedWaypointCovered(linkedWaypointID, at: point.coordinate, in: source) {
          continue
        }
        considerProjected(target: .routePoint(point.id), coordinate: point.coordinate)
      }
    }

    // While locked within the detach hysteresis margin, only transfer lock to a different target
    // if it is decisively closer by at least `hysteresis`, preventing ping-pong oscillation in dense harbors.
    if let current = currentCandidate, current.distance <= detachRadius {
      if let best = closestWithinAttach,
         best.target != current.target,
         best.distance + hysteresis < current.distance {
        return makeResult(
          target: best.target,
          coordinate: best.coordinate,
          screenPoint: best.screenPoint,
          from: reticlePoint
        )
      }
      return makeResult(
        target: current.target,
        coordinate: current.coordinate,
        screenPoint: current.screenPoint,
        from: reticlePoint
      )
    }

    if let best = closestWithinAttach {
      return makeResult(
        target: best.target,
        coordinate: best.coordinate,
        screenPoint: best.screenPoint,
        from: reticlePoint
      )
    }

    return nil
  }

  /// What a crosshair may report when the map moves by itself or by a zoom, or when a session starts: it must never
  /// *pull* the map nor attach something new from a distance. It keeps the target it is already attached to (within
  /// the detach radius), and attaches one only if it is already exactly on it.
  ///
  /// Why: a session that opens on a computed position (the middle of a short leg) must not be snapped onto a nearby
  /// endpoint before the user has touched the map, and a zoom must not make the map jump.
  static func evaluateHolding(
    reticlePoint: CGPoint,
    source: WaypointSnapSource,
    attachedTarget: MagneticSnapTarget?,
    isGloveMode: Bool,
    project: (CLLocationCoordinate2D) -> CGPoint,
    unproject: (CGPoint) -> CLLocationCoordinate2D
  ) -> WaypointSnapResult? {
    guard !source.isEmpty else { return nil }

    if let attachedTarget,
       let attachedCoordinate = coordinate(for: attachedTarget, in: source),
       let held = evaluateRetention(
        reticlePoint: reticlePoint,
        targetScreenPoint: project(attachedCoordinate),
        target: attachedTarget,
        coordinate: attachedCoordinate,
        detachRadius: detachRadius(isGloveMode: isGloveMode)
       ) {
      return held
    }

    return evaluate(
      reticlePoint: reticlePoint,
      source: source,
      currentlySnappedTarget: nil,
      attachRadius: WaypointSnapResult.alignmentTolerance,
      detachHysteresis: 0,
      project: project,
      unproject: unproject
    )
  }

  /// Symmetric between `evaluate` and `evaluateHolding`: a linked route point is shadowed strictly when its
  /// saved waypoint is visible (or active Go To) at the exact same coordinate. If a `WaypointEditPreview`
  /// temporarily moves the waypoint elsewhere, the route point stays snappable and retained during zoom.
  private static func isLinkedWaypointCovered(
    _ waypointID: String,
    at coordinate: CLLocationCoordinate2D,
    in source: WaypointSnapSource
  ) -> Bool {
    if case .goToWaypoint(let goTo) = source.activeTarget,
       !goTo.isDraft,
       goTo.id != source.draftWaypointID,
       goTo.id == waypointID,
       goTo.coordinate == coordinate {
      return true
    }
    return source.visibleWaypoints.contains {
      !$0.isDraft
        && $0.id != source.draftWaypointID
        && $0.id == waypointID
        && $0.coordinate == coordinate
    }
  }

  private static func coordinate(
    for target: MagneticSnapTarget,
    in source: WaypointSnapSource
  ) -> CLLocationCoordinate2D? {
    switch target {
    case .waypoint(let id):
      if let wp = source.visibleWaypoints.first(where: { !$0.isDraft && $0.id != source.draftWaypointID && $0.id == id }) {
        return wp.coordinate
      }
      if case .goToWaypoint(let goTo) = source.activeTarget,
         !goTo.isDraft,
         goTo.id != source.draftWaypointID,
         goTo.id == id {
        return goTo.coordinate
      }
      return nil

    case .routePoint(let id):
      for route in source.routes where route.isVisible || route.id == source.activeRouteID {
        if let point = route.points.first(where: { $0.id == id }) {
          guard CLLocationCoordinate2DIsValid(point.coordinate) else { return nil }
          if let linkedWaypointID = point.waypointID,
             isLinkedWaypointCovered(linkedWaypointID, at: point.coordinate, in: source) {
            return nil
          }
          return point.coordinate
        }
      }
      return nil
    }
  }

  private static func makeResult(
    target: MagneticSnapTarget,
    coordinate: CLLocationCoordinate2D,
    screenPoint: CGPoint,
    from reticlePoint: CGPoint
  ) -> WaypointSnapResult {
    WaypointSnapResult(
      target: target,
      coordinate: coordinate,
      visualOffset: CGSize(
        width: screenPoint.x - reticlePoint.x,
        height: screenPoint.y - reticlePoint.y
      )
    )
  }
}

//
//  WaypointMagneticSnapTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-22.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
@testable import Sillage

final class WaypointMagneticSnapTests: XCTestCase {

  private let reticle = CGPoint(x: 200, y: 300)
  private let origin = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
  private let pointsPerDegree: Double = 10_000.0

  /// Exact bijective affine projection around `origin <-> reticle` so `SearchBounds.around`
  /// unprojects and re-projects every screen point without artificial culling at boundaries.
  private func project(_ coord: CLLocationCoordinate2D) -> CGPoint {
    CGPoint(
      x: reticle.x + (coord.longitude - origin.longitude) * pointsPerDegree,
      y: reticle.y - (coord.latitude - origin.latitude) * pointsPerDegree
    )
  }

  private func unproject(_ point: CGPoint) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(
      latitude: origin.latitude - Double(point.y - reticle.y) / pointsPerDegree,
      longitude: origin.longitude + Double(point.x - reticle.x) / pointsPerDegree
    )
  }

  private func waypoint(_ id: String, dx: CGFloat, dy: CGFloat = 0) -> WaypointVisualState {
    WaypointVisualState(
      id: id,
      name: id,
      coordinate: unproject(CGPoint(x: reticle.x + dx, y: reticle.y + dy)),
      colorHex: "#00AAFF"
    )
  }

  private func routePoint(_ id: String, dx: CGFloat, dy: CGFloat = 0) -> RoutePoint {
    RoutePoint(
      id: id,
      coordinate: unproject(CGPoint(x: reticle.x + dx, y: reticle.y + dy))
    )
  }

  private func visibleRoute(id: String = "route-1", points: [RoutePoint]) -> Route {
    Route(id: id, name: id, isVisible: true, points: points)
  }

  func testAttachWhenWithinSnapRadius() {
    let wp = waypoint("wp-1", dx: 10, dy: 5) // dist ~11.18 <= 16

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [wp]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .waypoint("wp-1"))
    XCTAssertEqual(result?.resolvedWaypointID, "wp-1")
    XCTAssertEqual(result?.coordinate.latitude ?? 0, wp.coordinate.latitude, accuracy: 1e-9)
    XCTAssertEqual(result?.coordinate.longitude ?? 0, wp.coordinate.longitude, accuracy: 1e-9)
    XCTAssertEqual(result?.visualOffset.width ?? 0, 10, accuracy: 0.001)
    XCTAssertEqual(result?.visualOffset.height ?? 0, 5, accuracy: 0.001)
  }

  func testDoesNotAttachOutsideSnapRadius() {
    let wp = waypoint("wp-1", dx: 17, dy: 0) // dist 17 > 16

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [wp]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertNil(result)
  }

  func testHysteresisKeepsLockUntilDetachRadiusExceeded() {
    let withinHysteresis = waypoint("wp-1", dx: 20, dy: 0) // dist 20: > 16 attach, <= 22 detach

    let kept = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [withinHysteresis]),
      currentlySnappedTarget: .waypoint("wp-1"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(kept?.target, .waypoint("wp-1"))
    XCTAssertEqual(kept?.visualOffset.width ?? 0, 20, accuracy: 0.001)

    let beyondHysteresis = waypoint("wp-1", dx: 23, dy: 0) // dist 23 > 22 detach

    let detached = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [beyondHysteresis]),
      currentlySnappedTarget: .waypoint("wp-1"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertNil(detached)
  }

  func testSelectsClosestWaypointWhenMultipleWithinAttachRadius() {
    let farWP = waypoint("wp-far", dx: 14, dy: 0) // dist 14
    let nearWP = waypoint("wp-near", dx: 5, dy: 0) // dist 5

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [farWP, nearWP]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .waypoint("wp-near"))
  }

  func testDoesNotTransferLockWhenOtherWaypointIsWithinHysteresisMargin() {
    let currentWP = waypoint("wp-current", dx: 15, dy: 0) // dist 15 (locked)
    let slightlyCloserWP = waypoint("wp-neighbor", dx: 11, dy: 0) // dist 11: 11 + 6 = 17 >= 15 -> must NOT steal lock

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [currentWP, slightlyCloserWP]),
      currentlySnappedTarget: .waypoint("wp-current"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .waypoint("wp-current"))
  }

  func testTransfersLockToCloserWaypointInsideAttachRadius() {
    let currentWP = waypoint("wp-current", dx: 18, dy: 0) // dist 18 (inside hysteresis)
    let closerWP = waypoint("wp-closer", dx: 4, dy: 0) // dist 4: 4 + 6 = 10 < 18 -> decisively closer

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [currentWP, closerWP]),
      currentlySnappedTarget: .waypoint("wp-current"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .waypoint("wp-closer"))
  }

  func testSnapResultIsAlignedOnlyWhenTheReticleIsOnTheWaypoint() {
    func snap(dx: CGFloat) -> WaypointSnapResult? {
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        source: WaypointSnapSource(visibleWaypoints: [waypoint("wp", dx: dx)]),
        currentlySnappedTarget: nil,
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )
    }

    XCTAssertEqual(snap(dx: 0)?.isAligned, true)
    // A quarter of a point: below what a pixel can show.
    XCTAssertEqual(snap(dx: 0.25)?.isAligned, true)
    // 10 pt away: attached, but the map still has to be pulled onto it.
    XCTAssertEqual(snap(dx: 10)?.isAligned, false)
  }

  // MARK: - Holding (zoom, programmatic move, session start): keep, never pull

  private func holding(
    attachedTarget: MagneticSnapTarget?,
    waypoints: [WaypointVisualState]
  ) -> WaypointSnapResult? {
    WaypointMagneticSnap.evaluateHolding(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: waypoints),
      attachedTarget: attachedTarget,
      isGloveMode: false,
      project: project,
      unproject: unproject
    )
  }

  func testHoldingKeepsTheAttachedWaypointWithinTheDetachRadius() {
    // 20 pt: beyond the 16 pt attach radius, inside 16 + 6 = 22 pt.
    XCTAssertEqual(holding(attachedTarget: .waypoint("held"), waypoints: [waypoint("held", dx: 20)])?.target, .waypoint("held"))
    // 25 pt: released.
    XCTAssertNil(holding(attachedTarget: .waypoint("held"), waypoints: [waypoint("held", dx: 25)]))
  }

  func testHoldingNeverAcquiresAWaypointFromADistance() {
    // 10 pt away, well inside the attach radius: a user pan would attach it, a zoom or a programmatic move must not.
    XCTAssertNil(holding(attachedTarget: nil, waypoints: [waypoint("near", dx: 10)]))
    // Not even when another waypoint is attached but gone: no hand-over to the neighbor.
    XCTAssertNil(holding(attachedTarget: .waypoint("gone"), waypoints: [waypoint("near", dx: 10)]))
  }

  func testHoldingAttachesAWaypointTheCrosshairIsAlreadyExactlyOn() {
    XCTAssertEqual(holding(attachedTarget: nil, waypoints: [waypoint("on-top", dx: 0.3)])?.target, .waypoint("on-top"))
    XCTAssertNil(holding(attachedTarget: nil, waypoints: [waypoint("almost", dx: 1.5)]))
  }

  func testHoldingPrefersTheAttachedWaypointOverACloserNeighbor() {
    let result = holding(attachedTarget: .waypoint("held"), waypoints: [waypoint("held", dx: 12), waypoint("closer", dx: 5)])
    XCTAssertEqual(result?.target, .waypoint("held"))
  }

  func testRoutePointCandidateSnapsWithRoutePointTargetAndNilResolvedWaypointID() {
    let rp = routePoint("rp-1", dx: 8, dy: 0)
    let route = visibleRoute(points: [rp, routePoint("rp-far", dx: 300, dy: 0)])

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [], routes: [route]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .routePoint("rp-1"))
    XCTAssertNil(result?.resolvedWaypointID)
    XCTAssertEqual(result?.coordinate.latitude ?? 0, rp.coordinate.latitude, accuracy: 1e-9)
    XCTAssertEqual(result?.coordinate.longitude ?? 0, rp.coordinate.longitude, accuracy: 1e-9)
  }

  func testHysteresisBetweenLockedRoutePointAndNeighboringWaypoint() {
    let lockedRP = routePoint("rp-1", dx: 15, dy: 0) // dist 15
    let route = visibleRoute(points: [lockedRP, routePoint("rp-far", dx: 300, dy: 0)])
    let slightlyCloserWP = waypoint("wp-1", dx: 11, dy: 0) // dist 11: 11 + 6 = 17 >= 15 -> keeps route point lock

    let kept = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [slightlyCloserWP], routes: [route]),
      currentlySnappedTarget: .routePoint("rp-1"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )
    XCTAssertEqual(kept?.target, .routePoint("rp-1"))
    XCTAssertNil(kept?.resolvedWaypointID)

    let decisivelyCloserWP = waypoint("wp-1", dx: 4, dy: 0) // dist 4: 4 + 6 = 10 < 15 -> transfers lock to waypoint

    let transferred = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [decisivelyCloserWP], routes: [route]),
      currentlySnappedTarget: .routePoint("rp-1"),
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )
    XCTAssertEqual(transferred?.target, .waypoint("wp-1"))
    XCTAssertEqual(transferred?.resolvedWaypointID, "wp-1")
  }

  func testVisibleWaypointWinsTieOverCoincidentRoutePoint() {
    let visibleWP = waypoint("wp-shared", dx: 0, dy: 0)
    let freeRoutePointAtSameSpot = RoutePoint(id: "rp-coincident", coordinate: visibleWP.coordinate)
    let route = visibleRoute(points: [freeRoutePointAtSameSpot, routePoint("rp-2", dx: 300, dy: 0)])

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [visibleWP], routes: [route]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    XCTAssertEqual(result?.target, .waypoint("wp-shared"))
    XCTAssertEqual(result?.resolvedWaypointID, "wp-shared")
  }
}

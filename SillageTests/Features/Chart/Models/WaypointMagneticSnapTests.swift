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

  func testAttachWhenWithinSnapRadius() {
    let wpCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let candidate = WaypointSnapCandidate(
      id: "wp-1",
      coordinate: wpCoord,
      screenPoint: CGPoint(x: 210, y: 305) // dist ~11.18 <= 16
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [candidate],
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .waypoint("wp-1"))
    XCTAssertEqual(result?.resolvedWaypointID, "wp-1")
    XCTAssertEqual(result?.coordinate.latitude, wpCoord.latitude)
    XCTAssertEqual(result?.coordinate.longitude, wpCoord.longitude)
    XCTAssertEqual(result?.visualOffset.width ?? 0, 10, accuracy: 0.001)
    XCTAssertEqual(result?.visualOffset.height ?? 0, 5, accuracy: 0.001)
  }

  func testDoesNotAttachOutsideSnapRadius() {
    let candidate = WaypointSnapCandidate(
      id: "wp-1",
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      screenPoint: CGPoint(x: 217, y: 300) // dist 17 > 16
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [candidate],
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertNil(result)
  }

  func testHysteresisKeepsLockUntilDetachRadiusExceeded() {
    let wpCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let withinHysteresis = WaypointSnapCandidate(
      id: "wp-1",
      coordinate: wpCoord,
      screenPoint: CGPoint(x: 220, y: 300) // dist 20: > 16 attach, <= 22 detach
    )

    let kept = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [withinHysteresis],
      currentlySnappedTarget: .waypoint("wp-1"),
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(kept?.target, .waypoint("wp-1"))
    XCTAssertEqual(kept?.visualOffset.width ?? 0, 20, accuracy: 0.001)

    let beyondHysteresis = WaypointSnapCandidate(
      id: "wp-1",
      coordinate: wpCoord,
      screenPoint: CGPoint(x: 223, y: 300) // dist 23 > 22 detach
    )

    let detached = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [beyondHysteresis],
      currentlySnappedTarget: .waypoint("wp-1"),
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertNil(detached)
  }

  func testSelectsClosestWaypointWhenMultipleWithinAttachRadius() {
    let farCandidate = WaypointSnapCandidate(
      id: "wp-far",
      coordinate: CLLocationCoordinate2D(latitude: 47.01, longitude: -3.01),
      screenPoint: CGPoint(x: 214, y: 300) // dist 14
    )
    let nearCandidate = WaypointSnapCandidate(
      id: "wp-near",
      coordinate: CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02),
      screenPoint: CGPoint(x: 205, y: 300) // dist 5
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [farCandidate, nearCandidate],
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .waypoint("wp-near"))
  }

  func testDoesNotTransferLockWhenOtherWaypointIsWithinHysteresisMargin() {
    let currentCandidate = WaypointSnapCandidate(
      id: "wp-current",
      coordinate: CLLocationCoordinate2D(latitude: 47.01, longitude: -3.01),
      screenPoint: CGPoint(x: 215, y: 300) // dist 15 (locked)
    )
    let slightlyCloserCandidate = WaypointSnapCandidate(
      id: "wp-neighbor",
      coordinate: CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02),
      screenPoint: CGPoint(x: 211, y: 300) // dist 11: 11 + 6 = 17 >= 15 -> must NOT steal lock
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [currentCandidate, slightlyCloserCandidate],
      currentlySnappedTarget: .waypoint("wp-current"),
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .waypoint("wp-current"))
  }

  func testTransfersLockToCloserWaypointInsideAttachRadius() {
    let currentCandidate = WaypointSnapCandidate(
      id: "wp-current",
      coordinate: CLLocationCoordinate2D(latitude: 47.01, longitude: -3.01),
      screenPoint: CGPoint(x: 218, y: 300) // dist 18 (inside hysteresis)
    )
    let closerCandidate = WaypointSnapCandidate(
      id: "wp-closer",
      coordinate: CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02),
      screenPoint: CGPoint(x: 204, y: 300) // dist 4: 4 + 6 = 10 < 18 -> decisively closer
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [currentCandidate, closerCandidate],
      currentlySnappedTarget: .waypoint("wp-current"),
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .waypoint("wp-closer"))
  }

  func testSnapResultIsAlignedOnlyWhenTheReticleIsOnTheWaypoint() {
    let coordinate = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    func snap(at point: CGPoint) -> WaypointSnapResult? {
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        candidates: [WaypointSnapCandidate(id: "wp", coordinate: coordinate, screenPoint: point)],
        currentlySnappedTarget: nil,
        attachRadius: 16,
        detachHysteresis: 6
      )
    }

    XCTAssertEqual(snap(at: reticle)?.isAligned, true)
    // A quarter of a point: below what a pixel can show.
    XCTAssertEqual(snap(at: CGPoint(x: 200.25, y: 300))?.isAligned, true)
    // 10 pt away: attached, but the map still has to be pulled onto it.
    XCTAssertEqual(snap(at: CGPoint(x: 210, y: 300))?.isAligned, false)
  }

  // MARK: - Holding (zoom, programmatic move, session start): keep, never pull

  private func holding(
    attachedTarget: MagneticSnapTarget?,
    candidates: [WaypointSnapCandidate]
  ) -> WaypointSnapResult? {
    WaypointMagneticSnap.evaluateHolding(
      reticlePoint: reticle,
      candidates: candidates,
      attachedTarget: attachedTarget,
      isGloveMode: false
    )
  }

  private func candidate(_ id: String, dx: CGFloat, dy: CGFloat = 0) -> WaypointSnapCandidate {
    WaypointSnapCandidate(
      id: id,
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      screenPoint: CGPoint(x: reticle.x + dx, y: reticle.y + dy)
    )
  }

  func testHoldingKeepsTheAttachedWaypointWithinTheDetachRadius() {
    // 20 pt: beyond the 16 pt attach radius, inside 16 + 6 = 22 pt.
    XCTAssertEqual(holding(attachedTarget: .waypoint("held"), candidates: [candidate("held", dx: 20)])?.target, .waypoint("held"))
    // 25 pt: released.
    XCTAssertNil(holding(attachedTarget: .waypoint("held"), candidates: [candidate("held", dx: 25)]))
  }

  func testHoldingNeverAcquiresAWaypointFromADistance() {
    // 10 pt away, well inside the attach radius: a user pan would attach it, a zoom or a programmatic move must not.
    XCTAssertNil(holding(attachedTarget: nil, candidates: [candidate("near", dx: 10)]))
    // Not even when another waypoint is attached but gone: no hand-over to the neighbor.
    XCTAssertNil(holding(attachedTarget: .waypoint("gone"), candidates: [candidate("near", dx: 10)]))
  }

  func testHoldingAttachesAWaypointTheCrosshairIsAlreadyExactlyOn() {
    XCTAssertEqual(holding(attachedTarget: nil, candidates: [candidate("on-top", dx: 0.3)])?.target, .waypoint("on-top"))
    XCTAssertNil(holding(attachedTarget: nil, candidates: [candidate("almost", dx: 1.5)]))
  }

  func testHoldingPrefersTheAttachedWaypointOverACloserNeighbor() {
    let result = holding(attachedTarget: .waypoint("held"), candidates: [candidate("held", dx: 12), candidate("closer", dx: 5)])
    XCTAssertEqual(result?.target, .waypoint("held"))
  }

  func testRoutePointCandidateSnapsWithRoutePointTargetAndNilResolvedWaypointID() {
    let routePointCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -3.05)
    let candidate = WaypointSnapCandidate(
      target: .routePoint("rp-1"),
      coordinate: routePointCoord,
      screenPoint: CGPoint(x: 208, y: 300)
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [candidate],
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .routePoint("rp-1"))
    XCTAssertNil(result?.resolvedWaypointID)
    XCTAssertEqual(result?.coordinate.latitude, routePointCoord.latitude)
    XCTAssertEqual(result?.coordinate.longitude, routePointCoord.longitude)
  }

  func testHysteresisBetweenLockedRoutePointAndNeighboringWaypoint() {
    let lockedRoutePoint = WaypointSnapCandidate(
      target: .routePoint("rp-1"),
      coordinate: CLLocationCoordinate2D(latitude: 47.01, longitude: -3.01),
      screenPoint: CGPoint(x: 215, y: 300) // dist 15
    )
    let slightlyCloserWaypoint = WaypointSnapCandidate(
      target: .waypoint("wp-1"),
      coordinate: CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02),
      screenPoint: CGPoint(x: 211, y: 300) // dist 11: 11 + 6 = 17 >= 15 -> keeps route point lock
    )

    let kept = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [slightlyCloserWaypoint, lockedRoutePoint],
      currentlySnappedTarget: .routePoint("rp-1"),
      attachRadius: 16,
      detachHysteresis: 6
    )
    XCTAssertEqual(kept?.target, .routePoint("rp-1"))
    XCTAssertNil(kept?.resolvedWaypointID)

    let decisivelyCloserWaypoint = WaypointSnapCandidate(
      target: .waypoint("wp-1"),
      coordinate: CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02),
      screenPoint: CGPoint(x: 204, y: 300) // dist 4: 4 + 6 = 10 < 15 -> transfers lock to waypoint
    )

    let transferred = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: [decisivelyCloserWaypoint, lockedRoutePoint],
      currentlySnappedTarget: .routePoint("rp-1"),
      attachRadius: 16,
      detachHysteresis: 6
    )
    XCTAssertEqual(transferred?.target, .waypoint("wp-1"))
    XCTAssertEqual(transferred?.resolvedWaypointID, "wp-1")
  }

  func testVisibleWaypointWinsTieOverCoincidentRoutePoint() {
    let sharedCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let visibleWP = WaypointVisualState(
      id: "wp-shared",
      name: "Buoy",
      coordinate: sharedCoord,
      colorHex: "#00AAFF"
    )
    let freeRoutePointAtSameSpot = RoutePoint(id: "rp-coincident", coordinate: sharedCoord)
    let route = Route(
      id: "route-1",
      name: "Passage",
      isVisible: true,
      points: [freeRoutePointAtSameSpot, RoutePoint(id: "rp-2", coordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.2))]
    )

    let candidates = WaypointMagneticSnap.makeCandidates(
      visibleWaypoints: [visibleWP],
      activeTarget: nil,
      routes: [route],
      activeRouteID: nil,
      draftWaypointID: nil,
      southWest: CLLocationCoordinate2D(latitude: 46.5, longitude: -3.5),
      northEast: CLLocationCoordinate2D(latitude: 47.5, longitude: -2.5),
      project: { coord in
        CGPoint(
          x: reticle.x + (coord.longitude - sharedCoord.longitude) * 1000,
          y: reticle.y + (coord.latitude - sharedCoord.latitude) * 1000
        )
      }
    )

    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      candidates: candidates,
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6
    )

    XCTAssertEqual(result?.target, .waypoint("wp-shared"))
    XCTAssertEqual(result?.resolvedWaypointID, "wp-shared")
  }
}

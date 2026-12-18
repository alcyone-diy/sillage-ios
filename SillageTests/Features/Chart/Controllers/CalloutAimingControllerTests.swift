//
//  CalloutAimingControllerTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("CalloutAimingController & WaypointMagneticSnap Candidate Tests")
struct CalloutAimingControllerTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)

  private func makeSUT() -> (
    sut: CalloutAimingController,
    styleSynchronizer: MapStyleStateSynchronizer,
    cameraController: MapCameraController,
    calloutViewModel: MapCalloutViewModel
  ) {
    let sync = MapStyleStateSynchronizer()
    let camera = MapCameraController()
    let sut = CalloutAimingController(styleSynchronizer: sync, cameraController: camera)
    let calloutVM = MapCalloutViewModel()
    return (sut, sync, camera, calloutVM)
  }

  // MARK: - 6pt Long-Press Tremor Threshold

  @Test("Long-press drag threshold ignores < 6pt finger micro-tremors and latches once >= 6pt is reached")
  func longPressDragThresholdRejectsMicroTremorsThenLatches() {
    let (sut, _, _, _) = makeSUT()
    let start = CGPoint(x: 200, y: 300)
    sut.beginLongPressSession(at: start)

    #expect(sut.isLongPressActive == true)
    #expect(sut.hasDraggedDuringLongPress == false)

    // Sub-threshold finger micro-tremors (e.g. 3pt, 5.9pt) must be ignored to protect Glove Mode waypoint lock
    #expect(sut.acceptLongPressDragSample(at: CGPoint(x: 203, y: 304)) == false) // 5.0pt < 6.0pt
    #expect(sut.hasDraggedDuringLongPress == false)

    // Crossing >= 6pt latches `hasDraggedDuringLongPress`
    #expect(sut.acceptLongPressDragSample(at: CGPoint(x: 206, y: 300)) == true) // 6.0pt
    #expect(sut.hasDraggedDuringLongPress == true)

    // Once latched as an intentional drag, even fine positioning near the start point is accepted
    #expect(sut.acceptLongPressDragSample(at: CGPoint(x: 201, y: 300)) == true)
  }

  // MARK: - Re-entrancy Guard (`isStartingMagneticRecenter`) & Cancellation Cleanup

  @Test("performMagneticRecenter blocks synchronous re-entrant regionDidChange while allowing final arrival callback")
  func performMagneticRecenterSynchronousReentrancyGuard() {
    let (sut, _, _, calloutVM) = makeSUT()
    calloutVM.beginAiming(at: Self.laRochelle, waypointID: "wp-1", needsCentering: false)

    var canProcessDuringSynchronousCancellationCallback = true

    sut.performMagneticRecenter {
      // Simulate MapLibre's synchronous re-entrant `regionDidChangeWith` fired inside `setCenter(..., animated: true)`
      // when cancelling ongoing pan deceleration inertia:
      #expect(sut.isStartingMagneticRecenter == true)
      canProcessDuringSynchronousCancellationCallback = sut.shouldProcessRegionDidChange(
        calloutViewModel: calloutVM,
        isMeasureActive: false
      )
    }

    #expect(canProcessDuringSynchronousCancellationCallback == false)
    // Immediately after stack frame unwinds (`defer`), `isStartingMagneticRecenter` is cleared while `isMagneticRecentering` stays active
    #expect(sut.isStartingMagneticRecenter == false)
    #expect(sut.isMagneticRecentering == true)
    #expect(
      sut.shouldProcessRegionDidChange(calloutViewModel: calloutVM, isMeasureActive: false) == true
    )
  }

  @Test("performCalloutRestore blocks synchronous re-entrant regionDidChange while allowing final arrival callback")
  func performCalloutRestoreSynchronousReentrancyGuard() {
    let (sut, _, _, calloutVM) = makeSUT()
    calloutVM.beginAiming(at: Self.laRochelle, waypointID: "wp-1", needsCentering: true)

    var canProcessDuringSynchronousCancellationCallback = true

    sut.performCalloutRestore {
      #expect(sut.isStartingCalloutRestore == true)
      canProcessDuringSynchronousCancellationCallback = sut.shouldProcessRegionDidChange(
        calloutViewModel: calloutVM,
        isMeasureActive: false
      )
    }

    #expect(canProcessDuringSynchronousCancellationCallback == false)
    #expect(sut.isStartingCalloutRestore == false)
    #expect(
      sut.shouldProcessRegionDidChange(calloutViewModel: calloutVM, isMeasureActive: false) == true
    )
  }

  @Test("cancelLongPressSession cleans up controller flags, aiming preview, and GPU aiming coordinate in synchronizer")
  func cancelLongPressSessionFullCleanup() {
    let (sut, sync, _, calloutVM) = makeSUT()

    // Seed synchronizer snapshot and active aiming preview
    let baseline = MapStyleSnapshot(
      chartSource: .openSeaMap,
      isOpenSeaMapOverlayEnabled: false,
      marineTheme: .standard,
      offlineMask: nil,
      offlineHighlight: nil,
      offlineSelectionBounds: nil,
      gpsAccuracy: nil,
      savedTrack: nil,
      activeTrack: ActiveTrackFingerprint(),
      bearingLine: nil,
      measureState: .inactive,
      measureActivePin: .end,
      visibleWaypoints: [],
      goToWaypoint: nil,
      anchor: nil,
      headingVector: nil,
      vessel: nil,
      isDataStale: false,
      aimingCoordinate: Self.ileDeRe
    )
    _ = sync.computeDirtyDomains(for: baseline, forceAll: false)

    sut.beginLongPressSession(at: CGPoint(x: 150, y: 250))
    _ = sut.acceptLongPressDragSample(at: CGPoint(x: 170, y: 250))
    calloutVM.startAimingPreview(at: Self.ileDeRe, waypointID: "wp-re")

    #expect(sut.isLongPressActive == true)
    #expect(sut.hasDraggedDuringLongPress == true)
    #expect(calloutVM.isCalloutVisible == true)
    #expect(sync.lastSnapshot?.aimingCoordinate == Self.ileDeRe)

    sut.cancelLongPressSession(calloutViewModel: calloutVM, style: nil)

    #expect(sut.isLongPressActive == false)
    #expect(sut.hasDraggedDuringLongPress == false)
    #expect(calloutVM.isCalloutVisible == false)
    #expect(calloutVM.aimingCoordinate == nil)
    #expect(sync.lastSnapshot?.aimingCoordinate == nil)
  }

  // MARK: - Zoom Retention & Candidate Filtering

  @Test("evaluateRetention retains locked target within detach radius and drops beyond")
  func lockedWaypointRetentionDuringZoom() {
    let reticle = CGPoint(x: 200, y: 320)

    let retained = WaypointMagneticSnap.evaluateRetention(
      reticlePoint: reticle,
      targetScreenPoint: CGPoint(x: 215, y: 320), // 15pt <= 22pt detach radius
      target: .waypoint("wp-1"),
      coordinate: Self.laRochelle,
      detachRadius: 22.0
    )
    #expect(retained?.target == .waypoint("wp-1"))
    #expect(retained?.resolvedWaypointID == "wp-1")
    #expect(retained?.visualOffset == CGSize(width: 15, height: 0))

    let retainedRoutePoint = WaypointMagneticSnap.evaluateRetention(
      reticlePoint: reticle,
      targetScreenPoint: CGPoint(x: 210, y: 320),
      target: .routePoint("rp-1"),
      coordinate: Self.ileDeRe,
      detachRadius: 22.0
    )
    #expect(retainedRoutePoint?.target == .routePoint("rp-1"))
    #expect(retainedRoutePoint?.resolvedWaypointID == nil)

    let detached = WaypointMagneticSnap.evaluateRetention(
      reticlePoint: reticle,
      targetScreenPoint: CGPoint(x: 225, y: 320), // 25pt > 22pt detach radius
      target: .waypoint("wp-1"),
      coordinate: Self.laRochelle,
      detachRadius: 22.0
    )
    #expect(detached == nil)
  }

  @Test("shouldSuppressCalloutForDraft suppresses callout when draft sits on a route point and allows closer separate targets")
  func draftWaypointSuppressionAgainstRoutePoint() {
    let routeHitSameSpot = WaypointSnapResult(
      target: .routePoint("rp-1"),
      coordinate: Self.laRochelle,
      visualOffset: CGSize(width: 4, height: 3) // dist 5
    )
    let closerWaypoint = WaypointSnapResult(
      target: .waypoint("wp-near"),
      coordinate: Self.ileDeRe,
      visualOffset: CGSize(width: 2, height: 0) // dist 2
    )

    // No draft touched -> never suppress
    #expect(CalloutAimingController.shouldSuppressCalloutForDraft(draftDistance: nil, hit: routeHitSameSpot) == false)
    // Draft touched on open water -> suppress
    #expect(CalloutAimingController.shouldSuppressCalloutForDraft(draftDistance: 5, hit: nil) == true)
    // Draft placed directly on top of a route point (same distance) -> suppress
    #expect(CalloutAimingController.shouldSuppressCalloutForDraft(draftDistance: 5, hit: routeHitSameSpot) == true)
    // Another target strictly closer to the user's finger than the draft -> do not suppress
    #expect(CalloutAimingController.shouldSuppressCalloutForDraft(draftDistance: 5, hit: closerWaypoint) == false)
  }

  @Test("WaypointMagneticSnap.evaluate excludes drafts, avoids double-projecting GoTo duplicates, and supports antimeridian bounds")
  func candidateFilteringAndAntimeridianSupport() {
    let reticle = CGPoint(x: 200, y: 300)
    // Bijective antimeridian projection centered on (-17.8, 180.0) at 100 pt/deg
    let scale: Double = 100.0
    let centerLat: CLLocationDegrees = -17.8
    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      let wrappedDeltaLon = coord.longitude >= 0 ? (coord.longitude - 180.0) : (coord.longitude + 180.0)
      return CGPoint(
        x: reticle.x + wrappedDeltaLon * scale,
        y: reticle.y - (coord.latitude - centerLat) * scale
      )
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      let deltaLon = Double(pt.x - reticle.x) / scale
      let lon = deltaLon < 0 ? (180.0 + deltaLon) : (-180.0 + deltaLon)
      let lat = centerLat - Double(pt.y - reticle.y) / scale
      return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    let wpEast = WaypointVisualState(
      id: "wp-east",
      name: "Fiji East",
      coordinate: CLLocationCoordinate2D(latitude: -17.8, longitude: 179.90), // -10 pt from reticle
      colorHex: "#00AAFF"
    )
    let wpDraft = WaypointVisualState(
      id: "wp-draft",
      name: "Draft",
      coordinate: CLLocationCoordinate2D(latitude: -17.8, longitude: -179.99), // +1 pt (would win if not excluded)
      colorHex: "#FFAA00",
      isDraft: true
    )
    let wpGoToWest = WaypointVisualState(
      id: "wp-west",
      name: "Samoa West",
      coordinate: CLLocationCoordinate2D(latitude: -17.8, longitude: -179.95), // +5 pt from reticle
      colorHex: "#FF00FF"
    )

    var projectedWestCount = 0
    let countedProject: (CLLocationCoordinate2D) -> CGPoint = { coord in
      if coord == wpGoToWest.coordinate { projectedWestCount += 1 }
      return project(coord)
    }

    let source = WaypointSnapSource(
      visibleWaypoints: [wpEast, wpDraft, wpGoToWest],
      activeTarget: .goToWaypoint(wpGoToWest), // duplicate of wpGoToWest in visibleWaypoints
      draftWaypointID: nil
    )

    let hit = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: source,
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: countedProject,
      unproject: unproject
    )

    // Draft at +1 pt is excluded; Samoa West at +5 pt beats Fiji East at -10 pt and is projected strictly once
    #expect(hit?.target == .waypoint("wp-west"))
    #expect(projectedWestCount == 1)

    // Moving reticle over Fiji East (+179.90°) snaps to the east side of the antimeridian
    let eastHit = WaypointMagneticSnap.evaluate(
      reticlePoint: project(wpEast.coordinate),
      source: source,
      currentlySnappedTarget: nil,
      attachRadius: 4,
      detachHysteresis: 0,
      project: project,
      unproject: unproject
    )
    #expect(eastHit?.target == .waypoint("wp-east"))
  }

  @Test("WaypointMagneticSnap.evaluate includes visible and active route points, excludes hidden inactive routes, and deduplicates linked visible waypoints")
  func routePointCandidateFilteringAndDeduplication() {
    let origin = CLLocationCoordinate2D(latitude: 46.20, longitude: -1.19)
    let originPt = CGPoint(x: 200, y: 300)
    let scale: Double = 10_000.0
    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      CGPoint(
        x: originPt.x + (coord.longitude - origin.longitude) * scale,
        y: originPt.y - (coord.latitude - origin.latitude) * scale
      )
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      CLLocationCoordinate2D(
        latitude: origin.latitude - Double(pt.y - originPt.y) / scale,
        longitude: origin.longitude + Double(pt.x - originPt.x) / scale
      )
    }

    let visibleWP = WaypointVisualState(
      id: "wp-visible",
      name: "Visible WP",
      coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.15),
      colorHex: "#00AAFF"
    )
    let goToWP = WaypointVisualState(
      id: "wp-goto",
      name: "Hidden GoTo WP",
      coordinate: CLLocationCoordinate2D(latitude: 46.17, longitude: -1.16),
      colorHex: "#FF00FF"
    )
    let linkedHiddenCoord = CLLocationCoordinate2D(latitude: 46.18, longitude: -1.17)
    let freeCoord = CLLocationCoordinate2D(latitude: 46.19, longitude: -1.18)
    let activeHiddenCoord = CLLocationCoordinate2D(latitude: 46.20, longitude: -1.19)
    let inactiveHiddenCoord = CLLocationCoordinate2D(latitude: 46.22, longitude: -1.21)

    let visibleRoute = Route(
      id: "route-visible",
      name: "Visible Route",
      isVisible: true,
      points: [
        RoutePoint(id: "rp-linked-visible", name: "Visible WP", coordinate: visibleWP.coordinate, waypointID: visibleWP.id),
        RoutePoint(id: "rp-linked-goto", name: "Hidden GoTo WP", coordinate: goToWP.coordinate, waypointID: goToWP.id),
        RoutePoint(id: "rp-linked-hidden", name: "Hidden WP", coordinate: linkedHiddenCoord, waypointID: "wp-hidden"),
        RoutePoint(id: "rp-free", coordinate: freeCoord)
      ]
    )
    let hiddenActiveRoute = Route(
      id: "route-active-hidden",
      name: "Active Hidden Route",
      isVisible: false,
      points: [
        RoutePoint(id: "rp-active-1", coordinate: activeHiddenCoord),
        RoutePoint(id: "rp-active-2", coordinate: CLLocationCoordinate2D(latitude: 46.21, longitude: -1.20))
      ]
    )
    let hiddenInactiveRoute = Route(
      id: "route-hidden",
      name: "Hidden Route",
      isVisible: false,
      points: [
        RoutePoint(id: "rp-hidden-1", coordinate: inactiveHiddenCoord),
        RoutePoint(id: "rp-hidden-2", coordinate: CLLocationCoordinate2D(latitude: 46.23, longitude: -1.22))
      ]
    )

    let source = WaypointSnapSource(
      visibleWaypoints: [visibleWP],
      activeTarget: .goToWaypoint(goToWP),
      routes: [visibleRoute, hiddenActiveRoute, hiddenInactiveRoute],
      activeRouteID: hiddenActiveRoute.id,
      draftWaypointID: nil
    )

    func snapAt(_ coord: CLLocationCoordinate2D) -> MagneticSnapTarget? {
      WaypointMagneticSnap.evaluate(
        reticlePoint: project(coord),
        source: source,
        currentlySnappedTarget: nil,
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )?.target
    }

    // Linked to visible waypoint -> covered by saved `.waypoint`
    #expect(snapAt(visibleWP.coordinate) == .waypoint("wp-visible"))
    // Linked to GoTo waypoint -> covered by saved `.waypoint`
    #expect(snapAt(goToWP.coordinate) == .waypoint("wp-goto"))
    // Linked to hidden non-GoTo waypoint -> snaps as `.routePoint`
    #expect(snapAt(linkedHiddenCoord) == .routePoint("rp-linked-hidden"))
    // Free route point -> snaps as `.routePoint`
    #expect(snapAt(freeCoord) == .routePoint("rp-free"))
    // Hidden active route -> snaps as `.routePoint`
    #expect(snapAt(activeHiddenCoord) == .routePoint("rp-active-1"))
    // Hidden inactive route -> excluded
    #expect(snapAt(inactiveHiddenCoord) == nil)
  }

  @Test("WaypointMagneticSnap.evaluate excludes goToWaypoint when it represents an active route target")
  func activeRouteTargetIsNotEmittedAsSavedWaypoint() {
    let targetCoord = CLLocationCoordinate2D(latitude: 46.20, longitude: -1.19)
    let originPt = CGPoint(x: 200, y: 300)
    let scale: Double = 10_000.0
    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      CGPoint(
        x: originPt.x + (coord.longitude - targetCoord.longitude) * scale,
        y: originPt.y - (coord.latitude - targetCoord.latitude) * scale
      )
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      CLLocationCoordinate2D(
        latitude: targetCoord.latitude - Double(pt.y - originPt.y) / scale,
        longitude: targetCoord.longitude + Double(pt.x - originPt.x) / scale
      )
    }

    let activeRouteTargetPoint = RoutePoint(id: "rp-target", coordinate: targetCoord)
    let activeRoute = Route(
      id: "route-active",
      name: "Active Route",
      isVisible: false,
      points: [
        activeRouteTargetPoint,
        RoutePoint(id: "rp-next", coordinate: CLLocationCoordinate2D(latitude: 46.21, longitude: -1.20))
      ]
    )
    let routeTargetVisual = WaypointVisualState(
      id: activeRouteTargetPoint.id,
      name: "Point 1",
      coordinate: activeRouteTargetPoint.coordinate,
      colorHex: "#AF52DE"
    )

    let hit = WaypointMagneticSnap.evaluate(
      reticlePoint: project(targetCoord),
      source: WaypointSnapSource(
        visibleWaypoints: [],
        activeTarget: .routePoint(routeTargetVisual),
        routes: [activeRoute],
        activeRouteID: activeRoute.id,
        draftWaypointID: nil
      ),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: project,
      unproject: unproject
    )

    // Must appear strictly as `.routePoint`, never as `.waypoint`
    #expect(hit?.target == .routePoint("rp-target"))
    #expect(hit?.resolvedWaypointID == nil)
  }
}

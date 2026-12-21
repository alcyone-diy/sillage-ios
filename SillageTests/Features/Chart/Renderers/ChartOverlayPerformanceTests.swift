//
//  ChartOverlayPerformanceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation
import Foundation
import MapLibre
import Testing
@testable import Sillage

@MainActor
@Suite("Chart Overlay Render Caches & 120 Hz Magnetic Snap Tests")
struct ChartOverlayPerformanceTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)
  private static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
  private static let accuracy = Measurement<UnitLength>(value: 5, unit: .meters)

  private func makeTrackPoint(offset: TimeInterval, segmentIndex: Int, lat: Double, lon: Double) -> TrackPoint {
    TrackPoint(
      timestamp: Self.baseDate.addingTimeInterval(offset),
      segmentIndex: segmentIndex,
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      horizontalAccuracy: Self.accuracy
    )
  }

  // MARK: - 1. AnchorStyleRenderer.RenderCache Independent Diffing & reloadStyle Reset

  @Test("AnchorStyleRenderer.RenderCache diffs point, radius, swing, and rode dash pattern independently and resets on reloadStyle")
  func anchorRenderCacheDiffsIndependentlyAndResets() {
    var cache = AnchorStyleRenderer.RenderCache()
    let radius30 = Measurement<UnitLength>(value: 30, unit: .meters)
    let radius45 = Measurement<UnitLength>(value: 45, unit: .meters)

    let swing2 = [
      CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520),
      CLLocationCoordinate2D(latitude: 46.1592, longitude: -1.1521)
    ]
    let swing3 = swing2 + [CLLocationCoordinate2D(latitude: 46.1593, longitude: -1.1522)]

    // Initial populate marks all anchor sub-domains dirty
    let armedSwing2 = AnchorVisualState(
      status: .armed,
      pointCoordinate: Self.laRochelle,
      radius: radius30,
      swingCoordinates: swing2
    )
    let initialDirty = cache.computeDirtyDomains(for: armedSwing2)
    #expect(initialDirty == [.point, .radius, .swing, .rode, .rodeDashPattern])

    // Identical state -> completely clean
    #expect(cache.computeDirtyDomains(for: armedSwing2).isEmpty)

    // Appending a swing point -> ONLY `.swing` is dirty (radius 64-pt polygon, point, rode, dash skipped!)
    let armedSwing3 = AnchorVisualState(
      status: .armed,
      pointCoordinate: Self.laRochelle,
      radius: radius30,
      swingCoordinates: swing3
    )
    #expect(cache.computeDirtyDomains(for: armedSwing3) == [.swing])

    // Adjusting anchor radius -> ONLY `.radius` is dirty (swing polyline, point, dash skipped!)
    let armedRadius45 = AnchorVisualState(
      status: .armed,
      pointCoordinate: Self.laRochelle,
      radius: radius45,
      swingCoordinates: swing3
    )
    #expect(cache.computeDirtyDomains(for: armedRadius45) == [.radius])

    // Transitioning `.armed -> .dragging` updates point, radius, swing, and rode dash (armed -> solid)
    let dragging = AnchorVisualState(
      status: .dragging,
      pointCoordinate: Self.laRochelle,
      radius: radius45,
      swingCoordinates: swing3
    )
    #expect(cache.computeDirtyDomains(for: dragging) == [.point, .radius, .swing, .rodeDashPattern])

    // Transitioning `.setup -> .dropped` keeps standard dash pattern -> does NOT mark `.rodeDashPattern` dirty
    let setup = AnchorVisualState(
      status: .setup,
      pointCoordinate: Self.laRochelle,
      radius: radius30,
      swingCoordinates: []
    )
    #expect(cache.computeDirtyDomains(for: setup) == [.point, .radius, .swing, .rodeDashPattern])
    let dropped = AnchorVisualState(
      status: .dropped,
      pointCoordinate: Self.laRochelle,
      radius: radius30,
      swingCoordinates: []
    )
    #expect(cache.computeDirtyDomains(for: dropped) == [.point, .radius])

    // Clearing anchor (`nil`) clears point and radius without touching dash pattern
    #expect(cache.computeDirtyDomains(for: nil) == [.point, .radius])
    #expect(cache.computeDirtyDomains(for: nil).isEmpty)

    // Simulated `reloadStyle`: reset forces a full populate even for the same state
    cache.reset()
    let postReloadDirty = cache.computeDirtyDomains(for: dragging)
    #expect(postReloadDirty == [.point, .radius, .swing, .rode, .rodeDashPattern])
  }

  // MARK: - 2. NavigationStyleRenderer.ActiveTrackPolylineCache

  @Test("ActiveTrackPolylineCache reuses completed historical segment MLNPolyline instances and invalidates on reset, truncation, and clear")
  func activeTrackPolylineCacheReusesCompletedSegmentsAndHandlesEdgeCases() throws {
    let cache = NavigationStyleRenderer.ActiveTrackPolylineCache()

    var liveBuffer: ArraySlice<TrackPoint> = [
      makeTrackPoint(offset: 0, segmentIndex: 0, lat: 46.10, lon: -1.10),
      makeTrackPoint(offset: 1, segmentIndex: 0, lat: 46.11, lon: -1.11)
    ]
    liveBuffer.reserveCapacity(32)
    let initialBufferAddress = liveBuffer.withUnsafeBufferPointer { $0.baseAddress }

    // 1. Single active segment -> MLNPolylineFeature, no completed segments cached yet
    let shape1 = try #require(cache.makeFeature(from: liveBuffer) as? MLNPolylineFeature)
    #expect(shape1.pointCount == 2)
    #expect(cache.completedPolylines.isEmpty)

    // 2. Start segment 1 (single point so far) -> segment 0 completes and is cached!
    liveBuffer.append(makeTrackPoint(offset: 2, segmentIndex: 1, lat: 46.20, lon: -1.20))
    let shape2 = try #require(cache.makeFeature(from: liveBuffer) as? MLNPolylineFeature)
    #expect(shape2.pointCount == 2)
    #expect(cache.completedPolylines.count == 1)
    let cachedSeg0 = try #require(cache.completedPolylines.first)
    #expect(shape2 === cachedSeg0)

    // 3. Append points to segment 1 -> returns MLNMultiPolylineFeature reusing the EXACT cached segment 0 instance
    liveBuffer.append(makeTrackPoint(offset: 3, segmentIndex: 1, lat: 46.21, lon: -1.21))
    let multi1 = try #require(cache.makeFeature(from: liveBuffer) as? MLNMultiPolylineFeature)
    #expect(multi1.polylines.count == 2)
    #expect(multi1.polylines[0] === cachedSeg0)
    #expect(multi1.polylines[1].pointCount == 2)

    liveBuffer.append(makeTrackPoint(offset: 4, segmentIndex: 1, lat: 46.22, lon: -1.22))
    let multi2 = try #require(cache.makeFeature(from: liveBuffer) as? MLNMultiPolylineFeature)
    #expect(multi2.polylines.count == 2)
    #expect(multi2.polylines[0] === cachedSeg0)
    #expect(multi2.polylines[1].pointCount == 3)

    // Verify CoW uniqueness: cache never retained `liveBuffer`, so appends mutated in place at the exact same address!
    let postAppendAddress = liveBuffer.withUnsafeBufferPointer { $0.baseAddress }
    #expect(initialBufferAddress == postAppendAddress)

    // 4. Singleton segment 2 followed by segment 3 -> segment 1 cached, singleton 2 skipped, seg 0 & seg 1 both reused
    liveBuffer.append(makeTrackPoint(offset: 5, segmentIndex: 2, lat: 46.25, lon: -1.25))
    liveBuffer.append(makeTrackPoint(offset: 6, segmentIndex: 3, lat: 46.30, lon: -1.30))
    liveBuffer.append(makeTrackPoint(offset: 7, segmentIndex: 3, lat: 46.31, lon: -1.31))
    let multi3 = try #require(cache.makeFeature(from: liveBuffer) as? MLNMultiPolylineFeature)
    #expect(multi3.polylines.count == 3)
    #expect(multi3.polylines[0] === cachedSeg0)
    let cachedSeg1 = cache.completedPolylines[1]
    #expect(multi3.polylines[1] === cachedSeg1)
    #expect(multi3.polylines[1].pointCount == 3)
    #expect(multi3.polylines[2].pointCount == 2)

    // 5. Simulated `reloadStyle`: `reset()` invalidates cached instances and rebuilds fresh polylines
    cache.reset()
    #expect(cache.completedPolylines.isEmpty)
    let postReload = try #require(cache.makeFeature(from: liveBuffer) as? MLNMultiPolylineFeature)
    #expect(postReload.polylines.count == 3)
    #expect(postReload.polylines[0] !== cachedSeg0)
    #expect(postReload.polylines[1] !== cachedSeg1)

    // 6. Ring-buffer head truncation (`removeFirst()`): seg 0 shrinks to a singleton and is dropped cleanly
    liveBuffer.removeFirst()
    let afterHeadTruncation = try #require(cache.makeFeature(from: liveBuffer) as? MLNMultiPolylineFeature)
    #expect(afterHeadTruncation.polylines.count == 2)
    #expect(afterHeadTruncation.polylines[0].pointCount == 3)
    #expect(afterHeadTruncation.polylines[1].pointCount == 2)

    // 7. Clearing track returns nil and empties cache
    let empty: ArraySlice<TrackPoint> = []
    #expect(cache.makeFeature(from: empty) == nil)
    #expect(cache.completedPolylines.isEmpty)
  }

  // MARK: - 3. WaypointMagneticSnap 4-Corner BBox & Zero-Allocation Streaming Evaluation

  @Test("WaypointMagneticSnap.SearchBounds encloses rotated courseUp reticle corners and culls distant harbor waypoints")
  func rotatedCourseUpFourCornerBBoxAndProjectionCulling() throws {
    let center = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let reticle = CGPoint(x: 200, y: 300)
    let pointsPerDegree: Double = 10_000.0
    // 45° clockwise rotation (`courseUp`) where a naive 2-corner (SW/NE) bbox would collapse along one diagonal
    let angle = Double.pi / 4.0
    let cosA = cos(angle)
    let sinA = sin(angle)

    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      let dx = (coord.longitude - center.longitude) * pointsPerDegree
      let dy = -(coord.latitude - center.latitude) * pointsPerDegree
      let rx = dx * cosA - dy * sinA
      let ry = dx * sinA + dy * cosA
      return CGPoint(x: reticle.x + rx, y: reticle.y + ry)
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      let rx = Double(pt.x - reticle.x)
      let ry = Double(pt.y - reticle.y)
      let dx = rx * cosA + ry * sinA
      let dy = -rx * sinA + ry * cosA
      return CLLocationCoordinate2D(
        latitude: center.latitude - dy / pointsPerDegree,
        longitude: center.longitude + dx / pointsPerDegree
      )
    }

    // Place a target 14 pt straight right of the reticle in rotated screen space (inside 16 pt attach radius)
    let nearCoord = unproject(CGPoint(x: reticle.x + 14, y: reticle.y))
    let nearWP = WaypointVisualState(id: "wp-near", name: "Near", coordinate: nearCoord, colorHex: "#00AAFF")

    // Populate 200 distant harbor waypoints well outside the reticle (100–500 pt away)
    var waypoints: [WaypointVisualState] = [nearWP]
    for i in 1...200 {
      let distantCoord = unproject(CGPoint(x: reticle.x + CGFloat(100 + i * 2), y: reticle.y - CGFloat(80 + i)))
      waypoints.append(
        WaypointVisualState(id: "wp-\(i)", name: "WP \(i)", coordinate: distantCoord, colorHex: "#00AAFF")
      )
    }

    var projectCallCount = 0
    let countedProject: (CLLocationCoordinate2D) -> CGPoint = { coord in
      projectCallCount += 1
      return project(coord)
    }

    let source = WaypointSnapSource(visibleWaypoints: waypoints)
    let result = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: source,
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: countedProject,
      unproject: unproject
    )

    let hit = try #require(result)
    #expect(hit.target == .waypoint("wp-near"))
    #expect(abs(hit.visualOffset.width - 14.0) < 0.01)
    #expect(abs(hit.visualOffset.height) < 0.01)
    // Only the single in-reticle waypoint should have been projected — all 200 distant waypoints were culled!
    #expect(projectCallCount == 1)
  }

  @Test("WaypointMagneticSnap.SearchBounds fails open across the ±180° antimeridian and on invalid corner unprojections")
  func searchBoundsFailsOpenNearAntimeridianAndInvalidCorners() throws {
    let reticle = CGPoint(x: 200, y: 300)

    // 1. Reticle straddling ±180° antimeridian: corners wrap from +179.9° to -179.9°
    let antimeridianBounds = WaypointMagneticSnap.SearchBounds.around(
      reticlePoint: reticle,
      searchRadius: 22,
      unproject: { pt in
        let lon: CLLocationDegrees = pt.x < reticle.x ? 179.9 : -179.9
        let lat: CLLocationDegrees = pt.y < reticle.y ? -17.7 : -17.9
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
      }
    )
    #expect(antimeridianBounds.isUnbounded == false)
    #expect(antimeridianBounds.isLongitudeUnbounded == true)
    #expect(antimeridianBounds.contains(CLLocationCoordinate2D(latitude: -17.8, longitude: 179.95)))
    #expect(antimeridianBounds.contains(CLLocationCoordinate2D(latitude: -17.8, longitude: -179.95)))
    // Latitude culling still rejects far-away latitudes
    #expect(!antimeridianBounds.contains(CLLocationCoordinate2D(latitude: 10.0, longitude: 179.95)))

    // 2. >180° antimeridian span (e.g. 260° centered on 180° -> corners wrap to +50° / -50°, giving lonSpan = 100° < 180°)
    //    `center.longitude` falls outside [-50°, +50°] and forces longitude fail-open instead of keeping the complement hemisphere.
    let wideAntimeridianBounds = WaypointMagneticSnap.SearchBounds.around(
      reticlePoint: reticle,
      searchRadius: 22,
      unproject: { pt in
        let lon: CLLocationDegrees
        if pt.x < reticle.x {
          lon = 50.0
        } else if pt.x > reticle.x {
          lon = -50.0
        } else {
          lon = 180.0
        }
        let lat: CLLocationDegrees = pt.y < reticle.y ? 10.0 : (pt.y > reticle.y ? -10.0 : 0.0)
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
      }
    )
    #expect(wideAntimeridianBounds.isUnbounded == false)
    #expect(wideAntimeridianBounds.isLongitudeUnbounded == true)
    #expect(wideAntimeridianBounds.contains(CLLocationCoordinate2D(latitude: 0.0, longitude: 170.0)))
    #expect(wideAntimeridianBounds.contains(CLLocationCoordinate2D(latitude: 0.0, longitude: -170.0)))
    #expect(!wideAntimeridianBounds.contains(CLLocationCoordinate2D(latitude: 45.0, longitude: 170.0)))

    // 3. Invalid unprojected corner -> fails completely open so no valid target is ever dropped
    let invalidCornerBounds = WaypointMagneticSnap.SearchBounds.around(
      reticlePoint: reticle,
      searchRadius: 22,
      unproject: { _ in kCLLocationCoordinate2DInvalid }
    )
    #expect(invalidCornerBounds.isUnbounded == true)
    #expect(invalidCornerBounds.contains(Self.laRochelle))

    // 4. Streaming evaluation snaps seamlessly to a target across the ±180° antimeridian
    let westOfAntimeridian = CLLocationCoordinate2D(latitude: -17.8, longitude: -179.95)
    let wp = WaypointVisualState(id: "wp-fiji", name: "Fiji", coordinate: westOfAntimeridian, colorHex: "#00AAFF")
    let snap = WaypointMagneticSnap.evaluate(
      reticlePoint: reticle,
      source: WaypointSnapSource(visibleWaypoints: [wp]),
      currentlySnappedTarget: nil,
      attachRadius: 16,
      detachHysteresis: 6,
      project: { _ in CGPoint(x: reticle.x + 8, y: reticle.y) },
      unproject: { pt in
        let lon: CLLocationDegrees = pt.x < reticle.x ? 179.9 : -179.9
        let lat: CLLocationDegrees = pt.y < reticle.y ? -17.7 : -17.9
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
      }
    )
    #expect(snap?.target == .waypoint("wp-fiji"))
  }

  @Test("Zero-allocation streaming evaluate and evaluateHolding match linked-waypoint priority, draft exclusion, and hysteresis")
  func streamingEvaluateAndHoldingParity() throws {
    let origin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let reticle = CGPoint(x: 200, y: 300)
    let scale: Double = 10_000.0

    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      CGPoint(
        x: reticle.x + (coord.longitude - origin.longitude) * scale,
        y: reticle.y - (coord.latitude - origin.latitude) * scale
      )
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      CLLocationCoordinate2D(
        latitude: origin.latitude - Double(pt.y - reticle.y) / scale,
        longitude: origin.longitude + Double(pt.x - reticle.x) / scale
      )
    }

    let coordAt5 = unproject(CGPoint(x: reticle.x + 5, y: reticle.y))
    let coordAt12 = unproject(CGPoint(x: reticle.x + 12, y: reticle.y))
    let coordAt20 = unproject(CGPoint(x: reticle.x + 20, y: reticle.y))

    let visibleWP = WaypointVisualState(id: "wp-vis", name: "Visible", coordinate: coordAt5, colorHex: "#00AAFF")
    let draftWP = WaypointVisualState(id: "wp-draft", name: "Draft", coordinate: origin, colorHex: "#FF9500", isDraft: true)
    let goToWP = WaypointVisualState(id: "wp-goto", name: "GoTo", coordinate: coordAt12, colorHex: "#FF00FF")

    let linkedPoint = RoutePoint(id: "rp-linked", coordinate: coordAt5, waypointID: visibleWP.id)
    let freePoint = RoutePoint(id: "rp-free", coordinate: coordAt20)
    let visibleRoute = Route(id: "route-1", name: "R1", isVisible: true, points: [linkedPoint, freePoint])

    let source = WaypointSnapSource(
      visibleWaypoints: [draftWP, visibleWP],
      activeTarget: .goToWaypoint(goToWP),
      routes: [visibleRoute],
      activeRouteID: nil,
      draftWaypointID: draftWP.id
    )

    // 1. Draft at 0 pt is ignored; visible waypoint at 5 pt wins over its linked route point at the exact same coord
    let hit1 = try #require(
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        source: source,
        currentlySnappedTarget: nil,
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )
    )
    #expect(hit1.target == .waypoint("wp-vis"))

    // 2. Hysteresis retains locked `.routePoint("rp-free")` at 20 pt unless a target is decisively closer (`d + 6 < 20`)
    //    Here `wp-vis` is at 5 pt (5 + 6 = 11 < 20) -> transfers lock to `wp-vis`!
    let transferred = try #require(
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        source: source,
        currentlySnappedTarget: .routePoint("rp-free"),
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )
    )
    #expect(transferred.target == .waypoint("wp-vis"))

    //    When only `wp-goto` (12 pt) and `rp-free` (20 pt) exist: 12 + 6 = 18 < 20 -> transfers;
    //    if `rp-free` is locked at 17 pt: 12 + 6 = 18 >= 17 -> keeps `rp-free`!
    let coordAt17 = unproject(CGPoint(x: reticle.x + 17, y: reticle.y))
    let routeAt17 = Route(id: "route-2", name: "R2", isVisible: true, points: [RoutePoint(id: "rp-17", coordinate: coordAt17)])
    let hysteresisSource = WaypointSnapSource(
      visibleWaypoints: [],
      activeTarget: .goToWaypoint(goToWP),
      routes: [routeAt17]
    )
    let kept = try #require(
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        source: hysteresisSource,
        currentlySnappedTarget: .routePoint("rp-17"),
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )
    )
    #expect(kept.target == .routePoint("rp-17"))

    // 3. `evaluateHolding`: keeps attached target within detachRadius (20 pt <= 22 pt), never pulls a 5 pt neighbor
    let held = try #require(
      WaypointMagneticSnap.evaluateHolding(
        reticlePoint: reticle,
        source: source,
        attachedTarget: .routePoint("rp-free"),
        isGloveMode: false,
        project: project,
        unproject: unproject
      )
    )
    #expect(held.target == .routePoint("rp-free"))

    let notPulled = WaypointMagneticSnap.evaluateHolding(
      reticlePoint: reticle,
      source: source,
      attachedTarget: nil,
      isGloveMode: false,
      project: project,
      unproject: unproject
    )
    #expect(notPulled == nil)
  }

  @Test("ActiveTrackPolylineCache handles an initial singleton segment followed by a multi-point segment across appends")
  func activeTrackPolylineCacheHandlesInitialSingletonSegment() throws {
    let cache = NavigationStyleRenderer.ActiveTrackPolylineCache()
    var buffer: ArraySlice<TrackPoint> = [
      makeTrackPoint(offset: 0, segmentIndex: 0, lat: 46.10, lon: -1.10),
      makeTrackPoint(offset: 1, segmentIndex: 1, lat: 46.20, lon: -1.20),
      makeTrackPoint(offset: 2, segmentIndex: 1, lat: 46.21, lon: -1.21)
    ]

    let shape1 = try #require(cache.makeFeature(from: buffer) as? MLNPolylineFeature)
    #expect(shape1.pointCount == 2)
    #expect(cache.completedPolylines.isEmpty)

    buffer.append(makeTrackPoint(offset: 3, segmentIndex: 1, lat: 46.22, lon: -1.22))
    let shape2 = try #require(cache.makeFeature(from: buffer) as? MLNPolylineFeature)
    #expect(shape2.pointCount == 3)
    #expect(cache.completedPolylines.isEmpty)

    // Starting segment 2 caches segment 1 while still skipping the initial singleton segment 0
    buffer.append(makeTrackPoint(offset: 4, segmentIndex: 2, lat: 46.30, lon: -1.30))
    buffer.append(makeTrackPoint(offset: 5, segmentIndex: 2, lat: 46.31, lon: -1.31))
    let multi = try #require(cache.makeFeature(from: buffer) as? MLNMultiPolylineFeature)
    #expect(multi.polylines.count == 2)
    #expect(cache.completedPolylines.count == 1)
    #expect(multi.polylines[0] === cache.completedPolylines[0])
    #expect(multi.polylines[0].pointCount == 3)
    #expect(multi.polylines[1].pointCount == 2)
  }

  @Test("MapStyleStateSynchronizer resets renderer caches on reloadStyle (forceAll or new style identity) and keeps them otherwise")
  func synchronizerResetsRendererCachesOnStyleReload() throws {
    final class StyleToken {}
    let styleA = StyleToken()
    let styleB = StyleToken()

    let synchronizer = MapStyleStateSynchronizer()

    // 1. Initial load for styleA resets and marks reload
    #expect(synchronizer.prepareStyleSync(for: ObjectIdentifier(styleA), forceAll: false) == true)

    // Seed all per-style caches (active track completed segment, anchor render cache, route badge registry)
    let points: ArraySlice<TrackPoint> = [
      makeTrackPoint(offset: 0, segmentIndex: 0, lat: 46.10, lon: -1.10),
      makeTrackPoint(offset: 1, segmentIndex: 0, lat: 46.11, lon: -1.11),
      makeTrackPoint(offset: 2, segmentIndex: 1, lat: 46.20, lon: -1.20),
      makeTrackPoint(offset: 3, segmentIndex: 1, lat: 46.21, lon: -1.21)
    ]
    _ = synchronizer.activeTrackPolylineCache.makeFeature(from: points)
    _ = synchronizer.anchorRenderCache.computeDirtyDomains(for: nil)
    synchronizer.routeBadgeRegistry.insert("route-point-badge-112233-1", in: styleA, variant: "light@2.0")
    #expect(synchronizer.activeTrackPolylineCache.completedPolylines.count == 1)
    #expect(synchronizer.anchorRenderCache.hasApplied == true)
    let hasBadgeAfterSeed = synchronizer.routeBadgeRegistry.contains(
      "route-point-badge-112233-1",
      in: styleA,
      variant: "light@2.0"
    )
    #expect(hasBadgeAfterSeed)

    // 2. Normal incremental update on the same style preserves all caches
    #expect(synchronizer.prepareStyleSync(for: ObjectIdentifier(styleA), forceAll: false) == false)
    #expect(synchronizer.activeTrackPolylineCache.completedPolylines.count == 1)
    #expect(synchronizer.anchorRenderCache.hasApplied == true)
    let hasBadgeAfterIncremental = synchronizer.routeBadgeRegistry.contains(
      "route-point-badge-112233-1",
      in: styleA,
      variant: "light@2.0"
    )
    #expect(hasBadgeAfterIncremental)

    // 3. Explicit `forceAll: true` (e.g. `didFinishLoading` after `reloadStyle`) wipes all caches
    #expect(synchronizer.prepareStyleSync(for: ObjectIdentifier(styleA), forceAll: true) == true)
    #expect(synchronizer.activeTrackPolylineCache.completedPolylines.isEmpty)
    #expect(synchronizer.anchorRenderCache.hasApplied == false)
    #expect(!synchronizer.routeBadgeRegistry.isBound)

    // Re-seed all caches, then switch to a brand-new style identity without `forceAll` -> still wipes all caches
    _ = synchronizer.activeTrackPolylineCache.makeFeature(from: points)
    _ = synchronizer.anchorRenderCache.computeDirtyDomains(for: nil)
    synchronizer.routeBadgeRegistry.insert("route-point-badge-112233-1", in: styleA, variant: "light@2.0")
    #expect(synchronizer.activeTrackPolylineCache.completedPolylines.count == 1)
    #expect(synchronizer.anchorRenderCache.hasApplied == true)
    #expect(synchronizer.prepareStyleSync(for: ObjectIdentifier(styleB), forceAll: false) == true)
    #expect(synchronizer.activeTrackPolylineCache.completedPolylines.isEmpty)
    #expect(synchronizer.anchorRenderCache.hasApplied == false)
    #expect(!synchronizer.routeBadgeRegistry.isBound)
  }

  @Test("Displaced linked waypoint (edit preview) stays snappable as routePoint symmetrically in evaluate and evaluateHolding")
  func displacedLinkedWaypointSymmetryBetweenEvaluateAndHolding() throws {
    let origin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let reticle = CGPoint(x: 200, y: 300)
    let scale: Double = 10_000.0

    let project: (CLLocationCoordinate2D) -> CGPoint = { coord in
      CGPoint(
        x: reticle.x + (coord.longitude - origin.longitude) * scale,
        y: reticle.y - (coord.latitude - origin.latitude) * scale
      )
    }
    let unproject: (CGPoint) -> CLLocationCoordinate2D = { pt in
      CLLocationCoordinate2D(
        latitude: origin.latitude - Double(pt.y - reticle.y) / scale,
        longitude: origin.longitude + Double(pt.x - reticle.x) / scale
      )
    }

    let routePointCoord = unproject(CGPoint(x: reticle.x + 8, y: reticle.y))
    // Simulate a `WaypointEditPreview` temporarily moving the linked waypoint 80 pt away
    let previewMovedCoord = unproject(CGPoint(x: reticle.x + 80, y: reticle.y))
    let movedWP = WaypointVisualState(id: "wp-linked", name: "Edited WP", coordinate: previewMovedCoord, colorHex: "#00AAFF")
    let route = Route(
      id: "route-1",
      name: "Passage",
      isVisible: true,
      points: [
        RoutePoint(id: "rp-linked", coordinate: routePointCoord, waypointID: movedWP.id),
        RoutePoint(id: "rp-far", coordinate: unproject(CGPoint(x: reticle.x + 300, y: reticle.y)))
      ]
    )
    let source = WaypointSnapSource(visibleWaypoints: [movedWP], routes: [route])

    let snapped = try #require(
      WaypointMagneticSnap.evaluate(
        reticlePoint: reticle,
        source: source,
        currentlySnappedTarget: nil,
        attachRadius: 16,
        detachHysteresis: 6,
        project: project,
        unproject: unproject
      )
    )
    #expect(snapped.target == .routePoint("rp-linked"))

    // Zoom retention (`evaluateHolding`) must keep the exact same `.routePoint("rp-linked")` instead of dropping it
    let held = try #require(
      WaypointMagneticSnap.evaluateHolding(
        reticlePoint: reticle,
        source: source,
        attachedTarget: .routePoint("rp-linked"),
        isGloveMode: false,
        project: project,
        unproject: unproject
      )
    )
    #expect(held.target == .routePoint("rp-linked"))
  }
}

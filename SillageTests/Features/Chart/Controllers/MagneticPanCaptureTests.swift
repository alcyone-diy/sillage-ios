//
//  MagneticPanCaptureTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import CoreGraphics
import CoreLocation
import MapLibre
@testable import Sillage

@MainActor
@Suite("MagneticPanCapture")
struct MagneticPanCaptureTests {

  private static func snap(offset: CGSize, target: MagneticSnapTarget = .waypoint("wp")) -> WaypointSnapResult {
    WaypointSnapResult(
      target: target,
      coordinate: CLLocationCoordinate2D(latitude: 46, longitude: -1),
      visualOffset: offset
    )
  }

  // MARK: - Pan tracking

  @Test("A user pan remembers the target it started on; a zoom or a programmatic move does not")
  func panTracking() {
    let sut = MagneticPanCapture()
    let start = MagneticSnapTarget.waypoint("start")

    sut.regionWillChange(reason: .gesturePan, isZoom: false, attachedTarget: start)
    #expect(sut.isUserPanMoveActive)
    #expect(sut.panStartTarget == start)

    sut.regionDidChange()
    #expect(!sut.isUserPanMoveActive)
    #expect(sut.panStartTarget == nil)

    sut.regionWillChange(reason: .gesturePinch, isZoom: true, attachedTarget: start)
    #expect(!sut.isUserPanMoveActive)
    #expect(sut.panStartTarget == nil)

    sut.regionWillChange(reason: .gesturePan, isZoom: false, attachedTarget: start)
    sut.regionWillChange(reason: .programmatic, isZoom: false, attachedTarget: start)
    #expect(!sut.isUserPanMoveActive)
    #expect(sut.panStartTarget == nil)
  }

  @Test("Leaving the target a pan started on lets the next target capture")
  func forgettingThePanStart() {
    let sut = MagneticPanCapture()
    sut.regionWillChange(reason: .gesturePan, isZoom: false, attachedTarget: .routePoint("start"))
    sut.forgetPanStartTarget()
    #expect(sut.panStartTarget == nil)
    #expect(sut.isUserPanMoveActive)
  }

  // MARK: - Recenter at rest

  @Test("At rest the map is recentered once on a waypoint the crosshair is not on, never again for the arrival callback")
  func recenterAtRestLatches() {
    let sut = MagneticPanCapture()
    let off = Self.snap(offset: CGSize(width: 10, height: 0))
    let aligned = Self.snap(offset: .zero)

    #expect(sut.shouldRecenterAtRest(on: off))
    #expect(sut.isMagneticRecentering)
    // The animation's own arrival callback: aligned, and the latch is released.
    #expect(!sut.shouldRecenterAtRest(on: aligned))
    #expect(!sut.isMagneticRecentering)
    #expect(!sut.shouldRecenterAtRest(on: nil))
  }

  @Test("The arrival of a recenter releases the latch however far a projection rounding leaves the crosshair")
  func arrivalReleasesTheLatchEvenWithAResidualOffset() {
    let sut = MagneticPanCapture()
    #expect(sut.shouldRecenterAtRest(on: Self.snap(offset: CGSize(width: 10, height: 0))))
    #expect(sut.isMagneticRecentering)

    // 1.3 pt off (not aligned): no second recenter, and the latch is released all the same.
    #expect(!sut.shouldRecenterAtRest(on: Self.snap(offset: CGSize(width: 1.3, height: 0))))
    #expect(!sut.isMagneticRecentering)
  }

  @Test("A second callback while still recentering does not recenter again")
  func noDoubleRecenter() {
    let sut = MagneticPanCapture()
    let off = Self.snap(offset: CGSize(width: 10, height: 0))
    #expect(sut.shouldRecenterAtRest(on: off))
    #expect(!sut.shouldRecenterAtRest(on: off))
  }

  @Test("A crosshair that only recenters on an acquired waypoint is never recentered on a kept one, and the latch is released")
  func recenterNotAllowed() {
    let sut = MagneticPanCapture()
    let off = Self.snap(offset: CGSize(width: 10, height: 0))

    // A waypoint merely kept after a zoom: not aligned, yet no recenter.
    #expect(!sut.shouldRecenterAtRest(on: off, allowsRecenter: false))
    #expect(!sut.isMagneticRecentering)

    // The default (the callout) still recenters it.
    #expect(sut.shouldRecenterAtRest(on: off))
    #expect(sut.isMagneticRecentering)

    // A refusal while a recenter is in flight releases the latch like any other refusal.
    #expect(!sut.shouldRecenterAtRest(on: off, allowsRecenter: false))
    #expect(!sut.isMagneticRecentering)
  }

  @Test("Within one point of the waypoint counts as aligned: no recenter")
  func alignedTolerance() {
    let sut = MagneticPanCapture()
    #expect(!sut.shouldRecenterAtRest(on: Self.snap(offset: CGSize(width: 0.4, height: 0.4))))
    #expect(Self.snap(offset: CGSize(width: 0, height: 1.5)).isAligned == false)
  }

  // MARK: - Re-entrancy guard

  @Test("performRecenter holds the re-entrancy guard only for its own stack frame")
  func performRecenterGuard() {
    let sut = MagneticPanCapture()
    sut.regionWillChange(reason: .gesturePan, isZoom: false, attachedTarget: .waypoint("x"))

    var guardInsideAction = false
    sut.performRecenter { guardInsideAction = sut.isStartingMagneticRecenter }

    #expect(guardInsideAction)
    #expect(!sut.isStartingMagneticRecenter)
    #expect(sut.isMagneticRecentering)
    // The recenter ends the pan: there is nothing left to capture until the next gesture.
    #expect(!sut.isUserPanMoveActive)
    #expect(sut.panStartTarget == nil)
  }

  @Test("A new gesture releases the recentering latch")
  func newGestureResets() {
    let sut = MagneticPanCapture()
    sut.performRecenter { }
    #expect(sut.isMagneticRecentering)
    sut.regionWillChange(reason: .gesturePan, isZoom: false, attachedTarget: nil)
    #expect(!sut.isMagneticRecentering)
  }
}

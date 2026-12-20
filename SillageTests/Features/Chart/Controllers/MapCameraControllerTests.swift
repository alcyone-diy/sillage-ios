//
//  MapCameraControllerTests.swift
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
import MapLibre
import Testing
import UIKit
@testable import Sillage

@MainActor
@Suite("MapCameraController Tests")
struct MapCameraControllerTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)

  // MARK: - Rough-Sea Tracking Tolerance & Gesture Classification

  @Test("Zoom gestures never break vessel tracking, whereas pure pan or rotate gestures are tracking-breaking candidates")
  func trackingBreakGestureClassification() {
    #expect(MapCameraController.isZoomReason(.gesturePinch) == true)
    #expect(MapCameraController.isZoomReason(.gestureZoomIn) == true)
    #expect(MapCameraController.isZoomReason(.gestureZoomOut) == true)
    #expect(MapCameraController.isZoomReason(.gestureOneFingerZoom) == true)
    #expect(MapCameraController.isZoomReason(.gesturePan) == false)

    // Pure pan or rotate -> candidate to break tracking
    #expect(MapCameraController.shouldBreakTracking(for: .gesturePan) == true)
    #expect(MapCameraController.shouldBreakTracking(for: .gestureRotate) == true)

    // Pure zoom or combined pinch+pan -> preserves tracking
    #expect(MapCameraController.shouldBreakTracking(for: .gesturePinch) == false)
    #expect(MapCameraController.shouldBreakTracking(for: [.gesturePinch, .gesturePan]) == false)
    #expect(MapCameraController.shouldBreakTracking(for: .programmatic) == false)
  }

  @Test("Sub-margin pan preserves tracking in rough seas, while exceeding threshold latches break (40pt standard / 60pt Glove Mode)")
  func trackingToleranceMarginEvaluation() {
    let sut = MapCameraController()
    let origin = CGPoint(x: 200, y: 400)

    sut.beginTrackingPanEvaluation(coordinate: Self.laRochelle, screenPoint: origin)
    #expect(sut.hasExceededTrackingMargin == false)

    // 35pt pan: below both standard (40pt) and Glove Mode (60pt) thresholds
    #expect(sut.evaluateTrackingDisplacement(currentScreenPoint: CGPoint(x: 235, y: 400), isGloveMode: false) == false)
    #expect(sut.hasExceededTrackingMargin == false)

    // 45pt pan: breaks tracking in standard mode, but NOT in Glove Mode
    #expect(sut.evaluateTrackingDisplacement(currentScreenPoint: CGPoint(x: 245, y: 400), isGloveMode: true) == false)
    #expect(sut.hasExceededTrackingMargin == false)

    #expect(sut.evaluateTrackingDisplacement(currentScreenPoint: CGPoint(x: 245, y: 400), isGloveMode: false) == true)
    #expect(sut.hasExceededTrackingMargin == true)

    // Subsequent samples stay latched and do not fire duplicate break transitions
    #expect(sut.evaluateTrackingDisplacement(currentScreenPoint: CGPoint(x: 300, y: 400), isGloveMode: false) == false)

    sut.resetTrackingPanEvaluation()
    #expect(sut.hasExceededTrackingMargin == false)
    #expect(sut.initialPanCenterCoordinate == nil)
    #expect(sut.initialPanScreenPoint == nil)
  }

  // MARK: - Course-Up Look-Ahead Content Inset

  @Test("courseUpContentInset offsets top by 1/3 height only in .courseUp on non-empty bounds and clears when auto-follow is suspended")
  func courseUpContentInsetCalculation() {
    let viewport = CGRect(x: 0, y: 0, width: 390, height: 840)

    #expect(
      MapCameraController.courseUpContentInset(for: viewport, trackingMode: .courseUp) ==
      UIEdgeInsets(top: 280, left: 0, bottom: 0, right: 0)
    )
    #expect(
      MapCameraController.courseUpContentInset(
        for: viewport,
        trackingMode: .courseUp,
        suspendsCameraAutoFollow: true
      ) == .zero
    )
    #expect(MapCameraController.courseUpContentInset(for: viewport, trackingMode: .northUp) == .zero)
    #expect(MapCameraController.courseUpContentInset(for: viewport, trackingMode: .free) == .zero)
    #expect(MapCameraController.courseUpContentInset(for: .zero, trackingMode: .courseUp) == .zero)
  }

  @Test("shouldDropStaleAutoFollowCenter drops buffered auto-follow moves when free, moving, or suspended")
  func staleAutoFollowCenterDropPolicy() {
    #expect(
      MapCameraController.shouldDropStaleAutoFollowCenter(
        trackingMode: .courseUp,
        isMapMoving: false,
        suspendsCameraAutoFollow: false
      ) == false
    )
    #expect(
      MapCameraController.shouldDropStaleAutoFollowCenter(
        trackingMode: .northUp,
        isMapMoving: false,
        suspendsCameraAutoFollow: false
      ) == false
    )
    #expect(
      MapCameraController.shouldDropStaleAutoFollowCenter(
        trackingMode: .free,
        isMapMoving: false,
        suspendsCameraAutoFollow: false
      ) == true
    )
    #expect(
      MapCameraController.shouldDropStaleAutoFollowCenter(
        trackingMode: .courseUp,
        isMapMoving: true,
        suspendsCameraAutoFollow: false
      ) == true
    )
    #expect(
      MapCameraController.shouldDropStaleAutoFollowCenter(
        trackingMode: .courseUp,
        isMapMoving: false,
        suspendsCameraAutoFollow: true
      ) == true
    )
  }

  // MARK: - Screen-Space Center Offset & Vertical Range Framing

  @Test("centerScreenPointForTarget shifts camera center by exact inverse delta between coordinate and target point")
  func centerScreenPointForTargetCalculation() {
    // Coordinate is currently at (260, 500), target reticle is at (195, 336), current camera center is at (195, 420)
    // Camera center must shift by (+65, +164) -> (260, 584) so the coordinate moves by (-65, -164) onto (195, 336).
    let shiftedCenter = MapCameraController.centerScreenPointForTarget(
      CGPoint(x: 260, y: 500),
      toAppearAt: CGPoint(x: 195, y: 336),
      currentCenterScreenPoint: CGPoint(x: 195, y: 420)
    )
    #expect(shiftedCenter == CGPoint(x: 260, y: 584))
  }

  @Test("verticalShiftToFitRange returns 0 when range fits inside visibleVerticalRange")
  func verticalShiftZeroWhenAlreadyVisible() {
    let shift = MapCameraController.verticalShiftToFitRange(
      minY: 220,
      maxY: 420,
      fallbackPointY: 350,
      fallbackBottomOffset: 62,
      visibleVerticalRange: 160...520
    )
    #expect(shift == 0.0)
  }

  @Test("verticalShiftToFitRange shifts camera down (positive deltaY) when obscured at bottom")
  func verticalShiftUpWhenObscuredAtBottom() {
    let shift = MapCameraController.verticalShiftToFitRange(
      minY: 300,
      maxY: 560,
      fallbackPointY: 498,
      fallbackBottomOffset: 62,
      visibleVerticalRange: 160...500
    )
    #expect(shift == 60.0)
  }

  @Test("verticalShiftToFitRange shifts camera up (negative deltaY) when obscured at top")
  func verticalShiftDownWhenObscuredAtTop() {
    let shift = MapCameraController.verticalShiftToFitRange(
      minY: 110,
      maxY: 320,
      fallbackPointY: 110,
      fallbackBottomOffset: 62,
      visibleVerticalRange: 160...500
    )
    #expect(shift == -50.0)
  }

  @Test("verticalShiftToFitRange falls back to keeping active point visible when span exceeds visibleVerticalRange")
  func verticalShiftUsesFallbackWhenSpanExceedsViewport() {
    let shift = MapCameraController.verticalShiftToFitRange(
      minY: 100,
      maxY: 600,
      fallbackPointY: 538,
      fallbackBottomOffset: 62,
      visibleVerticalRange: 160...500
    )
    #expect(shift == 100.0)
  }

  // MARK: - Style Reload Camera Snapshot Lifecycle

  @Test("pendingReloadCamera is ignored before initial camera boot, then captured and consumed once")
  func pendingReloadCameraCaptureAndSingleConsumption() {
    let sut = MapCameraController()
    let snapshot = SavedMapCameraSnapshot(center: Self.laRochelle, zoomLevel: 14.5, direction: 275.0)

    // Before initial boot camera is applied, network reconnect must not capture a (0,0) blank-style camera
    sut.captureReloadCamera(snapshot)
    #expect(sut.pendingReloadCamera == nil)

    sut.markInitialCameraApplied()
    sut.captureReloadCamera(snapshot)
    #expect(sut.pendingReloadCamera == snapshot)

    // Consumed once on didFinishLoading, then cleared
    #expect(sut.consumePendingReloadCamera() == snapshot)
    #expect(sut.consumePendingReloadCamera() == nil)
  }

  // MARK: - Auto-Follow Camera Save Throttle Classification

  @Test("shouldThrottleCameraSave only throttles programmatic updates while tracking is active")
  func cameraSaveThrottleClassification() {
    // Programmatic auto-follow in .northUp / .courseUp -> throttle
    #expect(MapCameraController.shouldThrottleCameraSave(for: .programmatic, trackingMode: .northUp) == true)
    #expect(MapCameraController.shouldThrottleCameraSave(for: .programmatic, trackingMode: .courseUp) == true)
    #expect(
      MapCameraController.shouldThrottleCameraSave(
        for: [.programmatic, .transitionCancelled],
        trackingMode: .courseUp
      ) == true
    )

    // Programmatic framing in .free -> save immediately
    #expect(MapCameraController.shouldThrottleCameraSave(for: .programmatic, trackingMode: .free) == false)

    // User gestures (even while tracking stays active, e.g. pinch zoom or compass reset) -> save immediately
    let gestureReasons: [MLNCameraChangeReason] = [
      .gesturePan,
      .gesturePinch,
      .gestureRotate,
      .gestureZoomIn,
      .gestureZoomOut,
      .gestureOneFingerZoom,
      .gestureTilt,
      .resetNorth,
      [.programmatic, .resetNorth],
      [.programmatic, .gesturePinch]
    ]
    for reason in gestureReasons {
      #expect(MapCameraController.shouldThrottleCameraSave(for: reason, trackingMode: .northUp) == false)
      #expect(MapCameraController.shouldThrottleCameraSave(for: reason, trackingMode: .courseUp) == false)
      #expect(MapCameraController.shouldThrottleCameraSave(for: reason, trackingMode: .free) == false)
    }

    // Unknown / empty reason -> save immediately
    #expect(MapCameraController.shouldThrottleCameraSave(for: [], trackingMode: .northUp) == false)
  }

  // MARK: - Auto-Follow Stationary Skip Thresholds

  @Test("shortestHeadingDelta handles normal spans, 0°/360° wrap-around, and returns nil for non-finite angles")
  func shortestHeadingDeltaCalculation() throws {
    let normal = try #require(
      MapCameraController.shortestHeadingDelta(
        from: Measurement(value: 10.0, unit: .degrees),
        to: Measurement(value: 10.2, unit: .degrees)
      )
    )
    #expect(abs(normal.converted(to: .degrees).value - 0.2) < 1e-9)

    let wrapForward = try #require(
      MapCameraController.shortestHeadingDelta(
        from: Measurement(value: 359.9, unit: .degrees),
        to: Measurement(value: 0.1, unit: .degrees)
      )
    )
    #expect(abs(wrapForward.converted(to: .degrees).value - 0.2) < 1e-9)

    let wrapBackward = try #require(
      MapCameraController.shortestHeadingDelta(
        from: Measurement(value: 0.1, unit: .degrees),
        to: Measurement(value: 359.8, unit: .degrees)
      )
    )
    #expect(abs(wrapBackward.converted(to: .degrees).value - 0.3) < 1e-9)

    let opposite = try #require(
      MapCameraController.shortestHeadingDelta(
        from: Measurement(value: 90.0, unit: .degrees),
        to: Measurement(value: 270.0, unit: .degrees)
      )
    )
    #expect(abs(opposite.converted(to: .degrees).value - 180.0) < 1e-9)

    let nonFinite = MapCameraController.shortestHeadingDelta(
      from: Measurement(value: .nan, unit: .degrees),
      to: Measurement(value: 90.0, unit: .degrees)
    )
    #expect(nonFinite == nil)
  }

  @Test("shouldSkipAutoFollowCenter skips only when screen offset < 0.5 pt, heading delta < 0.25°, and zoom is unchanged")
  func shouldSkipAutoFollowCenterThresholds() {
    let center = CGPoint(x: 195.0, y: 420.0)
    let heading0 = Measurement(value: 0.0, unit: UnitAngle.degrees)

    // Sub-threshold offset (0.49 pt) with no heading change -> skip
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: CGPoint(x: 195.49, y: 420.0),
        currentHeading: heading0,
        targetHeading: nil,
        hasExplicitZoomChange: false
      ) == true
    )

    // Exact 0.5 pt boundary and diagonal > 0.5 pt (hypot(0.4, 0.4) ~= 0.566) -> do not skip
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: CGPoint(x: 195.5, y: 420.0),
        currentHeading: heading0,
        targetHeading: nil,
        hasExplicitZoomChange: false
      ) == false
    )
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: CGPoint(x: 195.4, y: 420.4),
        currentHeading: heading0,
        targetHeading: nil,
        hasExplicitZoomChange: false
      ) == false
    )

    // Sub-threshold offset + sub-threshold heading across 0°/360° wrap (0.2° < 0.25°) -> skip
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: CGPoint(x: 195.2, y: 420.1),
        currentHeading: Measurement(value: 359.9, unit: .degrees),
        targetHeading: Measurement(value: 0.1, unit: .degrees),
        hasExplicitZoomChange: false
      ) == true
    )

    // Sub-threshold offset + heading >= 0.25° (exact boundary and wrap-around 0.3°) -> do not skip
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: center,
        currentHeading: Measurement(value: 10.0, unit: .degrees),
        targetHeading: Measurement(value: 10.25, unit: .degrees),
        hasExplicitZoomChange: false
      ) == false
    )
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: center,
        currentHeading: Measurement(value: 359.8, unit: .degrees),
        targetHeading: Measurement(value: 0.1, unit: .degrees),
        hasExplicitZoomChange: false
      ) == false
    )

    // Explicit zoom change -> never skip even at zero offset & zero heading delta
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: center,
        currentHeading: heading0,
        targetHeading: heading0,
        hasExplicitZoomChange: true
      ) == false
    )

    // Non-finite screen points -> never skip
    #expect(
      MapCameraController.shouldSkipAutoFollowCenter(
        currentCenterScreenPoint: center,
        targetScreenPoint: CGPoint(x: CGFloat.nan, y: 420.0),
        currentHeading: heading0,
        targetHeading: nil,
        hasExplicitZoomChange: false
      ) == false
    )
  }
}

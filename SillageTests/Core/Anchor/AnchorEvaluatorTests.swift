//
//  AnchorEvaluatorTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
@testable import Sillage

@MainActor
final class AnchorEvaluatorTests: XCTestCase {
  
  private let evaluator = AnchorEvaluator()
  private let centerCoord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
  
  func testEvaluate_whenVesselWithinRadius_maintainsState() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 50.0, unit: UnitLength.meters)
    )
    
    // Fix at the exact center with excellent accuracy
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 3.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 0.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.2, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed)
    XCTAssertEqual(result, AnchorEvaluationResult.maintainState)
  }
  
  func testEvaluate_whenVesselExceedsRadius_triggersDistanceAlarm() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 30.0, unit: UnitLength.meters)
    )
    
    // Projected position ~100m north
    guard let outsideCoord = centerCoord.greatCircleCoordinate(
      atDistance: Measurement(value: 100.0, unit: UnitLength.meters),
      bearing: Measurement(value: 0.0, unit: UnitAngle.degrees)
    ) else {
      XCTFail("Failed to project coordinate")
      return
    }
    
    let fix = NavigationFix(
      coordinate: outsideCoord,
      horizontalAccuracy: Measurement(value: 4.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 0.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 1.5, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed)
    
    if case .triggerAlarm(let reason) = result {
      if case .distanceExceeded(let distance, let radius) = reason {
        XCTAssertGreaterThan(distance, radius)
        XCTAssertEqual(radius, watch.radius)
      } else {
        XCTFail("Expected distanceExceeded reason, got \(reason)")
      }
    } else {
      XCTFail("Expected triggerAlarm result, got \(result)")
    }
  }
  
  private var sampleDragAlarmStatus: AnchorStatus {
    .alarm(
      reason: .distanceExceeded(
        distance: Measurement(value: 60.0, unit: .meters),
        radius: Measurement(value: 40.0, unit: .meters)
      )
    )
  }

  func testEvaluate_whenVesselReturnsInsideCircle_autoResolvesAlarm() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 50.0, unit: UnitLength.meters)
    )
    
    // Position 10m from anchor
    guard let insideCoord = centerCoord.greatCircleCoordinate(
      atDistance: Measurement(value: 10.0, unit: UnitLength.meters),
      bearing: Measurement(value: 90.0, unit: UnitAngle.degrees)
    ) else {
      XCTFail("Failed to project coordinate")
      return
    }
    
    let fix = NavigationFix(
      coordinate: insideCoord,
      horizontalAccuracy: Measurement(value: 3.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 90.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.5, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: watch, currentStatus: sampleDragAlarmStatus)
    
    if case .autoResolveAlarm(let reason) = result {
      if case .vesselReturnedInCircle(let distance) = reason {
        XCTAssertLessThanOrEqual(distance, watch.radius)
      }
    } else {
      XCTFail("Expected autoResolveAlarm result, got \(result)")
    }
  }
  
  func testEvaluate_whenAccuracyIsPoor_triggersPoorAccuracyAlarm() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 30.0, unit: UnitLength.meters)
    )
    
    // Required accuracy is radius / 2 = 15m. Accuracy of 20m is degraded.
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 20.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 0.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.1, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed)
    
    if case .triggerAlarm(let reason) = result {
      if case .poorAccuracy(let accuracy, let requiredAccuracy) = reason {
        XCTAssertEqual(accuracy, Measurement<UnitLength>(value: 20.0, unit: .meters))
        XCTAssertEqual(requiredAccuracy, Measurement<UnitLength>(value: 15.0, unit: .meters))
      } else {
        XCTFail("Expected poorAccuracy reason, got \(reason)")
      }
    } else {
      XCTFail("Expected triggerAlarm, got \(result)")
    }
  }
  
  func testEvaluate_whenAccuracyIsZeroOrNegative_triggersGPSLost() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 50.0, unit: UnitLength.meters)
    )
    
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 0.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 0.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.0, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed)
    XCTAssertEqual(result, AnchorEvaluationResult.triggerAlarm(reason: .gpsSignalLost))

    let nanAccuracyFix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: .nan, unit: UnitLength.meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: nanAccuracyFix, watch: watch, currentStatus: .armed),
      .triggerAlarm(reason: .gpsSignalLost)
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: nanAccuracyFix, watch: watch, currentStatus: sampleDragAlarmStatus),
      .triggerAlarm(reason: .gpsSignalLost)
    )
  }
  
  func testEvaluate_whenWatchHasNoCoordinate_maintainsState() {
    let pendingWatch = AnchorWatch(
      coordinate: nil,
      radius: Measurement(value: 50.0, unit: UnitLength.meters)
    )
    
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: UnitLength.meters),
      courseOverGround: Measurement(value: 0.0, unit: UnitAngle.degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.0, unit: UnitSpeed.knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    let result = evaluator.evaluate(fix: fix, watch: pendingWatch, currentStatus: .droppedPendingPosition)
    XCTAssertEqual(result, AnchorEvaluationResult.maintainState)
  }

  func testEvaluate_whenCoordinateIsInvalidOrOutOfBounds_neverSilencesDraggingAlarmAndTriggersGPSLostWhenArmed() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 50.0, unit: UnitLength.meters)
    )

    let invalidCoordinates: [CLLocationCoordinate2D] = [
      kCLLocationCoordinate2DInvalid,
      CLLocationCoordinate2D(latitude: 95.0, longitude: -1.15),
      CLLocationCoordinate2D(latitude: .nan, longitude: -1.15)
    ]

    for badCoord in invalidCoordinates {
      let corruptFix = NavigationFix(
        coordinate: badCoord,
        horizontalAccuracy: Measurement(value: 4.0, unit: UnitLength.meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: Date()
      )

      XCTAssertEqual(
        evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: .armed),
        .triggerAlarm(reason: .gpsSignalLost)
      )
      XCTAssertEqual(
        evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: sampleDragAlarmStatus),
        .triggerAlarm(reason: .gpsSignalLost)
      )
      XCTAssertEqual(
        evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: .alarm(reason: .gpsSignalLost)),
        .maintainState
      )
    }
  }

  func testEvaluate_reusesPrecomputedDistance_forTriggerAndAutoResolve() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 4.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    let outsideDistance = Measurement<UnitLength>(value: 65.0, unit: .meters)
    XCTAssertEqual(
      evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed, precomputedDistance: outsideDistance),
      .triggerAlarm(reason: .distanceExceeded(distance: outsideDistance, radius: watch.radius))
    )

    let insideDistance = Measurement<UnitLength>(value: 15.0, unit: .meters)
    XCTAssertEqual(
      evaluator.evaluate(fix: fix, watch: watch, currentStatus: sampleDragAlarmStatus, precomputedDistance: insideDistance),
      .autoResolveAlarm(reason: .vesselReturnedInCircle(distance: insideDistance))
    )
  }

  func testEvaluate_invalidPrecomputedDistance_neverAutoResolvesDraggingAndTriggersGPSLostWhenArmed() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let fix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 4.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    let invalidDistances: [Measurement<UnitLength>] = [
      Measurement(value: .nan, unit: .meters),
      Measurement(value: .infinity, unit: .meters),
      Measurement(value: -.infinity, unit: .meters),
      Measurement(value: -1.0, unit: .meters)
    ]

    for invalidDistance in invalidDistances {
      XCTAssertEqual(
        evaluator.evaluate(fix: fix, watch: watch, currentStatus: .armed, precomputedDistance: invalidDistance),
        .triggerAlarm(reason: .gpsSignalLost)
      )
      XCTAssertEqual(
        evaluator.evaluate(fix: fix, watch: watch, currentStatus: sampleDragAlarmStatus, precomputedDistance: invalidDistance),
        .triggerAlarm(reason: .gpsSignalLost)
      )
      XCTAssertEqual(
        evaluator.evaluate(fix: fix, watch: watch, currentStatus: .alarm(reason: .gpsSignalLost), precomputedDistance: invalidDistance),
        .maintainState
      )
    }
  }

  func testEvaluate_invalidCoordinatesWithValidPrecomputedDistance_neverAutoResolvesDraggingAndTriggersGPSLostWhenArmed() {
    let validInsideDistance = Measurement<UnitLength>(value: 10.0, unit: .meters)
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let corruptFix = NavigationFix(
      coordinate: kCLLocationCoordinate2DInvalid,
      horizontalAccuracy: Measurement(value: 4.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    XCTAssertEqual(
      evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: .armed, precomputedDistance: validInsideDistance),
      .triggerAlarm(reason: .gpsSignalLost)
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: sampleDragAlarmStatus, precomputedDistance: validInsideDistance),
      .triggerAlarm(reason: .gpsSignalLost)
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: corruptFix, watch: watch, currentStatus: .alarm(reason: .gpsSignalLost), precomputedDistance: validInsideDistance),
      .maintainState
    )

    let corruptWatch = AnchorWatch(
      coordinate: kCLLocationCoordinate2DInvalid,
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let validFix = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 4.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    XCTAssertEqual(
      evaluator.evaluate(fix: validFix, watch: corruptWatch, currentStatus: .armed, precomputedDistance: validInsideDistance),
      .triggerAlarm(reason: .gpsSignalLost)
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: validFix, watch: corruptWatch, currentStatus: sampleDragAlarmStatus, precomputedDistance: validInsideDistance),
      .triggerAlarm(reason: .gpsSignalLost)
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: validFix, watch: corruptWatch, currentStatus: .alarm(reason: .gpsSignalLost), precomputedDistance: validInsideDistance),
      .maintainState
    )
  }

  func testEvaluate_whenAlreadyDraggingFromGpsAlarm_escalatesToDistanceExceededOutsideRadius() throws {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let outsideCoord = try XCTUnwrap(
      centerCoord.greatCircleCoordinate(
        atDistance: Measurement(value: 75.0, unit: .meters),
        bearing: Measurement(value: 45.0, unit: .degrees)
      )
    )
    let accurateOutsideFix = NavigationFix(
      coordinate: outsideCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    let sensorReasons: [AnchorAlarmReason] = [
      .poorAccuracy(
        accuracy: Measurement(value: 30.0, unit: .meters),
        requiredAccuracy: Measurement(value: 20.0, unit: .meters)
      ),
      .gpsSignalLost
    ]

    for priorReason in sensorReasons {
      let result = evaluator.evaluate(
        fix: accurateOutsideFix,
        watch: watch,
        currentStatus: .alarm(reason: priorReason)
      )
      guard case .triggerAlarm(let newReason) = result,
            case .distanceExceeded(let distance, let radius) = newReason else {
        XCTFail("Expected .distanceExceeded escalation from \(priorReason), got \(result)")
        return
      }
      XCTAssertGreaterThan(distance, watch.radius)
      XCTAssertEqual(radius, watch.radius)
    }

    // Confirmed physical drag or debug simulation must NOT re-trigger on every 1 Hz fix
    // (peak distance is tracked separately in `AnchorAlarmPeaks` without mutating `AnchorStatus`).
    let nonEscalatingReasons: [AnchorAlarmReason] = [
      .distanceExceeded(
        distance: Measurement(value: 60.0, unit: .meters),
        radius: watch.radius
      ),
      .debugSimulation
    ]

    for priorReason in nonEscalatingReasons {
      XCTAssertEqual(
        evaluator.evaluate(
          fix: accurateOutsideFix,
          watch: watch,
          currentStatus: .alarm(reason: priorReason)
        ),
        .maintainState
      )
    }
  }

  func testEvaluate_poorAccuracyNeverDowngradesDragAndMaintainsExistingSensorAlarms() {
    let watch = AnchorWatch(
      coordinate: centerCoord,
      radius: Measurement(value: 40.0, unit: .meters) // requiredAccuracy = 20 m
    )
    let required = Measurement<UnitLength>(value: 20.0, unit: .meters)

    let poorFix35 = NavigationFix(
      coordinate: centerCoord,
      horizontalAccuracy: Measurement(value: 35.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    // Armed triggers `.poorAccuracy`; active drag / sensor alarms maintain discrete status
    // (drag never downgrades to poorAccuracy, and gpsLost -> poorAccuracy is debounced quietly in AnchorService).
    XCTAssertEqual(
      evaluator.evaluate(fix: poorFix35, watch: watch, currentStatus: .armed),
      .triggerAlarm(reason: .poorAccuracy(accuracy: Measurement(value: 35.0, unit: .meters), requiredAccuracy: required))
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: poorFix35, watch: watch, currentStatus: sampleDragAlarmStatus),
      .maintainState
    )
    XCTAssertEqual(
      evaluator.evaluate(
        fix: poorFix35,
        watch: watch,
        currentStatus: .alarm(reason: .poorAccuracy(accuracy: Measurement(value: 25.0, unit: .meters), requiredAccuracy: required))
      ),
      .maintainState
    )
    XCTAssertEqual(
      evaluator.evaluate(fix: poorFix35, watch: watch, currentStatus: .alarm(reason: .gpsSignalLost)),
      .maintainState
    )
  }
}

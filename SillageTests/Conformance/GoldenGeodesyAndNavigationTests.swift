//
//  GoldenGeodesyAndNavigationTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Golden Conformance — Geodesy & Navigation")
struct GoldenGeodesyAndNavigationTests {

  @Test("Geodesic distance vectors (WGS-84 Vincenty + antipodal fallback)")
  func geodesicDistance() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.geodesicDistance
    #expect(!vectors.isEmpty)

    for v in vectors {
      let actualM = try #require(
        v.origin.clCoordinate.geodesicDistance(to: v.destination.clCoordinate)?.converted(to: .meters).value,
        "Missing distance for \(v.id)"
      )
      #expect(abs(actualM - v.expectedDistanceM) <= v.toleranceM, "[\(v.id)] expected \(v.expectedDistanceM) m, got \(actualM) m")

      if let expectedNm = v.expectedDistanceNm, let tolNm = v.toleranceNm {
        let actualNm = try #require(
          v.origin.clCoordinate.geodesicDistance(to: v.destination.clCoordinate)?.converted(to: .nauticalMiles).value
        )
        #expect(abs(actualNm - expectedNm) <= tolNm, "[\(v.id)] expected \(expectedNm) NM, got \(actualNm) NM")
      }
    }
  }

  @Test("Great-circle bearing vectors")
  func greatCircleBearing() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.greatCircleBearing
    #expect(!vectors.isEmpty)

    for v in vectors {
      let actual = v.origin.clCoordinate.greatCircleBearing(to: v.destination.clCoordinate)?.converted(to: .degrees).value
      if let expected = v.expectedBearingDegTrue, let tol = v.toleranceDeg {
        let deg = try #require(actual, "[\(v.id)] expected bearing \(expected), got nil")
        #expect(abs(deg - expected) <= tol, "[\(v.id)] expected \(expected)°, got \(deg)°")
      } else {
        #expect(actual == nil, "[\(v.id)] expected nil bearing, got \(String(describing: actual))")
      }
    }
  }

  @Test("Invalid coordinates rejected without silent clamping")
  func invalidCoordinates() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.invalidCoordinates
    #expect(!vectors.isEmpty)

    for v in vectors {
      let dest = CLLocationCoordinate2D(latitude: v.destinationLat.doubleValue, longitude: v.destinationLon.doubleValue)
      #expect(v.origin.clCoordinate.geodesicDistance(to: dest) == nil, "[\(v.id)] geodesicDistance must return nil")
      #expect(v.origin.clCoordinate.greatCircleBearing(to: dest) == nil, "[\(v.id)] greatCircleBearing must return nil")
    }
  }

  @Test("Cross-track error (XTE) vectors")
  func crossTrackError() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.crossTrackError
    #expect(!vectors.isEmpty)

    for v in vectors {
      let actual = v.vessel.clCoordinate
        .crossTrackError(from: v.legOrigin.clCoordinate, to: v.legDestination.clCoordinate)?
        .converted(to: .meters).value
      if let expected = v.expectedXteM, let tol = v.toleranceM {
        let meters = try #require(actual, "[\(v.id)] expected XTE \(expected) m, got nil")
        #expect(abs(meters - expected) <= tol, "[\(v.id)] expected \(expected) m, got \(meters) m")
      } else {
        #expect(actual == nil, "[\(v.id)] expected nil XTE")
      }
    }
  }

  @Test("Active leg evaluation & GPS truth table vectors")
  func activeLegEvaluation() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.activeLegEvaluation
    #expect(!vectors.isEmpty)

    let refDate = Date(timeIntervalSince1970: 1_700_000_000)

    for v in vectors {
      let gpsState: GPSState = switch v.vessel.gpsState {
      case "active": .active
      case "degraded": .degraded
      case "stale": .stale
      default: .lost
      }
      let courseState: CourseState = switch v.vessel.courseState {
      case "active": .active
      case "stopped": .stopped
      default: .invalid
      }
      let state = InstrumentState(
        coordinate: CLLocationCoordinate2D(latitude: v.vessel.latDeg, longitude: v.vessel.lonDeg),
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
        smoothedSOG: v.vessel.sogKt.map { Measurement(value: $0, unit: .knots) },
        smoothedCOG: v.vessel.cogDegTrue.map { Measurement(value: $0, unit: .degrees) },
        courseState: courseState,
        gpsState: gpsState,
        sensorTimestamp: refDate,
        systemDate: refDate
      )

      let eligible = ActiveLegEvaluator.eligibleOriginCoordinate(from: state) != nil
      #expect(eligible == v.expected.eligibleForOriginLock, "[\(v.id)] eligible_for_origin_lock mismatch")

      let metrics = ActiveLegEvaluator.evaluate(
        destination: v.legDestination.clCoordinate,
        origin: v.legOrigin?.clCoordinate,
        state: state
      )
      let arrived = ActiveLegEvaluator.hasArrived(
        range: metrics.rangeToWaypoint,
        state: state,
        arrivalRadius: Measurement(value: v.arrivalRadiusM, unit: .meters)
      )
      #expect(arrived == v.expected.hasArrived, "[\(v.id)] has_arrived mismatch")

      try expectOptional(metrics.bearingToWaypoint?.converted(to: .degrees).value, expected: v.expected.btwDegTrue, tol: v.tolerance.btwDegTrue, label: "\(v.id).btw")
      try expectOptional(metrics.rangeToWaypoint?.converted(to: .meters).value, expected: v.expected.rngM, tol: v.tolerance.rngM, label: "\(v.id).rng")
      try expectOptional(metrics.crossTrackError?.converted(to: .meters).value, expected: v.expected.xteM, tol: v.tolerance.xteM, label: "\(v.id).xte")
      try expectOptional(metrics.velocityMadeGood?.converted(to: .knots).value, expected: v.expected.vmgKt, tol: v.tolerance.vmgKt, label: "\(v.id).vmg")
      try expectOptional(metrics.timeToGo?.converted(to: .seconds).value, expected: v.expected.ttgS, tol: v.tolerance.ttgS, label: "\(v.id).ttg")
    }
  }

  @Test("Great-circle & rhumb-line projection vectors")
  func projections() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.projections
    #expect(!vectors.isEmpty)

    for v in vectors {
      let dist = Measurement(value: v.distanceM, unit: UnitLength.meters)
      let brg = Measurement(value: v.bearingDegTrue, unit: UnitAngle.degrees)
      let projected: CLLocationCoordinate2D? = switch v.model {
      case "great_circle":
        v.origin.clCoordinate.greatCircleCoordinate(atDistance: dist, bearing: brg)
      case "rhumb_line":
        v.origin.clCoordinate.rhumbCoordinate(atDistance: dist, bearing: brg)
      default:
        nil
      }

      if let expected = v.expectedDestination, let tol = v.toleranceDeg {
        let actual = try #require(projected, "[\(v.id)] expected projected coordinate, got nil")
        #expect(abs(actual.latitude - expected.latDeg) <= tol, "[\(v.id)] lat mismatch")
        #expect(abs(actual.longitude - expected.lonDeg) <= tol, "[\(v.id)] lon mismatch")
      } else {
        #expect(projected == nil, "[\(v.id)] expected nil projection")
      }
    }
  }

  @Test("Measure tool initial pin placement vectors")
  func measureToolInitialPin() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.measureToolInitialPin
    #expect(!vectors.isEmpty)

    for v in vectors {
      let pin = MeasureToolGeometry.initialEndCoordinate(
        from: v.origin.clCoordinate,
        mapScale: v.mapScaleMPerPt.map { Measurement(value: $0, unit: .meters) },
        zoomLevel: v.zoomLevel,
        chartDirection: Measurement(value: v.chartDirectionDeg, unit: .degrees),
        screenDistancePoints: v.screenDistancePt
      )
      let distM = try #require(v.origin.clCoordinate.geodesicDistance(to: pin)?.converted(to: .meters).value)
      let brgDeg = try #require(v.origin.clCoordinate.greatCircleBearing(to: pin)?.converted(to: .degrees).value)
      #expect(abs(distM - v.expectedDistanceM) <= v.toleranceDistanceM, "[\(v.id)] distance mismatch")
      #expect(abs(brgDeg - v.expectedBearingDegTrue) <= v.toleranceBearingDeg, "[\(v.id)] bearing mismatch")
    }
  }

  @Test("Anti-meridian polyline splitter vectors")
  func antiMeridianPolylineSplit() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.antimeridianPolylineSplit
    #expect(!vectors.isEmpty)

    for v in vectors {
      let parts = AntiMeridianSplitter.split(v.inputCoordinates.map(\.clCoordinate))
      #expect(parts.count == v.expectedParts.count, "[\(v.id)] part count mismatch")
      for (partIdx, (actualPart, expectedPart)) in zip(parts, v.expectedParts).enumerated() {
        #expect(actualPart.count == expectedPart.count, "[\(v.id)] part \(partIdx) point count mismatch")
        for (ptIdx, (a, e)) in zip(actualPart, expectedPart).enumerated() {
          #expect(abs(a.latitude - e.latDeg) <= v.toleranceDeg, "[\(v.id)] part[\(partIdx)][\(ptIdx)] lat mismatch")
          #expect(abs(a.longitude - e.lonDeg) <= v.toleranceDeg, "[\(v.id)] part[\(partIdx)][\(ptIdx)] lon mismatch")
        }
      }
    }
  }

  @Test("Angle normalization & 3-digit bearing formatting vectors")
  func angleNormalization() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.angleNormalization
    #expect(!vectors.isEmpty)

    for v in vectors {
      let angle = Measurement(value: v.inputDeg, unit: UnitAngle.degrees)
      let normalized = angle.normalizedDegrees
      #expect(normalized >= 0.0 && normalized < 360.0, "[\(v.id)] normalized angle out of [0, 360): \(normalized)")
      #expect(abs(normalized - v.expectedNormalizedDeg) <= v.toleranceDeg, "[\(v.id)] expected \(v.expectedNormalizedDeg), got \(normalized)")
      #expect(angle.marineBearingFormatted == v.expectedBearingFormatted, "[\(v.id)] formatted mismatch")
    }
  }

  @Test("True <-> Magnetic conversion & declination formatting vectors")
  func trueMagneticConversion() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.trueMagneticConversion
    #expect(!vectors.isEmpty)

    for v in vectors {
      let decl = Measurement(value: v.declinationDeg, unit: UnitAngle.degrees)
      #expect(decl.marineDeclinationFormatted == v.expectedDeclinationFormatted, "[\(v.id)] declination format mismatch")

      let magnetic = Measurement(value: v.trueDeg - v.declinationDeg, unit: UnitAngle.degrees).normalizedDegrees
      #expect(abs(magnetic - v.expectedMagneticDeg) <= v.toleranceDeg, "[\(v.id)] expected magnetic \(v.expectedMagneticDeg), got \(magnetic)")

      let roundTrippedTrue = Measurement(value: magnetic + v.declinationDeg, unit: UnitAngle.degrees).normalizedDegrees
      #expect(abs(roundTrippedTrue - v.trueDeg) <= v.toleranceDeg, "[\(v.id)] round-trip true mismatch")
    }
  }

  @Test("Active route state transition vectors")
  func activeRouteTransitions() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.activeRouteTransitions
    #expect(!vectors.isEmpty)

    let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)

    for v in vectors {
      let initial = makeActiveRoute(from: v.initial, activatedAt: activatedAt)
      let actual: ActiveRoute? = switch v.command.kind {
      case "advance":
        initial.advanced(pointCount: v.pointCount)
      case "retreat":
        initial.retreated()
      case "direct_to":
        v.command.targetIndex.flatMap { initial.directTo(targetIndex: $0, pointCount: v.pointCount) }
      case "turn_back":
        initial.turnedBack(pointCount: v.pointCount)
      case "lock_boat_origin":
        v.command.coordinate.map { initial.lockingBoatOrigin($0.clCoordinate) }
      default:
        nil
      }

      if let expectedSnapshot = v.expectedResult {
        let expected = makeActiveRoute(from: expectedSnapshot, activatedAt: activatedAt)
        #expect(actual == expected, "[\(v.id)] transition mismatch")
      } else {
        #expect(actual == nil, "[\(v.id)] expected nil result")
      }
    }
  }

  // MARK: - Helpers

  private func expectOptional(
    _ actual: Double?,
    expected: Double?,
    tol: Double?,
    label: String
  ) throws {
    if let expected {
      let tolerance = try #require(tol, "[\(label)] non-null expected value requires non-null tolerance")
      let value = try #require(actual, "[\(label)] expected \(expected), got nil")
      #expect(abs(value - expected) <= tolerance, "[\(label)] expected \(expected) ±\(tolerance), got \(value)")
    } else {
      #expect(actual == nil, "[\(label)] expected nil, got \(String(describing: actual))")
    }
  }

  private func makeActiveRoute(from snapshot: GoldenActiveRouteStateSnapshot, activatedAt: Date) -> ActiveRoute {
    let direction: RouteDirection = snapshot.direction == "backward" ? .backward : .forward
    let origin: ActiveRouteLegOrigin = switch snapshot.originKind {
    case "planned_previous_point": .plannedPreviousPoint
    case "boat_locked": .boat(snapshot.lockedOrigin?.clCoordinate)
    default: .boat(nil)
    }
    return ActiveRoute(
      routeID: "golden-route",
      direction: direction,
      targetIndex: snapshot.targetIndex,
      origin: origin,
      activatedAt: activatedAt
    )
  }
}

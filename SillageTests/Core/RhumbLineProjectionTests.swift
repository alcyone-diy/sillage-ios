//
//  RhumbLineProjectionTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("RhumbLineProjection Edge Cases")
struct RhumbLineProjectionTests {

  @Test("Multi-wrap westward projection (degreesLon < -540°) normalizes longitude into [-180, 180]")
  func multiWrapWestwardLongitudeNormalization() throws {
    // At 80°N, cos(80°) ≈ 0.17365, so 10,000 km due West spans ~518° of longitude.
    // Starting at -170°W gives raw degreesLon ≈ -688° (< -540°).
    let origin = CLLocationCoordinate2D(latitude: 80.0, longitude: -170.0)
    let west = Measurement<UnitAngle>(value: 270.0, unit: .degrees)
    let distance = Measurement<UnitLength>(value: 10_000_000.0, unit: .meters)

    let projected = try #require(origin.rhumbCoordinate(atDistance: distance, bearing: west))

    #expect(CLLocationCoordinate2DIsValid(projected))
    #expect(projected.longitude >= -180.0 && projected.longitude <= 180.0)
    #expect(abs(projected.latitude - 80.0) < 1e-9)

    // Independent oracle along a parallel: dLonRad = -distance / (R * cos(lat))
    let latRad = 80.0 * .pi / 180.0
    let expectedRawDeg = -170.0 - (10_000_000.0 / (6_371_000.0 * cos(latRad))) * (180.0 / .pi)
    let expectedLon = expectedRawDeg.remainder(dividingBy: 360.0)
    #expect(abs(projected.longitude - expectedLon) < 1e-9)
  }

  @Test("Multi-wrap eastward and anti-meridian projections match analytical oracle and stay in [-180, 180]")
  func multiWrapEastwardAndAntiMeridian() throws {
    let highLat = CLLocationCoordinate2D(latitude: 80.0, longitude: 170.0)
    let east = Measurement<UnitAngle>(value: 90.0, unit: .degrees)
    let longDistance = Measurement<UnitLength>(value: 10_000_000.0, unit: .meters)

    let eastWrapped = try #require(highLat.rhumbCoordinate(atDistance: longDistance, bearing: east))
    #expect(CLLocationCoordinate2DIsValid(eastWrapped))
    #expect(eastWrapped.longitude >= -180.0 && eastWrapped.longitude <= 180.0)
    #expect(abs(eastWrapped.latitude - 80.0) < 1e-9)

    let highLatRad = 80.0 * .pi / 180.0
    let expectedEastRawDeg = 170.0 + (10_000_000.0 / (6_371_000.0 * cos(highLatRad))) * (180.0 / .pi)
    let expectedEastLon = expectedEastRawDeg.remainder(dividingBy: 360.0)
    #expect(abs(eastWrapped.longitude - expectedEastLon) < 1e-9)

    // Anti-meridian crossing due West
    let westOrigin = CLLocationCoordinate2D(latitude: 45.0, longitude: -179.95)
    let west = Measurement<UnitAngle>(value: 270.0, unit: .degrees)
    let shortDistance = Measurement<UnitLength>(value: 10_000.0, unit: .meters)
    let westCrossed = try #require(westOrigin.rhumbCoordinate(atDistance: shortDistance, bearing: west))
    #expect(CLLocationCoordinate2DIsValid(westCrossed))
    #expect(westCrossed.longitude > 0.0 && westCrossed.longitude <= 180.0)
    #expect(abs(westCrossed.latitude - 45.0) < 1e-9)

    // Exact ±180° / ±540° boundary along the equator (360° = 2πR; 180° = πR)
    let equatorOrigin = CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0)
    let halfCircumference = Measurement<UnitLength>(value: .pi * 6_371_000.0, unit: .meters)
    let oneAndHalfCircumference = Measurement<UnitLength>(value: 3.0 * .pi * 6_371_000.0, unit: .meters)

    let atEast180 = try #require(equatorOrigin.rhumbCoordinate(atDistance: halfCircumference, bearing: east))
    let atWest540 = try #require(equatorOrigin.rhumbCoordinate(atDistance: oneAndHalfCircumference, bearing: west))
    #expect(CLLocationCoordinate2DIsValid(atEast180))
    #expect(CLLocationCoordinate2DIsValid(atWest540))
    #expect(abs(abs(atEast180.longitude) - 180.0) < 1e-9)
    #expect(abs(abs(atWest540.longitude) - 180.0) < 1e-9)
  }

  @Test("Exact poles (±90°) are rejected symmetrically")
  func exactPolesRejectedSymmetrically() {
    let northPole = CLLocationCoordinate2D(latitude: 90.0, longitude: 0.0)
    let southPole = CLLocationCoordinate2D(latitude: -90.0, longitude: 0.0)
    let bearings: [Double] = [0.0, 45.0, 90.0, 180.0, 270.0]
    let distances: [Double] = [0.0, 1_000.0]

    for pole in [northPole, southPole] {
      for deg in bearings {
        let bearing = Measurement<UnitAngle>(value: deg, unit: .degrees)
        #expect(CLLocationCoordinate2D.RhumbLineProjection(origin: pole, bearing: bearing) == nil)
        for meters in distances {
          let distance = Measurement<UnitLength>(value: meters, unit: .meters)
          #expect(pole.rhumbCoordinate(atDistance: distance, bearing: bearing) == nil)
        }
      }
    }
  }

  @Test("Polar clamping preserves valid coordinates, longitude on meridians, and zero-distance origin")
  func polarClampingStaysValid() throws {
    let nearNorthPole = CLLocationCoordinate2D(latitude: 89.9, longitude: 10.0)
    let nearSouthPole = CLLocationCoordinate2D(latitude: -89.9, longitude: -25.0)
    let north = Measurement<UnitAngle>(value: 0.0, unit: .degrees)
    let south = Measurement<UnitAngle>(value: 180.0, unit: .degrees)
    let obliqueNorthEast = Measurement<UnitAngle>(value: 45.0, unit: .degrees)
    let distance = Measurement<UnitLength>(value: 50_000.0, unit: .meters)

    let clampedNorth = try #require(nearNorthPole.rhumbCoordinate(atDistance: distance, bearing: north))
    #expect(CLLocationCoordinate2DIsValid(clampedNorth))
    #expect(abs(clampedNorth.latitude - 89.9) < 1e-9)
    #expect(abs(clampedNorth.longitude - 10.0) < 1e-9)

    let clampedSouth = try #require(nearSouthPole.rhumbCoordinate(atDistance: distance, bearing: south))
    #expect(CLLocationCoordinate2DIsValid(clampedSouth))
    #expect(abs(clampedSouth.latitude - (-89.9)) < 1e-9)
    #expect(abs(clampedSouth.longitude - (-25.0)) < 1e-9)

    // Oblique trajectory entering the polar clamp remains valid
    let obliqueStart = CLLocationCoordinate2D(latitude: 89.5, longitude: 170.0)
    let obliqueClamped = try #require(obliqueStart.rhumbCoordinate(atDistance: Measurement(value: 200_000.0, unit: .meters), bearing: obliqueNorthEast))
    #expect(CLLocationCoordinate2DIsValid(obliqueClamped))
    #expect(abs(obliqueClamped.latitude - 89.9) < 1e-9)
    #expect(obliqueClamped.longitude >= -180.0 && obliqueClamped.longitude <= 180.0)

    // Zero distance preserves exact origin even between 89.9° and 90.0°
    let ultraHighLat = CLLocationCoordinate2D(latitude: 89.95, longitude: 12.5)
    let zeroDistance = Measurement<UnitLength>(value: 0.0, unit: .meters)
    let samePoint = try #require(ultraHighLat.rhumbCoordinate(atDistance: zeroDistance, bearing: obliqueNorthEast))
    #expect(samePoint == ultraHighLat)
  }

  @Test("Invalid origins, distances, and bearings are rejected across rhumb, great circle, and circularPolygon")
  func rejectsInvalidInputsConsistently() {
    let validOrigin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let validBearing = Measurement<UnitAngle>(value: 90.0, unit: .degrees)
    let validDistance = Measurement<UnitLength>(value: 1_000.0, unit: .meters)

    let invalidOrigins: [CLLocationCoordinate2D] = [
      CLLocationCoordinate2D(latitude: 95.0, longitude: 0.0),
      CLLocationCoordinate2D(latitude: -95.0, longitude: 0.0),
      CLLocationCoordinate2D(latitude: 45.0, longitude: 181.0),
      CLLocationCoordinate2D(latitude: 45.0, longitude: -181.0),
      kCLLocationCoordinate2DInvalid,
      CLLocationCoordinate2D(latitude: .nan, longitude: 0.0),
      CLLocationCoordinate2D(latitude: 0.0, longitude: .infinity)
    ]

    for origin in invalidOrigins {
      #expect(CLLocationCoordinate2D.RhumbLineProjection(origin: origin, bearing: validBearing) == nil)
      #expect(origin.rhumbCoordinate(atDistance: validDistance, bearing: validBearing) == nil)
      #expect(origin.greatCircleCoordinate(atDistance: validDistance, bearing: validBearing) == nil)
      #expect(origin.circularPolygon(radius: validDistance) == [])
    }

    let invalidDistances: [Measurement<UnitLength>] = [
      Measurement(value: -1.0, unit: .meters),
      Measurement(value: .nan, unit: .meters),
      Measurement(value: .infinity, unit: .meters),
      Measurement(value: .greatestFiniteMagnitude, unit: .kilometers)
    ]
    for distance in invalidDistances {
      #expect(validOrigin.rhumbCoordinate(atDistance: distance, bearing: validBearing) == nil)
      #expect(validOrigin.greatCircleCoordinate(atDistance: distance, bearing: validBearing) == nil)
    }

    let invalidBearings: [Measurement<UnitAngle>] = [
      Measurement(value: .nan, unit: .degrees),
      Measurement(value: .infinity, unit: .degrees),
      Measurement(value: -.infinity, unit: .degrees),
      Measurement(value: .greatestFiniteMagnitude, unit: .revolutions)
    ]
    for bearing in invalidBearings {
      #expect(CLLocationCoordinate2D.RhumbLineProjection(origin: validOrigin, bearing: bearing) == nil)
      #expect(validOrigin.rhumbCoordinate(atDistance: validDistance, bearing: bearing) == nil)
      #expect(validOrigin.greatCircleCoordinate(atDistance: validDistance, bearing: bearing) == nil)
    }
  }
}

//
//  MeasureToolGeometryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Measure Tool Geometry Tests")
struct MeasureToolGeometryTests {

  @Test("Projects Pin B at exact screen distance and 45° North-East when mapScale is provided")
  func initialEndCoordinateWithMapScale() throws {
    let origin = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let end = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: Measurement(value: 5.0, unit: .meters),
      zoomLevel: 10.0,
      chartDirection: Measurement(value: 0.0, unit: .degrees)
    )

    // 120 points * 5 meters/point = 600 meters
    let distanceMeters = try #require(origin.geodesicDistance(to: end)).converted(to: .meters).value
    #expect(abs(distanceMeters - 600.0) < 10.0)

    // Bearing should be ~45° (North-East)
    let bearingDegrees = try #require(origin.greatCircleBearing(to: end)).converted(to: .degrees).value
    #expect(abs(bearingDegrees - 45.0) < 2.0)
  }

  @Test("Applies chartDirection rotation and normalizes wrap-around past 360°")
  func initialEndCoordinateWithRotatedChartDirection() throws {
    let origin = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let scale = Measurement(value: 5.0, unit: UnitLength.meters)

    // 1. Chart rotated 90° (Course-Up East): 45° + 90° = 135° (South-East)
    let end90 = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: scale,
      zoomLevel: 12.0,
      chartDirection: Measurement(value: 90.0, unit: .degrees)
    )
    let bearing90 = try #require(origin.greatCircleBearing(to: end90)).converted(to: .degrees).value
    #expect(abs(bearing90 - 135.0) < 2.0)

    // 2. Chart rotated 350°: 45° + 350° = 395° -> normalized to 35°
    let end350 = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: scale,
      zoomLevel: 12.0,
      chartDirection: Measurement(value: 350.0, unit: .degrees)
    )
    let bearing350 = try #require(origin.greatCircleBearing(to: end350)).converted(to: .degrees).value
    #expect(abs(bearing350 - 35.0) < 2.0)
  }

  @Test("Falls back to 512pt Web Mercator zoom scale when mapScale is nil")
  func initialEndCoordinateWithoutMapScaleUsesZoomFallback() throws {
    let origin = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let zoomLevel = 14.0

    let end = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: nil,
      zoomLevel: zoomLevel,
      chartDirection: Measurement(value: 0.0, unit: .degrees)
    )

    let latRad = Measurement(value: 47.0, unit: UnitAngle.degrees).converted(to: .radians).value
    let expectedMpp = MeasureToolGeometry.equatorialMetersPerPointAtZoomZero.converted(to: .meters).value
      * cos(latRad) / pow(2.0, zoomLevel)
    let expectedDistanceMeters = MeasureToolGeometry.defaultInitialPinScreenDistance * expectedMpp

    let actualDistanceMeters = try #require(origin.geodesicDistance(to: end)).converted(to: .meters).value
    #expect(abs(actualDistanceMeters - expectedDistanceMeters) < 10.0)
  }

  @Test("Clamps zoom fallback scale near the pole so Pin B never collapses onto Pin A")
  func polarZoomFallbackClampsMinimumScale() throws {
    let nearPole = CLLocationCoordinate2D(latitude: 89.999, longitude: 0.0)
    let end = MeasureToolGeometry.initialEndCoordinate(
      from: nearPole,
      mapScale: nil,
      zoomLevel: 22.0,
      chartDirection: Measurement(value: 0.0, unit: .degrees)
    )

    // Minimum fallback 0.05 m/pt * 120 pt = 6.0 m
    let distanceMeters = try #require(nearPole.geodesicDistance(to: end)).converted(to: .meters).value
    #expect(distanceMeters >= 5.0)
    #expect(CLLocationCoordinate2DIsValid(end))
  }

  @Test("Respects custom screenDistancePoints and non-meter mapScale units")
  func customScreenDistanceAndUnitConversion() throws {
    let origin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    // 0.01 km/pt = 10 m/pt; 50 pt -> 500 m
    let end = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: Measurement(value: 0.01, unit: .kilometers),
      zoomLevel: 10.0,
      chartDirection: Measurement(value: 0.0, unit: .degrees),
      screenDistancePoints: 50.0
    )

    let distanceMeters = try #require(origin.geodesicDistance(to: end)).converted(to: .meters).value
    #expect(abs(distanceMeters - 500.0) < 10.0)
  }

  @Test("Falls back to zoom scale when mapScale is zero, negative, NaN, or infinite")
  func invalidMapScaleFallsBackToZoomLevel() {
    let origin = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let zoomLevel = 14.0
    let direction = Measurement(value: 0.0, unit: UnitAngle.degrees)

    let expectedFallback = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: nil,
      zoomLevel: zoomLevel,
      chartDirection: direction
    )

    let invalidScales: [Measurement<UnitLength>] = [
      Measurement(value: 0.0, unit: .meters),
      Measurement(value: -5.0, unit: .meters),
      Measurement(value: .nan, unit: .meters),
      Measurement(value: .infinity, unit: .meters)
    ]

    for invalidScale in invalidScales {
      let result = MeasureToolGeometry.initialEndCoordinate(
        from: origin,
        mapScale: invalidScale,
        zoomLevel: zoomLevel,
        chartDirection: direction
      )
      #expect(result == expectedFallback)
    }
  }

  @Test("Produces valid WGS-84 coordinates even at extreme or non-finite degenerate origins")
  func degenerateOriginsStayWithinValidBounds() {
    let direction = Measurement(value: 0.0, unit: UnitAngle.degrees)
    let extremeOrigins = [
      CLLocationCoordinate2D(latitude: 90.0, longitude: 180.0),
      CLLocationCoordinate2D(latitude: -90.0, longitude: -180.0),
      CLLocationCoordinate2D(latitude: .nan, longitude: .nan)
    ]

    for origin in extremeOrigins {
      let end = MeasureToolGeometry.initialEndCoordinate(
        from: origin,
        mapScale: Measurement(value: 5.0, unit: .meters),
        zoomLevel: 12.0,
        chartDirection: direction
      )
      #expect(CLLocationCoordinate2DIsValid(end))
    }
  }

  @Test("Falls back to default screen separation when screenDistancePoints is zero, negative, or non-finite")
  func invalidScreenDistanceFallsBackToDefault() {
    let origin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let mapScale = Measurement(value: 10.0, unit: UnitLength.meters)
    let direction = Measurement(value: 0.0, unit: UnitAngle.degrees)

    let expected = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: mapScale,
      zoomLevel: 12.0,
      chartDirection: direction
    )

    for invalidDistance in [0.0, -50.0, Double.nan, Double.infinity, -Double.infinity] {
      let result = MeasureToolGeometry.initialEndCoordinate(
        from: origin,
        mapScale: mapScale,
        zoomLevel: 12.0,
        chartDirection: direction,
        screenDistancePoints: invalidDistance
      )
      #expect(result == expected)
    }
  }

  @Test("Clamps non-finite zoom fallback scale to minimum fallback so Pin B stays valid and separated")
  func nonFiniteZoomFallbackStaysValid() throws {
    let origin = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let end = MeasureToolGeometry.initialEndCoordinate(
      from: origin,
      mapScale: nil,
      zoomLevel: .nan,
      chartDirection: Measurement(value: 0.0, unit: .degrees)
    )

    #expect(CLLocationCoordinate2DIsValid(end))
    let distanceMeters = try #require(origin.geodesicDistance(to: end)).converted(to: .meters).value
    #expect(distanceMeters >= 5.0)
  }
}

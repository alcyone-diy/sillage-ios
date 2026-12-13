//
//  MeasureToolGeometry.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Pure geometric helpers for the 2-point nautical measurement tool.
public enum MeasureToolGeometry: Sendable {
  /// Default screen distance (in points) separating Pin A and Pin B upon activation.
  public nonisolated static let defaultInitialPinScreenDistance: Double = 120.0

  /// Web Mercator (512pt world tile extent) equatorial scale at zoom 0:
  /// 40,075,016.686 m / 512 = 78,271.51696 meters per point.
  public nonisolated static let equatorialMetersPerPointAtZoomZero = Measurement(
    value: 78_271.51696,
    unit: UnitLength.meters
  )

  /// Minimum valid positive map scale threshold (0 m/pt) used to reject degenerate scales.
  private nonisolated static let zeroLength = Measurement(
    value: 0.0,
    unit: UnitLength.meters
  )

  /// Lower bound for the Mercator zoom fallback near the poles so Pin B never collapses onto Pin A.
  private nonisolated static let minimumFallbackMetersPerPoint = Measurement(
    value: 0.05,
    unit: UnitLength.meters
  )

  /// Upper-right screen bearing (45° clockwise from top of viewport).
  private nonisolated static let initialScreenBearing = Measurement(
    value: 45.0,
    unit: UnitAngle.degrees
  )

  /// Computes an initial end coordinate positioned at a fixed screen distance from `origin`,
  /// keeping the initial on-screen separation between Pin A and Pin B independent of map zoom and rotation.
  ///
  /// - Parameters:
  ///   - origin: Start coordinate (Pin A).
  ///   - mapScale: Current map scale (ground length per screen point), or `nil` to fall back to Web Mercator zoom math.
  ///   - zoomLevel: Current MapLibre zoom level (used when `mapScale` is `nil`).
  ///   - chartDirection: Current chart heading/rotation (0° = North-Up).
  ///   - screenDistancePoints: Desired initial screen separation in points.
  /// - Returns: Projected coordinate for Pin B.
  public nonisolated static func initialEndCoordinate(
    from origin: CLLocationCoordinate2D,
    mapScale: Measurement<UnitLength>?,
    zoomLevel: Double,
    chartDirection: Measurement<UnitAngle>,
    screenDistancePoints: Double = defaultInitialPinScreenDistance
  ) -> CLLocationCoordinate2D {
    // 1. Retrieve current map scale (length per point), or fall back to 512pt Web Mercator scale for the active zoom.
    // Non-positive or non-finite mapScale values fall back to zoom math so Pin B never collapses onto Pin A.
    let scalePerPoint: Measurement<UnitLength>
    if let mapScale, mapScale.value.isFinite, mapScale > zeroLength {
      scalePerPoint = mapScale
    } else {
      let latRadians = Measurement(value: origin.latitude, unit: UnitAngle.degrees).converted(to: .radians).value
      let calculatedScale = equatorialMetersPerPointAtZoomZero * (cos(latRadians) / pow(2.0, zoomLevel))
      scalePerPoint = calculatedScale.value.isFinite
        ? max(calculatedScale, minimumFallbackMetersPerPoint)
        : minimumFallbackMetersPerPoint
    }

    // 2. Physical ground distance corresponding to the fixed screen separation in points.
    let effectiveScreenDistance = (screenDistancePoints.isFinite && screenDistancePoints > 0)
      ? screenDistancePoints
      : defaultInitialPinScreenDistance
    let groundDistance = scalePerPoint * effectiveScreenDistance

    // 3. Orient towards the upper right of the screen (45°), normalized in [0, 360) with chart rotation applied.
    let rawBearing = initialScreenBearing + chartDirection
    let geographicBearing = Measurement(value: rawBearing.normalizedDegrees, unit: UnitAngle.degrees)

    // 4. Project along a Rhumb line (constant visual bearing on Mercator charts) with Great Circle fallback.
    if let projectedCoord = origin.rhumbCoordinate(atDistance: groundDistance, bearing: geographicBearing) ??
                            origin.greatCircleCoordinate(atDistance: groundDistance, bearing: geographicBearing) {
      return projectedCoord
    }

    // Fallback in extreme degenerate conditions, kept strictly within valid WGS-84 coordinate bounds.
    return clampedFallbackCoordinate(from: origin)
  }

  private nonisolated static func clampedFallbackCoordinate(from origin: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    let baseLat = origin.latitude.isFinite ? min(max(origin.latitude, -90.0), 90.0) : 0.0
    let baseLon = origin.longitude.isFinite ? origin.longitude : 0.0
    let offsetLat = (baseLat + 0.001 <= 90.0) ? (baseLat + 0.001) : (baseLat - 0.001)
    let rawLon = baseLon + 0.001
    let wrappedLon = ((rawLon + 180.0).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0) - 180.0
    return CLLocationCoordinate2D(latitude: offsetLat, longitude: wrappedLon)
  }
}

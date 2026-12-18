//
//  GeodesicConstants.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

public enum GeodesicConstants {
  /// Standard IUGG mean spherical Earth radius (6,371,000 m) used across spherical and loxodromic projections.
  nonisolated public static let earthMeanRadius = Measurement(value: 6_371_000.0, unit: UnitLength.meters)

  /// WGS-84 reference ellipsoid parameters (NIMA TR8350.2).
  public enum WGS84 {
    /// Equatorial radius (semi-major axis `a`).
    nonisolated public static let semiMajorAxis = Measurement(value: 6_378_137.0, unit: UnitLength.meters)

    /// Reciprocal of flattening (`1 / f`).
    nonisolated public static let inverseFlattening: Double = 298.257223563

    /// Ellipsoidal flattening (`f = 1 / 298.257223563`).
    nonisolated public static let flattening: Double = 1.0 / inverseFlattening

    /// Polar radius (`b = a * (1 - f)`).
    nonisolated public static let semiMinorAxis = Measurement(
      value: semiMajorAxis.value * (1.0 - flattening),
      unit: UnitLength.meters
    )
  }
}

/// Pre-computed scalar unit factors and fast-path extractors derived once from `Foundation.Measurement`
/// (never manual `* .pi / 180` formulas) for 1 Hz geodesic, kinematic, and geomagnetic math boundaries.
internal enum MeasurementMathBoundary {
  nonisolated static let earthRadiusMeters: Double =
    GeodesicConstants.earthMeanRadius.converted(to: .meters).value
  nonisolated static let radiansPerDegree: Double =
    Measurement(value: 1.0, unit: UnitAngle.degrees).converted(to: .radians).value
  nonisolated static let degreesPerRadian: Double =
    Measurement(value: 1.0, unit: UnitAngle.radians).converted(to: .degrees).value
  nonisolated static let piRadians: Double =
    Measurement(value: 180.0, unit: UnitAngle.degrees).converted(to: .radians).value
  nonisolated static let twoPiRadians: Double =
    Measurement(value: 360.0, unit: UnitAngle.degrees).converted(to: .radians).value
  nonisolated static let kilometersPerMeter: Double =
    Measurement(value: 1.0, unit: UnitLength.meters).converted(to: .kilometers).value

  nonisolated static func meters(from length: Measurement<UnitLength>) -> Double {
    length.unit == .meters ? length.value : length.converted(to: .meters).value
  }

  nonisolated static func metersPerSecond(from speed: Measurement<UnitSpeed>) -> Double {
    speed.unit == .metersPerSecond ? speed.value : speed.converted(to: .metersPerSecond).value
  }

  nonisolated static func radians(from angle: Measurement<UnitAngle>) -> Double {
    if angle.unit == .radians { return angle.value }
    if angle.unit == .degrees { return angle.value * radiansPerDegree }
    return angle.converted(to: .radians).value
  }

  nonisolated static func degrees(from angle: Measurement<UnitAngle>) -> Double {
    if angle.unit == .degrees { return angle.value }
    if angle.unit == .radians { return angle.value * degreesPerRadian }
    return angle.converted(to: .degrees).value
  }
}

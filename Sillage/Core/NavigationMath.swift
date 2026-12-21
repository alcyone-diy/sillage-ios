//
//  NavigationMath.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

// MARK: - Geodesic & Spherical Navigation Math
//
// Architectural Decision (Ellipsoid vs. Sphere):
// 1. Point-to-point surface distances (`distance(to:)`, `geodesicDistance(to:)`) use Vincenty's
//    inverse formula on the WGS-84 reference ellipsoid (~0.5 mm precision), falling back to
//    spherical Haversine strictly when iterative convergence fails near exact antipodes.
// 2. Chart-space projections, bearings, and Cross-Track Error (`circularPolygon`,
//    `greatCircleCoordinate`, `rhumbCoordinate`, `greatCircleBearing`, `crossTrackError`)
//    intentionally use the spherical / loxodromic Earth model (`GeodesicConstants.earthMeanRadius`)
//    to stay geometrically consistent with Web Mercator map rendering and spherical trigonometry.

extension CLLocationCoordinate2D {

  private nonisolated static let vincentyMaxIterations = 200
  private nonisolated static let vincentyConvergenceTolerance = 1e-12

  private nonisolated static let wgs84SemiMajorMeters: Double =
    GeodesicConstants.WGS84.semiMajorAxis.converted(to: .meters).value
  private nonisolated static let wgs84SemiMinorMeters: Double =
    GeodesicConstants.WGS84.semiMinorAxis.converted(to: .meters).value
  private nonisolated static let wgs84Flattening: Double = GeodesicConstants.WGS84.flattening
  private nonisolated static let wgs84SecondEccentricitySquared: Double =
    (wgs84SemiMajorMeters * wgs84SemiMajorMeters - wgs84SemiMinorMeters * wgs84SemiMinorMeters)
    / (wgs84SemiMinorMeters * wgs84SemiMinorMeters)

  private nonisolated static let circularPolygonPointCount = 64
  private nonisolated static let circularPolygonUnitCircle: [(sinBearing: Double, cosBearing: Double)] = {
    let degreeStep = 360.0 / Double(circularPolygonPointCount)
    return (0..<circularPolygonPointCount).map { index in
      let angleRadians = Double(index) * degreeStep * MeasurementMathBoundary.radiansPerDegree
      return (sin(angleRadians), cos(angleRadians))
    }
  }()

  /// Precomputed trigonometric invariants for projecting multiple distances along the same
  /// constant-bearing rhumb line (loxodrome) from a fixed origin.
  internal struct RhumbLineProjection: Sendable {
    private let origin: CLLocationCoordinate2D
    private let lat1Radians: Double
    private let lon1Radians: Double
    private let cosLat1: Double
    private let mercatorTanLat1: Double
    private let cosCourse: Double
    private let sinCourse: Double

    nonisolated init?(origin: CLLocationCoordinate2D, bearing: Measurement<UnitAngle>) {
      // A rhumb line (loxodrome) is undefined at the exact poles where Mercator projection diverges;
      // rejecting both ±90° symmetrically prevents IEEE-754 asymmetry between tan(0) and tan(π/2).
      guard CLLocationCoordinate2DIsValid(origin),
            abs(origin.latitude) < 90.0,
            bearing.value.isFinite else {
        return nil
      }
      let lat1Rad = origin.latitude * MeasurementMathBoundary.radiansPerDegree
      let lon1Rad = origin.longitude * MeasurementMathBoundary.radiansPerDegree
      let courseRad = MeasurementMathBoundary.radians(from: bearing)
      // Why: `.pi / 4` is the π/4 term of the Mercator stretched-latitude formula ln(tan(π/4 + φ/2)),
      // not a unit conversion; `lat1Rad` is already in radians at this math boundary.
      let mercatorTan = tan(.pi / 4.0 + lat1Rad / 2.0)
      guard courseRad.isFinite, mercatorTan.isFinite, mercatorTan > 0.0 else {
        return nil
      }

      self.origin = origin
      self.lat1Radians = lat1Rad
      self.lon1Radians = lon1Rad
      self.cosLat1 = cos(lat1Rad)
      self.mercatorTanLat1 = mercatorTan
      self.cosCourse = cos(courseRad)
      self.sinCourse = sin(courseRad)
    }

    nonisolated func coordinate(atDistance distance: Measurement<UnitLength>) -> CLLocationCoordinate2D? {
      guard distance.value.isFinite, distance.value >= 0 else { return nil }
      let distanceInMeters = MeasurementMathBoundary.meters(from: distance)
      guard distanceInMeters.isFinite else { return nil }
      if distanceInMeters == 0.0 {
        return origin
      }
      let angularDistanceRadians = distanceInMeters / MeasurementMathBoundary.earthRadiusMeters

      let lat2Radians = lat1Radians + angularDistanceRadians * cosCourse

      var lat2Deg = lat2Radians * MeasurementMathBoundary.degreesPerRadian
      // Clamp latitude to avoid division by zero (infinity) at the poles in Mercator projections
      if lat2Deg > 89.9 { lat2Deg = 89.9 }
      if lat2Deg < -89.9 { lat2Deg = -89.9 }

      let clampedLat2Radians = lat2Deg * MeasurementMathBoundary.radiansPerDegree
      let dPhi = log(tan(.pi / 4.0 + clampedLat2Radians / 2.0) / mercatorTanLat1)

      let q: Double
      if abs(dPhi) > 1e-12 {
        q = (clampedLat2Radians - lat1Radians) / dPhi
      } else {
        q = cosLat1
      }

      let dLonRadians = angularDistanceRadians * sinCourse / q
      let lon2Radians = lon1Radians + dLonRadians

      let degreesLon = lon2Radians * MeasurementMathBoundary.degreesPerRadian
      let normalizedLonDeg = degreesLon.remainder(dividingBy: 360.0)

      let candidate = CLLocationCoordinate2D(
        latitude: lat2Deg,
        longitude: normalizedLonDeg
      )
      guard CLLocationCoordinate2DIsValid(candidate) else { return nil }

      return candidate
    }
  }

  // MARK: - WGS-84 Ellipsoidal Distance (Vincenty Inverse)

  /// Calculates the geodesic surface distance to `destination` on the WGS-84 reference ellipsoid
  /// using Vincenty's inverse formula, returning `nil` if either coordinate is non-finite or out of geographic bounds.
  nonisolated public func geodesicDistance(to destination: CLLocationCoordinate2D) -> Measurement<UnitLength>? {
    guard self.latitude.isFinite,
          self.longitude.isFinite,
          destination.latitude.isFinite,
          destination.longitude.isFinite,
          abs(self.latitude) <= 90.0,
          abs(destination.latitude) <= 90.0,
          abs(self.longitude) <= 180.0,
          abs(destination.longitude) <= 180.0 else {
      return nil
    }
    return vincentyOrHaversineDistance(to: destination)
  }

  /// Calculates the geodesic surface distance to `destination` on the WGS-84 reference ellipsoid
  /// using Vincenty's inverse formula (with spherical Haversine fallback for near-antipodal pairs).
  /// Delegates directly to `geodesicDistance(to:)` without clamping out-of-bounds coordinates;
  /// returns `.nan` meters when either coordinate is non-finite or outside geographic bounds (`[-90, 90]` / `[-180, 180]`).
  nonisolated public func distance(to destination: CLLocationCoordinate2D) -> Measurement<UnitLength> {
    return geodesicDistance(to: destination) ?? Measurement(value: .nan, unit: .meters)
  }

  private nonisolated func vincentyOrHaversineDistance(to destination: CLLocationCoordinate2D) -> Measurement<UnitLength> {
    let rawDeltaLonDeg = (destination.longitude - self.longitude).truncatingRemainder(dividingBy: 360.0)
    let normalizedDeltaLonDeg: Double
    if rawDeltaLonDeg > 180.0 {
      normalizedDeltaLonDeg = rawDeltaLonDeg - 360.0
    } else if rawDeltaLonDeg < -180.0 {
      normalizedDeltaLonDeg = rawDeltaLonDeg + 360.0
    } else {
      normalizedDeltaLonDeg = rawDeltaLonDeg
    }

    // Fast-path identical coordinates (including ±180° anti-meridian alias and identical poles)
    if self.latitude == destination.latitude && (normalizedDeltaLonDeg == 0.0 || abs(self.latitude) == 90.0) {
      return Measurement(value: 0.0, unit: .meters)
    }

    let f = Self.wgs84Flattening
    let b = Self.wgs84SemiMinorMeters

    let (sinU1, cosU1) = Self.reducedLatitudeTrig(latitudeDegrees: self.latitude, flattening: f)
    let (sinU2, cosU2) = Self.reducedLatitudeTrig(latitudeDegrees: destination.latitude, flattening: f)
    let deltaLonRad = normalizedDeltaLonDeg * MeasurementMathBoundary.radiansPerDegree

    var lambda = deltaLonRad
    var sinSigma = 0.0
    var cosSigma = 0.0
    var sigma = 0.0
    var cos2Alpha = 0.0
    var cos2SigmaM = 0.0
    var converged = false

    for _ in 0..<Self.vincentyMaxIterations {
      let sinLambda = sin(lambda)
      let cosLambda = cos(lambda)

      let term1 = cosU2 * sinLambda
      let term2 = cosU1 * sinU2 - sinU1 * cosU2 * cosLambda
      sinSigma = hypot(term1, term2)
      cosSigma = sinU1 * sinU2 + cosU1 * cosU2 * cosLambda

      if sinSigma == 0.0 {
        if cosSigma >= 0.0 {
          return Measurement(value: 0.0, unit: .meters)
        } else {
          // Exact antipodal singularity; fall back to spherical Haversine.
          break
        }
      }

      sigma = atan2(sinSigma, cosSigma)
      let sinAlpha = (cosU1 * cosU2 * sinLambda) / sinSigma
      cos2Alpha = max(0.0, 1.0 - sinAlpha * sinAlpha)

      if cos2Alpha <= 1e-12 {
        // Equatorial geodesic: sigma1 is indeterminate, Vincenty defines cos(2*sigma_m) = 0.
        cos2SigmaM = 0.0
      } else {
        cos2SigmaM = cosSigma - (2.0 * sinU1 * sinU2) / cos2Alpha
      }

      let c = (f / 16.0) * cos2Alpha * (4.0 + f * (4.0 - 3.0 * cos2Alpha))
      let lambdaPrev = lambda
      let cos2SigmaMSq = cos2SigmaM * cos2SigmaM
      lambda = deltaLonRad + (1.0 - c) * f * sinAlpha * (
        sigma + c * sinSigma * (cos2SigmaM + c * cosSigma * (-1.0 + 2.0 * cos2SigmaMSq))
      )

      if !lambda.isFinite {
        break
      }

      if abs(lambda - lambdaPrev) <= Self.vincentyConvergenceTolerance {
        converged = true
        break
      }
    }

    guard converged else {
      return haversineDistance(to: destination)
    }

    let uSquared = cos2Alpha * Self.wgs84SecondEccentricitySquared
    let coeffA = 1.0 + (uSquared / 16384.0) * (4096.0 + uSquared * (-768.0 + uSquared * (320.0 - 175.0 * uSquared)))
    let coeffB = (uSquared / 1024.0) * (256.0 + uSquared * (-128.0 + uSquared * (74.0 - 47.0 * uSquared)))
    let cos2SigmaMSq = cos2SigmaM * cos2SigmaM
    let sinSigmaSq = sinSigma * sinSigma
    let deltaSigma = coeffB * sinSigma * (
      cos2SigmaM + (coeffB / 4.0) * (
        cosSigma * (-1.0 + 2.0 * cos2SigmaMSq) -
        (coeffB / 6.0) * cos2SigmaM * (-3.0 + 4.0 * sinSigmaSq) * (-3.0 + 4.0 * cos2SigmaMSq)
      )
    )

    let distanceMeters = b * coeffA * (sigma - deltaSigma)
    guard distanceMeters.isFinite, distanceMeters >= 0.0 else {
      return haversineDistance(to: destination)
    }
    return Measurement(value: distanceMeters, unit: .meters)
  }

  private nonisolated static func reducedLatitudeTrig(
    latitudeDegrees: Double,
    flattening: Double
  ) -> (sinU: Double, cosU: Double) {
    if latitudeDegrees >= 90.0 {
      return (1.0, 0.0)
    }
    if latitudeDegrees <= -90.0 {
      return (-1.0, 0.0)
    }
    let phi = latitudeDegrees * MeasurementMathBoundary.radiansPerDegree
    let tanU = (1.0 - flattening) * tan(phi)
    let cosU = 1.0 / hypot(1.0, tanU)
    let sinU = tanU * cosU
    return (sinU, cosU)
  }

  /// Spherical central angle in radians via Haversine, shared by spherical fallback and `crossTrackError`.
  private nonisolated func sphericalAngularDistanceRadians(to destination: CLLocationCoordinate2D) -> Double {
    let lat1 = self.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon1 = self.longitude * MeasurementMathBoundary.radiansPerDegree
    let lat2 = destination.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon2 = destination.longitude * MeasurementMathBoundary.radiansPerDegree

    let dLat = lat2 - lat1
    let dLon = lon2 - lon1

    let sinHalfDLat = sin(dLat * 0.5)
    let sinHalfDLon = sin(dLon * 0.5)
    let rawA = sinHalfDLat * sinHalfDLat + cos(lat1) * cos(lat2) * sinHalfDLon * sinHalfDLon
    let clampedA = min(1.0, max(0.0, rawA))
    return 2.0 * atan2(sqrt(clampedA), sqrt(1.0 - clampedA))
  }

  /// Spherical Great Circle distance fallback (`earthMeanRadius = 6,371,000 m`).
  nonisolated func haversineDistance(to destination: CLLocationCoordinate2D) -> Measurement<UnitLength> {
    let centralAngle = sphericalAngularDistanceRadians(to: destination)
    let distanceMeters = MeasurementMathBoundary.earthRadiusMeters * centralAngle
    return Measurement(value: distanceMeters, unit: .meters)
  }

  // MARK: - Spherical & Loxodromic Projections (Chart / Web Mercator Space)

  /// Generates a mathematically closed polygon (circle) of coordinates representing a radius around a center point
  /// using the spherical Earth model (`GeodesicConstants.earthMeanRadius`).
  /// - Parameter radius: The physical radius as a `Measurement<UnitLength>`.
  /// - Returns: An array of 65 coordinates (64 points + 1 closing point) forming the polygon.
  nonisolated func circularPolygon(radius: Measurement<UnitLength>) -> [CLLocationCoordinate2D]? {
    let radiusInMeters = MeasurementMathBoundary.meters(from: radius)
    guard radiusInMeters.isFinite, radiusInMeters > 0 else { return nil }
    guard CLLocationCoordinate2DIsValid(self) else { return [] }

    let lat1Radians = self.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon1Radians = self.longitude * MeasurementMathBoundary.radiansPerDegree
    let sinLat1 = sin(lat1Radians)
    let cosLat1 = cos(lat1Radians)

    let angularDistanceRadians = radiusInMeters / MeasurementMathBoundary.earthRadiusMeters
    let sinAngular = sin(angularDistanceRadians)
    let cosAngular = cos(angularDistanceRadians)

    let sinLat1CosAngular = sinLat1 * cosAngular
    let cosLat1SinAngular = cosLat1 * sinAngular

    var coordinates = [CLLocationCoordinate2D]()
    coordinates.reserveCapacity(Self.circularPolygonPointCount + 1)

    for (sinBearing, cosBearing) in Self.circularPolygonUnitCircle {
      // Clamp to [-1, 1] so floating-point overshoot (e.g. 1.0 + 2e-16 near the poles) never turns `asin` into NaN.
      let clampedSinLat2 = min(1.0, max(-1.0, sinLat1CosAngular + cosLat1SinAngular * cosBearing))
      let lat2Radians = asin(clampedSinLat2)
      let lon2Radians = lon1Radians + atan2(
        sinBearing * cosLat1SinAngular,
        cosAngular - sinLat1 * clampedSinLat2
      )

      let degreesLon = lon2Radians * MeasurementMathBoundary.degreesPerRadian
      let normalizedLonDeg = degreesLon.remainder(dividingBy: 360.0)
      let lat2Deg = lat2Radians * MeasurementMathBoundary.degreesPerRadian

      let candidate = CLLocationCoordinate2D(latitude: lat2Deg, longitude: normalizedLonDeg)
      if CLLocationCoordinate2DIsValid(candidate) {
        coordinates.append(candidate)
      }
    }

    if let first = coordinates.first {
      coordinates.append(first)
    }

    return coordinates
  }

  /// Projects a coordinate given a distance and bearing using the spherical Great Circle model.
  /// - Parameters:
  ///   - distance: Distance as a `Measurement<UnitLength>`.
  ///   - bearing: The compass bearing as a `Measurement<UnitAngle>` (0 = True North).
  /// - Returns: The projected coordinate, or nil if inputs/outputs are mathematically invalid.
  nonisolated func greatCircleCoordinate(atDistance distance: Measurement<UnitLength>, bearing: Measurement<UnitAngle>) -> CLLocationCoordinate2D? {
    guard distance.value.isFinite, distance.value >= 0, bearing.value.isFinite,
          CLLocationCoordinate2DIsValid(self) else { return nil }

    let distanceInMeters = MeasurementMathBoundary.meters(from: distance)
    let trueCourseRadians = MeasurementMathBoundary.radians(from: bearing)
    guard distanceInMeters.isFinite, trueCourseRadians.isFinite else { return nil }

    let lat1Radians = self.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon1Radians = self.longitude * MeasurementMathBoundary.radiansPerDegree
    let sinLat1 = sin(lat1Radians)
    let cosLat1 = cos(lat1Radians)

    let angularDistanceRadians = distanceInMeters / MeasurementMathBoundary.earthRadiusMeters
    let sinAngular = sin(angularDistanceRadians)
    let cosAngular = cos(angularDistanceRadians)

    let clampedSinLat2 = min(1.0, max(-1.0, sinLat1 * cosAngular + cosLat1 * sinAngular * cos(trueCourseRadians)))
    let lat2Radians = asin(clampedSinLat2)

    let lon2Radians = lon1Radians + atan2(
      sin(trueCourseRadians) * sinAngular * cosLat1,
      cosAngular - sinLat1 * clampedSinLat2
    )

    let degreesLon = lon2Radians * MeasurementMathBoundary.degreesPerRadian
    let normalizedLonDeg = degreesLon.remainder(dividingBy: 360.0)

    let lat2Deg = lat2Radians * MeasurementMathBoundary.degreesPerRadian

    let candidate = CLLocationCoordinate2D(
      latitude: lat2Deg,
      longitude: normalizedLonDeg
    )
    guard CLLocationCoordinate2DIsValid(candidate) else { return nil }

    return candidate
  }

  /// Projects a coordinate given a distance and bearing using the Rhumb Line (loxodromic) model.
  /// This maintains a constant compass heading, rendering as a straight line on a Mercator projection.
  /// - Parameters:
  ///   - distance: Distance as a `Measurement<UnitLength>`.
  ///   - bearing: The compass bearing as a `Measurement<UnitAngle>` (0 = True North).
  /// - Returns: The projected coordinate, or nil if inputs/outputs are mathematically invalid.
  nonisolated func rhumbCoordinate(atDistance distance: Measurement<UnitLength>, bearing: Measurement<UnitAngle>) -> CLLocationCoordinate2D? {
    RhumbLineProjection(origin: self, bearing: bearing)?.coordinate(atDistance: distance)
  }

  /// Calculates the spherical Great Circle initial bearing from this coordinate to another coordinate.
  /// - Parameter destination: The target coordinate.
  /// - Returns: The compass bearing as a `Measurement<UnitAngle>` (0 = True North).
  nonisolated func greatCircleBearing(to destination: CLLocationCoordinate2D) -> Measurement<UnitAngle>? {
    guard self.latitude.isFinite, self.longitude.isFinite,
          destination.latitude.isFinite, destination.longitude.isFinite else { return nil }
    // Technical Design Choice: Indeterminate bearing to identical position returns nil per maritime navigation principles
    guard self.latitude != destination.latitude || self.longitude != destination.longitude else { return nil }

    let lat1 = self.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon1 = self.longitude * MeasurementMathBoundary.radiansPerDegree
    let lat2 = destination.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon2 = destination.longitude * MeasurementMathBoundary.radiansPerDegree

    let dLon = lon2 - lon1
    let cosLat2 = cos(lat2)
    let y = sin(dLon) * cosLat2
    let x = cos(lat1) * sin(lat2) - sin(lat1) * cosLat2 * cos(dLon)
    let bearingRadians = atan2(y, x)

    var bearingDegrees = bearingRadians * MeasurementMathBoundary.degreesPerRadian
    bearingDegrees = (bearingDegrees + 360.0).truncatingRemainder(dividingBy: 360.0)

    guard bearingDegrees.isFinite else { return nil }

    return Measurement(value: bearingDegrees, unit: UnitAngle.degrees)
  }

  /// Calculates the spherical Cross Track Error (XTE) from this coordinate to the Great Circle track line
  /// defined by `origin` and `destination`.
  /// - Parameters:
  ///   - origin: The starting coordinate of the leg track line.
  ///   - destination: The target destination coordinate of the leg track line.
  /// - Returns: Physical cross-track error distance as a `Measurement<UnitLength>`, or `nil` if inputs are invalid or `origin == destination`.
  nonisolated func crossTrackError(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D) -> Measurement<UnitLength>? {
    guard let bearingToDestination = origin.greatCircleBearing(to: destination) else {
      return nil
    }
    return crossTrackError(from: origin, legBearing: bearingToDestination)
  }

  /// Calculates the spherical Cross Track Error (XTE) using a precomputed `origin -> destination`
  /// great-circle bearing so 1 Hz active-leg evaluations avoid recomputing the static leg bearing.
  nonisolated func crossTrackError(
    from origin: CLLocationCoordinate2D,
    legBearing bearingToDestination: Measurement<UnitAngle>
  ) -> Measurement<UnitLength>? {
    guard self.latitude.isFinite, self.longitude.isFinite,
          origin.latitude.isFinite, origin.longitude.isFinite,
          bearingToDestination.value.isFinite else {
      return nil
    }

    // Uses spherical angular distance directly so spherical trigonometry is never mixed with WGS-84 ellipsoidal arc lengths.
    let delta13 = origin.sphericalAngularDistanceRadians(to: self)
    guard delta13.isFinite else { return nil }

    guard delta13 > 0,
          let bearingToCurrent = origin.greatCircleBearing(to: self) else {
      return Measurement(value: 0.0, unit: .meters)
    }

    let theta13 = MeasurementMathBoundary.radians(from: bearingToCurrent)
    let theta12 = MeasurementMathBoundary.radians(from: bearingToDestination)

    let rawSinArg = sin(delta13) * sin(theta13 - theta12)
    let clampedSinArg = min(1.0, max(-1.0, rawSinArg))
    let crossTrackDistanceRadians = asin(clampedSinArg)
    let crossTrackMeters = crossTrackDistanceRadians * MeasurementMathBoundary.earthRadiusMeters

    guard crossTrackMeters.isFinite else { return nil }

    return Measurement(value: crossTrackMeters, unit: .meters)
  }
}

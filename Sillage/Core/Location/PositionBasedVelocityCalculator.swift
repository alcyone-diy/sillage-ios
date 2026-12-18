//
//  PositionBasedVelocityCalculator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Kinematic calculator actor estimating Course Over Ground (COG) and
/// Speed Over Ground (SOG) strictly from successive GPS coordinates and timestamps.
///
/// Concurrency & Performance Design:
/// Isolated as an independent `actor` to offload spherical/trigonometric projections and
/// internal buffer mutations off the MainActor (UI thread).
/// Uses local Euclidean flat-Earth projection (Pythagoras and atan2) instead of
/// computationally expensive Great Circle geodesics (Haversine/Vincenty), which are
/// wasteful and unnecessary over micro-displacements (1–20 meters).
public actor PositionBasedVelocityCalculator {

  public struct VelocityEstimate: Sendable, Equatable {
    public let speedOverGround: Measurement<UnitSpeed>?
    public let speedOverGroundAccuracy: Measurement<UnitSpeed>?
    public let courseOverGround: Measurement<UnitAngle>?
    public let courseOverGroundAccuracy: Measurement<UnitAngle>?

    public init(
      speedOverGround: Measurement<UnitSpeed>?,
      speedOverGroundAccuracy: Measurement<UnitSpeed>?,
      courseOverGround: Measurement<UnitAngle>?,
      courseOverGroundAccuracy: Measurement<UnitAngle>?
    ) {
      self.speedOverGround = speedOverGround
      self.speedOverGroundAccuracy = speedOverGroundAccuracy
      self.courseOverGround = courseOverGround
      self.courseOverGroundAccuracy = courseOverGroundAccuracy
    }
  }

  private struct FixEntry: Sendable {
    let latRad: Double
    let lonRad: Double
    let accuracy: Measurement<UnitLength>
    let accuracyMeters: Double
    let timestamp: Date
  }

  private static let accurateFixTriggerThreshold = Measurement<UnitLength>(value: 15.0, unit: .meters)
  private static let coarseFixRetentionThreshold = Measurement<UnitLength>(value: 20.0, unit: .meters)

  private var history: [FixEntry] = []
  private var wasMoving: Bool = false
  private let windowDuration: TimeInterval
  private let maxGapDuration: TimeInterval

  public init(
    windowDuration: TimeInterval = 6.0,
    maxGapDuration: TimeInterval = 10.0
  ) {
    self.windowDuration = windowDuration
    self.maxGapDuration = maxGapDuration
  }

  /// Calculates the velocity estimate for the newly received position.
  /// - Parameters:
  ///   - coordinate: The current geographic coordinate.
  ///   - horizontalAccuracy: Horizontal accuracy of the fix.
  ///   - timestamp: Acquisition timestamp.
  ///   - noiseMultiplier: Dynamic multiplier applied to the combined fix uncertainty (sigmaD).
  ///   - windowDuration: Optional overriding time window duration in seconds.
  /// - Returns: Velocity estimate with SOG and COG (or nil if stationary/indeterminate).
  public func calculate(
    coordinate: CLLocationCoordinate2D,
    horizontalAccuracy: Measurement<UnitLength>,
    timestamp: Date,
    noiseMultiplier: Double,
    windowDuration: TimeInterval? = nil
  ) -> VelocityEstimate {
    // Reject non-finite coordinates before entering longitude-wrapping loops (guards against infinite `while` on ±inf).
    guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else {
      return VelocityEstimate(
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil
      )
    }

    if let last = history.last {
      let dtImmediate = timestamp.timeIntervalSince(last.timestamp)
      if dtImmediate <= 0 {
        return VelocityEstimate(
          speedOverGround: nil,
          speedOverGroundAccuracy: nil,
          courseOverGround: nil,
          courseOverGroundAccuracy: nil
        )
      }
      if dtImmediate > maxGapDuration {
        history.removeAll()
        wasMoving = false
      }
    }

    let lat2Rad = coordinate.latitude * MeasurementMathBoundary.radiansPerDegree
    let lon2Rad = coordinate.longitude * MeasurementMathBoundary.radiansPerDegree
    let acc1 = MeasurementMathBoundary.meters(from: horizontalAccuracy)

    let currentEntry = FixEntry(
      latRad: lat2Rad,
      lonRad: lon2Rad,
      accuracy: horizontalAccuracy,
      accuracyMeters: acc1,
      timestamp: timestamp
    )
    history.append(currentEntry)

    // Drop coarse initial fixes (e.g. > 20m) only if we retain at least 2 accurate fixes
    if currentEntry.accuracy <= Self.accurateFixTriggerThreshold {
      let accurateCount = history.count { $0.accuracy <= Self.coarseFixRetentionThreshold }
      if accurateCount >= 2 {
        history.removeAll { $0.accuracy > Self.coarseFixRetentionThreshold }
      }
    }

    // Prune entries older than effective window duration (using parameter or actor fallback)
    let effectiveWindowDuration = max(windowDuration ?? self.windowDuration, 0.5)
    let windowCutoff = timestamp.addingTimeInterval(-effectiveWindowDuration)
    history.removeAll { $0.timestamp < windowCutoff }

    guard history.count >= 2 else {
      return VelocityEstimate(
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil
      )
    }

    var selectedBaseline: FixEntry?
    var selectedDx: Double = 0
    var selectedDy: Double = 0
    var selectedDist: Double = 0
    var selectedSigmaD: Double = 0
    var selectedDt: TimeInterval = 0

    // Adaptive Baseline Selection:
    // Evaluate prior fixes from most recent to oldest within effectiveWindowDuration.
    // The most recent fix whose displacement clears the dynamic noise threshold is selected.
    // This minimizes group delay at high SNR / higher speeds while maintaining stability at low speeds.
    for candidate in history.dropLast().reversed() {
      let dtCand = timestamp.timeIntervalSince(candidate.timestamp)
      guard dtCand > 0 && dtCand <= effectiveWindowDuration else { continue }

      let meanLatRad = (candidate.latRad + lat2Rad) * 0.5
      let dLatRad = lat2Rad - candidate.latRad

      var dLonRad = lon2Rad - candidate.lonRad
      while dLonRad > MeasurementMathBoundary.piRadians { dLonRad -= MeasurementMathBoundary.twoPiRadians }
      while dLonRad < -MeasurementMathBoundary.piRadians { dLonRad += MeasurementMathBoundary.twoPiRadians }

      let dx = MeasurementMathBoundary.earthRadiusMeters * dLonRad * cos(meanLatRad)
      let dy = MeasurementMathBoundary.earthRadiusMeters * dLatRad
      let dist = sqrt(dx * dx + dy * dy)

      let acc0 = candidate.accuracyMeters
      let sigmaD = sqrt(acc0 * acc0 + acc1 * acc1)
      let threshold = sigmaD * noiseMultiplier

      if dist >= threshold && dist > 0 {
        selectedBaseline = candidate
        selectedDx = dx
        selectedDy = dy
        selectedDist = dist
        selectedSigmaD = sigmaD
        selectedDt = dtCand
        break
      }
    }

    guard selectedBaseline != nil else {
      // All prior fixes in the window show displacement below the dynamic noise threshold.
      // Vessel is stationary or indeterminate.
      let oldest = history.first ?? currentEntry
      let dtOldest = max(timestamp.timeIntervalSince(oldest.timestamp), 0.001)
      let acc0 = oldest.accuracyMeters
      let sigmaD = sqrt(acc0 * acc0 + acc1 * acc1)
      let sigmaV = sigmaD / dtOldest
      let speedAccuracy = Measurement(value: sigmaV, unit: UnitSpeed.metersPerSecond)
      if wasMoving {
        // Vessel was in active motion: an isolated noisy fix or transient accuracy spike is treated
        // as indeterminate (coasting). We return nil instead of abruptly forcing 0.0 kn, preventing
        // downstream services from prematurely aborting vessel motion and clearing COG.
        wasMoving = false
        return VelocityEstimate(
          speedOverGround: nil,
          speedOverGroundAccuracy: speedAccuracy,
          courseOverGround: nil,
          courseOverGroundAccuracy: nil
        )
      }

      return VelocityEstimate(
        speedOverGround: Measurement(value: 0.0, unit: .metersPerSecond),
        speedOverGroundAccuracy: speedAccuracy,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil
      )
    }

    wasMoving = true

    let sigmaV = selectedSigmaD / selectedDt
    let speedAccuracy = Measurement(value: sigmaV, unit: UnitSpeed.metersPerSecond)
    let speedMps = selectedDist / selectedDt
    let speedOverGround = Measurement(value: speedMps, unit: UnitSpeed.metersPerSecond)

    // Navigation bearing from True North clockwise: theta = atan2(dx, dy)
    let bearingRad = atan2(selectedDx, selectedDy)
    var bearingDeg = bearingRad * MeasurementMathBoundary.degreesPerRadian
    bearingDeg = (bearingDeg + 360.0).truncatingRemainder(dividingBy: 360.0)
    let courseOverGround = Measurement(value: bearingDeg, unit: UnitAngle.degrees)

    // Angular uncertainty: sigma_theta ~ atan2(min(sigmaD, d), d)
    let sigmaThetaRad = atan2(min(selectedSigmaD, selectedDist), selectedDist)
    let sigmaThetaDeg = sigmaThetaRad * MeasurementMathBoundary.degreesPerRadian
    let courseOverGroundAccuracy = Measurement(value: sigmaThetaDeg, unit: UnitAngle.degrees)

    return VelocityEstimate(
      speedOverGround: speedOverGround,
      speedOverGroundAccuracy: speedAccuracy,
      courseOverGround: courseOverGround,
      courseOverGroundAccuracy: courseOverGroundAccuracy
    )
  }

  /// Resets the internal history buffer (e.g., when signal is interrupted or mode is switched).
  public func reset() {
    history.removeAll()
    wasMoving = false
  }
}

//
//  AnchorEvaluator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// The domain evaluation result specifying whether to trigger, resolve, or maintain an anchor alarm.
public enum AnchorEvaluationResult: Sendable, Equatable {
  case maintainState
  case triggerAlarm(reason: AnchorAlarmReason)
  case autoResolveAlarm(reason: ResolutionReason)

  public enum ResolutionReason: Sendable, Equatable {
    case vesselReturnedInCircle(distance: Measurement<UnitLength>)
  }
}

/// A pure domain evaluation engine responsible for evaluating vessel telemetry against an active anchor watch.
public struct AnchorEvaluator: Sendable {
  public init() {}

  /// Worst horizontal accuracy at which a fix is trusted for a watch of `radius` (half the radius).
  public static func requiredAccuracy(for radius: Measurement<UnitLength>) -> Measurement<UnitLength> {
    radius / 2.0
  }

  /// `true` when `accuracy` is a real value (> 0) within `requiredAccuracy(for:)`.
  public static func isAccurateEnough(_ accuracy: Measurement<UnitLength>, for radius: Measurement<UnitLength>) -> Bool {
    accuracy > Measurement(value: 0.0, unit: accuracy.unit) && accuracy <= requiredAccuracy(for: radius)
  }

  /// Evaluates a new GPS fix against the active watch and current watch status.
  /// - Parameters:
  ///   - fix: The incoming domain GPS fix containing coordinates, SOG, COG, and horizontal accuracy.
  ///   - watch: The active anchor watch containing target anchor coordinate and configured radius.
  ///   - currentStatus: The current anchor watch status (`.armed`, `.alarm(reason:)`, etc.).
  ///     - Escalates immediately to `.distanceExceeded` from `.armed`, `.poorAccuracy`, or `.gpsSignalLost`
  ///       (`SAFETY_INVARIANTS.md` §1).
  ///     - Escalates immediately to `.gpsSignalLost` from `.armed`, `.drag`, or `.poorAccuracy` on invalid
  ///       accuracy (`<= 0`) or invalid coordinates.
  ///     - Never downgrades a confirmed `.drag` alarm to `.poorAccuracy` (avoids losing drag urgency or
  ///       ping-ponging mute state when accuracy oscillates around `radius / 2`).
  ///   - precomputedDistance: Optional geodesic distance already computed between `watch.coordinate` and `fix.coordinate`
  ///     to avoid a redundant Vincenty calculation on the 1 Hz anchor loop.
  /// - Returns: An `AnchorEvaluationResult` indicating the state transition decision.
  public func evaluate(
    fix: NavigationFix,
    watch: AnchorWatch,
    currentStatus: AnchorStatus,
    precomputedDistance: Measurement<UnitLength>? = nil
  ) -> AnchorEvaluationResult {
    guard let targetCoordinate = watch.coordinate,
          currentStatus.isArmedOrAlarming else {
      return .maintainState
    }

    let zeroDistance = Measurement<UnitLength>(value: 0.0, unit: .meters)
    if !fix.horizontalAccuracy.value.isFinite || fix.horizontalAccuracy <= zeroDistance {
      return evaluateGpsLost(currentStatus: currentStatus)
    }

    let requiredAccuracy = Self.requiredAccuracy(for: watch.radius)
    if fix.horizontalAccuracy > requiredAccuracy {
      if currentStatus == .armed {
        return .triggerAlarm(reason: .poorAccuracy(accuracy: fix.horizontalAccuracy, requiredAccuracy: requiredAccuracy))
      }
      return .maintainState
    }

    // Validate coordinates before trusting `precomputedDistance` so a stale caller-cached distance
    // paired with a corrupted fix or anchor coordinate can never auto-resolve an active alarm.
    guard CLLocationCoordinate2DIsValid(targetCoordinate),
          CLLocationCoordinate2DIsValid(fix.coordinate) else {
      return evaluateGpsLost(currentStatus: currentStatus)
    }

    // Reuse caller-computed geodesic distance when provided to avoid running Vincenty twice per fix.
    // Validate explicitly rather than falling back via `??` so corrupted values (NaN / Inf / negative)
    // can never bypass the radius check and auto-resolve an active alarm.
    let currentDistance: Measurement<UnitLength>
    if let precomputedDistance {
      guard precomputedDistance.value.isFinite, precomputedDistance >= zeroDistance else {
        return evaluateGpsLost(currentStatus: currentStatus)
      }
      currentDistance = precomputedDistance
    } else {
      guard let computedDistance = targetCoordinate.geodesicDistance(to: fix.coordinate) else {
        return evaluateGpsLost(currentStatus: currentStatus)
      }
      currentDistance = computedDistance
    }

    // State Transition Rules
    if currentDistance > watch.radius {
      // Real physical dragging always overrides an active or silenced GPS sensor alarm (`SAFETY_INVARIANTS.md` §1).
      if currentStatus == .armed || currentStatus.canEscalateToDistanceExceeded {
        return .triggerAlarm(reason: .distanceExceeded(distance: currentDistance, radius: watch.radius))
      }
    } else {
      if currentStatus.isAlarm {
        return .autoResolveAlarm(reason: .vesselReturnedInCircle(distance: currentDistance))
      }
    }

    return .maintainState
  }

  private func evaluateGpsLost(currentStatus: AnchorStatus) -> AnchorEvaluationResult {
    if case .alarm(let currentReason) = currentStatus, currentReason.kind == .gpsLost {
      return .maintainState
    }
    return .triggerAlarm(reason: .gpsSignalLost)
  }
}

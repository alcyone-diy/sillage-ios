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
  case triggerAlarm(reason: AnchorTriggerReason)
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
  ///   - currentStatus: The current anchor watch status (.armed, .dragging, etc.).
  ///   - currentTriggerReason: The active alarm reason when `currentStatus == .dragging`, allowing a prior
  ///     GPS sensor alarm (`.poorAccuracy` or `.gpsSignalLost`) to escalate to `.distanceExceeded`.
  ///   - precomputedDistance: Optional geodesic distance already computed between `watch.coordinate` and `fix.coordinate`
  ///     to avoid a redundant Vincenty calculation on the 1 Hz anchor loop.
  /// - Returns: An `AnchorEvaluationResult` indicating the state transition decision.
  public func evaluate(
    fix: NavigationFix,
    watch: AnchorWatch,
    currentStatus: AnchorStatus,
    currentTriggerReason: AnchorTriggerReason? = nil,
    precomputedDistance: Measurement<UnitLength>? = nil
  ) -> AnchorEvaluationResult {
    guard let targetCoordinate = watch.coordinate else {
      return .maintainState
    }

    let zeroDistance = Measurement<UnitLength>(value: 0.0, unit: .meters)
    if fix.horizontalAccuracy <= zeroDistance {
      if currentStatus == .armed {
        return .triggerAlarm(reason: .gpsSignalLost)
      }
      return .maintainState
    }

    let requiredAccuracy = Self.requiredAccuracy(for: watch.radius)
    if fix.horizontalAccuracy > requiredAccuracy {
      if currentStatus == .armed {
        return .triggerAlarm(reason: .poorAccuracy(accuracy: fix.horizontalAccuracy, requiredAccuracy: requiredAccuracy))
      }
      return .maintainState
    }

    // Validate coordinates before trusting `precomputedDistance` so a stale caller-cached distance
    // paired with a corrupted fix or anchor coordinate can never auto-resolve a dragging alarm.
    guard CLLocationCoordinate2DIsValid(targetCoordinate),
          CLLocationCoordinate2DIsValid(fix.coordinate) else {
      if currentStatus == .armed {
        return .triggerAlarm(reason: .gpsSignalLost)
      }
      return .maintainState
    }

    // Reuse caller-computed geodesic distance when provided to avoid running Vincenty twice per fix.
    // Validate explicitly rather than falling back via `??` so corrupted values (NaN / Inf / negative)
    // can never bypass the radius check and auto-resolve an active dragging alarm.
    let currentDistance: Measurement<UnitLength>
    if let precomputedDistance {
      guard precomputedDistance.value.isFinite, precomputedDistance >= zeroDistance else {
        if currentStatus == .armed {
          return .triggerAlarm(reason: .gpsSignalLost)
        }
        return .maintainState
      }
      currentDistance = precomputedDistance
    } else {
      guard let computedDistance = targetCoordinate.geodesicDistance(to: fix.coordinate) else {
        if currentStatus == .armed {
          return .triggerAlarm(reason: .gpsSignalLost)
        }
        return .maintainState
      }
      currentDistance = computedDistance
    }

    // State Transition Rules
    if currentDistance > watch.radius {
      // Real physical dragging always overrides an active or silenced GPS sensor alarm (`SAFETY_INVARIANTS.md` §1).
      if currentStatus == .armed
          || (currentStatus == .dragging && currentTriggerReason?.canEscalateToDistanceExceeded == true) {
        return .triggerAlarm(reason: .distanceExceeded(distance: currentDistance, radius: watch.radius))
      }
    } else {
      if currentStatus == .dragging {
        return .autoResolveAlarm(reason: .vesselReturnedInCircle(distance: currentDistance))
      }
    }

    return .maintainState
  }
}

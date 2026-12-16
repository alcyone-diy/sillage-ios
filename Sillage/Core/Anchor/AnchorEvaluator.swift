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
  /// - Returns: An `AnchorEvaluationResult` indicating the state transition decision.
  public func evaluate(
    fix: NavigationFix,
    watch: AnchorWatch,
    currentStatus: AnchorStatus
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

    guard let currentDistance = targetCoordinate.geodesicDistance(to: fix.coordinate) else {
      // Never auto-resolve an active dragging alarm or silently ignore invalid coordinates (e.g. NaN / kCLLocationCoordinate2DInvalid).
      if currentStatus == .armed {
        return .triggerAlarm(reason: .gpsSignalLost)
      }
      return .maintainState
    }

    // State Transition Rules
    if currentDistance > watch.radius {
      if currentStatus == .armed {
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

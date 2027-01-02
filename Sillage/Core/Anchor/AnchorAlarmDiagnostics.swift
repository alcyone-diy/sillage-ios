//
//  AnchorAlarmDiagnostics.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-01.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation

/// Shared non-localized diagnostic formatting for `[ANCHOR_ALARM]` OSLog messages across
/// `AnchorService` and `AnchorAlertOrchestrator`.
nonisolated enum AnchorAlarmDiagnostics {
  static func formatReason(_ reason: AnchorAlarmReason) -> String {
    switch reason {
    case .distanceExceeded(let distance, let radius):
      let distanceMeters = distance.converted(to: .meters).value
      let radiusMeters = radius.converted(to: .meters).value
      let overshootMeters = distanceMeters - radiusMeters
      return "distanceExceeded (distance: \(String(format: "%.1f", distanceMeters))m > radius: \(String(format: "%.1f", radiusMeters))m, overshoot: +\(String(format: "%.1f", overshootMeters))m)"
    case .poorAccuracy(let accuracy, let requiredAccuracy):
      let accuracyMeters = accuracy.converted(to: .meters).value
      let requiredMeters = requiredAccuracy.converted(to: .meters).value
      return "poorAccuracy (accuracy: \(String(format: "%.1f", accuracyMeters))m > required: \(String(format: "%.1f", requiredMeters))m)"
    case .gpsSignalLost:
      return "gpsSignalLost"
    case .debugSimulation:
      return "debugSimulation"
    }
  }

  static func formatOptionalReason(_ reason: AnchorAlarmReason?) -> String {
    guard let reason else { return "none" }
    return formatReason(reason)
  }

  static func evaluatorTriggerExplanation(
    reason: AnchorAlarmReason,
    fix: NavigationFix,
    watch: AnchorWatch,
    distance: Measurement<UnitLength>?,
    streamState: String,
    now: Date,
    additionalNote: String?
  ) -> String {
    let fixAge = String(format: "%.1f", now.timeIntervalSince(fix.timestamp))
    let accuracyMeters = String(format: "%.1f", fix.horizontalAccuracy.converted(to: .meters).value)
    let radiusMeters = String(format: "%.1f", watch.radius.converted(to: .meters).value)
    let requiredMeters = String(format: "%.1f", AnchorEvaluator.requiredAccuracy(for: watch.radius).converted(to: .meters).value)

    var parts: [String] = ["stream=.\(streamState)", "fixAge=\(fixAge)s"]

    switch reason {
    case .distanceExceeded:
      parts.append("accuracy=\(accuracyMeters)m (required <= \(requiredMeters)m)")
      if let sog = fix.speedOverGround {
        parts.append("sog=\(String(format: "%.1f", sog.converted(to: .knots).value))kn")
      } else {
        parts.append("sog=nil")
      }
    case .poorAccuracy:
      parts.append("accuracy=\(accuracyMeters)m exceeds required \(requiredMeters)m (radius/2 for radius=\(radiusMeters)m)")
    case .gpsSignalLost:
      let zeroMeters = Measurement<UnitLength>(value: 0.0, unit: .meters)
      if fix.horizontalAccuracy <= zeroMeters {
        parts.append("evaluator rejected fix: horizontalAccuracy <= 0m (\(accuracyMeters)m)")
      } else if let anchorCoord = watch.coordinate, !CLLocationCoordinate2DIsValid(anchorCoord) {
        parts.append("evaluator rejected watch: invalid anchor coordinate")
      } else if !CLLocationCoordinate2DIsValid(fix.coordinate) {
        parts.append("evaluator rejected fix: invalid vessel coordinate")
      } else if let distance, !distance.value.isFinite || distance < zeroMeters {
        parts.append("evaluator rejected precomputed distance: \(distance.value)m")
      } else if distance == nil {
        parts.append("evaluator failed to compute geodesic distance between anchor and vessel")
      } else {
        parts.append("evaluator reported gpsSignalLost (accuracy=\(accuracyMeters)m)")
      }
    case .debugSimulation:
      parts.append("debug simulation")
    }

    if let additionalNote {
      parts.append(additionalNote)
    }
    return parts.joined(separator: ", ")
  }

  static func invalidFixExplanation(
    fix: NavigationFix,
    watch: AnchorWatch?,
    streamState: String,
    now: Date
  ) -> String {
    guard let watch else {
      return "Invalid accuracy (<= 0 m) or coordinate on \(streamState) fix."
    }
    return evaluatorTriggerExplanation(
      reason: .gpsSignalLost,
      fix: fix,
      watch: watch,
      distance: nil,
      streamState: streamState,
      now: now,
      additionalNote: "invalid accuracy (<= 0 m) or coordinate"
    )
  }

  static func watchdogExpiredExplanation(
    timeoutSeconds: TimeInterval,
    lastLiveFixTimestamp: Date?,
    now: Date,
    signalUncertainShown: Bool
  ) -> String {
    let timeoutStr = String(format: "%.1f", timeoutSeconds)
    let lastFixInfo: String = if let lastTimestamp = lastLiveFixTimestamp {
      "last watchdog fix \(String(format: "%.1f", now.timeIntervalSince(lastTimestamp)))s ago"
    } else {
      "no fresh/progressing fix received since arming"
    }
    return "GNSS silence watchdog expired after \(timeoutStr)s without a fresh or progressing fix (\(lastFixInfo), signalUncertainShown: \(signalUncertainShown))."
  }

  static func degradedDebounceStartedMessage(
    accuracy: Measurement<UnitLength>,
    watchRadius: Measurement<UnitLength>,
    delaySeconds: TimeInterval
  ) -> String {
    let accuracyMeters = String(format: "%.1f", accuracy.converted(to: .meters).value)
    let delayStr = String(format: "%.1f", delaySeconds)
    let radiusMeters = String(format: "%.1f", watchRadius.converted(to: .meters).value)
    let requiredMeters = String(format: "%.1f", AnchorEvaluator.requiredAccuracy(for: watchRadius).converted(to: .meters).value)
    return "[ANCHOR_ALARM] ⚓️ GPS accuracy degraded at anchor (accuracy: \(accuracyMeters)m, required: <= \(requiredMeters)m for radius \(radiusMeters)m). Debouncing accuracy alarm for \(delayStr)s while preserving distance checks when accuracy suffices."
  }

  static func alarmTransitionLabel(from previousStatus: AnchorStatus, wasMuted: Bool) -> String {
    if case .alarm(let previousReason) = previousStatus {
      return "transition from \(formatReason(previousReason)), wasMuted: \(wasMuted)"
    }
    return "from status: \(previousStatus.logLabel)"
  }
}

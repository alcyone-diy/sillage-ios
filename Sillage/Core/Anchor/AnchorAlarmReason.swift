//
//  AnchorAlarmReason.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// High-level semantic category of an active anchor watch alarm.
/// Single source of truth driving alarm escalation, titles, and distance vs accuracy highlighting.
nonisolated public enum AnchorAlarmKind: String, Sendable, Equatable {
  /// Vessel physically exceeded the guard circle (or debug drag simulation).
  case drag
  /// GNSS horizontal accuracy is too poor to trust vessel position against the guard circle.
  case gpsDegraded
  /// GNSS signal was lost or timed out while the watch was armed.
  case gpsLost
}

/// A pure domain data model specifying the reason for an active anchor watch alarm.
/// Must NOT contain any UI dependencies, localization logic, or formatted strings.
nonisolated public enum AnchorAlarmReason: Codable, Sendable, Equatable {
  case distanceExceeded(distance: Measurement<UnitLength>, radius: Measurement<UnitLength>)
  case poorAccuracy(accuracy: Measurement<UnitLength>, requiredAccuracy: Measurement<UnitLength>)
  case gpsSignalLost
  case debugSimulation

  /// Semantic category shared across escalation rules, UI titles, and metric highlighting.
  public var kind: AnchorAlarmKind {
    switch self {
    case .distanceExceeded, .debugSimulation:
      return .drag
    case .poorAccuracy:
      return .gpsDegraded
    case .gpsSignalLost:
      return .gpsLost
    }
  }

  /// `true` when the alarm was raised by degraded or lost GNSS rather than confirmed physical drift,
  /// so a subsequent trustworthy fix outside the guard circle must escalate to `.distanceExceeded`.
  public var canEscalateToDistanceExceeded: Bool {
    kind != .drag
  }

  /// `true` when the alarm was raised because the safety radius was actually exceeded (or simulated),
  /// as opposed to a GPS sensor alarm (`.poorAccuracy` or `.gpsSignalLost`).
  public var isDistanceViolation: Bool {
    kind == .drag
  }
}

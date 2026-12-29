//
//  AnchorTriggerReason.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// A pure domain data model specifying the reason for an anchor alarm trigger.
/// Must NOT contain any UI dependencies, localization logic, or formatted strings.
nonisolated public enum AnchorTriggerReason: Codable, Sendable, Equatable {
  case distanceExceeded(distance: Measurement<UnitLength>, radius: Measurement<UnitLength>)
  case poorAccuracy(accuracy: Measurement<UnitLength>, requiredAccuracy: Measurement<UnitLength>)
  case gpsSignalLost
  case debugSimulation

  /// `true` when the alarm was raised by degraded or lost GNSS rather than confirmed physical drift,
  /// so a subsequent trustworthy fix outside the guard circle must escalate to `.distanceExceeded`.
  public var canEscalateToDistanceExceeded: Bool {
    switch self {
    case .poorAccuracy, .gpsSignalLost:
      return true
    case .distanceExceeded, .debugSimulation:
      return false
    }
  }
}

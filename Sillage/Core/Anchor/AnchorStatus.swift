//
//  AnchorStatus.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Lifecycle state of an anchor watch session.
///
/// An active alarm always carries its mandatory `AnchorAlarmReason` so an alarm without a cause
/// (or a stray reason outside `.alarm`) is unrepresentable at compile time.
nonisolated public enum AnchorStatus: Codable, Sendable, Equatable {
  case inactive
  case droppedPendingPosition
  case dropped
  case armed
  case alarm(reason: AnchorAlarmReason)

  /// `true` whenever an anchor watch alarm is active (regardless of reason).
  public var isAlarm: Bool {
    if case .alarm = self { return true }
    return false
  }

  /// Active alarm reason when `self` is `.alarm(reason:)`, or `nil` otherwise.
  public var alarmReason: AnchorAlarmReason? {
    if case .alarm(let reason) = self { return reason }
    return nil
  }

  /// `true` while the anchor watch is actively monitoring or alarming (`.armed` or `.alarm`).
  public var isArmedOrAlarming: Bool {
    switch self {
    case .armed, .alarm:
      return true
    case .inactive, .droppedPendingPosition, .dropped:
      return false
    }
  }

  /// `true` when this status is a GPS sensor alarm that must escalate to `.distanceExceeded`
  /// as soon as a trustworthy fix arrives outside the safety circle.
  public var canEscalateToDistanceExceeded: Bool {
    alarmReason?.canEscalateToDistanceExceeded ?? false
  }

  /// Stable phase label for diagnostics and logs (without associated measurements).
  public var logLabel: String {
    switch self {
    case .inactive:
      return "inactive"
    case .droppedPendingPosition:
      return "droppedPendingPosition"
    case .dropped:
      return "dropped"
    case .armed:
      return "armed"
    case .alarm(let reason):
      return "alarm(\(reason.kind.rawValue))"
    }
  }

  // MARK: - Codable (Clean String Encoding for Non-Alarm States)

  private enum AlarmCodingKeys: String, CodingKey {
    case alarm
  }

  private enum AlarmPayloadKeys: String, CodingKey {
    case reason
  }

  public init(from decoder: Decoder) throws {
    if let singleValue = try? decoder.singleValueContainer(),
       let raw = try? singleValue.decode(String.self) {
      switch raw {
      case "inactive":
        self = .inactive
        return
      case "droppedPendingPosition":
        self = .droppedPendingPosition
        return
      case "dropped":
        self = .dropped
        return
      case "armed":
        self = .armed
        return
      default:
        throw DecodingError.dataCorruptedError(
          in: singleValue,
          debugDescription: "Unknown AnchorStatus string value: '\(raw)'"
        )
      }
    }

    let container = try decoder.container(keyedBy: AlarmCodingKeys.self)
    let payload = try container.nestedContainer(keyedBy: AlarmPayloadKeys.self, forKey: .alarm)
    let reason = try payload.decode(AnchorAlarmReason.self, forKey: .reason)
    self = .alarm(reason: reason)
  }

  public func encode(to encoder: Encoder) throws {
    switch self {
    case .inactive:
      var container = encoder.singleValueContainer()
      try container.encode("inactive")
    case .droppedPendingPosition:
      var container = encoder.singleValueContainer()
      try container.encode("droppedPendingPosition")
    case .dropped:
      var container = encoder.singleValueContainer()
      try container.encode("dropped")
    case .armed:
      var container = encoder.singleValueContainer()
      try container.encode("armed")
    case .alarm(let reason):
      var container = encoder.container(keyedBy: AlarmCodingKeys.self)
      var payload = container.nestedContainer(keyedBy: AlarmPayloadKeys.self, forKey: .alarm)
      try payload.encode(reason, forKey: .reason)
    }
  }
}

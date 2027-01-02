//
//  AnchorStateStoreProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// State container representing the persistent anchor watch session state.
///
/// Decodes both the current `AnchorStatus.alarm(reason:)` schema and legacy persisted snapshots
/// (`"status": "dragging"` with a sibling `"triggerReason"` key) so active watches survive app updates.
nonisolated public struct AnchorSessionData: Codable, Sendable, Equatable {
  public var activeWatch: AnchorWatch?
  public var status: AnchorStatus
  public var alarmPeaks: AnchorAlarmPeaks

  public init(
    activeWatch: AnchorWatch? = nil,
    status: AnchorStatus = .inactive,
    alarmPeaks: AnchorAlarmPeaks? = nil
  ) {
    self.activeWatch = activeWatch
    self.status = status
    self.alarmPeaks = alarmPeaks ?? Self.defaultPeaks(for: status)
  }

  private enum CodingKeys: String, CodingKey {
    case activeWatch
    case status
    case alarmPeaks
  }

  private enum LegacyCodingKeys: String, CodingKey {
    case triggerReason
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let activeWatch = try container.decodeIfPresent(AnchorWatch.self, forKey: .activeWatch)
    self.activeWatch = activeWatch

    let decodedStatus: AnchorStatus
    // Legacy schema migration: `"status": "dragging"` paired with sibling `"triggerReason"`.
    // Check legacy `"dragging"` before decoding `AnchorStatus` so a corrupted new-format `alarm`
    // object surfaces its actual `DecodingError`, while a corrupted or missing legacy `triggerReason`
    // fails safe into an active alarm rather than disarming the watch to `.inactive`.
    if let rawStatus = try? container.decode(String.self, forKey: .status),
       rawStatus == "dragging" {
      let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
      if let legacyReason = try? legacyContainer.decodeIfPresent(AnchorAlarmReason.self, forKey: .triggerReason) {
        decodedStatus = .alarm(reason: legacyReason)
      } else if let watch = activeWatch {
        decodedStatus = .alarm(reason: .distanceExceeded(distance: watch.radius, radius: watch.radius))
      } else {
        decodedStatus = .alarm(reason: .gpsSignalLost)
      }
    } else {
      decodedStatus = try container.decode(AnchorStatus.self, forKey: .status)
    }
    self.status = decodedStatus

    // Fail-safe telemetry decoding (`SAFETY_INVARIANTS.md` §1): never let a corrupted optional
    // `alarmPeaks` payload discard an armed or alarming anchor session on relaunch. Merge field-by-field
    // with `defaultPeaks` for active alarms and purge any residual peaks on non-alarm statuses.
    let defaultPeaks = Self.defaultPeaks(for: decodedStatus)
    if decodedStatus.isAlarm,
       let decodedPeaks = try? container.decodeIfPresent(AnchorAlarmPeaks.self, forKey: .alarmPeaks) {
      let sanitizedDistance = decodedPeaks.maxDistance.flatMap {
        $0.value.isFinite && $0.value >= 0 ? $0 : nil
      }
      let sanitizedAccuracy = decodedPeaks.maxAccuracy.flatMap {
        $0.value.isFinite && $0.value > 0 ? $0 : nil
      }
      self.alarmPeaks = AnchorAlarmPeaks(
        maxDistance: sanitizedDistance ?? defaultPeaks.maxDistance,
        maxAccuracy: sanitizedAccuracy ?? defaultPeaks.maxAccuracy
      )
    } else {
      self.alarmPeaks = defaultPeaks
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(activeWatch, forKey: .activeWatch)
    try container.encode(status, forKey: .status)
    if !alarmPeaks.isEmpty {
      try container.encode(alarmPeaks, forKey: .alarmPeaks)
    }
  }

  private static func defaultPeaks(for status: AnchorStatus) -> AnchorAlarmPeaks {
    switch status {
    case .alarm(let reason):
      switch reason {
      case .distanceExceeded(let distance, _):
        return AnchorAlarmPeaks(maxDistance: distance)
      case .poorAccuracy(let accuracy, _):
        return AnchorAlarmPeaks(maxAccuracy: accuracy)
      case .gpsSignalLost, .debugSimulation:
        return AnchorAlarmPeaks()
      }
    case .inactive, .droppedPendingPosition, .dropped, .armed:
      return AnchorAlarmPeaks()
    }
  }
}

/// Cross-cutting persistence port for saving and restoring anchor watch session snapshots.
nonisolated public protocol AnchorStateStoreProtocol: Sendable {
  func loadSession() -> AnchorSessionData
  func saveSession(_ session: AnchorSessionData)
  func flush() async
}

nonisolated public extension AnchorStateStoreProtocol {
  func flush() async {}
}

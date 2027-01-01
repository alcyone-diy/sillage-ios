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

  public init(
    activeWatch: AnchorWatch? = nil,
    status: AnchorStatus = .inactive
  ) {
    self.activeWatch = activeWatch
    self.status = status
  }

  private enum CodingKeys: String, CodingKey {
    case activeWatch
    case status
  }

  private enum LegacyCodingKeys: String, CodingKey {
    case triggerReason
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let activeWatch = try container.decodeIfPresent(AnchorWatch.self, forKey: .activeWatch)
    self.activeWatch = activeWatch

    // Legacy schema migration: `"status": "dragging"` paired with sibling `"triggerReason"`.
    // Check legacy `"dragging"` before decoding `AnchorStatus` so a corrupted new-format `alarm`
    // object surfaces its actual `DecodingError`, while a corrupted or missing legacy `triggerReason`
    // fails safe into an active alarm rather than disarming the watch to `.inactive`.
    if let rawStatus = try? container.decode(String.self, forKey: .status),
       rawStatus == "dragging" {
      let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
      if let legacyReason = try? legacyContainer.decodeIfPresent(AnchorAlarmReason.self, forKey: .triggerReason) {
        self.status = .alarm(reason: legacyReason)
      } else if let watch = activeWatch {
        self.status = .alarm(reason: .distanceExceeded(distance: watch.radius, radius: watch.radius))
      } else {
        self.status = .alarm(reason: .gpsSignalLost)
      }
      return
    }

    self.status = try container.decode(AnchorStatus.self, forKey: .status)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(activeWatch, forKey: .activeWatch)
    try container.encode(status, forKey: .status)
  }
}

/// Cross-cutting persistence port for saving and restoring anchor watch session snapshots.
nonisolated public protocol AnchorStateStoreProtocol: Sendable {
  func loadSession() -> AnchorSessionData
  func saveSession(_ session: AnchorSessionData)
}

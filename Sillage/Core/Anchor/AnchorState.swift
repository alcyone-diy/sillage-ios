//
//  AnchorState.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Peak telemetry recorded across the current active anchor alarm episode, kept separate from
/// `AnchorStatus` so 1 Hz peak updates never invalidate root status observers or bypass Live Activity throttling.
nonisolated public struct AnchorAlarmPeaks: Codable, Sendable, Equatable {
  public var maxDistance: Measurement<UnitLength>?
  public var maxAccuracy: Measurement<UnitLength>?

  public var isEmpty: Bool {
    maxDistance == nil && maxAccuracy == nil
  }

  public init(
    maxDistance: Measurement<UnitLength>? = nil,
    maxAccuracy: Measurement<UnitLength>? = nil
  ) {
    self.maxDistance = maxDistance
    self.maxAccuracy = maxAccuracy
  }
}

/// Progress toward auto-resolving an active anchor alarm after sustained accurate fixes inside the circle.
public struct AnchorAutoResolveProgress: Sendable, Equatable {
  public let currentFixes: Int
  public let requiredFixes: Int

  public var remainingFixes: Int {
    max(0, requiredFixes - currentFixes)
  }

  public init(currentFixes: Int, requiredFixes: Int) {
    self.currentFixes = currentFixes
    self.requiredFixes = requiredFixes
  }
}

/// Pure domain state snapshot representing an active or inactive anchor watch session.
/// Immutable, thread-safe, and Sendable across concurrent service boundaries.
public struct AnchorState: Sendable, Equatable {
  public let activeWatch: AnchorWatch?
  public let status: AnchorStatus
  public let currentDistance: Measurement<UnitLength>?
  public let latestFix: NavigationFix?
  public let gpsAccuracy: Measurement<UnitLength>?
  public let isMuted: Bool
  public let isSensorDegraded: Bool
  /// An armed or active watch has not received a fresh fix for a while; the silence alarm is pending.
  public let isSignalUncertain: Bool
  /// Peak distance / accuracy observed during the current alarm episode (reset when the alarm clears).
  public let alarmPeaks: AnchorAlarmPeaks
  /// Non-nil while an active alarm is confirming consecutive accurate fixes back inside the guard circle.
  public let autoResolveProgress: AnchorAutoResolveProgress?
  /// Transient UI setup/adjustment preview published while the user configures or repositions the anchor.
  public let setupPreview: AnchorSetupPreview?

  /// Convenience accessor for the active alarm reason when `status` is `.alarm(reason:)`.
  public var alarmReason: AnchorAlarmReason? {
    status.alarmReason
  }

  public init(
    activeWatch: AnchorWatch? = nil,
    status: AnchorStatus = .inactive,
    currentDistance: Measurement<UnitLength>? = nil,
    latestFix: NavigationFix? = nil,
    gpsAccuracy: Measurement<UnitLength>? = nil,
    isMuted: Bool = false,
    isSensorDegraded: Bool = false,
    isSignalUncertain: Bool = false,
    alarmPeaks: AnchorAlarmPeaks = AnchorAlarmPeaks(),
    autoResolveProgress: AnchorAutoResolveProgress? = nil,
    setupPreview: AnchorSetupPreview? = nil
  ) {
    self.activeWatch = activeWatch
    self.status = status
    self.currentDistance = currentDistance
    self.latestFix = latestFix
    self.gpsAccuracy = gpsAccuracy
    self.isMuted = isMuted
    self.isSensorDegraded = isSensorDegraded
    self.isSignalUncertain = isSignalUncertain
    self.alarmPeaks = alarmPeaks
    self.autoResolveProgress = autoResolveProgress
    self.setupPreview = setupPreview
  }
}

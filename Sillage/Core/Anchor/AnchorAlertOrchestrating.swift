//
//  AnchorAlertOrchestrating.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Payload describing an active anchor-dragging alarm handed from `AnchorService`
/// to its injected alert orchestrator.
nonisolated public struct AnchorDraggingAlertPayload: Sendable, Equatable {
  public let reason: AnchorTriggerReason?
  public let notificationTitle: String
  public let notificationBody: String
  /// `true` when resuming a persisted `.dragging` watch across an app relaunch.
  /// Avoids duplicating a previously delivered local notification on the foreground/siren-only path
  /// while still using AlarmKit in the background and falling back to siren + notification on failure.
  public let isResumed: Bool

  public init(
    reason: AnchorTriggerReason?,
    notificationTitle: String,
    notificationBody: String,
    isResumed: Bool = false
  ) {
    self.reason = reason
    self.notificationTitle = notificationTitle
    self.notificationBody = notificationBody
    self.isResumed = isResumed
  }
}

/// Centralized alert-arbitration port injected into `AnchorService`.
///
/// Arbitrates between full-screen system alarms (`AlarmKit` on iOS 26+ when backgrounded/locked)
/// and the in-app siren (`AlarmAudioService`) + local notification path while keeping `Core/` and
/// `AnchorService` 100% agnostic of `AlarmKit` and `UIKit`.
@MainActor
public protocol AnchorAlertOrchestrating: AnyObject, Sendable {
  /// Starts observing external system-alarm stop events (e.g. `AlarmManager.shared.alarmUpdates`).
  func start(onSystemAlarmStoppedByUser: @escaping @MainActor @Sendable () -> Void)

  /// Pre-warms audio session resources when an anchor watch is armed.
  func prepareForWatch()

  /// Triggers a dragging alarm alert through the active delivery channel.
  func triggerDraggingAlert(_ payload: AnchorDraggingAlertPayload)

  /// Stops all active alarm outputs (siren, scheduled/alerting system alarm, and optionally notifications).
  /// - Parameter clearNotifications: Pass `false` when defensively stopping residual alerts outside `.dragging`
  ///   so unrelated notifications are preserved.
  func stopAllAlerts(clearNotifications: Bool)
}

public extension AnchorAlertOrchestrating {
  func start(onSystemAlarmStoppedByUser: @escaping @MainActor @Sendable () -> Void) {}

  func stopAllAlerts() {
    stopAllAlerts(clearNotifications: true)
  }
}

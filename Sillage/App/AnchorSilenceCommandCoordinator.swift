//
//  AnchorSilenceCommandCoordinator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-01.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import OSLog

/// Single execution path for Lock Screen / background anchor-silence commands from both
/// `SilenceAnchorAlarmIntent` (Live Activity / AlarmKit) and `NotificationIntent.anchorActionSilence`
/// (`UNUserNotificationCenterDelegate`).
@MainActor
enum AnchorSilenceCommandCoordinator {
  /// Executes a Lock Screen / background anchor-silence command across cold and warm launches:
  /// - **Cold launch (`.uninitialized` / `.bootstrapping`)**: signals `markPendingAnchorSilenceCommand()`
  ///   before awaiting `waitUntilReady()` so `AppEnvironment.bootstrap()` consumes the silence
  ///   synchronously at `.ready` via `AnchorService.consumePendingColdLaunchSilence()`. Never re-runs
  ///   `silenceAlarm()` after waking so a fresh drag alarm or escalation arriving between `.ready` and
  ///   continuation resumption can never be silently muted (`SAFETY_INVARIANTS.md` §1).
  /// - **Warm launch (`.ready`)**: silences an active unmuted alarm, or defensively stops any residual
  ///   siren/system alarm without arming a hidden pre-mute.
  /// - Always awaits `anchorLiveActivityController.synchronizeCurrentState()` before returning so iOS
  ///   does not suspend the background process while the Lock Screen Live Activity is still stale.
  static func silenceAnchorAlarm(in environment: AppEnvironment, source: String) async {
    let markedPending: Bool
    switch environment.state {
    case .uninitialized, .bootstrapping:
      environment.markPendingAnchorSilenceCommand()
      markedPending = true
    case .ready, .error:
      markedPending = false
    }

    guard let container = await environment.waitUntilReady() else {
      Logger.anchor.error("⚓️ \(source, privacy: .public) could not silence alarm: AppEnvironment did not reach ready state.")
      return
    }

    if !markedPending {
      if container.anchorService.status.isAlarm && !container.anchorService.isMuted {
        Logger.anchor.info("⚓️ \(source, privacy: .public) silencing anchor alarm.")
        container.anchorService.silenceAlarm()
      } else {
        Logger.anchor.info("⚓️ \(source, privacy: .public) ignored (status: \(container.anchorService.status.logLabel, privacy: .public), isMuted: \(container.anchorService.isMuted, privacy: .public)); stopping any residual alerts without muting.")
        container.anchorAlertOrchestrator.stopAllAlerts(clearNotifications: false)
      }
    }

    // Await the ActivityKit update before returning to iOS so the background process is not
    // suspended while the Lock Screen Live Activity still shows an active Silence button.
    await container.anchorLiveActivityController.synchronizeCurrentState()
  }
}

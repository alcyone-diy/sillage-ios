//
//  FallbackInAppAnchorAlertOrchestrator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog

/// Pure-Swift fallback orchestrator used when `AnchorService` is instantiated directly without
/// an explicit infrastructure orchestrator (e.g. legacy unit tests). Keeps `Services/Anchor/`
/// 100% agnostic of `AlarmKit` and `UIKit`.
@MainActor
final class FallbackInAppAnchorAlertOrchestrator: AnchorAlertOrchestrating {
  private let alarmAudioService: any AlarmAudioServiceProtocol
  private let notificationService: any NotificationService
  private var alertGeneration: UInt64 = 0
  private var notificationTask: Task<Void, Never>?

  init(
    alarmAudioService: any AlarmAudioServiceProtocol,
    notificationService: any NotificationService
  ) {
    self.alarmAudioService = alarmAudioService
    self.notificationService = notificationService
  }

  isolated deinit {
    notificationTask?.cancel()
  }

  func prepareForWatch() {
    alarmAudioService.prepareAudioSession()
  }

  func triggerAlarmAlert(_ payload: AnchorAlarmAlertPayload) {
    alertGeneration &+= 1
    let generation = alertGeneration
    notificationTask?.cancel()
    notificationTask = nil

    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 Dispatching fallback in-app anchor alarm (reason: \(AnchorAlarmDiagnostics.formatReason(payload.reason), privacy: .public), resumed: \(payload.isResumed, privacy: .public), sendNotification: \(!payload.isResumed, privacy: .public)).")
    alarmAudioService.startSiren()
    guard !payload.isResumed else { return }

    let notificationService = self.notificationService
    notificationTask = Task { @MainActor [weak self] in
      guard self?.alertGeneration == generation, !Task.isCancelled else { return }
      do {
        try await notificationService.sendCriticalNotification(
          title: payload.notificationTitle,
          body: payload.notificationBody,
          identifier: NotificationIntent.anchorDragging.rawValue
        )
      } catch {
        Logger.anchor.error("Failed to schedule anchor dragging critical notification: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func stopAllAlerts(clearNotifications: Bool) {
    alertGeneration &+= 1
    notificationTask?.cancel()
    notificationTask = nil
    alarmAudioService.stopSiren()
    if clearNotifications {
      notificationService.clearAllNotifications()
    }
  }
}

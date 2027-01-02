//
//  AnchorAlertOrchestrator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import UIKit

/// Centralized anchor-dragging alert arbitrator injected into `AnchorService`.
///
/// Arbitration policy:
/// - **App in foreground (`.active`)**: Always uses `AlarmAudioService` (with `AnchorAlertView`
///   presented by the UI) + critical local notification so a system alarm sheet never covers the live chart.
/// - **App in background / locked (`!isAppActive()`) + iOS 26+ + `AlarmKit` authorized**:
///   Schedules a non-snoozable, non-repeating `AlarmKit` full-screen alarm instead of starting
///   `AlarmAudioService` concurrently (avoiding `AVAudioSession` interruption loops). If
///   `AlarmManager.shared.schedule(...)` throws for any reason, falls back **immediately** to
///   `AlarmAudioService` + `NotificationService`.
/// - **Otherwise (iOS < 26 or `AlarmKit` not authorized)**: Uses `AlarmAudioService` + `NotificationService`.
@MainActor
final class AnchorAlertOrchestrator: AnchorAlertOrchestrating {
  static let alarmSoundFileName = "AnchorAlarm_CleanEscalation_27s.wav"
  /// Short future offset so `.fixed(fireDate)` is never already in the past by the time XPC reaches `alarmd`.
  static let systemAlarmLeadTime: TimeInterval = 1.0
  /// Minimum time past expected fire date before a `scheduled`/`countdown` alarm removal
  /// (when the app was suspended across `.alerting`) is treated as a user Stop rather than a pre-alert drop.
  nonisolated static let suspendedStopMinimumPostFireInterval: TimeInterval = 1.5

  private let alarmAudioService: any AlarmAudioServiceProtocol
  private let notificationService: any NotificationService
  private let systemAlarmClient: any AnchorSystemAlarmClientProtocol
  private let isAppActive: @MainActor () -> Bool
  private let now: @Sendable () -> Date
  private let acquireBackgroundTask: @MainActor (String) -> BackgroundTaskToken?

  private struct TrackedSystemAlarm {
    let fireDate: Date
    let generation: UInt64
    let payload: AnchorAlarmAlertPayload
  }

  /// Monotonic token invalidating any in-flight async `scheduleAlarm` / notification task
  /// as soon as `stopAllAlerts` or a newer `triggerAlarmAlert` is issued.
  private var alertGeneration: UInt64 = 0
  private var trackedAlarms: [UUID: TrackedSystemAlarm] = [:]
  private var previousAlarmStates: [UUID: AnchorSystemAlarmState] = [:]
  private var manuallyCancelledAlarmIDs: Set<UUID> = []
  private var onSystemAlarmStoppedByUser: (@MainActor @Sendable () -> Void)?

  private var activeScheduleTask: Task<Void, Never>?
  private var activeNotificationTask: Task<Void, Never>?
  private var alarmUpdatesTask: Task<Void, Never>?

  /// Strictly pure initializer (`AGENTS.md` §8): call `start(onSystemAlarmStoppedByUser:)` to observe `alarmUpdates`.
  init(
    alarmAudioService: any AlarmAudioServiceProtocol,
    notificationService: any NotificationService,
    systemAlarmClient: any AnchorSystemAlarmClientProtocol = AlarmKitAnchorSystemAlarmClient(),
    isAppActive: @escaping @MainActor () -> Bool = {
      UIApplication.shared.applicationState == .active
    },
    now: @escaping @Sendable () -> Date = Date.init,
    acquireBackgroundTask: @escaping @MainActor (String) -> BackgroundTaskToken? = {
      BackgroundTaskRunner.acquireToken(name: $0)
    }
  ) {
    self.alarmAudioService = alarmAudioService
    self.notificationService = notificationService
    self.systemAlarmClient = systemAlarmClient
    self.isAppActive = isAppActive
    self.now = now
    self.acquireBackgroundTask = acquireBackgroundTask
  }

  isolated deinit {
    activeScheduleTask?.cancel()
    activeNotificationTask?.cancel()
    alarmUpdatesTask?.cancel()
  }

  // MARK: - External Stop Observation

  /// Starts observing `AlarmManager.shared.alarmUpdates` as a belt-and-suspenders sync alongside
  /// `SilenceAnchorAlarmIntent` so stopping a native `AlarmKit` alarm always silences `AnchorService`.
  func start(onSystemAlarmStoppedByUser: @escaping @MainActor @Sendable () -> Void) {
    self.onSystemAlarmStoppedByUser = onSystemAlarmStoppedByUser
    alarmUpdatesTask?.cancel()
    let stream = systemAlarmClient.alarmUpdates()
    alarmUpdatesTask = Task { @MainActor [weak self] in
      for await alarms in stream {
        guard !Task.isCancelled else { break }
        self?.handleAlarmUpdates(alarms)
      }
    }
  }

  func stop() {
    alarmUpdatesTask?.cancel()
    alarmUpdatesTask = nil
    activeScheduleTask?.cancel()
    activeScheduleTask = nil
    activeNotificationTask?.cancel()
    activeNotificationTask = nil
    onSystemAlarmStoppedByUser = nil
  }

  // MARK: - AnchorAlertOrchestrating

  func prepareForWatch() {
    alarmAudioService.prepareAudioSession()
  }

  func triggerAlarmAlert(_ payload: AnchorAlarmAlertPayload) {
    alertGeneration &+= 1
    let generation = alertGeneration
    activeScheduleTask?.cancel()
    activeScheduleTask = nil
    activeNotificationTask?.cancel()
    activeNotificationTask = nil

    let appActive = isAppActive()
    let alarmKitReady = systemAlarmClient.isSupportedAndAuthorized
    if !appActive, alarmKitReady {
      triggerSystemAlarmWithFallback(payload: payload, generation: generation)
    } else {
      Logger.anchor.fault("[ANCHOR_ALARM] 🚨 Dispatching in-app anchor alarm (reason: \(AnchorAlarmDiagnostics.formatReason(payload.reason), privacy: .public), resumed: \(payload.isResumed, privacy: .public), appActive: \(appActive, privacy: .public), alarmKitAuthorized: \(alarmKitReady, privacy: .public), sendNotification: \(!payload.isResumed, privacy: .public)).")
      triggerInAppAlert(
        payload: payload,
        generation: generation,
        sendNotification: !payload.isResumed
      )
    }
  }

  func stopAllAlerts(clearNotifications: Bool) {
    alertGeneration &+= 1
    activeScheduleTask?.cancel()
    activeScheduleTask = nil
    activeNotificationTask?.cancel()
    activeNotificationTask = nil

    alarmAudioService.stopSiren()
    cancelTrackedAndSystemAlarms()

    if clearNotifications {
      notificationService.clearAllNotifications()
    }
  }

  // MARK: - Private Arbitration Paths

  private func triggerSystemAlarmWithFallback(
    payload: AnchorAlarmAlertPayload,
    generation: UInt64
  ) {
    // Ensure no residual in-app siren competes with AlarmKit's audio session.
    alarmAudioService.stopSiren()
    cancelTrackedAndSystemAlarms()

    let alarmID = UUID()
    let fireDate = now().addingTimeInterval(Self.systemAlarmLeadTime)
    let request = AnchorSystemAlarmRequest(
      id: alarmID,
      fireDate: fireDate,
      reason: payload.reason,
      soundName: Self.alarmSoundFileName
    )
    trackedAlarms[alarmID] = TrackedSystemAlarm(
      fireDate: fireDate,
      generation: generation,
      payload: payload
    )

    let systemAlarmClient = self.systemAlarmClient
    let bgToken = acquireBackgroundTask("AnchorAlarmKitSchedule")
    activeScheduleTask = Task { @MainActor [weak self] in
      defer { bgToken?.invalidate() }

      do {
        try await systemAlarmClient.scheduleAlarm(request)
        guard let self, !Task.isCancelled, self.alertGeneration == generation else {
          // Alert was silenced, disarmed, cleared, superseded, or orchestrator deallocated while in flight.
          self?.manuallyCancelledAlarmIDs.insert(alarmID)
          self?.trackedAlarms.removeValue(forKey: alarmID)
          systemAlarmClient.stopOrCancelAlarm(id: alarmID)
          return
        }
        Logger.anchor.fault("[ANCHOR_ALARM] 🚨 Scheduled AlarmKit full-screen anchor alarm (id: \(alarmID.uuidString, privacy: .public), reason: \(AnchorAlarmDiagnostics.formatReason(payload.reason), privacy: .public), resumed: \(payload.isResumed, privacy: .public)).")
      } catch {
        guard let self else { return }
        self.trackedAlarms.removeValue(forKey: alarmID)
        guard !Task.isCancelled, self.alertGeneration == generation else { return }
        Logger.anchor.error("[ANCHOR_ALARM] 🚨 AlarmKit schedule failed (\(error.localizedDescription, privacy: .public)); falling back immediately to in-app siren and critical notification.")
        self.triggerInAppAlert(
          payload: payload,
          generation: generation,
          sendNotification: true
        )
      }
    }
  }

  private func triggerInAppAlert(
    payload: AnchorAlarmAlertPayload,
    generation: UInt64,
    sendNotification: Bool
  ) {
    alarmAudioService.startSiren()
    guard sendNotification else { return }

    let notificationService = self.notificationService
    activeNotificationTask = Task { @MainActor [weak self] in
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

  private func cancelTrackedAndSystemAlarms() {
    let trackedIDs = Array(trackedAlarms.keys)
    trackedAlarms.removeAll()

    for id in trackedIDs {
      manuallyCancelledAlarmIDs.insert(id)
      systemAlarmClient.stopOrCancelAlarm(id: id)
    }

    let systemCancelledIDs = systemAlarmClient.stopOrCancelAllAlarms()
    for id in systemCancelledIDs {
      manuallyCancelledAlarmIDs.insert(id)
    }
  }

  private func handleAlarmUpdates(_ alarms: [AnchorSystemAlarmDescriptor]) {
    let currentTime = now()
    var nextStates: [UUID: AnchorSystemAlarmState] = [:]
    for alarm in alarms {
      nextStates[alarm.id] = alarm.state
    }

    var shouldNotifyExternalStop = false
    var preAlertFallbackContext: TrackedSystemAlarm?

    for (removedID, previousState) in previousAlarmStates where nextStates[removedID] == nil {
      // Remove tracking entry before evaluating fallback so it can never fire twice.
      let tracked = trackedAlarms.removeValue(forKey: removedID)
      let wasManuallyCancelled = manuallyCancelledAlarmIDs.remove(removedID) != nil
      if wasManuallyCancelled {
        continue
      }

      if previousState == .alerting {
        Logger.anchor.info("⚓️ AlarmKit alarm \(removedID.uuidString, privacy: .public) stopped while alerting; syncing silence state.")
        shouldNotifyExternalStop = true
      } else if (previousState == .scheduled || previousState == .countdown),
                let tracked,
                currentTime.timeIntervalSince(tracked.fireDate) >= Self.suspendedStopMinimumPostFireInterval {
        Logger.anchor.info("⚓️ AlarmKit alarm \(removedID.uuidString, privacy: .public) removed past fire date while suspended; syncing silence state.")
        shouldNotifyExternalStop = true
      } else {
        Logger.anchor.fault("[ANCHOR_ALARM] 🚨 AlarmKit alarm \(removedID.uuidString, privacy: .public) removed before alerting (was \(String(describing: previousState), privacy: .public)); not muting anchor watch.")
        // Marine safety failsafe: `AnchorService` is already in `.alarm` and will not re-emit `.triggerAlarm`,
        // so an unexpected pre-alert eviction from `alarmd` must immediately fall back to audio + notification.
        if let tracked, tracked.generation == self.alertGeneration {
          preAlertFallbackContext = tracked
        }
      }
    }

    previousAlarmStates = nextStates
    if nextStates.isEmpty && trackedAlarms.isEmpty {
      manuallyCancelledAlarmIDs.removeAll()
    }

    if shouldNotifyExternalStop {
      onSystemAlarmStoppedByUser?()
    } else if let fallback = preAlertFallbackContext, fallback.generation == self.alertGeneration {
      Logger.anchor.fault("[ANCHOR_ALARM] 🚨 Falling back immediately to in-app siren and critical notification after pre-alert AlarmKit eviction (reason: \(AnchorAlarmDiagnostics.formatReason(fallback.payload.reason), privacy: .public)).")
      triggerInAppAlert(
        payload: fallback.payload,
        generation: fallback.generation,
        sendNotification: true
      )
    }
  }
}

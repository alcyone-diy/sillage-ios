//
//  AlarmKitPoCViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation
import Observation
import OSLog

/// Thin `@MainActor` coordinator for the Section 2.1 `AlarmKit` hardware PoC screen.
///
/// Delegates domain responsibilities to focused collaborators:
/// - `AlarmKitPoCAlarmClientProtocol`: `AlarmManager.shared` scheduling, cancellation, and streams.
/// - `AlarmKitPoCAlarmTracker`: pure transition logging and removal/Stop sync classification.
/// - `AlarmKitPoCTriggerRunner`: foreground, delayed BG task, and BG GPS fix wake-up triggers (+ RAII GPS lease).
/// - `AlarmKitPoCSoundAuditing`: off-main-actor (`actor`) bundle & `Library/Sounds` inspection/copy/remove.
/// - `AlarmKitPoCAudioSessionMonitoring`: `AVAudioSession` interruption & route-change diagnostics.
@Observable
@MainActor
final class AlarmKitPoCViewModel {

  // MARK: - Observable Configuration

  var scheduleStrategy: AlarmKitPoCScheduleStrategy = .fixedPlusOneSecond
  var launchContext: AlarmKitPoCLaunchContext = .delayedBackgroundTask {
    didSet {
      // Clamp immediately when switching from `.nextBackgroundGPSFix` (up to 60 s) back to
      // `.delayedBackgroundTask` (~20 s UIKit background task budget) so `delaySeconds` stays valid.
      delaySeconds = min(delaySeconds, maxDelaySeconds)
    }
  }
  var delaySeconds: Int = 10
  var audioCoExecutionMode: AlarmKitPoCAudioCoExecutionMode = .alarmKitOnly
  var stopSyncMode: AlarmKitPoCStopSyncMode = .pocStopIntent
  var syncAlarmUpdatesToSilence: Bool = true
  var soundOption: AlarmKitPoCSoundOption = .escalationWav

  var maxDelaySeconds: Int {
    launchContext.maxDelaySeconds
  }

  // MARK: - Observable State

  let isAlarmKitAvailable: Bool
  private(set) var authorizationStateLabel: String = "Checking..."
  private(set) var activeAlarms: [AlarmKitPoCActiveAlarmSummary] = []
  private(set) var soundAuditEntries: [AlarmKitPoCSoundAuditEntry] = []
  private(set) var anchorStatusLabel: String = "Unknown"
  private(set) var isAnchorMuted: Bool = false
  private(set) var anchorTriggerReasonLabel: String = "None"
  private(set) var pendingTriggerDescription: String?
  private(set) var logs: [AlarmKitPoCLogEntry] = []
  private(set) var lastErrorMessage: String?

  // MARK: - Dependencies & Private Runtime State

  private static let maxLogEntries = 200

  private let alarmClient: any AlarmKitPoCAlarmClientProtocol
  private let soundAuditor: any AlarmKitPoCSoundAuditing
  private let audioSessionMonitor: any AlarmKitPoCAudioSessionMonitoring
  private let triggerRunner: AlarmKitPoCTriggerRunner
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let applicationStateLabel: @MainActor () -> String

  private var alarmTracker: AlarmKitPoCAlarmTracker
  private weak var anchorService: AnchorService?
  private var observerTasks: [Task<Void, Never>] = []
  private var authorizationTask: Task<Void, Never>?
  private var soundAuditTask: Task<Void, Never>?
  private var isObserving = false

  /// Strictly pure initializer (`AGENTS.md` §8 Zero-Flicker Init).
  init(
    alarmClient: any AlarmKitPoCAlarmClientProtocol = AlarmKitPoCAlarmClient(),
    soundAuditor: any AlarmKitPoCSoundAuditing = AlarmKitPoCSoundAuditor(),
    audioSessionMonitor: any AlarmKitPoCAudioSessionMonitoring = AlarmKitPoCAudioSessionMonitor(),
    triggerRunner: AlarmKitPoCTriggerRunner? = nil,
    alarmTracker: AlarmKitPoCAlarmTracker = AlarmKitPoCAlarmTracker(),
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    applicationStateLabel: @escaping @MainActor () -> String = {
      AlarmKitPoCDiagnostics.currentApplicationStateLabel()
    }
  ) {
    self.alarmClient = alarmClient
    self.soundAuditor = soundAuditor
    self.audioSessionMonitor = audioSessionMonitor
    self.triggerRunner = triggerRunner ?? AlarmKitPoCTriggerRunner(
      clock: clock,
      now: now,
      applicationStateLabel: applicationStateLabel
    )
    self.alarmTracker = alarmTracker
    self.clock = clock
    self.now = now
    self.applicationStateLabel = applicationStateLabel
    self.isAlarmKitAvailable = alarmClient.isAvailable
  }

  isolated deinit {
    if isObserving {
      AlarmKitPoCStopBridge.setObserver(nil)
    }
    triggerRunner.cancel()
    authorizationTask?.cancel()
    soundAuditTask?.cancel()
    for task in observerTasks {
      task.cancel()
    }
  }

  // MARK: - Lifecycle

  func startObserving(container: AppEnvironment.AppContainer) {
    startObserving(anchorService: container.anchorService)
  }

  func startObserving(anchorService: AnchorService) {
    guard !isObserving else { return }
    isObserving = true
    self.anchorService = anchorService
    updateAnchorStateSnapshot(anchorService.currentState)
    refreshSoundAudit()

    // Drain stop-intent events captured while the debug screen was closed.
    for event in AlarmKitPoCStopBridge.drainBufferedEvents() {
      handleStopIntentEvent(event)
    }
    AlarmKitPoCStopBridge.setObserver { [weak self] event in
      self?.handleStopIntentEvent(event)
    }

    startAudioSessionObservers()
    startAnchorStateObserver(anchorService: anchorService)
    startAlarmKitObservers()

    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    appendLog(
      category: "SYS",
      message: "PoC attached (iOS \(osVersion), AlarmKit: \(isAlarmKitAvailable ? "available" : "unavailable"))"
    )
  }

  func stopObserving() {
    guard isObserving else { return }
    isObserving = false
    AlarmKitPoCStopBridge.setObserver(nil)
    cancelPendingTrigger(logCancellation: false)

    authorizationTask?.cancel()
    authorizationTask = nil
    soundAuditTask?.cancel()
    soundAuditTask = nil
    for task in observerTasks {
      task.cancel()
    }
    observerTasks.removeAll()
  }

  // MARK: - Authorization & Alarm Management

  func requestAuthorization() {
    guard alarmClient.isAvailable else {
      authorizationStateLabel = "Unsupported (iOS < 26)"
      appendLog(category: "AUTH", message: "AlarmKit requires iOS 26.0+.")
      return
    }

    authorizationTask?.cancel()
    let client = alarmClient
    authorizationTask = Task { @MainActor [weak self] in
      do {
        let label = try await client.requestAuthorization()
        guard let self, !Task.isCancelled else { return }
        self.authorizationStateLabel = label
        self.appendLog(category: "AUTH", message: "requestAuthorization() -> \(label)")
        self.authorizationTask = nil
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.lastErrorMessage = error.localizedDescription
        self.appendLog(category: "ERROR", message: "requestAuthorization() threw: \(error.localizedDescription)")
        self.authorizationTask = nil
      }
    }
  }

  func cancelAllAlarms() {
    guard alarmClient.isAvailable else { return }
    do {
      let alarms = try alarmClient.currentAlarms()
      if alarms.isEmpty {
        appendLog(category: "ALARM", message: "No active AlarmKit alarms to cancel.")
        return
      }
      for alarm in alarms {
        alarmTracker.markManuallyCancelled(id: alarm.id)
        let shortID = AlarmKitPoCDiagnosticReportFormatter.shortID(alarm.id)
        do {
          let isAlerting = alarm.state == .alerting
          try alarmClient.stopOrCancel(id: alarm.id, isAlerting: isAlerting)
          if isAlerting {
            appendLog(category: "ALARM", message: "Stopped alerting alarm \(shortID).")
          } else {
            appendLog(category: "ALARM", message: "Cancelled alarm \(shortID) (was \(alarm.stateLabel)).")
          }
          alarmTracker.clearScheduledTimestampsAfterManualCancel(id: alarm.id)
        } catch {
          alarmTracker.unmarkManuallyCancelled(id: alarm.id)
          appendLog(category: "ERROR", message: "Failed to stop/cancel \(shortID): \(error.localizedDescription)")
        }
      }
      refreshAlarmsSnapshot()
    } catch {
      lastErrorMessage = error.localizedDescription
      appendLog(category: "ERROR", message: "Reading AlarmManager.shared.alarms threw: \(error.localizedDescription)")
    }
  }

  // MARK: - Scenario Execution

  func runSelectedScenario(container: AppEnvironment.AppContainer) {
    runSelectedScenario(
      positioningService: container.positioningService,
      anchorService: container.anchorService
    )
  }

  func runSelectedScenario(
    positioningService: any PositioningService,
    anchorService: AnchorService
  ) {
    lastErrorMessage = nil
    cancelPendingTrigger(logCancellation: false)

    guard alarmClient.isAvailable else {
      lastErrorMessage = AlarmKitPoCAlarmClientError.unsupported.localizedDescription
      appendLog(category: "ERROR", message: "Cannot run scenario: AlarmKit unavailable on this iOS version.")
      return
    }

    let config = AlarmKitPoCScenarioConfiguration(
      strategy: scheduleStrategy,
      launchContext: launchContext,
      delaySeconds: launchContext.clampedDelaySeconds(delaySeconds),
      audioCoExecutionMode: audioCoExecutionMode,
      stopSyncMode: stopSyncMode,
      soundOption: soundOption
    )

    appendLog(
      category: "RUN",
      message: "Starting PoC: strategy=\(config.strategy.displayName), context=\(config.launchContext.displayName), delay=\(config.delaySeconds)s, audio=\(config.audioCoExecutionMode.displayName), stop=\(config.stopSyncMode.displayName), sound=\(config.soundOption.displayName)"
    )

    triggerRunner.arm(
      context: config.launchContext,
      delaySeconds: config.delaySeconds,
      positioningService: positioningService,
      prepareAudioSession: { anchorService.alarmAudioService.prepareAudioSession() },
      onStatusChange: { [weak self] description in
        self?.pendingTriggerDescription = description
      },
      onLog: { [weak self] category, message in
        self?.appendLog(category: category, message: message)
      },
      onFire: { [weak self] triggerOrigin in
        guard let self else { return }
        await self.executeAlarmScenario(
          anchorService: anchorService,
          configuration: config,
          triggerOrigin: triggerOrigin
        )
      }
    )
  }

  func cancelPendingTrigger(logCancellation: Bool = true) {
    let hadPending = triggerRunner.cancel()
    pendingTriggerDescription = nil
    if logCancellation && hadPending {
      appendLog(category: "RUN", message: "Cancelled pending PoC trigger and released BG tokens.")
    }
  }

  // MARK: - Anchor Quick Controls

  func simulateDragging(container: AppEnvironment.AppContainer) {
    container.anchorService.alarmAudioService.prepareAudioSession()
    // `simulateDebugDragging()` already calls `triggerAlarm(reason: .debugSimulation)` -> `startSiren()`.
    container.anchorService.simulateDebugDragging()
    appendLog(category: "ANCHOR", message: "Manual simulateDebugDragging() triggered.")
  }

  func silenceAnchor(container: AppEnvironment.AppContainer) {
    container.anchorService.silenceAlarm()
    appendLog(category: "ANCHOR", message: "Manual anchorService.silenceAlarm() called.")
  }

  func disarmAnchor(container: AppEnvironment.AppContainer) {
    container.anchorService.disarm()
    appendLog(category: "ANCHOR", message: "Manual anchorService.disarm() called.")
  }

  // MARK: - Sound Bundle Audit (Section 2.1 Item 4)

  func refreshSoundAudit() {
    soundAuditTask?.cancel()
    let auditor = soundAuditor
    soundAuditTask = Task { @MainActor [weak self] in
      let entries = await auditor.audit()
      guard let self, !Task.isCancelled else { return }
      self.soundAuditEntries = entries
      let summary = entries
        .map { "\($0.label)=\($0.exists ? "FOUND (\($0.resolvedPath))" : "MISSING")" }
        .joined(separator: " | ")
      self.appendLog(category: "SOUND", message: "Bundle audit: \(summary)")
      self.soundAuditTask = nil
    }
  }

  func copyEscalationWavToLibrarySounds() {
    soundAuditTask?.cancel()
    let auditor = soundAuditor
    soundAuditTask = Task { @MainActor [weak self] in
      do {
        let result = try await auditor.copyEscalationWavToLibrarySounds()
        guard let self, !Task.isCancelled else { return }
        self.soundAuditEntries = result.entries
        self.appendLog(category: "SOUND", message: "Copied WAV to Library/Sounds/\(result.fileName).")
      } catch let auditError as AlarmKitPoCSoundAuditError {
        guard let self, !Task.isCancelled else { return }
        self.lastErrorMessage = auditError.localizedDescription
        if auditError == .sourceMissingInBundle {
          self.appendLog(category: "ERROR", message: "Cannot copy to Library/Sounds: source WAV missing from bundle.")
        }
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.lastErrorMessage = error.localizedDescription
        self.appendLog(category: "ERROR", message: "Copy to Library/Sounds failed: \(error.localizedDescription)")
      }
      if let self, !Task.isCancelled {
        self.soundAuditTask = nil
      }
    }
  }

  func removeEscalationWavFromLibrarySounds() {
    soundAuditTask?.cancel()
    let auditor = soundAuditor
    soundAuditTask = Task { @MainActor [weak self] in
      do {
        let result = try await auditor.removeEscalationWavFromLibrarySounds()
        guard let self, !Task.isCancelled else { return }
        self.soundAuditEntries = result.entries
        if let removedFileName = result.removedFileName {
          self.appendLog(category: "SOUND", message: "Removed Library/Sounds/\(removedFileName).")
        } else {
          self.appendLog(category: "SOUND", message: "Library/Sounds WAV already absent.")
        }
      } catch AlarmKitPoCSoundAuditError.librarySoundsDirectoryUnavailable {
        // Nothing to remove when `Library/Sounds` cannot be resolved.
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.lastErrorMessage = error.localizedDescription
        self.appendLog(category: "ERROR", message: "Remove from Library/Sounds failed: \(error.localizedDescription)")
      }
      if let self, !Task.isCancelled {
        self.soundAuditTask = nil
      }
    }
  }

  // MARK: - Diagnostic Report

  func clearLogs() {
    logs.removeAll()
  }

  func formattedDiagnosticReport() -> String {
    AlarmKitPoCDiagnosticReportFormatter.formatReport(
      AlarmKitPoCDiagnosticReportFormatter.Snapshot(
        generatedAt: now(),
        osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
        authorizationStateLabel: authorizationStateLabel,
        anchorStatusLabel: anchorStatusLabel,
        isAnchorMuted: isAnchorMuted,
        anchorTriggerReasonLabel: anchorTriggerReasonLabel,
        soundAuditEntries: soundAuditEntries,
        logs: logs
      )
    )
  }

  // MARK: - Private Scenario Execution

  private func executeAlarmScenario(
    anchorService: AnchorService,
    configuration: AlarmKitPoCScenarioConfiguration,
    triggerOrigin: String
  ) async {
    switch configuration.audioCoExecutionMode {
    case .alarmKitOnly:
      break
    case .simultaneousWithSiren:
      // `simulateDebugDragging()` already starts the progressive siren via `triggerAlarm(reason:)`.
      anchorService.simulateDebugDragging()
      appendLog(category: "AUDIO", message: "Triggered AnchorService dragging siren simultaneously with AlarmKit.")
    case .sirenThenAlarmKitAfter3s:
      anchorService.simulateDebugDragging()
      appendLog(category: "AUDIO", message: "Triggered AnchorService dragging siren first; waiting 3 s before AlarmKit schedule...")
      do {
        try await clock.sleep(for: .seconds(3))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
    }

    let alarmID = UUID()
    let scheduledAt = now()
    let expectedFireDate = configuration.strategy.expectedFireDate(from: scheduledAt)
    alarmTracker.recordScheduled(id: alarmID, scheduledAt: scheduledAt, expectedFireDate: expectedFireDate)

    let appState = applicationStateLabel()
    let shortID = AlarmKitPoCDiagnosticReportFormatter.shortID(alarmID)
    appendLog(
      category: "ALARM",
      message: "Calling AlarmManager.shared.schedule(id: \(shortID), strategy: \(configuration.strategy.displayName), sound: \(configuration.soundOption.displayName), appState: \(appState))"
    )

    let request = AlarmKitPoCScheduleRequest(
      alarmID: alarmID,
      scheduledAt: scheduledAt,
      strategy: configuration.strategy,
      stopMode: configuration.stopSyncMode,
      sound: configuration.soundOption,
      triggerOrigin: triggerOrigin
    )

    do {
      let result = try await alarmClient.schedule(request)
      if Task.isCancelled {
        // Trigger was cancelled or superseded while `schedule()` was in flight: revoke immediately
        // (matching `AnchorAlertOrchestrator`) so no phantom alarm fires or overlaps the next run.
        alarmTracker.markManuallyCancelled(id: result.alarmID)
        alarmTracker.clearScheduled(id: alarmID)
        try? alarmClient.stopOrCancel(id: result.alarmID, isAlerting: result.state == .alerting)
        return
      }
      appendLog(
        category: "ALARM",
        message: "schedule() succeeded in \(result.elapsedMs) ms -> id=\(AlarmKitPoCDiagnosticReportFormatter.shortID(result.alarmID)), state=\(result.state.rawValue)"
      )
      refreshAlarmsSnapshot()
    } catch {
      alarmTracker.clearScheduled(id: alarmID)
      guard !Task.isCancelled else { return }
      lastErrorMessage = error.localizedDescription
      appendLog(
        category: "ERROR",
        message: "AlarmManager.shared.schedule() threw: \(error.localizedDescription)"
      )
    }
  }

  // MARK: - Observers

  private func startAlarmKitObservers() {
    guard alarmClient.isAvailable else {
      authorizationStateLabel = "Unsupported (iOS < 26)"
      return
    }

    authorizationStateLabel = alarmClient.currentAuthorizationStateLabel
    refreshAlarmsSnapshot()

    let authStream = alarmClient.authorizationUpdates()
    let authTask = Task { @MainActor [weak self] in
      for await label in authStream {
        guard let self, !Task.isCancelled else { break }
        self.authorizationStateLabel = label
        self.appendLog(category: "AUTH", message: "authorizationUpdates -> \(label)")
      }
    }
    observerTasks.append(authTask)

    let alarmsStream = alarmClient.alarmUpdates()
    let alarmsTask = Task { @MainActor [weak self] in
      for await alarms in alarmsStream {
        guard let self, !Task.isCancelled else { break }
        self.processAlarmUpdates(alarms)
      }
    }
    observerTasks.append(alarmsTask)
  }

  private func refreshAlarmsSnapshot() {
    do {
      activeAlarms = try alarmClient.currentAlarms()
    } catch {
      appendLog(category: "ERROR", message: "Reading AlarmManager.shared.alarms failed: \(error.localizedDescription)")
    }
  }

  private func processAlarmUpdates(_ alarms: [AlarmKitPoCActiveAlarmSummary]) {
    activeAlarms = alarms
    let outcome = alarmTracker.processUpdate(alarms, now: now())
    for message in outcome.logMessages {
      appendLog(category: "UPDATES", message: message)
    }

    if outcome.shouldSyncSilence,
       syncAlarmUpdatesToSilence,
       let anchorService,
       anchorService.status.isAlarm,
       !anchorService.isMuted {
      appendLog(
        category: "SYNC",
        message: "alarmUpdates removal synced -> calling anchorService.silenceAlarm()"
      )
      anchorService.silenceAlarm()
    }
  }

  private func startAudioSessionObservers() {
    let stream = audioSessionMonitor.diagnosticEvents()
    let task = Task { @MainActor [weak self] in
      for await message in stream {
        guard let self, !Task.isCancelled else { break }
        self.appendLog(category: "AUDIO", message: message)
      }
    }
    observerTasks.append(task)
  }

  private func startAnchorStateObserver(anchorService: AnchorService) {
    let stream = anchorService.stateUpdates
    let task = Task { @MainActor [weak self] in
      var lastSummary: String?
      for await state in stream {
        guard let self, !Task.isCancelled else { break }
        self.updateAnchorStateSnapshot(state)
        let summary = "status=\(self.anchorStatusLabel), isMuted=\(state.isMuted), reason=\(self.anchorTriggerReasonLabel)"
        if summary != lastSummary {
          lastSummary = summary
          self.appendLog(category: "ANCHOR", message: "stateUpdates -> \(summary)")
        }
      }
    }
    observerTasks.append(task)
  }

  private func handleStopIntentEvent(_ event: AlarmKitPoCStopIntentEvent) {
    appendLog(
      category: "INTENT",
      message: "StopAnchorAlarmPoCIntent.perform() fired (alarmID=\(event.alarmID ?? "nil"), appState=\(event.applicationState))",
      timestamp: event.timestamp
    )
  }

  private func updateAnchorStateSnapshot(_ state: AnchorState) {
    let statusLabel = state.status.logLabel
    if anchorStatusLabel != statusLabel {
      anchorStatusLabel = statusLabel
    }
    if isAnchorMuted != state.isMuted {
      isAnchorMuted = state.isMuted
    }
    let reasonLabel = state.alarmReason.map { String(describing: $0) } ?? "None"
    if anchorTriggerReasonLabel != reasonLabel {
      anchorTriggerReasonLabel = reasonLabel
    }
  }

  private func appendLog(category: String, message: String, timestamp: Date? = nil) {
    logs.append(AlarmKitPoCLogEntry(timestamp: timestamp ?? now(), category: category, message: message))
    if logs.count > Self.maxLogEntries {
      logs.removeFirst(logs.count - Self.maxLogEntries)
    }
    Logger.anchor.info("🧪 [AlarmKitPoC/\(category, privacy: .public)] \(message, privacy: .public)")
  }
}
#endif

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
import ActivityKit
import AlarmKit
import AppIntents
import AVFoundation
import Foundation
import Observation
import OSLog
import SillageLiveActivityShared
import SwiftUI
import UIKit

/// Hardware PoC harness covering all 4 verification items in Phase 2 Section 2.1:
/// 1. Background immediate trigger strategies (`.fixed(now)`, `.fixed(now+1s)`, `.timer(1s)`, `schedule: nil`)
///    including live background GPS wake-up execution.
/// 2. Audio interaction with `AlarmAudioService` and `AVAudioSession.interruptionNotification`.
/// 3. Native AlarmKit Stop button synchronization via `LiveActivityIntent` and `AlarmManager.shared.alarmUpdates`.
/// 4. Bundle and `Library/Sounds` placement audit for `AnchorAlarm_CleanEscalation_27s.wav`.
@Observable
@MainActor
final class AlarmKitPoCViewModel {

  // MARK: - Configuration Types

  enum ScheduleStrategy: String, CaseIterable, Identifiable, Sendable {
    case fixedNow
    case fixedPlusOneSecond
    case shortTimerOneSecond
    case unscheduledNil

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .fixedNow: return ".alarm(.fixed(now))"
      case .fixedPlusOneSecond: return ".alarm(.fixed(now + 1 s))"
      case .shortTimerOneSecond: return ".timer(duration: 1 s)"
      case .unscheduledNil: return ".alarm(schedule: nil)"
      }
    }
  }

  enum LaunchContext: String, CaseIterable, Identifiable, Sendable {
    case immediateForeground
    case delayedBackgroundTask
    case nextBackgroundGPSFix

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .immediateForeground: return "Immediate (Foreground)"
      case .delayedBackgroundTask: return "Delayed BG Task (lock screen)"
      case .nextBackgroundGPSFix: return "Next BG GPS Fix (after delay)"
      }
    }
  }

  enum AudioCoExecutionMode: String, CaseIterable, Identifiable, Sendable {
    case alarmKitOnly
    case simultaneousWithSiren
    case sirenThenAlarmKitAfter3s

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .alarmKitOnly: return "AlarmKit Only (Baseline)"
      case .simultaneousWithSiren: return "AlarmKit + AlarmAudioService"
      case .sirenThenAlarmKitAfter3s: return "Siren first, AlarmKit +3 s"
      }
    }
  }

  enum StopSyncMode: String, CaseIterable, Identifiable, Sendable {
    case pocStopIntent
    case productionSilenceIntent
    case noneAlarmUpdatesOnly

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .pocStopIntent: return "StopAnchorAlarmPoCIntent"
      case .productionSilenceIntent: return "SilenceAnchorAlarmIntent"
      case .noneAlarmUpdatesOnly: return "None (alarmUpdates only)"
      }
    }
  }

  enum SoundOption: String, CaseIterable, Identifiable, Sendable {
    case systemDefault
    case escalationWav
    case escalationNoExt
    case sirenWav
    case escalationSubdir

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .systemDefault: return ".default (System)"
      case .escalationWav: return ".named(\"AnchorAlarm_CleanEscalation_27s.wav\")"
      case .escalationNoExt: return ".named(\"AnchorAlarm_CleanEscalation_27s\")"
      case .sirenWav: return ".named(\"SirenAlarm.wav\")"
      case .escalationSubdir: return ".named(\"Sounds/AnchorAlarm_CleanEscalation_27s.wav\")"
      }
    }

    var alertSound: AlertConfiguration.AlertSound {
      switch self {
      case .systemDefault:
        return .default
      case .escalationWav:
        return .named("AnchorAlarm_CleanEscalation_27s.wav")
      case .escalationNoExt:
        return .named("AnchorAlarm_CleanEscalation_27s")
      case .sirenWav:
        return .named("SirenAlarm.wav")
      case .escalationSubdir:
        return .named("Sounds/AnchorAlarm_CleanEscalation_27s.wav")
      }
    }
  }

  struct SoundAuditEntry: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let exists: Bool
    let resolvedPath: String
    let fileSizeBytes: Int64?
  }

  struct ActiveAlarmSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let stateLabel: String
    let scheduleLabel: String
  }

  struct LogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let category: String
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), category: String, message: String) {
      self.id = id
      self.timestamp = timestamp
      self.category = category
      self.message = message
    }
  }

  // MARK: - Observable Configuration

  static let maxDelayedBackgroundTaskSeconds = 20
  static let maxBackgroundGPSSeconds = 60

  var scheduleStrategy: ScheduleStrategy = .fixedPlusOneSecond
  var launchContext: LaunchContext = .delayedBackgroundTask {
    didSet {
      // Clamp immediately when switching from `.nextBackgroundGPSFix` (up to 60 s) back to
      // `.delayedBackgroundTask` (~20 s UIKit background task budget) so `delaySeconds` stays valid.
      delaySeconds = min(delaySeconds, maxDelaySeconds)
    }
  }
  var delaySeconds: Int = 10
  var audioCoExecutionMode: AudioCoExecutionMode = .alarmKitOnly
  var stopSyncMode: StopSyncMode = .pocStopIntent
  var syncAlarmUpdatesToSilence: Bool = true
  var soundOption: SoundOption = .escalationWav

  var maxDelaySeconds: Int {
    switch launchContext {
    case .delayedBackgroundTask:
      return Self.maxDelayedBackgroundTaskSeconds
    case .immediateForeground, .nextBackgroundGPSFix:
      return Self.maxBackgroundGPSSeconds
    }
  }

  // MARK: - Observable State

  private(set) var isAlarmKitAvailable: Bool = {
    if #available(iOS 26.0, *) { return true }
    return false
  }()
  private(set) var authorizationStateLabel: String = "Checking..."
  private(set) var activeAlarms: [ActiveAlarmSummary] = []
  private(set) var soundAuditEntries: [SoundAuditEntry] = []
  private(set) var anchorStatusLabel: String = "Unknown"
  private(set) var isAnchorMuted: Bool = false
  private(set) var anchorTriggerReasonLabel: String = "None"
  private(set) var pendingTriggerDescription: String?
  private(set) var logs: [LogEntry] = []
  private(set) var lastErrorMessage: String?

  // MARK: - Private Runtime State

  private static let gpsOwnerIdentifier = "AlarmKitPoC"
  private nonisolated static let escalationFileName = "AnchorAlarm_CleanEscalation_27s"
  private nonisolated static let sirenFileName = "SirenAlarm"
  private nonisolated static let wavExtension = "wav"
  private static let maxLogEntries = 200
  /// Minimum elapsed time after expected fire date before treating a `scheduled`/`countdown` removal
  /// (when suspended across `.alerting`) as a probable user Stop rather than an immediate `alarmd` drop.
  private static let suspendedStopMinimumPostFireInterval: TimeInterval = 1.5

  private weak var anchorService: AnchorService?
  private var observerTasks: [Task<Void, Never>] = []
  private var pendingTriggerTask: Task<Void, Never>?
  // Retained alongside `backgroundMonitoringToken` because `MonitoringToken` holds only a weak reference
  // to `DefaultBackgroundMonitoringService`, which owns the underlying location/background tokens.
  private var backgroundMonitoringService: DefaultBackgroundMonitoringService?
  private var backgroundMonitoringToken: (any BackgroundMonitoringToken)?
  private var scheduledAtByAlarmID: [UUID: Date] = [:]
  private var expectedFireDateByAlarmID: [UUID: Date] = [:]
  private var manuallyCancelledAlarmIDs: Set<UUID> = []
  private var previousAlarmStates: [UUID: String] = [:]
  private var isObserving = false

  /// Strictly pure initializer (`AGENTS.md` §8 Zero-Flicker Init).
  init() {}

  // MARK: - Lifecycle

  func startObserving(container: AppEnvironment.AppContainer) {
    guard !isObserving else { return }
    isObserving = true
    anchorService = container.anchorService
    updateAnchorStateSnapshot(container.anchorService.currentState)
    refreshSoundAudit()

    // Drain stop-intent events captured while the debug screen was closed.
    for event in AlarmKitPoCStopBridge.drainBufferedEvents() {
      handleStopIntentEvent(event)
    }
    AlarmKitPoCStopBridge.setObserver { [weak self] event in
      self?.handleStopIntentEvent(event)
    }

    startAudioSessionObservers()
    startAnchorStateObserver(anchorService: container.anchorService)
    startAlarmKitObservers()

    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    appendLog(category: "SYS", message: "PoC attached (iOS \(osVersion), AlarmKit: \(isAlarmKitAvailable ? "available" : "unavailable"))")
  }

  func stopObserving() {
    guard isObserving else { return }
    isObserving = false
    AlarmKitPoCStopBridge.setObserver(nil)
    cancelPendingTrigger(logCancellation: false)

    for task in observerTasks {
      task.cancel()
    }
    observerTasks.removeAll()
  }

  // MARK: - Authorization & Alarm Management

  func requestAuthorization() {
    guard #available(iOS 26.0, *) else {
      authorizationStateLabel = "Unsupported (iOS < 26)"
      appendLog(category: "AUTH", message: "AlarmKit requires iOS 26.0+.")
      return
    }

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let state = try await AlarmManager.shared.requestAuthorization()
        self.authorizationStateLabel = Self.authorizationLabel(state)
        self.appendLog(category: "AUTH", message: "requestAuthorization() -> \(self.authorizationStateLabel)")
      } catch {
        self.lastErrorMessage = error.localizedDescription
        self.appendLog(category: "ERROR", message: "requestAuthorization() threw: \(error.localizedDescription)")
      }
    }
  }

  func cancelAllAlarms() {
    guard #available(iOS 26.0, *) else { return }
    do {
      let alarms = try AlarmManager.shared.alarms
      if alarms.isEmpty {
        appendLog(category: "ALARM", message: "No active AlarmKit alarms to cancel.")
        return
      }
      for alarm in alarms {
        manuallyCancelledAlarmIDs.insert(alarm.id)
        do {
          if alarm.state == .alerting {
            try AlarmManager.shared.stop(id: alarm.id)
            appendLog(category: "ALARM", message: "Stopped alerting alarm \(Self.shortID(alarm.id)).")
          } else {
            try AlarmManager.shared.cancel(id: alarm.id)
            appendLog(category: "ALARM", message: "Cancelled alarm \(Self.shortID(alarm.id)) (was \(Self.alarmStateLabel(alarm.state))).")
          }
          scheduledAtByAlarmID.removeValue(forKey: alarm.id)
          expectedFireDateByAlarmID.removeValue(forKey: alarm.id)
        } catch {
          manuallyCancelledAlarmIDs.remove(alarm.id)
          appendLog(category: "ERROR", message: "Failed to stop/cancel \(Self.shortID(alarm.id)): \(error.localizedDescription)")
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
    lastErrorMessage = nil
    cancelPendingTrigger(logCancellation: false)

    guard #available(iOS 26.0, *) else {
      lastErrorMessage = "AlarmKit requires iOS 26.0 or later."
      appendLog(category: "ERROR", message: "Cannot run scenario: AlarmKit unavailable on this iOS version.")
      return
    }

    let strategy = scheduleStrategy
    let context = launchContext
    let delay = min(max(1, delaySeconds), maxDelaySeconds)
    let audioMode = audioCoExecutionMode
    let stopMode = stopSyncMode
    let sound = soundOption

    appendLog(
      category: "RUN",
      message: "Starting PoC: strategy=\(strategy.displayName), context=\(context.displayName), delay=\(delay)s, audio=\(audioMode.displayName), stop=\(stopMode.displayName), sound=\(sound.displayName)"
    )

    switch context {
    case .immediateForeground:
      pendingTriggerDescription = "Scheduling immediately..."
      pendingTriggerTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.executeAlarmScenario(
          container: container,
          strategy: strategy,
          audioMode: audioMode,
          stopMode: stopMode,
          sound: sound,
          triggerOrigin: "foreground"
        )
        self.pendingTriggerDescription = nil
        self.pendingTriggerTask = nil
      }

    case .delayedBackgroundTask:
      pendingTriggerDescription = "Armed (BG task in \(delay) s — lock iPhone now)"
      container.anchorService.alarmAudioService.prepareAudioSession()
      pendingTriggerTask = Task { @MainActor [weak self] in
        let bgToken = BackgroundTaskRunner.acquireToken(name: "AlarmKitPoCDelay")
        defer { bgToken.invalidate() }
        do {
          try await Task.sleep(for: .seconds(delay))
        } catch {
          return
        }
        guard let self, !Task.isCancelled else { return }
        let appState = AlarmKitPoCDiagnostics.applicationStateLabel(UIApplication.shared.applicationState)
        self.appendLog(category: "BG", message: "Delayed BG task fired after \(delay) s (appState=\(appState))")
        await self.executeAlarmScenario(
          container: container,
          strategy: strategy,
          audioMode: audioMode,
          stopMode: stopMode,
          sound: sound,
          triggerOrigin: "delayedBGTask(\(appState))"
        )
        self.pendingTriggerDescription = nil
        self.pendingTriggerTask = nil
      }

    case .nextBackgroundGPSFix:
      // Acquire an explicit RAII background monitoring lease with `.unfiltered` so CoreLocation
      // wakes the app in the background on real fixes; always released when fired or cancelled.
      acquireBackgroundMonitoring(using: container.positioningService)
      container.anchorService.alarmAudioService.prepareAudioSession()

      let targetDate = Date().addingTimeInterval(TimeInterval(delay))
      pendingTriggerDescription = "Armed for BG GPS fix after \(delay) s — lock iPhone now"
      appendLog(category: "GPS", message: "Acquired BG location token (.unfiltered). Waiting \(delay) s then firing on next GPS fix.")

      let stream = container.positioningService.locationUpdates
      pendingTriggerTask = Task { @MainActor [weak self] in
        defer {
          self?.releaseBackgroundMonitoringToken()
        }
        var skippedCount = 0
        for await state in stream {
          guard let self, !Task.isCancelled else { break }
          let fix: NavigationFix?
          switch state {
          case .active(let activeFix):
            fix = activeFix
          case .degraded(let degradedFix):
            fix = degradedFix
          case .lost(let error):
            self.appendLog(category: "GPS", message: "GPS lost while armed: \(error.localizedDescription)")
            fix = nil
          }
          guard let fix else { continue }

          let remaining = targetDate.timeIntervalSinceNow
          if remaining > 0 {
            skippedCount += 1
            if skippedCount == 1 || skippedCount % 5 == 0 {
              let appState = AlarmKitPoCDiagnostics.applicationStateLabel(UIApplication.shared.applicationState)
              self.appendLog(
                category: "GPS",
                message: "Fix #\(skippedCount) received (\(Int(ceil(remaining))) s remaining, appState=\(appState))"
              )
            }
            continue
          }

          let appState = AlarmKitPoCDiagnostics.applicationStateLabel(UIApplication.shared.applicationState)
          let accuracyMeters = Int(fix.horizontalAccuracy.converted(to: .meters).value.rounded())
          self.appendLog(
            category: "GPS",
            message: "BG GPS wake-up fix matched (appState=\(appState), ±\(accuracyMeters) m, fixAge=\(String(format: "%.1f", Date().timeIntervalSince(fix.timestamp))) s). Scheduling AlarmKit..."
          )
          await self.executeAlarmScenario(
            container: container,
            strategy: strategy,
            audioMode: audioMode,
            stopMode: stopMode,
            sound: sound,
            triggerOrigin: "bgGPS(\(appState))"
          )
          self.pendingTriggerDescription = nil
          self.pendingTriggerTask = nil
          break
        }
      }
    }
  }

  func cancelPendingTrigger(logCancellation: Bool = true) {
    let hadPending = pendingTriggerTask != nil || backgroundMonitoringToken != nil
    pendingTriggerTask?.cancel()
    pendingTriggerTask = nil
    releaseBackgroundMonitoringToken()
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
    Task.detached(priority: .utility) { [weak self] in
      let entries = Self.auditSoundFiles(
        bundle: .main,
        librarySoundsDirectory: Self.librarySoundsDirectoryURL()
      )
      await MainActor.run { [weak self] in
        guard let self else { return }
        self.soundAuditEntries = entries
        let summary = entries
          .map { "\($0.label)=\($0.exists ? "FOUND (\($0.resolvedPath))" : "MISSING")" }
          .joined(separator: " | ")
        self.appendLog(category: "SOUND", message: "Bundle audit: \(summary)")
      }
    }
  }

  func copyEscalationWavToLibrarySounds() {
    Task.detached(priority: .utility) { [weak self] in
      guard let sourceURL = Self.locateEscalationWav(in: .main) else {
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.lastErrorMessage = "AnchorAlarm_CleanEscalation_27s.wav not found in main bundle."
          self.appendLog(category: "ERROR", message: "Cannot copy to Library/Sounds: source WAV missing from bundle.")
        }
        return
      }
      guard let destinationDir = Self.librarySoundsDirectoryURL() else {
        await MainActor.run { [weak self] in
          self?.lastErrorMessage = "Unable to resolve Library/Sounds directory."
        }
        return
      }
      let destinationURL = destinationDir.appendingPathComponent("\(Self.escalationFileName).\(Self.wavExtension)")
      do {
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
          try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        let entries = Self.auditSoundFiles(bundle: .main, librarySoundsDirectory: destinationDir)
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.soundAuditEntries = entries
          self.appendLog(category: "SOUND", message: "Copied WAV to Library/Sounds/\(destinationURL.lastPathComponent).")
        }
      } catch {
        let errorMessage = error.localizedDescription
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.lastErrorMessage = errorMessage
          self.appendLog(category: "ERROR", message: "Copy to Library/Sounds failed: \(errorMessage)")
        }
      }
    }
  }

  func removeEscalationWavFromLibrarySounds() {
    Task.detached(priority: .utility) { [weak self] in
      guard let destinationDir = Self.librarySoundsDirectoryURL() else { return }
      let destinationURL = destinationDir.appendingPathComponent("\(Self.escalationFileName).\(Self.wavExtension)")
      guard FileManager.default.fileExists(atPath: destinationURL.path) else {
        let entries = Self.auditSoundFiles(bundle: .main, librarySoundsDirectory: destinationDir)
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.soundAuditEntries = entries
          self.appendLog(category: "SOUND", message: "Library/Sounds WAV already absent.")
        }
        return
      }
      do {
        try FileManager.default.removeItem(at: destinationURL)
        let entries = Self.auditSoundFiles(bundle: .main, librarySoundsDirectory: destinationDir)
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.soundAuditEntries = entries
          self.appendLog(category: "SOUND", message: "Removed Library/Sounds/\(destinationURL.lastPathComponent).")
        }
      } catch {
        let errorMessage = error.localizedDescription
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.lastErrorMessage = errorMessage
          self.appendLog(category: "ERROR", message: "Remove from Library/Sounds failed: \(errorMessage)")
        }
      }
    }
  }

  // MARK: - Diagnostic Report

  func clearLogs() {
    logs.removeAll()
  }

  func formattedDiagnosticReport() -> String {
    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    var lines: [String] = [
      "=== Sillage AlarmKit PoC Report (Section 2.1) ===",
      "Date: \(ISO8601DateFormatter().string(from: Date()))",
      "OS: \(osVersion)",
      "Authorization: \(authorizationStateLabel)",
      "Anchor: status=\(anchorStatusLabel), isMuted=\(isAnchorMuted), reason=\(anchorTriggerReasonLabel)",
      "",
      "--- Sound Bundle Audit ---"
    ]
    for entry in soundAuditEntries {
      let sizeSuffix = entry.fileSizeBytes.map { " (\($0) bytes)" } ?? ""
      lines.append("\(entry.label): \(entry.exists ? "FOUND" : "MISSING") -> \(entry.resolvedPath)\(sizeSuffix)")
    }
    lines.append("")
    lines.append("--- Event Timeline ---")
    let formatter = Self.makeLogTimestampFormatter()
    for entry in logs {
      lines.append("[\(formatter.string(from: entry.timestamp))] [\(entry.category)] \(entry.message)")
    }
    return lines.joined(separator: "\n")
  }

  // MARK: - Static Testable Helpers

  nonisolated static func auditSoundFiles(
    bundle: Bundle,
    librarySoundsDirectory: URL?
  ) -> [SoundAuditEntry] {
    let bundleRootURL = bundle.bundleURL
    let rootEscalation = bundle.url(forResource: escalationFileName, withExtension: wavExtension)
    let subdirEscalation = bundle.url(
      forResource: escalationFileName,
      withExtension: wavExtension,
      subdirectory: "Sounds"
    )
    let rootSiren = bundle.url(forResource: sirenFileName, withExtension: wavExtension)
    let libraryEscalation = librarySoundsDirectory?.appendingPathComponent("\(escalationFileName).\(wavExtension)")

    return [
      makeSoundAuditEntry(
        id: "bundle_root_escalation",
        label: "Bundle root (Escalation 27s)",
        url: rootEscalation,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "bundle_sounds_escalation",
        label: "Bundle/Sounds (Escalation 27s)",
        url: subdirEscalation,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "bundle_root_siren",
        label: "Bundle root (Siren 2s)",
        url: rootSiren,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "library_sounds_escalation",
        label: "Library/Sounds (Escalation 27s)",
        url: libraryEscalation.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
        relativeTo: librarySoundsDirectory
      )
    ]
  }

  private nonisolated static func makeSoundAuditEntry(
    id: String,
    label: String,
    url: URL?,
    relativeTo baseURL: URL?
  ) -> SoundAuditEntry {
    guard let url else {
      return SoundAuditEntry(
        id: id,
        label: label,
        exists: false,
        resolvedPath: "Not found",
        fileSizeBytes: nil
      )
    }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    let displayPath: String
    if let basePath = baseURL?.standardizedFileURL.path,
       url.standardizedFileURL.path.hasPrefix(basePath) {
      let trimmed = String(url.standardizedFileURL.path.dropFirst(basePath.count))
      displayPath = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
    } else {
      displayPath = url.lastPathComponent
    }
    return SoundAuditEntry(
      id: id,
      label: label,
      exists: true,
      resolvedPath: displayPath,
      fileSizeBytes: size
    )
  }

  private nonisolated static func locateEscalationWav(in bundle: Bundle) -> URL? {
    bundle.url(forResource: escalationFileName, withExtension: wavExtension)
      ?? bundle.url(forResource: escalationFileName, withExtension: wavExtension, subdirectory: "Sounds")
  }

  private nonisolated static func librarySoundsDirectoryURL() -> URL? {
    FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Sounds", isDirectory: true)
  }

  // MARK: - Private AlarmKit Scheduling

  @available(iOS 26.0, *)
  private func executeAlarmScenario(
    container: AppEnvironment.AppContainer,
    strategy: ScheduleStrategy,
    audioMode: AudioCoExecutionMode,
    stopMode: StopSyncMode,
    sound: SoundOption,
    triggerOrigin: String
  ) async {
    switch audioMode {
    case .alarmKitOnly:
      break
    case .simultaneousWithSiren:
      // `simulateDebugDragging()` already starts the progressive siren via `triggerAlarm(reason:)`.
      container.anchorService.simulateDebugDragging()
      appendLog(category: "AUDIO", message: "Triggered AnchorService dragging siren simultaneously with AlarmKit.")
    case .sirenThenAlarmKitAfter3s:
      container.anchorService.simulateDebugDragging()
      appendLog(category: "AUDIO", message: "Triggered AnchorService dragging siren first; waiting 3 s before AlarmKit schedule...")
      do {
        try await Task.sleep(for: .seconds(3))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
    }

    let alarmID = UUID()
    let now = Date()
    let alertTitle: LocalizedStringResource = "Anchor Dragging (PoC)"

    // Keep Snooze & Repeat disabled (marine safety rule: secondaryButton intentionally nil).
    let alertPresentation: AlarmPresentation.Alert
    if #available(iOS 26.1, *) {
      alertPresentation = AlarmPresentation.Alert(title: alertTitle)
    } else {
      alertPresentation = AlarmPresentation.Alert(
        title: alertTitle,
        stopButton: AlarmButton(
          text: "Stop",
          textColor: .white,
          systemImageName: "stop.circle.fill"
        )
      )
    }

    let countdownPresentation: AlarmPresentation.Countdown? = (strategy == .shortTimerOneSecond)
      ? AlarmPresentation.Countdown(title: "Anchor Alarm")
      : nil
    let presentation = AlarmPresentation(alert: alertPresentation, countdown: countdownPresentation)
    let metadata = AnchorAlarmPoCMetadata(
      scenario: "\(strategy.rawValue)/\(triggerOrigin)",
      soundLabel: sound.rawValue,
      scheduledAt: now
    )
    let attributes = AlarmAttributes(
      presentation: presentation,
      metadata: metadata,
      tintColor: .red
    )

    let stopIntent: (any LiveActivityIntent)?
    switch stopMode {
    case .pocStopIntent:
      stopIntent = StopAnchorAlarmPoCIntent(alarmID: alarmID.uuidString)
    case .productionSilenceIntent:
      stopIntent = SilenceAnchorAlarmIntent()
    case .noneAlarmUpdatesOnly:
      stopIntent = nil
    }

    let expectedFireDate: Date
    let configuration: AlarmManager.AlarmConfiguration<AnchorAlarmPoCMetadata>
    switch strategy {
    case .fixedNow:
      expectedFireDate = now
      configuration = .alarm(
        schedule: .fixed(now),
        attributes: attributes,
        stopIntent: stopIntent,
        sound: sound.alertSound
      )
    case .fixedPlusOneSecond:
      expectedFireDate = now.addingTimeInterval(1.0)
      configuration = .alarm(
        schedule: .fixed(expectedFireDate),
        attributes: attributes,
        stopIntent: stopIntent,
        sound: sound.alertSound
      )
    case .shortTimerOneSecond:
      expectedFireDate = now.addingTimeInterval(1.0)
      configuration = .timer(
        duration: 1.0,
        attributes: attributes,
        stopIntent: stopIntent,
        sound: sound.alertSound
      )
    case .unscheduledNil:
      expectedFireDate = now
      configuration = .alarm(
        schedule: nil,
        attributes: attributes,
        stopIntent: stopIntent,
        sound: sound.alertSound
      )
    }

    scheduledAtByAlarmID[alarmID] = now
    expectedFireDateByAlarmID[alarmID] = expectedFireDate
    let appState = AlarmKitPoCDiagnostics.applicationStateLabel(UIApplication.shared.applicationState)
    appendLog(
      category: "ALARM",
      message: "Calling AlarmManager.shared.schedule(id: \(Self.shortID(alarmID)), strategy: \(strategy.displayName), sound: \(sound.displayName), appState: \(appState))"
    )

    do {
      let scheduledAlarm = try await AlarmManager.shared.schedule(id: alarmID, configuration: configuration)
      let elapsedMs = Int((Date().timeIntervalSince(now) * 1000).rounded())
      appendLog(
        category: "ALARM",
        message: "schedule() succeeded in \(elapsedMs) ms -> id=\(Self.shortID(scheduledAlarm.id)), state=\(Self.alarmStateLabel(scheduledAlarm.state))"
      )
      refreshAlarmsSnapshot()
    } catch {
      scheduledAtByAlarmID.removeValue(forKey: alarmID)
      expectedFireDateByAlarmID.removeValue(forKey: alarmID)
      lastErrorMessage = error.localizedDescription
      appendLog(
        category: "ERROR",
        message: "AlarmManager.shared.schedule() threw: \(error.localizedDescription)"
      )
    }
  }

  // MARK: - Observers

  private func startAlarmKitObservers() {
    guard #available(iOS 26.0, *) else {
      authorizationStateLabel = "Unsupported (iOS < 26)"
      return
    }

    authorizationStateLabel = Self.authorizationLabel(AlarmManager.shared.authorizationState)
    refreshAlarmsSnapshot()

    let authTask = Task { @MainActor [weak self] in
      for await state in AlarmManager.shared.authorizationUpdates {
        guard let self, !Task.isCancelled else { break }
        let label = Self.authorizationLabel(state)
        self.authorizationStateLabel = label
        self.appendLog(category: "AUTH", message: "authorizationUpdates -> \(label)")
      }
    }
    observerTasks.append(authTask)

    let alarmsTask = Task { @MainActor [weak self] in
      for await alarms in AlarmManager.shared.alarmUpdates {
        guard let self, !Task.isCancelled else { break }
        self.processAlarmUpdates(alarms)
      }
    }
    observerTasks.append(alarmsTask)
  }

  @available(iOS 26.0, *)
  private func refreshAlarmsSnapshot() {
    do {
      let alarms = try AlarmManager.shared.alarms
      activeAlarms = alarms.map { Self.summarize($0) }
    } catch {
      appendLog(category: "ERROR", message: "Reading AlarmManager.shared.alarms failed: \(error.localizedDescription)")
    }
  }

  @available(iOS 26.0, *)
  private func processAlarmUpdates(_ alarms: [Alarm]) {
    activeAlarms = alarms.map { Self.summarize($0) }
    let now = Date()
    var nextStates: [UUID: String] = [:]

    for alarm in alarms {
      let stateLabel = Self.alarmStateLabel(alarm.state)
      nextStates[alarm.id] = stateLabel
      let previous = previousAlarmStates[alarm.id]
      if previous != stateLabel {
        let deltaSuffix: String
        if let scheduledAt = scheduledAtByAlarmID[alarm.id] {
          let elapsedMs = Int((now.timeIntervalSince(scheduledAt) * 1000).rounded())
          deltaSuffix = " (+\(elapsedMs) ms since schedule)"
        } else {
          deltaSuffix = ""
        }
        appendLog(
          category: "UPDATES",
          message: "Alarm \(Self.shortID(alarm.id)): \(previous ?? "new") -> \(stateLabel)\(deltaSuffix)"
        )
      }
    }

    for (removedID, previousState) in previousAlarmStates where nextStates[removedID] == nil {
      let deltaSuffix: String
      if let scheduledAt = scheduledAtByAlarmID.removeValue(forKey: removedID) {
        let elapsedMs = Int((now.timeIntervalSince(scheduledAt) * 1000).rounded())
        deltaSuffix = " (+\(elapsedMs) ms since schedule)"
      } else {
        deltaSuffix = ""
      }
      let expectedFireDate = expectedFireDateByAlarmID.removeValue(forKey: removedID)
      let wasManuallyCancelled = manuallyCancelledAlarmIDs.remove(removedID) != nil

      if wasManuallyCancelled {
        appendLog(
          category: "UPDATES",
          message: "Alarm \(Self.shortID(removedID)) removed (was \(previousState), manually cancelled)\(deltaSuffix)"
        )
        continue
      }

      let shouldSyncSilence: Bool
      if previousState == "alerting" {
        appendLog(
          category: "UPDATES",
          message: "Alarm \(Self.shortID(removedID)) removed (was alerting)\(deltaSuffix)"
        )
        shouldSyncSilence = true
      } else if (previousState == "scheduled" || previousState == "countdown"),
                let expectedFireDate,
                now.timeIntervalSince(expectedFireDate) >= Self.suspendedStopMinimumPostFireInterval {
        let postFireMs = Int((now.timeIntervalSince(expectedFireDate) * 1000).rounded())
        appendLog(
          category: "UPDATES",
          message: "Alarm \(Self.shortID(removedID)) removed (was \(previousState) — probable stop while suspended, +\(postFireMs) ms past fireDate)\(deltaSuffix)"
        )
        shouldSyncSilence = true
      } else {
        appendLog(
          category: "UPDATES",
          message: "Alarm \(Self.shortID(removedID)) removed (was \(previousState) — dropped before alerting, not treated as user Stop)\(deltaSuffix)"
        )
        shouldSyncSilence = false
      }

      if shouldSyncSilence,
         syncAlarmUpdatesToSilence,
         let anchorService,
         anchorService.status == .dragging,
         !anchorService.isMuted {
        appendLog(
          category: "SYNC",
          message: "alarmUpdates removal synced -> calling anchorService.silenceAlarm()"
        )
        anchorService.silenceAlarm()
      }
    }

    previousAlarmStates = nextStates
  }

  private struct AudioObserverBox: @unchecked Sendable {
    let tokens: [any NSObjectProtocol]
  }

  private func startAudioSessionObservers() {
    let stream = AsyncStream<String> { continuation in
      let center = NotificationCenter.default

      let interruptionToken = center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil,
        queue: nil
      ) { notification in
        let userInfo = notification.userInfo
        let typeRaw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let optionsRaw = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
        let reasonRaw = userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
        let session = AVAudioSession.sharedInstance()
        let otherAudio = session.isOtherAudioPlaying
        let silenceHint = session.secondaryAudioShouldBeSilencedHint

        let typeLabel: String
        if let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) {
          typeLabel = (type == .began) ? "began" : "ended"
        } else {
          typeLabel = "unknown(\(typeRaw.map(String.init) ?? "nil"))"
        }
        let shouldResume = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) }
        let reasonLabel = reasonRaw.map(Self.interruptionReasonLabel) ?? "nil"
        continuation.yield(
          "AVAudioSession interruption: type=\(typeLabel), shouldResume=\(shouldResume.map(String.init) ?? "nil"), reason=\(reasonLabel), otherAudio=\(otherAudio), silenceHint=\(silenceHint)"
        )
      }

      let routeToken = center.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: nil
      ) { notification in
        let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
          .map { "\($0.portType.rawValue):\($0.portName)" }
          .joined(separator: ",")
        continuation.yield(
          "AVAudioSession routeChange: reasonRaw=\(reasonRaw.map(String.init) ?? "nil"), outputs=[\(outputs)]"
        )
      }

      let box = AudioObserverBox(tokens: [interruptionToken, routeToken])
      continuation.onTermination = { _ in
        for token in box.tokens {
          NotificationCenter.default.removeObserver(token)
        }
      }
    }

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
    anchorStatusLabel = String(describing: state.status)
    isAnchorMuted = state.isMuted
    anchorTriggerReasonLabel = state.triggerReason.map { String(describing: $0) } ?? "None"
  }

  /// Retains the `DefaultBackgroundMonitoringService` instance for the full lifetime of its token
  /// so `allowsBackgroundLocationUpdates` stays active and `removeDistanceFilter(for:)` runs on release.
  func acquireBackgroundMonitoring(using positioningService: any PositioningService) {
    releaseBackgroundMonitoringToken()
    let service = DefaultBackgroundMonitoringService(positioningService: positioningService)
    backgroundMonitoringService = service
    backgroundMonitoringToken = service.startMonitoring(
      ownerIdentifier: Self.gpsOwnerIdentifier,
      distanceFilter: .unfiltered
    )
  }

  func releaseBackgroundMonitoringToken() {
    // Explicitly invalidate and nil the token BEFORE releasing the service (never rely on ARC property order).
    backgroundMonitoringToken?.invalidate()
    backgroundMonitoringToken = nil
    backgroundMonitoringService = nil
  }

  private func appendLog(category: String, message: String, timestamp: Date = Date()) {
    logs.append(LogEntry(timestamp: timestamp, category: category, message: message))
    if logs.count > Self.maxLogEntries {
      logs.removeFirst(logs.count - Self.maxLogEntries)
    }
    Logger.anchor.info("🧪 [AlarmKitPoC/\(category, privacy: .public)] \(message, privacy: .public)")
  }

  // MARK: - Formatting Helpers

  @available(iOS 26.0, *)
  private static func authorizationLabel(_ state: AlarmManager.AuthorizationState) -> String {
    switch state {
    case .notDetermined: return "notDetermined"
    case .denied: return "denied"
    case .authorized: return "authorized"
    @unknown default: return "unknown"
    }
  }

  @available(iOS 26.0, *)
  private static func alarmStateLabel(_ state: Alarm.State) -> String {
    switch state {
    case .scheduled: return "scheduled"
    case .countdown: return "countdown"
    case .paused: return "paused"
    case .alerting: return "alerting"
    @unknown default: return "unknown"
    }
  }

  @available(iOS 26.0, *)
  private static func summarize(_ alarm: Alarm) -> ActiveAlarmSummary {
    let scheduleDescription: String
    if let schedule = alarm.schedule {
      switch schedule {
      case .fixed(let date):
        scheduleDescription = "fixed(\(date.formatted(date: .omitted, time: .standard)))"
      case .relative(let relative):
        scheduleDescription = "relative(\(relative.time.hour):\(String(format: "%02d", relative.time.minute)))"
      @unknown default:
        scheduleDescription = "other"
      }
    } else if let countdown = alarm.countdownDuration {
      let pre = countdown.preAlert.map { "\(Int($0))s" } ?? "nil"
      let post = countdown.postAlert.map { "\(Int($0))s" } ?? "nil"
      scheduleDescription = "timer(pre:\(pre), post:\(post))"
    } else {
      scheduleDescription = "schedule:nil"
    }
    return ActiveAlarmSummary(
      id: alarm.id,
      stateLabel: alarmStateLabel(alarm.state),
      scheduleLabel: scheduleDescription
    )
  }

  private nonisolated static func interruptionReasonLabel(_ rawValue: UInt) -> String {
    guard let reason = AVAudioSession.InterruptionReason(rawValue: rawValue) else {
      return "unknown(\(rawValue))"
    }
    switch reason {
    case .default: return "default"
    case .appWasSuspended: return "appWasSuspended"
    case .builtInMicMuted: return "builtInMicMuted"
    case .routeDisconnected: return "routeDisconnected"
    @unknown default: return "unknown(\(rawValue))"
    }
  }

  private static func shortID(_ id: UUID) -> String {
    String(id.uuidString.prefix(8))
  }

  private static func makeLogTimestampFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }
}
#endif

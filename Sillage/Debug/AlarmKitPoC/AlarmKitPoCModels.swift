//
//  AlarmKitPoCModels.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import ActivityKit
import Foundation

// MARK: - Scenario Configuration Types

/// AlarmKit scheduling strategies exercised by the Section 2.1 hardware PoC.
nonisolated enum AlarmKitPoCScheduleStrategy: String, CaseIterable, Identifiable, Sendable {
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

  /// Expected wall-clock fire date used by `AlarmKitPoCAlarmTracker` to distinguish
  /// pre-alert drops from probable user Stop actions while the app was suspended.
  func expectedFireDate(from scheduledAt: Date) -> Date {
    switch self {
    case .fixedNow, .unscheduledNil:
      return scheduledAt
    case .fixedPlusOneSecond, .shortTimerOneSecond:
      return scheduledAt.addingTimeInterval(1.0)
    }
  }
}

/// Execution trigger context for the AlarmKit hardware PoC.
nonisolated enum AlarmKitPoCLaunchContext: String, CaseIterable, Identifiable, Sendable {
  static let maxDelayedBackgroundTaskSeconds = 20
  static let maxBackgroundGPSSeconds = 60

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

  var maxDelaySeconds: Int {
    switch self {
    case .delayedBackgroundTask:
      return Self.maxDelayedBackgroundTaskSeconds
    case .immediateForeground, .nextBackgroundGPSFix:
      return Self.maxBackgroundGPSSeconds
    }
  }

  func clampedDelaySeconds(_ requested: Int) -> Int {
    min(max(1, requested), maxDelaySeconds)
  }
}

/// Audio co-execution matrix between AlarmKit and `AlarmAudioService`.
nonisolated enum AlarmKitPoCAudioCoExecutionMode: String, CaseIterable, Identifiable, Sendable {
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

/// Native AlarmKit Stop button synchronization strategies.
nonisolated enum AlarmKitPoCStopSyncMode: String, CaseIterable, Identifiable, Sendable {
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

/// Sound resource candidates tested for AlarmKit resolution (Section 2.1 Item 4).
nonisolated enum AlarmKitPoCSoundOption: String, CaseIterable, Identifiable, Sendable {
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

/// Immutable snapshot of the scenario selected when the skipper taps "Run PoC Scenario".
nonisolated struct AlarmKitPoCScenarioConfiguration: Equatable, Sendable {
  let strategy: AlarmKitPoCScheduleStrategy
  let launchContext: AlarmKitPoCLaunchContext
  let delaySeconds: Int
  let audioCoExecutionMode: AlarmKitPoCAudioCoExecutionMode
  let stopSyncMode: AlarmKitPoCStopSyncMode
  let soundOption: AlarmKitPoCSoundOption
}

// MARK: - Diagnostic Snapshot Models

/// Domain-local mirror of `AlarmKit.Alarm.State` eliminating raw-string comparisons
/// across `AlarmKitPoCAlarmTracker`, `AlarmKitPoCViewModel`, and `AlarmKitPoCView`.
nonisolated enum AlarmKitPoCAlarmState: String, Equatable, Sendable {
  case scheduled
  case countdown
  case paused
  case alerting
  case unknown
}

nonisolated struct AlarmKitPoCActiveAlarmSummary: Identifiable, Equatable, Sendable {
  let id: UUID
  let state: AlarmKitPoCAlarmState
  let scheduleLabel: String

  var stateLabel: String { state.rawValue }
}

nonisolated struct AlarmKitPoCSoundAuditEntry: Identifiable, Equatable, Sendable {
  let id: String
  let label: String
  let exists: Bool
  let resolvedPath: String
  let fileSizeBytes: Int64?
}

nonisolated struct AlarmKitPoCLogEntry: Identifiable, Equatable, Sendable {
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

// MARK: - Diagnostic Report Formatting

/// Pure formatter for clipboard diagnostic reports and short AlarmKit identifiers.
nonisolated enum AlarmKitPoCDiagnosticReportFormatter {
  struct Snapshot: Sendable {
    let generatedAt: Date
    let osVersion: String
    let authorizationStateLabel: String
    let anchorStatusLabel: String
    let isAnchorMuted: Bool
    let anchorTriggerReasonLabel: String
    let soundAuditEntries: [AlarmKitPoCSoundAuditEntry]
    let logs: [AlarmKitPoCLogEntry]
  }

  static func formatReport(_ snapshot: Snapshot) -> String {
    var lines: [String] = [
      "=== Sillage AlarmKit PoC Report (Section 2.1) ===",
      "Date: \(ISO8601DateFormatter().string(from: snapshot.generatedAt))",
      "OS: \(snapshot.osVersion)",
      "Authorization: \(snapshot.authorizationStateLabel)",
      "Anchor: status=\(snapshot.anchorStatusLabel), isMuted=\(snapshot.isAnchorMuted), reason=\(snapshot.anchorTriggerReasonLabel)",
      "",
      "--- Sound Bundle Audit ---"
    ]
    for entry in snapshot.soundAuditEntries {
      let sizeSuffix = entry.fileSizeBytes.map { " (\($0) bytes)" } ?? ""
      lines.append("\(entry.label): \(entry.exists ? "FOUND" : "MISSING") -> \(entry.resolvedPath)\(sizeSuffix)")
    }
    lines.append("")
    lines.append("--- Event Timeline ---")
    let formatter = makeLogTimestampFormatter()
    for entry in snapshot.logs {
      lines.append("[\(formatter.string(from: entry.timestamp))] [\(entry.category)] \(entry.message)")
    }
    return lines.joined(separator: "\n")
  }

  static func shortID(_ id: UUID) -> String {
    String(id.uuidString.prefix(8))
  }

  static func makeLogTimestampFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }
}
#endif

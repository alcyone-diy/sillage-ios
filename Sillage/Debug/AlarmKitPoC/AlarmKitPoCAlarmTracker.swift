//
//  AlarmKitPoCAlarmTracker.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation

/// Pure state machine tracking `AlarmKit` lifecycle transitions and classifying alarm removals
/// for Section 2.1 Item 3 (`alarmUpdates` -> `anchorService.silenceAlarm()` synchronization).
///
/// Mirrors the production removal-classification guard (`AnchorAlertOrchestrator`) so pre-alert
/// `alarmd` drops and manual cancellations never trigger a false silence (`SAFETY_INVARIANTS.md` §1).
nonisolated struct AlarmKitPoCAlarmTracker: Sendable {
  struct UpdateOutcome: Equatable, Sendable {
    let logMessages: [String]
    let shouldSyncSilence: Bool
  }

  /// Minimum elapsed time after expected fire date before treating a `scheduled`/`countdown` removal
  /// (when suspended across `.alerting`) as a probable user Stop rather than an immediate `alarmd` drop.
  let suspendedStopMinimumPostFireInterval: TimeInterval

  private var scheduledAtByAlarmID: [UUID: Date] = [:]
  private var expectedFireDateByAlarmID: [UUID: Date] = [:]
  private var manuallyCancelledAlarmIDs: Set<UUID> = []
  private var previousAlarmStates: [UUID: AlarmKitPoCAlarmState] = [:]

  init(
    suspendedStopMinimumPostFireInterval: TimeInterval = AnchorAlertOrchestrator.suspendedStopMinimumPostFireInterval
  ) {
    self.suspendedStopMinimumPostFireInterval = suspendedStopMinimumPostFireInterval
  }

  mutating func recordScheduled(id: UUID, scheduledAt: Date, expectedFireDate: Date) {
    scheduledAtByAlarmID[id] = scheduledAt
    expectedFireDateByAlarmID[id] = expectedFireDate
  }

  mutating func clearScheduled(id: UUID) {
    scheduledAtByAlarmID.removeValue(forKey: id)
    expectedFireDateByAlarmID.removeValue(forKey: id)
  }

  /// Marks an alarm as manually cancelled *before* invoking `AlarmManager.stop/cancel(id:)` so
  /// a concurrent `alarmUpdates` removal is never misclassified as a user Lock Screen Stop.
  mutating func markManuallyCancelled(id: UUID) {
    manuallyCancelledAlarmIDs.insert(id)
  }

  mutating func unmarkManuallyCancelled(id: UUID) {
    manuallyCancelledAlarmIDs.remove(id)
  }

  mutating func clearScheduledTimestampsAfterManualCancel(id: UUID) {
    scheduledAtByAlarmID.removeValue(forKey: id)
    expectedFireDateByAlarmID.removeValue(forKey: id)
  }

  mutating func processUpdate(
    _ alarms: [AlarmKitPoCActiveAlarmSummary],
    now: Date
  ) -> UpdateOutcome {
    var logMessages: [String] = []
    var shouldSyncSilence = false
    var nextStates: [UUID: AlarmKitPoCAlarmState] = [:]

    for alarm in alarms {
      nextStates[alarm.id] = alarm.state
      let previous = previousAlarmStates[alarm.id]
      if previous != alarm.state {
        let deltaSuffix = scheduleDeltaSuffix(for: alarm.id, now: now, removeTimestamp: false)
        let previousLabel = previous?.rawValue ?? "new"
        logMessages.append(
          "Alarm \(AlarmKitPoCDiagnosticReportFormatter.shortID(alarm.id)): \(previousLabel) -> \(alarm.state.rawValue)\(deltaSuffix)"
        )
      }
    }

    // Sort removed IDs for deterministic log ordering across runs and tests.
    let removedEntries = previousAlarmStates
      .filter { nextStates[$0.key] == nil }
      .sorted { $0.key.uuidString < $1.key.uuidString }

    for (removedID, previousState) in removedEntries {
      let deltaSuffix = scheduleDeltaSuffix(for: removedID, now: now, removeTimestamp: true)
      let expectedFireDate = expectedFireDateByAlarmID.removeValue(forKey: removedID)
      let wasManuallyCancelled = manuallyCancelledAlarmIDs.remove(removedID) != nil
      let shortID = AlarmKitPoCDiagnosticReportFormatter.shortID(removedID)

      if wasManuallyCancelled {
        logMessages.append(
          "Alarm \(shortID) removed (was \(previousState.rawValue), manually cancelled)\(deltaSuffix)"
        )
        continue
      }

      if previousState == .alerting {
        logMessages.append(
          "Alarm \(shortID) removed (was alerting)\(deltaSuffix)"
        )
        shouldSyncSilence = true
      } else if (previousState == .scheduled || previousState == .countdown),
                let expectedFireDate,
                now.timeIntervalSince(expectedFireDate) >= suspendedStopMinimumPostFireInterval {
        let postFireMs = Int((now.timeIntervalSince(expectedFireDate) * 1000).rounded())
        logMessages.append(
          "Alarm \(shortID) removed (was \(previousState.rawValue) — probable stop while suspended, +\(postFireMs) ms past fireDate)\(deltaSuffix)"
        )
        shouldSyncSilence = true
      } else {
        logMessages.append(
          "Alarm \(shortID) removed (was \(previousState.rawValue) — dropped before alerting, not treated as user Stop)\(deltaSuffix)"
        )
      }
    }

    previousAlarmStates = nextStates
    if nextStates.isEmpty && scheduledAtByAlarmID.isEmpty {
      manuallyCancelledAlarmIDs.removeAll()
    }
    return UpdateOutcome(
      logMessages: logMessages,
      shouldSyncSilence: shouldSyncSilence
    )
  }

  private mutating func scheduleDeltaSuffix(for id: UUID, now: Date, removeTimestamp: Bool) -> String {
    let scheduledAt = removeTimestamp
      ? scheduledAtByAlarmID.removeValue(forKey: id)
      : scheduledAtByAlarmID[id]
    guard let scheduledAt else { return "" }
    let elapsedMs = Int((now.timeIntervalSince(scheduledAt) * 1000).rounded())
    return " (+\(elapsedMs) ms since schedule)"
  }
}
#endif

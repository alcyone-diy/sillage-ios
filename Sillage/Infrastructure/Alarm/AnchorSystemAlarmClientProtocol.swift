//
//  AnchorSystemAlarmClientProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Domain-local mirror of `AlarmKit.Alarm.State` so `AnchorAlertOrchestrator`
/// can be unit-tested exhaustively without constructing live `AlarmKit.Alarm` values.
nonisolated enum AnchorSystemAlarmState: Sendable, Equatable {
  case scheduled
  case countdown
  case paused
  case alerting
}

/// Snapshot of an active system alarm managed by `AlarmKit`.
nonisolated struct AnchorSystemAlarmDescriptor: Sendable, Equatable {
  let id: UUID
  let state: AnchorSystemAlarmState
}

/// Parameters for scheduling a non-repeating, non-snoozable system anchor alarm.
nonisolated struct AnchorSystemAlarmRequest: Sendable, Equatable {
  let id: UUID
  let fireDate: Date
  let reason: AnchorTriggerReason?
  let soundName: String
}

/// Operational errors thrown by `AnchorSystemAlarmClientProtocol` adapters.
nonisolated enum AnchorSystemAlarmError: Error, Sendable, Equatable {
  case unsupported
}

/// Testable seam isolating `AlarmKit` calls from `AnchorAlertOrchestrator`.
/// Lives in `Infrastructure/Alarm/` so `Core/` and `AnchorService` never import `AlarmKit`.
@MainActor
protocol AnchorSystemAlarmClientProtocol: Sendable {
  /// `true` strictly on iOS 26+ when `AlarmManager.shared.authorizationState == .authorized`.
  var isSupportedAndAuthorized: Bool { get }

  /// Schedules a one-shot, non-repeating, non-snoozable system alarm.
  func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws

  /// Stops (if alerting) or cancels a specific alarm by ID.
  func stopOrCancelAlarm(id: UUID)

  /// Stops or cancels all active Sillage system alarms, including alarms persisted across relaunches.
  /// Returns the IDs that were stopped/cancelled so `alarmUpdates` ignores our own cancellations.
  @discardableResult
  func stopOrCancelAllAlarms() -> [UUID]

  /// Stream of active system alarms (mirrors `AlarmManager.shared.alarmUpdates`), or an empty stream when unsupported.
  func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]>
}

/// Inert system-alarm client for hermetic unit tests and screenshot runs.
@MainActor
final class NoOpAnchorSystemAlarmClient: AnchorSystemAlarmClientProtocol {
  let isSupportedAndAuthorized: Bool = false

  func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws {
    throw AnchorSystemAlarmError.unsupported
  }

  func stopOrCancelAlarm(id: UUID) {}

  @discardableResult
  func stopOrCancelAllAlarms() -> [UUID] {
    []
  }

  func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
    AsyncStream { $0.finish() }
  }
}

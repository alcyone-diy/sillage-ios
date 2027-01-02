//
//  AlarmKitPoCAlarmClient.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import ActivityKit
import AlarmKit
import AppIntents
import Foundation
import SillageLiveActivityShared
import SwiftUI

/// Operational errors raised by `AlarmKitPoCAlarmClientProtocol` when AlarmKit is unavailable.
nonisolated enum AlarmKitPoCAlarmClientError: Error, LocalizedError, Equatable, Sendable {
  case unsupported

  var errorDescription: String? {
    switch self {
    case .unsupported:
      return "AlarmKit requires iOS 26.0 or later."
    }
  }
}

/// Parameters for scheduling a single PoC `AlarmKit` alarm.
nonisolated struct AlarmKitPoCScheduleRequest: Equatable, Sendable {
  let alarmID: UUID
  let scheduledAt: Date
  let strategy: AlarmKitPoCScheduleStrategy
  let stopMode: AlarmKitPoCStopSyncMode
  let sound: AlarmKitPoCSoundOption
  let triggerOrigin: String
}

/// Snapshot returned after `AlarmManager.shared.schedule(id:configuration:)` succeeds.
nonisolated struct AlarmKitPoCScheduleResult: Equatable, Sendable {
  let alarmID: UUID
  let state: AlarmKitPoCAlarmState
  let elapsedMs: Int
}

/// Protocol isolating `AlarmManager.shared` and `AlarmKit`/`ActivityKit`/`AppIntents`
/// types from `AlarmKitPoCViewModel` (`AGENTS.md` §8).
@MainActor
protocol AlarmKitPoCAlarmClientProtocol: Sendable {
  var isAvailable: Bool { get }
  var currentAuthorizationStateLabel: String { get }

  func requestAuthorization() async throws -> String
  func authorizationUpdates() -> AsyncStream<String>
  func currentAlarms() throws -> [AlarmKitPoCActiveAlarmSummary]
  func alarmUpdates() -> AsyncStream<[AlarmKitPoCActiveAlarmSummary]>
  func schedule(_ request: AlarmKitPoCScheduleRequest) async throws -> AlarmKitPoCScheduleResult
  func stopOrCancel(id: UUID, isAlerting: Bool) throws
}

/// Live `AlarmKit` adapter wrapping `AlarmManager.shared` for the Section 2.1 hardware PoC.
@MainActor
final class AlarmKitPoCAlarmClient: AlarmKitPoCAlarmClientProtocol {
  var isAvailable: Bool {
    if #available(iOS 26.0, *) { return true }
    return false
  }

  var currentAuthorizationStateLabel: String {
    guard #available(iOS 26.0, *) else { return "Unsupported (iOS < 26)" }
    return Self.authorizationLabel(AlarmManager.shared.authorizationState)
  }

  func requestAuthorization() async throws -> String {
    guard #available(iOS 26.0, *) else {
      throw AlarmKitPoCAlarmClientError.unsupported
    }
    let state = try await AlarmManager.shared.requestAuthorization()
    return Self.authorizationLabel(state)
  }

  func authorizationUpdates() -> AsyncStream<String> {
    guard #available(iOS 26.0, *) else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let forwardingTask = Task {
        for await state in AlarmManager.shared.authorizationUpdates {
          guard !Task.isCancelled else { break }
          continuation.yield(Self.authorizationLabel(state))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in
        forwardingTask.cancel()
      }
    }
  }

  func currentAlarms() throws -> [AlarmKitPoCActiveAlarmSummary] {
    guard #available(iOS 26.0, *) else { return [] }
    return try AlarmManager.shared.alarms.map(Self.summarize)
  }

  func alarmUpdates() -> AsyncStream<[AlarmKitPoCActiveAlarmSummary]> {
    guard #available(iOS 26.0, *) else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let forwardingTask = Task {
        for await alarms in AlarmManager.shared.alarmUpdates {
          guard !Task.isCancelled else { break }
          continuation.yield(alarms.map(Self.summarize))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in
        forwardingTask.cancel()
      }
    }
  }

  func schedule(_ request: AlarmKitPoCScheduleRequest) async throws -> AlarmKitPoCScheduleResult {
    guard #available(iOS 26.0, *) else {
      throw AlarmKitPoCAlarmClientError.unsupported
    }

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

    let countdownPresentation: AlarmPresentation.Countdown? = (request.strategy == .shortTimerOneSecond)
      ? AlarmPresentation.Countdown(title: "Anchor Alarm")
      : nil
    let presentation = AlarmPresentation(alert: alertPresentation, countdown: countdownPresentation)
    let metadata = AnchorAlarmPoCMetadata(
      scenario: "\(request.strategy.rawValue)/\(request.triggerOrigin)",
      soundLabel: request.sound.rawValue,
      scheduledAt: request.scheduledAt
    )
    let attributes = AlarmAttributes(
      presentation: presentation,
      metadata: metadata,
      tintColor: .red
    )

    let stopIntent: (any LiveActivityIntent)?
    switch request.stopMode {
    case .pocStopIntent:
      stopIntent = StopAnchorAlarmPoCIntent(alarmID: request.alarmID.uuidString)
    case .productionSilenceIntent:
      stopIntent = SilenceAnchorAlarmIntent()
    case .noneAlarmUpdatesOnly:
      stopIntent = nil
    }

    let expectedFireDate = request.strategy.expectedFireDate(from: request.scheduledAt)
    let configuration: AlarmManager.AlarmConfiguration<AnchorAlarmPoCMetadata>
    switch request.strategy {
    case .fixedNow:
      configuration = .alarm(
        schedule: .fixed(request.scheduledAt),
        attributes: attributes,
        stopIntent: stopIntent,
        sound: request.sound.alertSound
      )
    case .fixedPlusOneSecond:
      configuration = .alarm(
        schedule: .fixed(expectedFireDate),
        attributes: attributes,
        stopIntent: stopIntent,
        sound: request.sound.alertSound
      )
    case .shortTimerOneSecond:
      configuration = .timer(
        duration: 1.0,
        attributes: attributes,
        stopIntent: stopIntent,
        sound: request.sound.alertSound
      )
    case .unscheduledNil:
      configuration = .alarm(
        schedule: nil,
        attributes: attributes,
        stopIntent: stopIntent,
        sound: request.sound.alertSound
      )
    }

    let scheduledAlarm = try await AlarmManager.shared.schedule(
      id: request.alarmID,
      configuration: configuration
    )
    let elapsedMs = Int((Date().timeIntervalSince(request.scheduledAt) * 1000).rounded())
    return AlarmKitPoCScheduleResult(
      alarmID: scheduledAlarm.id,
      state: Self.mapState(scheduledAlarm.state),
      elapsedMs: elapsedMs
    )
  }

  func stopOrCancel(id: UUID, isAlerting: Bool) throws {
    guard #available(iOS 26.0, *) else {
      throw AlarmKitPoCAlarmClientError.unsupported
    }
    if isAlerting {
      try AlarmManager.shared.stop(id: id)
    } else {
      try AlarmManager.shared.cancel(id: id)
    }
  }

  // MARK: - AlarmKit Mapping Helpers

  @available(iOS 26.0, *)
  private nonisolated static func authorizationLabel(_ state: AlarmManager.AuthorizationState) -> String {
    switch state {
    case .notDetermined: return "notDetermined"
    case .denied: return "denied"
    case .authorized: return "authorized"
    @unknown default: return "unknown"
    }
  }

  @available(iOS 26.0, *)
  private nonisolated static func mapState(_ state: Alarm.State) -> AlarmKitPoCAlarmState {
    switch state {
    case .scheduled: return .scheduled
    case .countdown: return .countdown
    case .paused: return .paused
    case .alerting: return .alerting
    @unknown default: return .unknown
    }
  }

  @available(iOS 26.0, *)
  private nonisolated static func summarize(_ alarm: Alarm) -> AlarmKitPoCActiveAlarmSummary {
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
    return AlarmKitPoCActiveAlarmSummary(
      id: alarm.id,
      state: mapState(alarm.state),
      scheduleLabel: scheduleDescription
    )
  }
}
#endif

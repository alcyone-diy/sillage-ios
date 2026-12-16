//
//  AlarmKitAnchorSystemAlarmClient.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import ActivityKit
import AlarmKit
import Foundation
import OSLog
import SillageLiveActivityShared
import SwiftUI

/// Metadata attached to production `AlarmKit` anchor alarms (iOS 26+).
@available(iOS 26.0, *)
nonisolated struct AnchorSystemAlarmMetadata: AlarmMetadata {
  let reasonCode: String
  let triggeredAt: Date
}

/// Production `AlarmKit` adapter backing `AnchorAlertOrchestrator` on iOS 26+.
///
/// Marine safety invariants:
/// - Snooze is explicitly disabled (`secondaryButton` omitted) so a half-asleep skipper
///   cannot snooze an active anchor drag.
/// - Repeat is explicitly disabled (one-shot `.fixed(fireDate)` schedule).
/// - The native Stop button invokes `SilenceAnchorAlarmIntent` so silencing works from the
///   Lock Screen even on a cold relaunch.
@MainActor
final class AlarmKitAnchorSystemAlarmClient: AnchorSystemAlarmClientProtocol {
  var isSupportedAndAuthorized: Bool {
    guard #available(iOS 26.0, *) else { return false }
    return AlarmManager.shared.authorizationState == .authorized
  }

  func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws {
    guard #available(iOS 26.0, *) else {
      throw AnchorSystemAlarmError.unsupported
    }

    let alertTitle = Self.localizedAlertTitle(for: request.reason)

    // Keep Snooze & Repeat explicitly disabled (marine safety: secondaryButton intentionally omitted).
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

    let presentation = AlarmPresentation(alert: alertPresentation)
    let metadata = AnchorSystemAlarmMetadata(
      reasonCode: Self.reasonCode(for: request.reason),
      triggeredAt: request.fireDate
    )
    let attributes = AlarmAttributes(
      presentation: presentation,
      metadata: metadata,
      tintColor: .red
    )

    let configuration: AlarmManager.AlarmConfiguration<AnchorSystemAlarmMetadata> = .alarm(
      schedule: .fixed(request.fireDate),
      attributes: attributes,
      stopIntent: SilenceAnchorAlarmIntent(),
      sound: .named(request.soundName)
    )

    _ = try await AlarmManager.shared.schedule(id: request.id, configuration: configuration)
  }

  func stopOrCancelAlarm(id: UUID) {
    guard #available(iOS 26.0, *) else { return }
    do {
      let alarms = try AlarmManager.shared.alarms
      if let matching = alarms.first(where: { $0.id == id }) {
        try stopOrCancel(alarm: matching)
      } else {
        // Defensively cancel in case `schedule` just completed before appearing in `alarms`.
        try? AlarmManager.shared.cancel(id: id)
      }
    } catch {
      Logger.anchor.error("⚓️ Failed to stop/cancel AlarmKit alarm \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  @discardableResult
  func stopOrCancelAllAlarms() -> [UUID] {
    guard #available(iOS 26.0, *) else { return [] }
    do {
      let alarms = try AlarmManager.shared.alarms
      guard !alarms.isEmpty else { return [] }
      var cancelledIDs: [UUID] = []
      for alarm in alarms {
        do {
          try stopOrCancel(alarm: alarm)
          cancelledIDs.append(alarm.id)
        } catch {
          Logger.anchor.error("⚓️ Failed to stop/cancel AlarmKit alarm \(alarm.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
      return cancelledIDs
    } catch {
      Logger.anchor.error("⚓️ Failed to read AlarmManager.shared.alarms during cancellation: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
    guard #available(iOS 26.0, *) else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let forwardingTask = Task {
        for await alarms in AlarmManager.shared.alarmUpdates {
          guard !Task.isCancelled else { break }
          continuation.yield(alarms.map(Self.mapDescriptor))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in
        forwardingTask.cancel()
      }
    }
  }

  @available(iOS 26.0, *)
  private func stopOrCancel(alarm: Alarm) throws {
    if alarm.state == .alerting {
      try AlarmManager.shared.stop(id: alarm.id)
    } else {
      try AlarmManager.shared.cancel(id: alarm.id)
    }
  }

  @available(iOS 26.0, *)
  private nonisolated static func mapDescriptor(_ alarm: Alarm) -> AnchorSystemAlarmDescriptor {
    let mappedState: AnchorSystemAlarmState
    switch alarm.state {
    case .scheduled:
      mappedState = .scheduled
    case .countdown:
      mappedState = .countdown
    case .paused:
      mappedState = .paused
    case .alerting:
      mappedState = .alerting
    @unknown default:
      mappedState = .scheduled
    }
    return AnchorSystemAlarmDescriptor(id: alarm.id, state: mappedState)
  }

  private nonisolated static func localizedAlertTitle(for reason: AnchorTriggerReason?) -> LocalizedStringResource {
    switch reason {
    case .distanceExceeded:
      return "⚓️ DRAGGING ANCHOR!"
    case .poorAccuracy:
      return "⚠️ Anchor Alarm: GPS Degraded"
    case .gpsSignalLost:
      return "⚠️ Anchor Alarm: GPS Lost"
    case .debugSimulation:
      return "⚓️ DRAGGING ANCHOR! (Debug)"
    case nil:
      return "DRAGGING ANCHOR"
    }
  }

  private nonisolated static func reasonCode(for reason: AnchorTriggerReason?) -> String {
    switch reason {
    case .distanceExceeded:
      return "distanceExceeded"
    case .poorAccuracy:
      return "poorAccuracy"
    case .gpsSignalLost:
      return "gpsSignalLost"
    case .debugSimulation:
      return "debugSimulation"
    case nil:
      return "unknown"
    }
  }
}

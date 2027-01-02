//
//  AlarmKitPoCIntents.swift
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
import Foundation
import OSLog
import SillageLiveActivityShared
import Synchronization
import UIKit

/// Metadata attached to AlarmKit hardware PoC alarms (Section 2.1).
@available(iOS 26.0, *)
nonisolated struct AnchorAlarmPoCMetadata: AlarmMetadata {
  let scenario: String
  let soundLabel: String
  let scheduledAt: Date
}

/// Snapshot recorded when `StopAnchorAlarmPoCIntent.perform()` executes.
nonisolated struct AlarmKitPoCStopIntentEvent: Sendable, Equatable, Identifiable {
  let id: UUID
  let timestamp: Date
  let alarmID: String?
  let applicationState: String

  init(
    id: UUID = UUID(),
    timestamp: Date = Date(),
    alarmID: String?,
    applicationState: String
  ) {
    self.id = id
    self.timestamp = timestamp
    self.alarmID = alarmID
    self.applicationState = applicationState
  }
}

/// Synchronous bridge allowing `StopAnchorAlarmPoCIntent` (instantiated directly by iOS without DI)
/// to record stop-button invocations for the PoC diagnostic log even if the debug screen is closed.
nonisolated enum AlarmKitPoCStopBridge {
  private struct State: Sendable {
    var observer: (@MainActor @Sendable (AlarmKitPoCStopIntentEvent) -> Void)?
    var bufferedEvents: [AlarmKitPoCStopIntentEvent] = []
  }

  private static let maxBufferedEvents = 20
  private static let stateLock = Mutex<State>(State())

  static func setObserver(_ observer: (@MainActor @Sendable (AlarmKitPoCStopIntentEvent) -> Void)?) {
    stateLock.withLock { $0.observer = observer }
  }

  static func drainBufferedEvents() -> [AlarmKitPoCStopIntentEvent] {
    stateLock.withLock { state in
      let events = state.bufferedEvents
      state.bufferedEvents.removeAll()
      return events
    }
  }

  static func reset() {
    stateLock.withLock { state in
      state.observer = nil
      state.bufferedEvents.removeAll()
    }
  }

  static func notifyStopIntentInvoked(_ event: AlarmKitPoCStopIntentEvent) async {
    let observer: (@MainActor @Sendable (AlarmKitPoCStopIntentEvent) -> Void)? = stateLock.withLock { state in
      if let activeObserver = state.observer {
        return activeObserver
      }
      state.bufferedEvents.append(event)
      if state.bufferedEvents.count > maxBufferedEvents {
        state.bufferedEvents.removeFirst(state.bufferedEvents.count - maxBufferedEvents)
      }
      return nil
    }
    if let observer {
      await observer(event)
    }
  }
}

/// Helper formatting UIKit lifecycle state for AlarmKit PoC diagnostics.
enum AlarmKitPoCDiagnostics {
  @MainActor
  static func currentApplicationStateLabel() -> String {
    applicationStateLabel(UIApplication.shared.applicationState)
  }

  @MainActor
  static func applicationStateLabel(_ state: UIApplication.State) -> String {
    switch state {
    case .active:
      return "active"
    case .inactive:
      return "inactive"
    case .background:
      return "background"
    @unknown default:
      return "unknown(\(state.rawValue))"
    }
  }
}

/// Instrumented `#if DEBUG` `LiveActivityIntent` wired to AlarmKit's native Stop button for Section 2.1 PoC.
/// Logs exact execution timing and application state, then delegates to the production
/// `AnchorLiveActivityCommandBridge` so `anchorService.silenceAlarm()` is exercised end-to-end.
struct StopAnchorAlarmPoCIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Stop Anchor Alarm (PoC)"
  static let description = IntentDescription(
    "Debug PoC intent verifying AlarmKit native Stop synchronization with AnchorService."
  )
  static let openAppWhenRun: Bool = false
  static let isDiscoverable: Bool = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @Parameter(title: "Alarm ID")
  var alarmID: String?

  init() {
    self.alarmID = nil
  }

  init(alarmID: String) {
    self.alarmID = alarmID
  }

  func perform() async throws -> some IntentResult {
    await perform(handlerProvider: AnchorLiveActivityCommandBridge.currentHandler)
    return .result()
  }

  /// Internal seam isolating `perform()` from global `AnchorLiveActivityCommandBridge` state in unit tests.
  func perform(
    handlerProvider: @escaping @Sendable () -> (any AnchorLiveActivityCommandHandling)?
  ) async {
    let appState = await MainActor.run {
      AlarmKitPoCDiagnostics.applicationStateLabel(UIApplication.shared.applicationState)
    }
    let event = AlarmKitPoCStopIntentEvent(
      timestamp: Date(),
      alarmID: alarmID,
      applicationState: appState
    )
    Logger.anchor.info(
      "🧪 AlarmKit PoC stopIntent fired (alarmID: \(self.alarmID ?? "nil", privacy: .public), appState: \(appState, privacy: .public))"
    )
    await AlarmKitPoCStopBridge.notifyStopIntentInvoked(event)
    if let handler = handlerProvider() {
      await handler.silenceAnchorAlarm()
    } else {
      Logger.anchor.error("🧪 AlarmKit PoC stopIntent: no AnchorLiveActivityCommandBridge handler registered.")
    }
  }
}
#endif

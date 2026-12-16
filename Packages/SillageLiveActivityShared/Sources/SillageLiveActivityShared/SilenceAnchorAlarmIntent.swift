//
//  SilenceAnchorAlarmIntent.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AppIntents
import Foundation
import os
import OSLog

/// Command port registered by the host app so interactive Live Activity intents can
/// silence the anchor alarm without importing app-layer types into the shared package.
public protocol AnchorLiveActivityCommandHandling: Sendable {
  func silenceAnchorAlarm() async
}

/// Synchronous bridge connecting `SilenceAnchorAlarmIntent` to the host app's command handler.
///
/// Uses `OSAllocatedUnfairLock` because `LiveActivityIntent` is instantiated directly by iOS
/// without dependency injection, and `AppDelegate.application(_:didFinishLaunchingWithOptions:)`
/// must register the handler synchronously before returning `true` to prevent any cold-launch
/// race condition with `SilenceAnchorAlarmIntent.perform()`.
public enum AnchorLiveActivityCommandBridge {
  private static let handlerLock = OSAllocatedUnfairLock<(any AnchorLiveActivityCommandHandling)?>(
    initialState: nil
  )

  /// Registers the command handler synchronously. Call from `AppDelegate` before launch completes.
  public static func register(_ handler: any AnchorLiveActivityCommandHandling) {
    handlerLock.withLock { $0 = handler }
  }

  /// Removes the currently registered command handler (primarily for unit tests).
  public static func clear() {
    handlerLock.withLock { $0 = nil }
  }

  /// Returns the currently registered command handler, if any.
  public static func currentHandler() -> (any AnchorLiveActivityCommandHandling)? {
    handlerLock.withLock { $0 }
  }
}

/// Exposes `AppIntents` declared in `SillageLiveActivityShared` to the host app and widget extension.
public struct SillageLiveActivitySharedIntentsPackage: AppIntentsPackage {}

/// Interactive Lock Screen / Dynamic Island intent that silences the active anchor drag siren
/// without foregrounding Sillage or requiring device unlock.
public struct SilenceAnchorAlarmIntent: LiveActivityIntent {
  // Uses the same subsystem as `Logger+Sillage.swift` so field diagnostics stay unified in Console.
  private static let logger = Logger(subsystem: "com.alcyone.sillage", category: "LiveActivity")

  // AppIntents metadata extraction rejects `bundle: .atURL(Bundle.module.bundleURL)` at build time;
  // plain `LocalizedStringResource` literals are extracted automatically by `appintentsmetadataprocessor`.
  public static let title: LocalizedStringResource = "Silence Anchor Alarm"

  public static let description = IntentDescription(
    "Silences the active anchor drag siren without opening Sillage."
  )

  public static let openAppWhenRun: Bool = false
  public static let isDiscoverable: Bool = false
  public static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  public init() {}

  public func perform() async throws -> some IntentResult {
    guard let handler = AnchorLiveActivityCommandBridge.currentHandler() else {
      Self.logger.error("SilenceAnchorAlarmIntent invoked with no registered command handler.")
      return .result()
    }
    await handler.silenceAnchorAlarm()
    return .result()
  }
}

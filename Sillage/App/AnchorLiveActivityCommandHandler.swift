//
//  AnchorLiveActivityCommandHandler.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AppIntents
import OSLog
import SillageLiveActivityShared

/// Exposes `SilenceAnchorAlarmIntent` declared in `SillageLiveActivityShared` to the host app's
/// `appintentsmetadataprocessor` so Lock Screen / Dynamic Island actions resolve on cold launch.
struct SillageAppIntentsPackage: AppIntentsPackage {
  static var includedPackages: [any AppIntentsPackage.Type] {
    [SillageLiveActivitySharedIntentsPackage.self]
  }
}

/// Bridges `SilenceAnchorAlarmIntent` from `SillageLiveActivityShared` to `AppEnvironment`.
///
/// Registered synchronously in `AppDelegate.application(_:didFinishLaunchingWithOptions:)` so a
/// Lock Screen tap on cold launch never races ahead of bootstrap; delegates to
/// `AnchorSilenceCommandCoordinator` to mark pending silence, await bootstrap, and sync ActivityKit.
final class AnchorLiveActivityCommandHandler: AnchorLiveActivityCommandHandling {
  private let environmentProvider: @MainActor @Sendable () -> AppEnvironment?

  init(environmentProvider: @escaping @MainActor @Sendable () -> AppEnvironment?) {
    self.environmentProvider = environmentProvider
  }

  func silenceAnchorAlarm() async {
    await performSilenceOnMainActor()
  }

  @MainActor
  private func performSilenceOnMainActor() async {
    guard let environment = environmentProvider() else {
      Logger.anchor.error("⚓️ SilenceAnchorAlarmIntent ignored: AppEnvironment is no longer available.")
      return
    }
    await AnchorSilenceCommandCoordinator.silenceAnchorAlarm(
      in: environment,
      source: "SilenceAnchorAlarmIntent"
    )
  }
}

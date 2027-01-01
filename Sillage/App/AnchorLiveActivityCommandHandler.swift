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
/// Lock Screen tap on cold launch never races ahead of bootstrap; awaits `waitUntilReady()` before
/// silencing `AnchorService` (which also stops a siren restarted by `AnchorService.resumeWatch()`).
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
    await Self.silenceAnchorAlarm(in: environment, source: "SilenceAnchorAlarmIntent")
  }

  /// Shared Lock Screen / background anchor-silence sequence used by both
  /// `SilenceAnchorAlarmIntent` and the `anchorActionSilence` notification action.
  @MainActor
  static func silenceAnchorAlarm(in environment: AppEnvironment, source: String) async {
    // Signal before awaiting bootstrap so `.ready` consumes the silence deterministically
    // without scheduling a phantom resumed AlarmKit alarm or siren blip during cold launch.
    let markedPending: Bool
    switch environment.state {
    case .uninitialized, .bootstrapping:
      environment.markPendingAnchorSilenceCommand()
      markedPending = true
    case .ready, .error:
      markedPending = false
    }

    guard let container = await environment.waitUntilReady() else {
      Logger.anchor.error("⚓️ \(source, privacy: .public) could not silence alarm: AppEnvironment did not reach ready state.")
      return
    }

    if container.anchorService.status.isAlarm {
      if !container.anchorService.isMuted {
        Logger.anchor.info("⚓️ \(source, privacy: .public) silencing anchor alarm.")
        container.anchorService.silenceAlarm()
      }
    } else {
      Logger.anchor.info("⚓️ \(source, privacy: .public) ignored: anchor watch has no active alarm.")
      if !markedPending {
        // Defensively stop any residual siren or system alarm without arming a hidden pre-mute.
        container.anchorService.silenceAlarm()
      }
    }

    // Await the ActivityKit update before returning to iOS so the background process is not
    // suspended while the Lock Screen Live Activity still shows an active Silence button.
    await container.anchorLiveActivityController.synchronizeCurrentState()
  }
}

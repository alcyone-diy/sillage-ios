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
    // Signal before awaiting bootstrap so `.ready` consumes the silence deterministically
    // without scheduling a phantom resumed AlarmKit alarm or siren blip during cold launch.
    switch environment.state {
    case .uninitialized, .bootstrapping:
      environment.markPendingAnchorSilenceCommand()
    case .ready, .error:
      break
    }
    guard let container = await environment.waitUntilReady() else {
      Logger.anchor.error("⚓️ SilenceAnchorAlarmIntent could not silence alarm: AppEnvironment did not reach ready state.")
      return
    }
    guard container.anchorService.status == .dragging else {
      Logger.anchor.info("⚓️ SilenceAnchorAlarmIntent ignored: anchor watch is no longer dragging.")
      // Flush current state so any stale Lock Screen Silence button clears before iOS suspends.
      await container.anchorLiveActivityController.synchronizeCurrentState()
      return
    }
    if !container.anchorService.isMuted {
      Logger.anchor.info("⚓️ SilenceAnchorAlarmIntent silencing anchor alarm.")
      container.anchorService.silenceAlarm()
    }
    // Await the ActivityKit update before returning from `perform()` so iOS does not suspend the
    // background process while the Silence button is still shown on the Lock Screen.
    await container.anchorLiveActivityController.synchronizeCurrentState()
  }
}

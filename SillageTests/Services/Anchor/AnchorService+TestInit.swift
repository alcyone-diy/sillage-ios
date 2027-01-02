//
//  AnchorService+TestInit.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

@MainActor
private final class NoOpAlarmAudioService: AlarmAudioServiceProtocol {
  func prepareAudioSession() {}
  func startSiren() {}
  func stopSiren() {}
}

extension AnchorService {
  /// Test-only convenience initializer injecting a no-op siren audio service so non-audio unit tests
  /// do not spin up `AVAudioSession` / `AVAudioEngine`, while production keeps `alarmAudioService` required.
  @MainActor
  convenience init(
    positioningService: PositioningService,
    preferencesService: PreferencesServiceProtocol,
    notificationService: NotificationService,
    permissionService: PermissionServiceProtocol,
    backgroundMonitoringService: BackgroundMonitoringService,
    stateStore: AnchorStateStoreProtocol,
    alertOrchestrator: (any AnchorAlertOrchestrating)? = nil,
    degradedAlertDelay: Duration = AnchorWatchTimingConfig.defaultDegradedAlertDelay,
    signalSilenceTimeout: Duration = AnchorWatchTimingConfig.defaultSignalSilenceTimeout,
    signalUncertainAfter: Duration = AnchorWatchTimingConfig.defaultSignalUncertainAfter,
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.init(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      alarmAudioService: NoOpAlarmAudioService(),
      stateStore: stateStore,
      alertOrchestrator: alertOrchestrator,
      degradedAlertDelay: degradedAlertDelay,
      signalSilenceTimeout: signalSilenceTimeout,
      signalUncertainAfter: signalUncertainAfter,
      clock: clock,
      now: now,
      monotonicNow: monotonicNow
    )
  }
}

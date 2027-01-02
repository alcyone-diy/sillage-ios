//
//  AnchorWatchEffects.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Single source of truth for anchor watch temporal thresholds shared across
/// `AnchorWatchStateMachine`, `AnchorWatchTimerScheduler`, and `AnchorService` (`SAFETY_INVARIANTS.md` §1).
nonisolated public struct AnchorWatchTimingConfig: Sendable, Equatable {
  /// Silence after which an armed watch raises `.gpsSignalLost`.
  /// Why a watchdog: CoreLocation can stop delivering fixes without ever calling `didFailWithError`, and transient
  /// errors (`kCLErrorLocationUnknown`) are deliberately ignored by the positioning service. Without this timer a
  /// real GPS blackout at anchor would be silent. Kept independent from track recording, which must not split a
  /// segment on a brief loss.
  public static let defaultSignalSilenceTimeout: Duration = .seconds(60)
  /// Silence after which the UI shows an "awaiting fix" hint (no siren) ahead of the alarm.
  public static let defaultSignalUncertainAfter: Duration = .seconds(10)
  /// Debounce delay before raising `.poorAccuracy` on `.degraded` fixes (and minimum cadence spacing for
  /// quiet `.gpsSignalLost -> .poorAccuracy` recovery).
  public static let defaultDegradedAlertDelay: Duration = .seconds(2)
  /// Ceiling after which an incomplete `.gpsSignalLost -> .poorAccuracy` recovery window expires.
  public static let defaultGpsLostRecoveryExpirationCeiling: Duration = .seconds(AnchorFixFreshnessPolicy.maxDropFixAge)

  public static let `default` = AnchorWatchTimingConfig()

  public let signalSilenceTimeout: Duration
  public let signalUncertainAfter: Duration
  public let degradedAlertDelay: Duration
  public let gpsLostRecoveryExpirationCeiling: Duration

  public init(
    signalSilenceTimeout: Duration = defaultSignalSilenceTimeout,
    signalUncertainAfter: Duration = defaultSignalUncertainAfter,
    degradedAlertDelay: Duration = defaultDegradedAlertDelay,
    gpsLostRecoveryExpirationCeiling: Duration = defaultGpsLostRecoveryExpirationCeiling
  ) {
    self.signalSilenceTimeout = signalSilenceTimeout
    self.signalUncertainAfter = signalUncertainAfter
    self.degradedAlertDelay = degradedAlertDelay
    self.gpsLostRecoveryExpirationCeiling = gpsLostRecoveryExpirationCeiling
  }
}

/// Operating mode for the bounded GNSS signal-silence watchdog (`SAFETY_INVARIANTS.md` §1).
public enum AnchorSignalWatchdogMode: Sendable, Equatable {
  /// Armed watch or active non-GPS-lost alarm: warns at `uncertainAfter` (10 s) and alarms at `silenceTimeout` (60 s).
  case monitoring
  /// Active `.gpsSignalLost` alarm counting consecutive in-circle recovery fixes: aborts recovery at `uncertainAfter`
  /// without setting `isSignalUncertain`.
  case gpsLostRecovery
}

/// Incoming positioning stream quality classification fed into `AnchorWatchStateMachine`.
public enum AnchorFixStreamQuality: Sendable, Equatable {
  case active
  case degraded

  var logLabel: String {
    switch self {
    case .active: return "active"
    case .degraded: return "degraded"
    }
  }
}

/// Declarative side effects returned by `AnchorWatchStateMachine` transitions and executed in strict safety order
/// by `AnchorService`.
public struct AnchorWatchEffects: Sendable, Equatable {
  public enum Persistence: Sendable, Equatable {
    case none
    case scheduleDebounced
    case immediate
  }

  public enum AlertAction: Sendable, Equatable {
    case none
    case prepareForWatch
    case trigger(reason: AnchorAlarmReason, isResumed: Bool)
    case stopAll(clearNotifications: Bool)
  }

  public enum SignalWatchdogAction: Sendable, Equatable {
    case unchanged
    case stop
    case restart(mode: AnchorSignalWatchdogMode)
    case startIfStopped(mode: AnchorSignalWatchdogMode)
  }

  public enum TimerAction: Sendable, Equatable {
    case unchanged
    case start
    case cancel
  }

  public enum MonitoringAction: Sendable, Equatable {
    case unchanged
    case ensureListeningOnly
    case syncActiveSession
  }

  public var persistence: Persistence = .none
  public var alert: AlertAction = .none
  public var signalWatchdog: SignalWatchdogAction = .unchanged
  public var degradedDebounce: TimerAction = .unchanged
  public var gpsLostRecovery: TimerAction = .unchanged
  public var monitoring: MonitoringAction = .unchanged
  public var shouldRequestArmingPermissions: Bool = false
  public var shouldNotify: Bool = false

  public init() {}

  /// Upgrades persistence urgency without ever downgrading `.immediate` to `.scheduleDebounced`.
  mutating func requestPersistence(_ level: Persistence) {
    switch (persistence, level) {
    case (_, .immediate):
      persistence = .immediate
    case (.none, .scheduleDebounced):
      persistence = .scheduleDebounced
    case (.none, .none), (.scheduleDebounced, .none), (.scheduleDebounced, .scheduleDebounced), (.immediate, _):
      break
    }
  }
}

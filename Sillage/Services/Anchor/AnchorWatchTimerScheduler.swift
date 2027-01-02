//
//  AnchorWatchTimerScheduler.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Schedules and cancels the three `Clock`-driven timers for anchor watch safety guarantees:
/// 1. Bounded GNSS signal-silence watchdog (10 s awaiting-fix hint -> <= 60 s GPS-loss alarm, `SAFETY_INVARIANTS.md` §1)
/// 2. Armed degraded-accuracy debounce (2 s before raising `.poorAccuracy`)
/// 3. `.gpsSignalLost -> .poorAccuracy` sustained recovery cadence window (2 s ready -> 15 s expire)
///
/// Owns zero domain state; uses per-timer monotonic generations and `isolated deinit` to guarantee
/// deterministic cancellation with no retain cycles across suspension points.
@MainActor
final class AnchorWatchTimerScheduler {
  enum Event: Sendable, Equatable {
    case signalWatchdogUncertain
    case signalWatchdogRecoveryInterrupted
    case signalWatchdogExpired
    case degradedDebounceExpired
    case gpsLostRecoveryWindowReady
    case gpsLostRecoveryWindowExpired
  }

  private let clock: any Clock<Duration>
  private let timing: AnchorWatchTimingConfig

  private var onEvent: (@MainActor (Event) -> Void)?

  private var signalWatchdogTask: Task<Void, Never>?
  private var signalWatchdogGeneration: UInt64 = 0

  private var degradedDebounceTask: Task<Void, Never>?
  private var degradedDebounceGeneration: UInt64 = 0

  private var gpsLostRecoveryTask: Task<Void, Never>?
  private var gpsLostRecoveryGeneration: UInt64 = 0

  var isSignalWatchdogRunning: Bool {
    signalWatchdogTask != nil
  }

  var isGpsLostRecoveryRunning: Bool {
    gpsLostRecoveryTask != nil
  }

  init(
    clock: any Clock<Duration> = ContinuousClock(),
    timing: AnchorWatchTimingConfig = .default
  ) {
    self.clock = clock
    self.timing = timing
  }

  isolated deinit {
    signalWatchdogTask?.cancel()
    degradedDebounceTask?.cancel()
    gpsLostRecoveryTask?.cancel()
  }

  /// Registers the `@MainActor` event sink (typically bound with `[weak anchorService]`).
  func setEventHandler(_ handler: @escaping @MainActor (Event) -> Void) {
    self.onEvent = handler
  }

  // MARK: - Signal Silence Watchdog

  func restartSignalWatchdog(mode: AnchorSignalWatchdogMode) {
    signalWatchdogGeneration &+= 1
    let generation = signalWatchdogGeneration
    signalWatchdogTask?.cancel()
    signalWatchdogTask = nil

    let uncertainAfter = min(timing.signalUncertainAfter, timing.signalSilenceTimeout)
    let remaining = timing.signalSilenceTimeout - uncertainAfter
    let clock = self.clock

    signalWatchdogTask = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: uncertainAfter)
        guard !Task.isCancelled else { return }

        if mode == .gpsLostRecovery {
          guard let self, self.signalWatchdogGeneration == generation else { return }
          self.signalWatchdogTask = nil
          self.onEvent?(.signalWatchdogRecoveryInterrupted)
          return
        }

        // Re-acquire `self` weakly per suspension point so the task never retains `self` across sleeps.
        if let self, self.signalWatchdogGeneration == generation {
          self.onEvent?(.signalWatchdogUncertain)
        } else {
          return
        }

        try await clock.sleep(for: remaining)
        guard !Task.isCancelled else { return }
        if let self, self.signalWatchdogGeneration == generation {
          self.signalWatchdogTask = nil
          self.onEvent?(.signalWatchdogExpired)
        }
      } catch {
        // Cancelled by a fresh fix, disarm, clear, or alarm transition.
      }
    }
  }

  func startSignalWatchdogIfStopped(mode: AnchorSignalWatchdogMode) {
    guard signalWatchdogTask == nil else { return }
    restartSignalWatchdog(mode: mode)
  }

  func stopSignalWatchdog() {
    signalWatchdogGeneration &+= 1
    signalWatchdogTask?.cancel()
    signalWatchdogTask = nil
  }

  // MARK: - Degraded Accuracy Debounce

  func startDegradedDebounce() {
    degradedDebounceGeneration &+= 1
    let generation = degradedDebounceGeneration
    degradedDebounceTask?.cancel()
    degradedDebounceTask = nil

    let delay = timing.degradedAlertDelay
    let clock = self.clock

    degradedDebounceTask = Task { @MainActor [weak self] in
      try? await clock.sleep(for: delay)
      guard !Task.isCancelled,
            let self,
            self.degradedDebounceGeneration == generation else { return }
      self.degradedDebounceTask = nil
      self.onEvent?(.degradedDebounceExpired)
    }
  }

  func cancelDegradedDebounce() {
    degradedDebounceGeneration &+= 1
    degradedDebounceTask?.cancel()
    degradedDebounceTask = nil
  }

  // MARK: - GPS-Lost to Poor-Accuracy Recovery Window

  func startGpsLostRecoveryWindowIfNeeded() {
    guard gpsLostRecoveryTask == nil else { return }
    gpsLostRecoveryGeneration &+= 1
    let generation = gpsLostRecoveryGeneration

    let delay = timing.degradedAlertDelay
    let expirationWindow = timing.gpsLostRecoveryExpirationCeiling - delay
    let clock = self.clock

    gpsLostRecoveryTask = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: delay)
        guard !Task.isCancelled else { return }
        if expirationWindow > .zero {
          if let self, self.gpsLostRecoveryGeneration == generation {
            self.onEvent?(.gpsLostRecoveryWindowReady)
          } else {
            return
          }

          try await clock.sleep(for: expirationWindow)
          guard !Task.isCancelled else { return }
          if let self, self.gpsLostRecoveryGeneration == generation {
            self.gpsLostRecoveryTask = nil
            self.onEvent?(.gpsLostRecoveryWindowExpired)
          }
        } else if let self, self.gpsLostRecoveryGeneration == generation {
          self.gpsLostRecoveryTask = nil
          self.onEvent?(.gpsLostRecoveryWindowReady)
        }
      } catch {
        // Cancelled by recovery, escalation, disarm, or clear.
      }
    }
  }

  func cancelGpsLostRecoveryWindow() {
    gpsLostRecoveryGeneration &+= 1
    gpsLostRecoveryTask?.cancel()
    gpsLostRecoveryTask = nil
  }
}

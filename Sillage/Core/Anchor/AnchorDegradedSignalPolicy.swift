//
//  AnchorDegradedSignalPolicy.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Pure domain value object tracking degraded-GPS hysteresis phases (`SAFETY_INVARIANTS.md` §1):
/// 1. Armed degraded-accuracy debounce (`DegradedSignalState`) — eliminates illegal combinations of
///    `isSensorDegraded` and debounce phase at compile time.
/// 2. `.gpsSignalLost -> .poorAccuracy` sustained recovery cadence (`GpsLostRecoveryState`) — requires
///    >= 2 live poor-accuracy fixes separated by `degradedAlertDelay` (2 s) within 15 s before quietly
///    transitioning out of `.gpsSignalLost`.
public struct AnchorDegradedSignalPolicy: Sendable, Equatable {
  /// Explicit degraded-accuracy phase.
  public enum DegradedSignalState: Sendable, Equatable {
    case clear
    case degradedDuringAlarm
    case debouncing
    case elapsed

    public var isSensorDegraded: Bool {
      self != .clear
    }

    var diagnosticLabel: String {
      switch self {
      case .clear, .degradedDuringAlarm: return "none"
      case .debouncing: return "debouncing"
      case .elapsed: return "elapsed"
      }
    }
  }

  /// Explicit cadence window state for quiet `.gpsSignalLost -> .poorAccuracy` recovery.
  public enum GpsLostRecoveryState: Sendable, Equatable {
    case idle
    case awaitingWindow(peakAccuracy: Measurement<UnitLength>)
    case windowReady(peakAccuracy: Measurement<UnitLength>)
  }

  public enum GpsLostRecoveryOutcome: Sendable, Equatable {
    /// First poor-accuracy fix in `.gpsSignalLost`: start the 2 s -> 15 s recovery cadence timer.
    case startTimer
    /// Follow-up fix arrived before the 2 s cadence window opened; peak updated, keep waiting.
    case waiting
    /// Cadence window was open and this live poor-accuracy fix completes quiet recovery.
    case completed(peakAccuracy: Measurement<UnitLength>)
  }

  public private(set) var degradedState: DegradedSignalState = .clear
  public private(set) var gpsLostRecoveryState: GpsLostRecoveryState = .idle

  public init() {}

  public var isSensorDegraded: Bool {
    degradedState.isSensorDegraded
  }

  public var hasDebounceElapsed: Bool {
    degradedState == .elapsed
  }

  public var diagnosticPhaseLabel: String {
    degradedState.diagnosticLabel
  }

  public mutating func markDegradedDuringAlarmIfClear() {
    if degradedState == .clear {
      degradedState = .degradedDuringAlarm
    }
  }

  public mutating func setDegradedFromRecovery(isDegradedStream: Bool) {
    degradedState = isDegradedStream ? .degradedDuringAlarm : .clear
  }

  /// Enters `.debouncing` if currently `.clear`. Returns `true` when the caller should start the debounce timer.
  @discardableResult
  public mutating func beginDebounceIfClear() -> Bool {
    guard degradedState == .clear else { return false }
    degradedState = .debouncing
    return true
  }

  /// Marks debounce elapsed if currently `.debouncing`. Returns `true` when transition occurred.
  @discardableResult
  public mutating func markDebounceElapsedIfDebouncing() -> Bool {
    guard degradedState == .debouncing else { return false }
    degradedState = .elapsed
    return true
  }

  public mutating func markElapsed() {
    degradedState = .elapsed
  }

  public mutating func markElapsedIfSensorDegraded() {
    if isSensorDegraded {
      degradedState = .elapsed
    }
  }

  public mutating func resetDegraded() {
    degradedState = .clear
  }

  public mutating func resetGpsLostRecovery() {
    gpsLostRecoveryState = .idle
  }

  public mutating func handleGpsLostRecoveryWindowReady() {
    guard case .awaitingWindow(let peakAccuracy) = gpsLostRecoveryState else { return }
    gpsLostRecoveryState = .windowReady(peakAccuracy: peakAccuracy)
  }

  public mutating func handleGpsLostRecoveryWindowExpired() {
    gpsLostRecoveryState = .idle
  }

  /// Evaluates a live poor-accuracy fix during `.gpsSignalLost`.
  public mutating func recordGpsLostPoorAccuracyFix(
    _ accuracy: Measurement<UnitLength>
  ) -> GpsLostRecoveryOutcome {
    switch gpsLostRecoveryState {
    case .idle:
      gpsLostRecoveryState = .awaitingWindow(peakAccuracy: accuracy)
      return .startTimer
    case .awaitingWindow(let currentPeak):
      gpsLostRecoveryState = .awaitingWindow(peakAccuracy: max(currentPeak, accuracy))
      return .waiting
    case .windowReady(let currentPeak):
      let peak = max(currentPeak, accuracy)
      gpsLostRecoveryState = .idle
      return .completed(peakAccuracy: peak)
    }
  }
}

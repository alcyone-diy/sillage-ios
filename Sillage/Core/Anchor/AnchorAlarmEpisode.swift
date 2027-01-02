//
//  AnchorAlarmEpisode.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Pure domain value object encapsulating all transient and peak state of a single anchor alarm episode
/// (`SAFETY_INVARIANTS.md` §1):
/// - Peak distance and accuracy observed across the episode (`AnchorAlarmPeaks`)
/// - Mute state and cliff-side `.gpsSignalLost` silence preservation across `.gpsSignalLost <-> .poorAccuracy`
/// - Deferred cold-launch persisted-alarm resume tracking (preventing stale Lock Screen silence from muting fresh drag)
/// - Consecutive accurate in-circle fix hysteresis for safe alarm auto-resolution
public struct AnchorAlarmEpisode: Sendable, Equatable {
  /// Consecutive accurate live fixes inside the guard circle required to auto-resolve an active alarm (~5 s at 1 Hz).
  nonisolated public static let fixesInsideCircleToResolve = 5

  public enum ColdLaunchSilenceOutcome: Sendable, Equatable {
    /// Silenced the still-deferred persisted alarm cleanly before alert playback resumed.
    case silencedDeferredAlarm
    /// Status is no longer `.alarm`; defensively stop residual alerts without arming a hidden pre-mute.
    case ignoredOutsideAlarm
    /// A fresh live alarm triggered during bootstrap; leave it unmuted.
    case skippedFreshLiveAlarm
  }

  public private(set) var peaks: AnchorAlarmPeaks
  public private(set) var isMuted: Bool = false
  private var consecutiveFixesInsideCircle: Int = 0
  /// Remembers whether the skipper already silenced `.gpsSignalLost` during the current unresolved GPS-alarm
  /// episode so cliff-side `.gpsSignalLost -> .poorAccuracy -> .gpsSignalLost` oscillations do not re-unmute.
  private var hasSilencedGpsLostInEpisode: Bool = false
  /// Tracks whether bootstrap deferred a persisted `.alarm` alert, preventing `resumeAlarmAlertIfNeeded()`
  /// from double-triggering or letting a stale cold-launch silence suppress a fresh live alarm.
  private var hasPendingDeferredAlarmAlert: Bool = false

  public init(peaks: AnchorAlarmPeaks = AnchorAlarmPeaks()) {
    self.peaks = peaks
  }

  public var hasActiveInCircleStreak: Bool {
    consecutiveFixesInsideCircle > 0
  }

  /// Non-nil while an active alarm is confirming consecutive accurate fixes back inside the guard circle.
  public func autoResolveProgress(for status: AnchorStatus) -> AnchorAutoResolveProgress? {
    guard status.isAlarm, consecutiveFixesInsideCircle > 0 else { return nil }
    return AnchorAutoResolveProgress(
      currentFixes: consecutiveFixesInsideCircle,
      requiredFixes: Self.fixesInsideCircleToResolve
    )
  }

  /// Atomically resets all episode state on session boundaries (`drop`, `arm`, `disarm`, `clear`, auto-resolve).
  public mutating func reset() {
    peaks = AnchorAlarmPeaks()
    isMuted = false
    consecutiveFixesInsideCircle = 0
    hasSilencedGpsLostInEpisode = false
    hasPendingDeferredAlarmAlert = false
  }

  public mutating func resetInCircleStreak() {
    consecutiveFixesInsideCircle = 0
  }

  /// Clears mute, peaks, and prior GPS-lost silence state ahead of a debug drag simulation.
  public mutating func prepareForDebugSimulation() {
    isMuted = false
    peaks = AnchorAlarmPeaks()
    hasSilencedGpsLostInEpisode = false
  }

  public mutating func deferPersistedAlarmResume() {
    hasPendingDeferredAlarmAlert = true
  }

  /// Consumes a deferred persisted `.alarm` resume once bootstrap completes without a pending silence command.
  /// Returns the alarm reason to alert on, or `nil` if nothing remained deferred or the alarm was muted/cleared.
  public mutating func consumeDeferredAlarmResume(for status: AnchorStatus) -> AnchorAlarmReason? {
    guard hasPendingDeferredAlarmAlert else { return nil }
    hasPendingDeferredAlarmAlert = false
    guard case .alarm(let reason) = status, !isMuted else { return nil }
    return reason
  }

  /// Silences an active alarm. Returns `false` outside `.alarm` so a late silence tap never arms a hidden pre-mute.
  @discardableResult
  public mutating func silence(for status: AnchorStatus) -> Bool {
    guard status.isAlarm else { return false }
    isMuted = true
    if status.alarmReason?.kind == .gpsLost {
      hasSilencedGpsLostInEpisode = true
    }
    hasPendingDeferredAlarmAlert = false
    return true
  }

  public mutating func unSilence() {
    isMuted = false
    hasSilencedGpsLostInEpisode = false
  }

  /// Evaluates a cold-launch Lock Screen silence command arriving at `AppEnvironment.ready`.
  public mutating func consumeColdLaunchSilence(for status: AnchorStatus) -> ColdLaunchSilenceOutcome {
    guard status.isAlarm else {
      hasPendingDeferredAlarmAlert = false
      return .ignoredOutsideAlarm
    }
    if hasPendingDeferredAlarmAlert {
      _ = silence(for: status)
      return .silencedDeferredAlarm
    }
    return .skippedFreshLiveAlarm
  }

  /// Recomputes or clears peak drag distance after the skipper manually repositions the anchor point.
  public mutating func updateDragPeakAfterManualAdjustment(
    recalculatedDistance: Measurement<UnitLength>?,
    fixAccuracy: Measurement<UnitLength>?,
    status: AnchorStatus,
    watchRadius: Measurement<UnitLength>
  ) {
    guard status.alarmReason?.kind == .drag else { return }
    if let recalculatedDistance,
       let fixAccuracy,
       recalculatedDistance > watchRadius,
       AnchorEvaluator.isAccurateEnough(fixAccuracy, for: watchRadius) {
      peaks.maxDistance = recalculatedDistance
    } else {
      // Vessel is now within the adjusted circle (or accuracy is degraded / no fix): clear the accumulated peak
      // instead of clamping to `watchRadius`; the banner falls back to the initial trigger distance while resolving.
      peaks.maxDistance = nil
    }
  }

  /// Records worst distance / accuracy observed during an active alarm episode. Returns `true` when any peak grew.
  @discardableResult
  public mutating func recordPeaks(
    distance: Measurement<UnitLength>?,
    accuracy: Measurement<UnitLength>,
    status: AnchorStatus,
    watchRadius: Measurement<UnitLength>
  ) -> Bool {
    var didUpdate = false
    if status.alarmReason?.kind == .drag,
       let distance,
       distance.value.isFinite,
       distance > watchRadius,
       AnchorEvaluator.isAccurateEnough(accuracy, for: watchRadius),
       peaks.maxDistance.map({ distance > $0 }) ?? true {
      peaks.maxDistance = distance
      didUpdate = true
    }
    if accuracy.value.isFinite,
       accuracy > AnchorEvaluator.requiredAccuracy(for: watchRadius),
       peaks.maxAccuracy.map({ accuracy > $0 }) ?? true {
      peaks.maxAccuracy = accuracy
      didUpdate = true
    }
    return didUpdate
  }

  /// Promotes transient peak accuracy accumulated during `.gpsSignalLost -> .poorAccuracy` recovery.
  public mutating func recordRecoveredPoorAccuracyPeak(
    _ candidatePeak: Measurement<UnitLength>
  ) -> Measurement<UnitLength> {
    let peak = max(peaks.maxAccuracy ?? candidatePeak, candidatePeak)
    peaks.maxAccuracy = peak
    return peak
  }

  /// Records an alarm trigger/escalation and decides whether alerts must fire unmuted (`true`)
  /// or remain silently muted due to prior `.gpsSignalLost` silence in the same unresolved episode (`false`).
  public mutating func recordAlarmTriggered(reason: AnchorAlarmReason) -> Bool {
    let wasMuted = isMuted
    consecutiveFixesInsideCircle = 0

    switch reason {
    case .distanceExceeded(let distance, _):
      peaks.maxDistance = max(peaks.maxDistance ?? distance, distance)
    case .poorAccuracy(let accuracy, _):
      peaks.maxAccuracy = max(peaks.maxAccuracy ?? accuracy, accuracy)
    case .gpsSignalLost, .debugSimulation:
      break
    }

    // Preserve prior `.gpsSignalLost` silence across cliff-side `.gpsSignalLost -> .poorAccuracy -> .gpsSignalLost`
    // oscillations; confirmed physical `.drag` always resets this and unmutes (`SAFETY_INVARIANTS.md` §1).
    let preservePriorGpsLostSilence =
      reason.kind == .gpsLost && wasMuted && hasSilencedGpsLostInEpisode
    if reason.kind == .drag {
      hasSilencedGpsLostInEpisode = false
    }

    hasPendingDeferredAlarmAlert = false
    if preservePriorGpsLostSilence {
      return false
    }

    isMuted = false
    return true
  }

  /// Records one live accurate fix inside the guard circle during an active alarm.
  /// Returns `true` when the consecutive streak reaches `fixesInsideCircleToResolve`.
  public mutating func recordInCircleFix() -> Bool {
    consecutiveFixesInsideCircle += 1
    return consecutiveFixesInsideCircle >= Self.fixesInsideCircleToResolve
  }
}

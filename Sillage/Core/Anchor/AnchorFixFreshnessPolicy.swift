//
//  AnchorFixFreshnessPolicy.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation

/// Pure domain policy governing GNSS fix validity, drop freshness, pending-drop live-stream cadence proof,
/// and the monotonic live-fix watermark used by the anchor silence watchdog (`SAFETY_INVARIANTS.md` §1).
public struct AnchorFixFreshnessPolicy: Sendable, Equatable {
  /// Maximum age (absolute, so future timestamps are rejected too) of a fix used to place the anchor.
  /// Why 15 s: at 2-3 kn a vessel covers 60-90 m in 60 s, which can exceed the swing radius itself.
  nonisolated public static let maxDropFixAge: TimeInterval = 15
  /// Minimum real (monotonic) time between two pending-drop fixes before their cadence is compared.
  /// Why: CoreLocation can deliver a buffered batch of old fixes within milliseconds; a live stream cannot.
  nonisolated public static let minCadenceElapsed: TimeInterval = 1.0
  /// Minimum measurement-time progress between two fixes; rejects duplicated fixes re-delivered as-is.
  nonisolated public static let minCadenceTimestampDelta: TimeInterval = 0.5
  /// Maximum gap between measurement-time progress and real elapsed time (delivery jitter tolerance).
  nonisolated public static let maxCadenceDrift: TimeInterval = 1.5

  /// Outcome of evaluating an incoming fix against a `.droppedPendingPosition` watch.
  public enum PendingDropEvaluation: Sendable, Equatable {
    /// Fix accuracy exceeds `AnchorEvaluator.requiredAccuracy(for: radius)`.
    /// `shouldLog` is `true` only once per pending drop to prevent 1 Hz log spam.
    case inaccurate(shouldLog: Bool)
    /// Fix is trustworthy and proven live (`clockSkewOffsetSeconds` is non-nil when proven via cadence
    /// despite a skewed system clock).
    case resolved(clockSkewOffsetSeconds: TimeInterval?)
    /// Fix looks stale against the system clock; waiting for monotonic cadence confirmation.
    /// `initialStaleOffsetSeconds` is non-nil when this fix starts a new baseline and should be logged.
    case awaitingLiveStream(initialStaleOffsetSeconds: TimeInterval?)
  }

  /// First rejected fix of a pending drop, used as a reference to prove the GNSS stream is live.
  private struct PendingFixBaseline: Sendable, Equatable {
    let timestamp: Date
    let receivedAt: ContinuousClock.Instant
  }

  private var pendingFixBaseline: PendingFixBaseline?
  /// Limits the "waiting for a more accurate fix" log to once per pending drop.
  private var hasLoggedInaccuratePendingFix: Bool = false
  /// Latest fix measurement time seen since arming. Lets the watchdog recognize a live stream when the system clock
  /// is off, stays preserved across active-watch `.gpsSignalLost` transitions so older cached batches remain rejected,
  /// and resets on session boundaries (`arm`, `disarm`, `clear`, `drop`, or `.lost` while inactive).
  public private(set) var lastLiveFixTimestamp: Date?

  public init() {}

  /// Validates that a fix carries a finite positive horizontal accuracy and valid WGS-84 coordinates.
  public static func isValidFix(_ fix: NavigationFix) -> Bool {
    fix.horizontalAccuracy.value.isFinite
      && fix.horizontalAccuracy > Measurement(value: 0.0, unit: .meters)
      && CLLocationCoordinate2DIsValid(fix.coordinate)
  }

  /// Returns `true` when the fix measurement time is within `maxDropFixAge` of `now`.
  public static func isFresh(_ fix: NavigationFix, now: Date) -> Bool {
    abs(now.timeIntervalSince(fix.timestamp)) <= maxDropFixAge
  }

  /// Returns the freshest available navigation fix among `candidates` within `maxDropFixAge`, or `nil` if none qualify.
  /// Filters by freshness before picking `.max` so an aberrant future timestamp cannot mask a valid fix.
  public static func bestAvailableFix(candidates: [NavigationFix?], now: Date) -> NavigationFix? {
    candidates
      .compactMap { $0 }
      .filter { isFresh($0, now: now) }
      .max { $0.timestamp < $1.timestamp }
  }

  /// Evaluates whether `fix` may resolve a `.droppedPendingPosition` anchor for `radius`.
  /// - Accuracy check runs first: waiting for a fix the watch can trust avoids anchoring on an 80 m cold start.
  /// - Nominal path: the fix is fresh against the system clock.
  /// - Skewed-clock fallback: a live GNSS stream is proven when two rejected fixes show measurement time advancing
  ///   at the same pace as real monotonic time; buffered batches arrive almost at once and fail this check.
  public mutating func evaluatePendingDrop(
    fix: NavigationFix,
    radius: Measurement<UnitLength>,
    now: Date,
    monotonicNow: ContinuousClock.Instant
  ) -> PendingDropEvaluation {
    if !AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: radius) {
      let shouldLog = !hasLoggedInaccuratePendingFix
      hasLoggedInaccuratePendingFix = true
      return .inaccurate(shouldLog: shouldLog)
    }

    if Self.isFresh(fix, now: now) {
      pendingFixBaseline = nil
      return .resolved(clockSkewOffsetSeconds: nil)
    }

    let current = PendingFixBaseline(timestamp: fix.timestamp, receivedAt: monotonicNow)
    guard let baseline = pendingFixBaseline else {
      pendingFixBaseline = current
      return .awaitingLiveStream(initialStaleOffsetSeconds: now.timeIntervalSince(fix.timestamp))
    }

    let elapsed = baseline.receivedAt.duration(to: monotonicNow).timeInterval
    // Do not touch the baseline below 1 s: a > 1 Hz receiver would otherwise never accumulate enough elapsed time.
    guard elapsed >= Self.minCadenceElapsed else {
      return .awaitingLiveStream(initialStaleOffsetSeconds: nil)
    }

    let timestampDelta = fix.timestamp.timeIntervalSince(baseline.timestamp)
    if timestampDelta >= Self.minCadenceTimestampDelta,
       abs(timestampDelta - elapsed) <= Self.maxCadenceDrift {
      pendingFixBaseline = nil
      return .resolved(clockSkewOffsetSeconds: now.timeIntervalSince(fix.timestamp))
    }

    // Timestamp jump after a stale batch, or a duplicated fix: restart the proof from this fix.
    pendingFixBaseline = current
    return .awaitingLiveStream(initialStaleOffsetSeconds: nil)
  }

  /// Evaluates whether `fix` proves a live GNSS stream (fresh against system clock OR timestamp strictly
  /// advancing past every fix previously seen), advancing `lastLiveFixTimestamp` monotonically.
  /// Supports devices with offset system clocks while rejecting repeated cached fixes.
  @discardableResult
  public mutating func recordLiveFixProof(_ fix: NavigationFix, now: Date) -> Bool {
    let hasProgressed = lastLiveFixTimestamp.map { fix.timestamp > $0 } ?? false
    // Always keep the maximum so an older cached fix after a newer one can never look like progress.
    lastLiveFixTimestamp = max(lastLiveFixTimestamp ?? fix.timestamp, fix.timestamp)
    return Self.isFresh(fix, now: now) || hasProgressed
  }

  /// Clears only the pending-drop cadence baseline (e.g., when discarding the cached fix on GPS loss).
  public mutating func resetPendingDropBaseline() {
    pendingFixBaseline = nil
  }

  /// Resets all pending-drop state when starting a new drop.
  public mutating func resetPendingDrop() {
    pendingFixBaseline = nil
    hasLoggedInaccuratePendingFix = false
  }

  /// Clears the monotonic live-fix watermark on watch session boundaries.
  public mutating func resetLiveFixWatermark() {
    lastLiveFixTimestamp = nil
  }
}

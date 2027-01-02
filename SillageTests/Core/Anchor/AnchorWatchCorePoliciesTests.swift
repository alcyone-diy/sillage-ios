//
//  AnchorWatchCorePoliciesTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Anchor Watch Core Domain Policies")
struct AnchorWatchCorePoliciesTests {
  private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

  private func makeFix(
    lat: Double = 47.218371,
    lon: Double = -1.553621,
    accuracyMeters: Double = 5.0,
    timestamp: Date
  ) -> NavigationFix {
    NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  // MARK: - AnchorFixFreshnessPolicy

  @Test("isValidFix rejects non-positive/non-finite accuracy and invalid coordinates, accepts anti-meridian and poles")
  func isValidFixEdges() {
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(accuracyMeters: 0.0, timestamp: baseDate)))
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(accuracyMeters: -5.0, timestamp: baseDate)))
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(accuracyMeters: .nan, timestamp: baseDate)))
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(accuracyMeters: .infinity, timestamp: baseDate)))
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(lat: 91.0, lon: 0.0, timestamp: baseDate)))
    #expect(!AnchorFixFreshnessPolicy.isValidFix(makeFix(lat: 0.0, lon: 181.0, timestamp: baseDate)))

    #expect(AnchorFixFreshnessPolicy.isValidFix(makeFix(lat: 0.0, lon: 180.0, accuracyMeters: 4.0, timestamp: baseDate)))
    #expect(AnchorFixFreshnessPolicy.isValidFix(makeFix(lat: 0.0, lon: -180.0, accuracyMeters: 4.0, timestamp: baseDate)))
    #expect(AnchorFixFreshnessPolicy.isValidFix(makeFix(lat: 90.0, lon: 0.0, accuracyMeters: 4.0, timestamp: baseDate)))
  }

  @Test("bestAvailableFix filters out stale and aberrant future fixes before choosing the newest")
  func bestAvailableFixFiltersFutureAndStale() {
    let stale = makeFix(timestamp: baseDate.addingTimeInterval(-30))
    let validOlder = makeFix(lat: 47.0, timestamp: baseDate.addingTimeInterval(-5))
    let validNewer = makeFix(lat: 48.0, timestamp: baseDate.addingTimeInterval(-2))
    let aberrantFuture = makeFix(lat: 49.0, timestamp: baseDate.addingTimeInterval(120))

    let picked = AnchorFixFreshnessPolicy.bestAvailableFix(
      candidates: [stale, validOlder, validNewer, aberrantFuture],
      now: baseDate
    )
    #expect(picked?.coordinate.latitude == 48.0)
  }

  @Test("evaluatePendingDrop rejects inaccurate fixes, buffered stale bursts, and resolves skewed-clock live stream")
  func pendingDropCadenceAndClockSkew() {
    var policy = AnchorFixFreshnessPolicy()
    let radius = Measurement(value: 40.0, unit: UnitLength.meters) // requiredAccuracy = 20 m
    let t0 = ContinuousClock.now

    // 1. Inaccurate fix logs only once.
    let inaccurate1 = makeFix(accuracyMeters: 35.0, timestamp: baseDate)
    let evalInacc1 = policy.evaluatePendingDrop(fix: inaccurate1, radius: radius, now: baseDate, monotonicNow: t0)
    let evalInacc2 = policy.evaluatePendingDrop(fix: inaccurate1, radius: radius, now: baseDate, monotonicNow: t0)
    #expect(evalInacc1 == .inaccurate(shouldLog: true))
    #expect(evalInacc2 == .inaccurate(shouldLog: false))

    // 2. Skewed system clock (1 hour ahead of GNSS timestamps): first stale fix starts baseline.
    let skewedTime0 = baseDate.addingTimeInterval(-3600)
    let stale1 = makeFix(accuracyMeters: 6.0, timestamp: skewedTime0)
    let eval1 = policy.evaluatePendingDrop(fix: stale1, radius: radius, now: baseDate, monotonicNow: t0)
    if case .awaitingLiveStream(let offset) = eval1 {
      #expect(offset != nil)
    } else {
      Issue.record("Expected .awaitingLiveStream with initial offset, got \(eval1)")
    }

    // 3. Buffered burst arriving 0.2 s later does not satisfy minCadenceElapsed (1.0 s).
    let burstFix = makeFix(accuracyMeters: 6.0, timestamp: skewedTime0.addingTimeInterval(1.0))
    let evalBurst = policy.evaluatePendingDrop(
      fix: burstFix,
      radius: radius,
      now: baseDate,
      monotonicNow: t0.advanced(by: .milliseconds(200))
    )
    #expect(evalBurst == .awaitingLiveStream(initialStaleOffsetSeconds: nil))

    // 4. Duplicated timestamp after 1.5 s monotonic fails minCadenceTimestampDelta and restarts baseline.
    let dupFix = makeFix(accuracyMeters: 6.0, timestamp: skewedTime0)
    let t1 = t0.advanced(by: .milliseconds(1500))
    let evalDup = policy.evaluatePendingDrop(fix: dupFix, radius: radius, now: baseDate, monotonicNow: t1)
    #expect(evalDup == .awaitingLiveStream(initialStaleOffsetSeconds: nil))

    // 5. Genuine live fix 1.2 s later (both monotonic and measurement time advance by 1.2 s) resolves.
    let liveSkewedFix = makeFix(accuracyMeters: 6.0, timestamp: skewedTime0.addingTimeInterval(1.2))
    let t2 = t1.advanced(by: .milliseconds(1200))
    let evalResolved = policy.evaluatePendingDrop(fix: liveSkewedFix, radius: radius, now: baseDate, monotonicNow: t2)
    if case .resolved(let skewOffset) = evalResolved {
      #expect(skewOffset != nil)
    } else {
      Issue.record("Expected .resolved with clockSkewOffsetSeconds, got \(evalResolved)")
    }
  }

  @Test("recordLiveFixProof advances watermark monotonically and rejects repeated/older cached fixes")
  func liveFixWatermarkMonotonicity() {
    var policy = AnchorFixFreshnessPolicy()
    let skewed0 = baseDate.addingTimeInterval(-600)
    let skewed1 = baseDate.addingTimeInterval(-599)

    // First stale fix cannot prove progress yet.
    let firstProof = policy.recordLiveFixProof(makeFix(timestamp: skewed0), now: baseDate)
    #expect(!firstProof)
    // Strictly newer timestamp proves a live stream despite skewed system clock.
    let progressingProof = policy.recordLiveFixProof(makeFix(timestamp: skewed1), now: baseDate)
    #expect(progressingProof)
    // Repeated or older cached fix is rejected, and watermark never regresses.
    let repeatedProof = policy.recordLiveFixProof(makeFix(timestamp: skewed1), now: baseDate)
    let olderProof = policy.recordLiveFixProof(makeFix(timestamp: skewed0), now: baseDate)
    #expect(!repeatedProof)
    #expect(!olderProof)
    #expect(policy.lastLiveFixTimestamp == skewed1)
  }

  // MARK: - AnchorAlarmEpisode

  @Test("AnchorAlarmEpisode blocks hidden pre-mute, preserves cliff-side GPS-lost silence, and always unmutes on real drag")
  func alarmEpisodeMuteAndEscalationInvariants() {
    var episode = AnchorAlarmEpisode()

    // No hidden pre-mute outside `.alarm`.
    let armedSilence = episode.silence(for: .armed)
    #expect(!armedSilence)
    #expect(!episode.isMuted)

    // Trigger `.gpsSignalLost` -> silence it.
    let firstGpsLostAlerts = episode.recordAlarmTriggered(reason: .gpsSignalLost)
    #expect(firstGpsLostAlerts)
    let gpsLostSilenced = episode.silence(for: .alarm(reason: .gpsSignalLost))
    #expect(gpsLostSilenced)
    #expect(episode.isMuted)

    // Cliff-side oscillation returning to `.gpsSignalLost` keeps mute intact.
    let repeatedGpsLostAlerts = episode.recordAlarmTriggered(reason: .gpsSignalLost)
    #expect(!repeatedGpsLostAlerts)
    #expect(episode.isMuted)

    // Physical drag ALWAYS overrides muted GPS alarm and clears prior GPS-lost silence memory.
    let dragReason = AnchorAlarmReason.distanceExceeded(
      distance: Measurement(value: 55, unit: .meters),
      radius: Measurement(value: 40, unit: .meters)
    )
    let dragAlerts = episode.recordAlarmTriggered(reason: dragReason)
    #expect(dragAlerts)
    #expect(!episode.isMuted)
    #expect(episode.peaks.maxDistance == Measurement(value: 55, unit: .meters))

    // If silenced on drag and GPS later drops out, it must alert unmuted (prior GPS-lost silence was cleared).
    let dragSilenced = episode.silence(for: .alarm(reason: dragReason))
    #expect(dragSilenced)
    let subsequentGpsLostAlerts = episode.recordAlarmTriggered(reason: .gpsSignalLost)
    #expect(subsequentGpsLostAlerts)
    #expect(!episode.isMuted)
  }

  @Test("AnchorAlarmEpisode cold-launch silence only silences still-deferred alarms and never fresh live drag")
  func alarmEpisodeColdLaunchSilence() {
    var deferred = AnchorAlarmEpisode()
    deferred.deferPersistedAlarmResume()
    let coldOutcome = deferred.consumeColdLaunchSilence(for: .alarm(reason: .gpsSignalLost))
    #expect(coldOutcome == .silencedDeferredAlarm)
    #expect(deferred.isMuted)
    let resumedReason = deferred.consumeDeferredAlarmResume(for: .alarm(reason: .gpsSignalLost))
    #expect(resumedReason == nil)

    // Fresh live drag during bootstrap clears deferral, so stale Lock Screen silence is skipped.
    var liveEscalated = AnchorAlarmEpisode()
    liveEscalated.deferPersistedAlarmResume()
    let drag = AnchorAlarmReason.distanceExceeded(
      distance: Measurement(value: 60, unit: .meters),
      radius: Measurement(value: 40, unit: .meters)
    )
    let triggered = liveEscalated.recordAlarmTriggered(reason: drag)
    #expect(triggered)
    let liveColdOutcome = liveEscalated.consumeColdLaunchSilence(for: .alarm(reason: drag))
    #expect(liveColdOutcome == .skippedFreshLiveAlarm)
    #expect(!liveEscalated.isMuted)

    // Calling consumeColdLaunchSilence outside `.alarm` even if deferred flag was set must never pre-mute
    // or report `.silencedDeferredAlarm`, and must clear the stale deferred flag.
    var staleDeferredOutsideAlarm = AnchorAlarmEpisode()
    staleDeferredOutsideAlarm.deferPersistedAlarmResume()
    let nonAlarmOutcome = staleDeferredOutsideAlarm.consumeColdLaunchSilence(for: .armed)
    #expect(nonAlarmOutcome == .ignoredOutsideAlarm)
    #expect(!staleDeferredOutsideAlarm.isMuted)
    let resumedAfterClear = staleDeferredOutsideAlarm.consumeDeferredAlarmResume(for: .alarm(reason: .gpsSignalLost))
    #expect(resumedAfterClear == nil)
  }

  // MARK: - AnchorDegradedSignalPolicy

  @Test("AnchorDegradedSignalPolicy tracks degraded debounce and GPS-lost poor-accuracy recovery peak cleanly")
  func degradedPolicyStates() {
    var policy = AnchorDegradedSignalPolicy()
    #expect(!policy.isSensorDegraded)
    let startedDebounce = policy.beginDebounceIfClear()
    #expect(startedDebounce)
    #expect(policy.isSensorDegraded)
    #expect(!policy.hasDebounceElapsed)
    let duplicateDebounce = policy.beginDebounceIfClear()
    #expect(!duplicateDebounce)
    let markedElapsed = policy.markDebounceElapsedIfDebouncing()
    #expect(markedElapsed)
    #expect(policy.hasDebounceElapsed)

    policy.resetDegraded()
    #expect(!policy.isSensorDegraded)

    // GPS-lost -> poor-accuracy cadence window accumulates max accuracy across waiting fixes.
    let acc1 = Measurement(value: 35, unit: UnitLength.meters)
    let acc2 = Measurement(value: 62, unit: UnitLength.meters)
    let acc3 = Measurement(value: 48, unit: UnitLength.meters)
    let outcome1 = policy.recordGpsLostPoorAccuracyFix(acc1)
    let outcome2 = policy.recordGpsLostPoorAccuracyFix(acc2)
    #expect(outcome1 == .startTimer)
    #expect(outcome2 == .waiting)
    policy.handleGpsLostRecoveryWindowReady()
    let outcome3 = policy.recordGpsLostPoorAccuracyFix(acc3)
    #expect(outcome3 == .completed(peakAccuracy: acc2))
    #expect(policy.gpsLostRecoveryState == .idle)
  }

  // MARK: - AnchorWatch Spatial Swing Filter

  @Test("AnchorWatch.recordSwingPointIfMoved enforces 2 m threshold including across anti-meridian")
  func watchSwingSpatialFilterAcrossAntiMeridian() {
    let anchor = CLLocationCoordinate2D(latitude: 0.0, longitude: 179.99999)
    var watch = AnchorWatch(coordinate: anchor, radius: Measurement(value: 50, unit: .meters))

    // First point always recorded.
    let recordedFirst = watch.recordSwingPointIfMoved(coordinate: anchor, timestamp: baseDate)
    #expect(recordedFirst)
    #expect(watch.swingHistory.count == 1)

    // ~1.1 m move (< 2 m threshold) is filtered out.
    let tinyMove = CLLocationCoordinate2D(latitude: 0.0, longitude: 179.999999)
    let recordedTiny = watch.recordSwingPointIfMoved(coordinate: tinyMove, timestamp: baseDate.addingTimeInterval(1))
    #expect(!recordedTiny)
    #expect(watch.swingHistory.count == 1)

    // Crossing ±180° by ~4 m (>= 2 m threshold) is recorded cleanly.
    let acrossDateLine = CLLocationCoordinate2D(latitude: 0.0, longitude: -179.99997)
    let recordedAcross = watch.recordSwingPointIfMoved(coordinate: acrossDateLine, timestamp: baseDate.addingTimeInterval(2))
    #expect(recordedAcross)
    #expect(watch.swingHistory.count == 2)
  }
}

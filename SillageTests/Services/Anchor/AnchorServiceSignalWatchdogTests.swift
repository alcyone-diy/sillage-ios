//
//  AnchorServiceSignalWatchdogTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-30.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Clocks
import Foundation
import CoreLocation
@testable import Sillage

/// Covers the GNSS silence watchdog of an armed anchor and the unfiltered stream it requests.
/// Time is fully virtual (`TestClock` for sleeps, a mutable box for the system date), so no test waits 60 s.
@MainActor
struct AnchorServiceSignalWatchdogTests {

  /// Mutable system date shared with the service under test; only touched from the main actor.
  private final class DateBox: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
  }

  /// Service under test with its non-optional dependencies and virtual time helpers.
  @MainActor
  private final class SUT {
    let gps = MockPositioningService()
    let monitoring = MockBackgroundMonitoringService()
    let audio = MockAlarmAudioService()
    let clock = TestClock<Duration>()
    let dateBox = DateBox()
    let service: AnchorService
    let anchorCoordinate = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)

    init() {
      let prefs = MockPreferencesService()
      prefs.clearAll()
      let box = dateBox
      service = AnchorService(
        positioningService: gps,
        preferencesService: prefs,
        notificationService: MockNotificationService(),
        permissionService: MockPermissionService(),
        backgroundMonitoringService: monitoring,
        alarmAudioService: audio,
        stateStore: MockAnchorStateStore(),
        clock: self.clock,
        now: { box.date }
      )
    }

    /// Lets freshly created tasks reach their first suspension point before virtual time moves.
    func settle() async {
      for _ in 0..<50 { await Task.yield() }
    }

    /// Advances virtual time in 1 s steps, letting tasks settle after each one.
    /// Why: the watchdog registers its second sleep only after resuming from the first. A single big jump can finish
    /// before that task runs (under CPU load), so the second deadline would be computed from the end of the jump
    /// instead of the real boundary and the alarm would fire late.
    func advance(_ seconds: Double) async {
      var remaining = seconds
      while remaining > 0 {
        let step = min(1, remaining)
        dateBox.date = dateBox.date.addingTimeInterval(step)
        await clock.advance(by: .seconds(step))
        await settle()
        remaining -= step
      }
    }

    /// `ageSeconds` is relative to the virtual system date; `offsetMeters` keeps each delivered fix distinguishable
    /// (about 1.1e-5 degrees of latitude per meter) while staying well inside the 50 m radius.
    func makeFix(ageSeconds: TimeInterval = 0, offsetMeters: Double = 0) -> NavigationFix {
      NavigationFix(
        coordinate: CLLocationCoordinate2D(
          latitude: anchorCoordinate.latitude + offsetMeters * 0.000_009,
          longitude: anchorCoordinate.longitude
        ),
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: dateBox.date.addingTimeInterval(-ageSeconds)
      )
    }

    func deliver(_ fix: NavigationFix) async throws {
      gps.simulateFix(fix)
      try await waitFor {
        self.service.latestFix?.coordinate.latitude == fix.coordinate.latitude
          && self.service.latestFix?.timestamp == fix.timestamp
      }
      await settle()
    }

    func arm() async {
      service.arm(coordinate: anchorCoordinate, radius: Measurement(value: 50, unit: .meters))
      await settle()
    }
  }

  private func makeSUT() async throws -> SUT {
    let sut = SUT()
    try await waitFor { sut.gps.isSubscribed }
    return sut
  }

  // MARK: - Silence Watchdog

  @Test("No fix: awaiting-fix hint at 10 s, gpsSignalLost alarm at 60 s")
  func noFixShowsUncertainThenTriggersGpsSignalLost() async throws {
    let sut = try await makeSUT()
    await sut.arm()

    await sut.advance(9)
    #expect(!sut.service.isSignalUncertain)
    #expect(sut.service.status == .armed)

    // Discreet hint first (no siren), alarm only at expiry.
    await sut.advance(2)
    #expect(sut.service.isSignalUncertain)
    #expect(sut.service.status == .armed)
    #expect(sut.audio.startSirenCallCount == 0)

    await sut.advance(48)
    #expect(sut.service.status == .armed, "Alarm must not fire before the 60 s timeout")

    await sut.advance(2)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
    #expect(!sut.service.isSignalUncertain)
    #expect(sut.audio.startSirenCallCount == 1)
  }

  @Test("A fresh fix restarts the countdown and clears the awaiting-fix hint")
  func freshFixResetsTimerAndClearsUncertainState() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(30)
    #expect(sut.service.isSignalUncertain)

    try await sut.deliver(sut.makeFix())
    #expect(!sut.service.isSignalUncertain)

    // 59 s after the fresh fix: still armed. The original 60 s window would have expired by now.
    await sut.advance(59)
    #expect(sut.service.status == .armed)

    await sut.advance(2)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
  }

  @Test("Clearing the hint is published to state subscribers")
  func clearedHintIsPublished() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(30)
    #expect(sut.service.isSignalUncertain)

    var iterator = sut.service.stateUpdates.makeAsyncIterator()
    let snapshot = await iterator.next()
    #expect(snapshot?.isSignalUncertain == true)

    sut.gps.simulateFix(sut.makeFix())
    let update = await iterator.next()
    #expect(update?.isSignalUncertain == false)
  }

  @Test("Stationary heartbeat (identical position, new timestamps) never triggers the alarm")
  func stationaryHeartbeatNeverTriggers() async throws {
    let sut = try await makeSUT()
    await sut.arm()

    // Anchored boat: same position, new timestamp every 20 s for 5 minutes.
    for _ in 0..<15 {
      await sut.advance(20)
      try await sut.deliver(sut.makeFix())
    }

    #expect(sut.service.status == .armed)
    #expect(!sut.service.isSignalUncertain)
    #expect(sut.audio.startSirenCallCount == 0)
  }

  @Test("A cached stale fix does not restart the countdown")
  func cachedStaleFixDoesNotResetTimer() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(50)
    #expect(sut.service.isSignalUncertain)

    // CoreLocation re-delivering a position measured 5 minutes ago must not hide a frozen stream.
    try await sut.deliver(sut.makeFix(ageSeconds: 300))
    #expect(sut.service.isSignalUncertain)

    await sut.advance(11)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
  }

  // MARK: - System Clock Offset

  @Test("System clock 5 min ahead of GNSS time: progressing fixes keep the watchdog alive")
  func offsetClockWithProgressingFixesResetsTimer() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(50)
    #expect(sut.service.isSignalUncertain)

    // First stale fix only becomes the baseline: it proves nothing yet.
    try await sut.deliver(sut.makeFix(ageSeconds: 300, offsetMeters: 1))
    #expect(sut.service.isSignalUncertain)

    // Second stale fix whose measurement time advanced with real time: the stream is live.
    await sut.advance(1)
    try await sut.deliver(sut.makeFix(ageSeconds: 300, offsetMeters: 2))
    #expect(!sut.service.isSignalUncertain)

    await sut.advance(59)
    #expect(sut.service.status == .armed)
    await sut.advance(2)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
  }

  @Test("System clock offset: the same stale fix re-delivered never progresses and the watchdog expires")
  func offsetClockWithRepeatedCachedFixExpires() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    let cachedTimestamp = sut.dateBox.date.addingTimeInterval(-300)

    await sut.advance(20)
    try await sut.deliver(NavigationFix(
      coordinate: sut.makeFix(offsetMeters: 1).coordinate,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil, courseOverGroundAccuracy: nil,
      speedOverGround: nil, speedOverGroundAccuracy: nil,
      timestamp: cachedTimestamp
    ))
    await sut.advance(20)
    try await sut.deliver(NavigationFix(
      coordinate: sut.makeFix(offsetMeters: 2).coordinate,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil, courseOverGroundAccuracy: nil,
      speedOverGround: nil, speedOverGroundAccuracy: nil,
      timestamp: cachedTimestamp
    ))
    #expect(sut.service.status == .armed)

    await sut.advance(21)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
  }

  @Test("An older cached fix after a newer one is not progress")
  func olderCachedFixAfterNewerOneIsNotProgress() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(10)
    try await sut.deliver(sut.makeFix(offsetMeters: 1))

    await sut.advance(30)
    // Measured long before the last accepted fix: must not restart the countdown.
    try await sut.deliver(sut.makeFix(ageSeconds: 300, offsetMeters: 2))

    // 61 s after the last accepted fix.
    await sut.advance(31)
    #expect(sut.service.status == .dragging)
    #expect(sut.service.triggerReason == .gpsSignalLost)
  }

  // MARK: - Lifecycle

  @Test("Disarm cancels the countdown")
  func disarmCancelsTimer() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    await sut.advance(30)
    #expect(sut.service.isSignalUncertain)

    sut.service.disarm()
    #expect(!sut.service.isSignalUncertain)

    await sut.advance(120)
    #expect(sut.service.status == .dropped)
    #expect(sut.service.triggerReason == nil)
  }

  @Test("Clear cancels the countdown")
  func clearCancelsTimer() async throws {
    let sut = try await makeSUT()
    await sut.arm()
    sut.service.clear()

    await sut.advance(120)
    #expect(sut.service.status == .inactive)
    #expect(sut.service.triggerReason == nil)
  }

  @Test("A watch that is not armed never raises the silence alarm")
  func notArmedNeverRaisesAlarm() async throws {
    let sut = try await makeSUT()
    sut.service.drop(coordinate: sut.anchorCoordinate, radius: Measurement(value: 50, unit: .meters))
    await sut.settle()
    #expect(sut.service.status == .dropped)

    await sut.advance(300)
    #expect(sut.service.status == .dropped)
    #expect(!sut.service.isSignalUncertain)
  }

  @Test("The pending countdown does not keep the service alive")
  func taskIsReleasedWithTheService() async throws {
    weak var weakService: AnchorService?
    do {
      let sut = try await makeSUT()
      weakService = sut.service
      await sut.arm()
    }
    // The pending watchdog sleep must not retain the service (no retain cycle).
    try await waitFor { weakService == nil }
  }

  // MARK: - Unfiltered Stream While Armed

  @Test("Armed requests an unfiltered stream on the same monitoring session; disarm downgrades back to 1 m; clear releases it")
  func armedRequestsUnfilteredStreamAndDisarmDowngradesIt() async throws {
    let sut = try await makeSUT()
    sut.service.drop(coordinate: sut.anchorCoordinate, radius: Measurement(value: 50, unit: .meters))
    let token = try #require(sut.monitoring.requestedToken)
    #expect(token.distanceFilter == .distance(Measurement(value: 1.0, unit: .meters)))

    // Arming reuses the same session (no background token churn) and removes the filter.
    sut.service.arm(coordinate: sut.anchorCoordinate, radius: Measurement(value: 50, unit: .meters))
    #expect(sut.monitoring.startCallCount == 1)
    #expect(token.distanceFilter == .unfiltered)

    // Disarming releases `.unfiltered` immediately while keeping the 1 m dropped session alive.
    sut.service.disarm()
    #expect(!token.isInvalidated)
    #expect(sut.monitoring.startCallCount == 1)
    #expect(token.distanceFilter == .distance(Measurement(value: 1.0, unit: .meters)))

    // Weighing anchor (`clear()`) releases the background monitoring token completely.
    sut.service.clear()
    #expect(token.isInvalidated)
  }
}

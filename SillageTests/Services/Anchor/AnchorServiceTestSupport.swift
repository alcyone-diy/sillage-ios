//
//  AnchorServiceTestSupport.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Synchronization
import Testing
@testable import Sillage

@MainActor
enum AnchorServiceTestSupport {

  struct GPSTestError: Error {}

  /// Thread-safe wall and monotonic clock shared with `AnchorService` under test.
  final class MutableClock: Sendable {
    private struct State: Sendable {
      var date = Date(timeIntervalSince1970: 1_800_000_000)
      var instant = ContinuousClock.now
    }

    private let state = Mutex(State())

    var date: Date { state.withLock { $0.date } }
    var instant: ContinuousClock.Instant { state.withLock { $0.instant } }

    func advance(by duration: Duration) {
      state.withLock { state in
        state.date = state.date.addingTimeInterval(duration.timeInterval)
        state.instant = state.instant.advanced(by: duration)
      }
    }
  }

  /// Fixture for non-time-driven tests; keeps an internal frozen `TestClock` so background watchdogs
  /// and debounced persistence timers cannot fire spuriously under parallel simulator load.
  @MainActor
  struct Fixture {
    let service: AnchorService
    let gps: MockPositioningService
    let prefs: MockPreferencesService
    let notifications: MockNotificationService
    let permissions: MockPermissionService
    let monitoring: MockBackgroundMonitoringService
    let stateStore: MockAnchorStateStore
    let audio: MockAlarmAudioService

    func cleanup() {
      service.stopSetupLocationUpdates()
      service.clear()
    }
  }

  /// Fixture with fully synchronized virtual wall clock, monotonic clock, and `TestClock`.
  @MainActor
  struct ClockedFixture {
    let service: AnchorService
    let gps: MockPositioningService
    let prefs: MockPreferencesService
    let notifications: MockNotificationService
    let permissions: MockPermissionService
    let monitoring: MockBackgroundMonitoringService
    let stateStore: MockAnchorStateStore
    let audio: MockAlarmAudioService
    let clock: MutableClock
    let testClock: Clocks.TestClock<Duration>

    /// Delivers a fix through the GPS stream and waits until the service processes it.
    /// Each fix in a test must carry a distinct latitude so the wait predicate is unambiguous.
    func deliver(_ fix: NavigationFix) async throws {
      gps.simulateFix(fix)
      try await waitUntil { self.service.latestFix?.coordinate.latitude == fix.coordinate.latitude }
    }

    func settle() async {
      for _ in 0..<10 { await Task.yield() }
    }

    /// Advances virtual wall time, monotonic time, and `TestClock` sleepers together.
    func advance(by duration: Duration) async {
      await settle()
      clock.advance(by: duration)
      await testClock.advance(by: duration)
      await settle()
    }

    func makeFix(
      coordinate: CLLocationCoordinate2D,
      horizontalAccuracyMeters: Double,
      ageSeconds: TimeInterval = 0
    ) -> NavigationFix {
      AnchorServiceTestSupport.makeFix(
        coordinate: coordinate,
        horizontalAccuracyMeters: horizontalAccuracyMeters,
        timestamp: clock.date.addingTimeInterval(-ageSeconds)
      )
    }

    func makeClockedFix(
      latitude: Double,
      longitude: Double = -2.0,
      horizontalAccuracyMeters: Double = 5.0,
      ageSeconds: TimeInterval
    ) -> NavigationFix {
      makeFix(
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
        horizontalAccuracyMeters: horizontalAccuracyMeters,
        ageSeconds: ageSeconds
      )
    }

    func cleanup() {
      service.stopSetupLocationUpdates()
      service.clear()
    }
  }

  static func makeFixture(
    stateStore: MockAnchorStateStore? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) -> Fixture {
    let gps = MockPositioningService()
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let notifications = MockNotificationService()
    let permissions = MockPermissionService()
    let monitoring = MockBackgroundMonitoringService()
    let resolvedStore = stateStore ?? MockAnchorStateStore()
    let audio = MockAlarmAudioService()
    let frozenClock = Clocks.TestClock<Duration>()

    let service = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: monitoring,
      alarmAudioService: audio,
      stateStore: resolvedStore,
      clock: frozenClock
    )

    if stateStore == nil {
      #expect(!gps.isSubscribed, sourceLocation: sourceLocation)
    }

    return Fixture(
      service: service,
      gps: gps,
      prefs: prefs,
      notifications: notifications,
      permissions: permissions,
      monitoring: monitoring,
      stateStore: resolvedStore,
      audio: audio
    )
  }

  static func makeClockedFixture(
    stateStore: MockAnchorStateStore? = nil,
    degradedAlertDelay: Duration = AnchorWatchTimingConfig.defaultDegradedAlertDelay,
    sourceLocation: SourceLocation = #_sourceLocation
  ) -> ClockedFixture {
    let gps = MockPositioningService()
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let notifications = MockNotificationService()
    let permissions = MockPermissionService()
    let monitoring = MockBackgroundMonitoringService()
    let resolvedStore = stateStore ?? MockAnchorStateStore()
    let audio = MockAlarmAudioService()
    let clock = MutableClock()
    let testClock = Clocks.TestClock<Duration>()

    let service = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: monitoring,
      alarmAudioService: audio,
      stateStore: resolvedStore,
      degradedAlertDelay: degradedAlertDelay,
      clock: testClock,
      now: { clock.date },
      monotonicNow: { clock.instant }
    )

    if stateStore == nil {
      #expect(!gps.isSubscribed, sourceLocation: sourceLocation)
    }

    return ClockedFixture(
      service: service,
      gps: gps,
      prefs: prefs,
      notifications: notifications,
      permissions: permissions,
      monitoring: monitoring,
      stateStore: resolvedStore,
      audio: audio,
      clock: clock,
      testClock: testClock
    )
  }

  static func makeFix(
    coordinate: CLLocationCoordinate2D,
    horizontalAccuracyMeters: Double,
    timestamp: Date = Date()
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: horizontalAccuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }
}

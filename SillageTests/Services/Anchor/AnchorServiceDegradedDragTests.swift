//
//  AnchorServiceDegradedDragTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Synchronization
import Testing
@testable import Sillage

/// Cross-layer safety tests verifying the real `CoreLocationPositioningService -> AnchorService -> AnchorEvaluator`
/// chain for radii > 100 m, where `CoreLocationPositioningService` classifies fixes with `horizontalAccuracy > 50 m`
/// as `.degraded` while `AnchorEvaluator.requiredAccuracy(for: radius) = radius / 2` still trusts the fix.
///
/// Safety invariants (`SAFETY_INVARIANTS.md` §0, §1): No silent dead zone & no silent visible drag,
/// no false auto-resolution on degraded GPS data, and no spurious secondary notifications.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct AnchorServiceDegradedDragTests {

  private final class AtomicDate: Sendable {
    private let storage: Mutex<Date>

    init(_ initial: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
      self.storage = Mutex(initial)
    }

    var current: Date {
      storage.withLock { $0 }
    }

    @discardableResult
    func advance(by seconds: TimeInterval) -> Date {
      storage.withLock { date in
        date = date.addingTimeInterval(seconds)
        return date
      }
    }
  }

  @MainActor
  private final class RealChainSUT {
    let positioning: CoreLocationPositioningService
    let notifications = MockNotificationService()
    let audio = MockAlarmAudioService()
    let clock = TestClock<Duration>()
    let currentDate = AtomicDate()
    let service: AnchorService
    let anchorCoordinate = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)

    init(positioning: CoreLocationPositioningService) {
      self.positioning = positioning
      let prefs = MockPreferencesService()
      prefs.clearAll()
      let date = currentDate
      self.service = AnchorService(
        positioningService: positioning,
        preferencesService: prefs,
        notificationService: notifications,
        permissionService: MockPermissionService(),
        backgroundMonitoringService: MockBackgroundMonitoringService(),
        alarmAudioService: audio,
        stateStore: MockAnchorStateStore(),
        degradedAlertDelay: .seconds(2),
        clock: clock,
        now: { date.current }
      )
    }

    static func makeSettledPositioning() async -> CoreLocationPositioningService {
      let positioning = CoreLocationPositioningService(initialAccuracyMode: .best)
      var authIterator = positioning.authorizationStatusStream.makeAsyncIterator()
      _ = await authIterator.next()
      return positioning
    }

    static func makeSettled() async -> RealChainSUT {
      let positioning = await makeSettledPositioning()
      return RealChainSUT(positioning: positioning)
    }

    func arm(radiusMeters: Double) async {
      service.arm(
        coordinate: anchorCoordinate,
        radius: Measurement(value: radiusMeters, unit: .meters)
      )
      await Task.yield()
    }

    func advance(seconds: Double) async {
      for _ in 0..<5 { await Task.yield() }
      currentDate.advance(by: seconds)
      await clock.advance(by: .seconds(seconds))
      for _ in 0..<5 { await Task.yield() }
    }

    func deliverLocation(
      distanceMeters: Double,
      horizontalAccuracyMeters: Double
    ) async throws {
      let coordinate: CLLocationCoordinate2D
      if distanceMeters == 0 {
        coordinate = anchorCoordinate
      } else {
        coordinate = try #require(
          anchorCoordinate.greatCircleCoordinate(
            atDistance: Measurement(value: distanceMeters, unit: .meters),
            bearing: Measurement(value: 0.0, unit: .degrees)
          )
        )
      }
      // Advance timestamp by 1 ms so each delivered fix is uniquely observable in `service.latestFix`.
      let timestamp = currentDate.advance(by: 0.001)
      let location = CLLocation(
        coordinate: coordinate,
        altitude: 0,
        horizontalAccuracy: horizontalAccuracyMeters,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: 0.0,
        speedAccuracy: 0.5,
        timestamp: timestamp
      )
      positioning.processLocation(location)
      await Task.yield()
      try await waitUntil {
        self.service.latestFix?.timestamp == timestamp
      }
    }
  }

  // MARK: - Large-Radius Degraded Drag Detection

  @Test("Radius 150 m with 60 m degraded fix outside circle triggers immediate distanceExceeded alarm")
  func largeRadiusDegradedFixOutsideCircleTriggersImmediateDistanceAlarm() async throws {
    let sut = await RealChainSUT.makeSettled()
    defer { sut.service.clear() }

    await sut.arm(radiusMeters: 150.0)

    // 60 m > 50 m (CoreLocationPositioningService emits .degraded),
    // but 60 m <= 75 m (AnchorEvaluator.requiredAccuracy(for: 150 m)).
    try await sut.deliverLocation(distanceMeters: 300.0, horizontalAccuracyMeters: 60.0)

    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isSensorDegraded == true)
    #expect(sut.audio.startSirenCallCount == 1)
    #expect(sut.audio.isPlaying == true)

    guard case .distanceExceeded(let distance, let radius) = sut.service.alarmReason else {
      Issue.record("Expected .distanceExceeded, got \(String(describing: sut.service.alarmReason))")
      return
    }
    #expect(distance.converted(to: .meters).value > 295.0)
    #expect(radius == Measurement(value: 150.0, unit: .meters))

    // Only the dragging notification should fire; no secondary degraded notification should follow.
    try await waitUntil { !sut.notifications.sentNotifications.isEmpty }
    await sut.advance(seconds: 5.0)
    #expect(sut.notifications.sentNotifications.count == 1)
    #expect(sut.notifications.sentNotifications.first?.identifier == NotificationIntent.anchorDragging.rawValue)
  }

  @Test("Dragging after degraded debounce elapses inside circle triggers distanceExceeded without prior false alarm")
  func draggingAfterElapsedDegradedWindowTriggersDistanceExceeded() async throws {
    let sut = await RealChainSUT.makeSettled()
    defer { sut.service.clear() }

    await sut.arm(radiusMeters: 150.0)

    // 1. Vessel inside circle with 60 m degraded accuracy (<= 75 m required) -> stays armed past 2 s with no alert.
    try await sut.deliverLocation(distanceMeters: 15.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.status == .armed)
    #expect(sut.service.isSensorDegraded == true)
    #expect(sut.audio.startSirenCallCount == 0)

    await sut.advance(seconds: 2.0)
    #expect(sut.service.status == .armed)
    #expect(sut.audio.startSirenCallCount == 0)
    #expect(sut.notifications.sentNotifications.isEmpty)

    // 2. Vessel drags to 300 m while GPS accuracy remains 60 m (still <= 75 m required accuracy).
    try await sut.deliverLocation(distanceMeters: 300.0, horizontalAccuracyMeters: 60.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }

    #expect(sut.service.status.isAlarm)
    #expect(sut.audio.startSirenCallCount == 1)
    #expect(sut.audio.isPlaying == true)
    if case .distanceExceeded(let distance, let radius) = sut.service.alarmReason {
      #expect(distance.converted(to: .meters).value > 295.0)
      #expect(radius == Measurement(value: 150.0, unit: .meters))
    } else {
      Issue.record("Expected .distanceExceeded, got \(String(describing: sut.service.alarmReason))")
    }
    #expect(sut.notifications.sentNotifications.map(\.identifier) == [NotificationIntent.anchorDragging.rawValue])
  }

  @Test("Dragging during the 2 s degraded debounce window triggers immediately with a single notification")
  func draggingDuringDegradedDebounceTriggersImmediately() async throws {
    let sut = await RealChainSUT.makeSettled()
    defer { sut.service.clear() }

    await sut.arm(radiusMeters: 150.0)

    // Enter degraded debounce inside circle.
    try await sut.deliverLocation(distanceMeters: 20.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.status == .armed)
    #expect(sut.service.isSensorDegraded == true)

    // 1 s later (still inside 2 s debounce), vessel drags outside 150 m radius.
    await sut.advance(seconds: 1.0)
    try await sut.deliverLocation(distanceMeters: 220.0, horizontalAccuracyMeters: 60.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }

    #expect(sut.service.status.isAlarm)
    #expect(sut.audio.startSirenCallCount == 1)
    if case .distanceExceeded = sut.service.alarmReason {
      // Expected
    } else {
      Issue.record("Expected .distanceExceeded, got \(String(describing: sut.service.alarmReason))")
    }

    // Advance past the original 2 s debounce deadline: no duplicate or secondary notification fires.
    await sut.advance(seconds: 3.0)
    #expect(sut.notifications.sentNotifications.map(\.identifier) == [NotificationIntent.anchorDragging.rawValue])
  }

  @Test("Degraded fixes during active drag preserve distanceExceeded, track peaks, and never trigger a secondary notification")
  func degradedFixDuringActiveDraggingAlarmNeverTriggersSecondaryNotification() async throws {
    let sut = await RealChainSUT.makeSettled()
    defer { sut.service.clear() }

    await sut.arm(radiusMeters: 150.0)

    // 1. Trigger dragging alarm on an active fix outside the circle.
    try await sut.deliverLocation(distanceMeters: 220.0, horizontalAccuracyMeters: 10.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    #expect(sut.service.status.isAlarm)
    #expect(sut.audio.startSirenCallCount == 1)

    // 2. Degraded fix (60 m > 50 m, <= 75 m required) updates peak distance to 230 m with NO secondary notification.
    try await sut.deliverLocation(distanceMeters: 230.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.isSensorDegraded == true)
    await sut.advance(seconds: 3.0)

    let peakAfter60 = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(peakAfter60.converted(to: .meters).value - 230.0) < 1.0)

    // 3. Even when accuracy worsens to 120 m (> 75 m required), confirmed drag must NEVER downgrade to
    //    `.poorAccuracy`, must keep peak distance at 230 m (ignoring untrustworthy 240 m), track max accuracy 120 m,
    //    and send NO secondary notification.
    try await sut.deliverLocation(distanceMeters: 240.0, horizontalAccuracyMeters: 120.0)
    await sut.advance(seconds: 3.0)

    if case .distanceExceeded = sut.service.alarmReason {
      // Original drag reason preserved
    } else {
      Issue.record("Expected .distanceExceeded to remain active, got \(String(describing: sut.service.alarmReason))")
    }
    let peakAfter120 = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(peakAfter120.converted(to: .meters).value - 230.0) < 1.0)
    #expect(sut.service.alarmPeaks.maxAccuracy == Measurement(value: 120.0, unit: .meters))
    #expect(sut.audio.startSirenCallCount == 1)
    #expect(sut.notifications.sentNotifications.map(\.identifier) == [NotificationIntent.anchorDragging.rawValue])
  }

  @Test("No false auto-resolution: degraded fixes back inside circle never resolve a large-radius drag alarm")
  func degradedFixesInsideCircleNeverAutoResolveLargeRadiusDrag() async throws {
    let sut = await RealChainSUT.makeSettled()
    defer { sut.service.clear() }

    await sut.arm(radiusMeters: 150.0)

    try await sut.deliverLocation(distanceMeters: 300.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.status.isAlarm)

    // Even 10 consecutive degraded fixes (60 m <= 75 m) inside the circle must never auto-resolve.
    for _ in 0..<10 {
      try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 60.0)
    }
    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isSensorDegraded == true)
    #expect(sut.audio.isPlaying == true)

    // Only sustained accurate active fixes (<= 50 m and <= radius / 2) inside the circle resolve the alarm.
    for _ in 0..<AnchorService.fixesInsideCircleToResolve {
      try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 10.0)
    }
    #expect(sut.service.status == .armed)
    #expect(sut.service.isSensorDegraded == false)
    #expect(sut.audio.isPlaying == false)
  }

  // MARK: - Cross-Layer Threshold Matrix (Real CoreLocationPositioningService -> AnchorService)

  @Test(
    "Cross-layer invariant matrix: zero silent dead zone across all (radius, accuracy) regimes when outside circle",
    arguments: [50.0, 100.0, 150.0, 300.0, 500.0]
  )
  func crossLayerNoSilentDeadZoneMatrix(radius: Double) async throws {
    let positioning = await RealChainSUT.makeSettledPositioning()
    let accuraciesMeters: [Double] = [5.0, 25.0, 26.0, 50.0, 51.0, 60.0, 75.0, 76.0, 150.0, 250.0, 251.0]
    let requiredAccuracy = radius / 2.0

    for accuracy in accuraciesMeters {
      let sut = RealChainSUT(positioning: positioning)
      defer { sut.service.clear() }

      await sut.arm(radiusMeters: radius)
      try await sut.deliverLocation(
        distanceMeters: radius + 50.0,
        horizontalAccuracyMeters: accuracy
      )

      if accuracy <= requiredAccuracy {
        // Accurate enough for this radius (whether <= 50 m active or > 50 m degraded):
        // distanceExceeded must fire immediately with zero debounce delay.
        #expect(
          sut.service.status.isAlarm,
          "radius=\(radius)m, accuracy=\(accuracy)m must trigger immediate drag alarm"
        )
        if case .distanceExceeded = sut.service.alarmReason {
          // Expected
        } else {
          Issue.record("radius=\(radius)m, accuracy=\(accuracy)m expected .distanceExceeded, got \(String(describing: sut.service.alarmReason))")
        }
        #expect(sut.audio.startSirenCallCount == 1)
      } else {
        // Exceeds requiredAccuracy: active (> 25 m / <= 50 m) fires immediately; degraded (> 50 m) fires after 2 s debounce.
        if accuracy > 50.0 {
          #expect(sut.service.status == .armed, "radius=\(radius)m, accuracy=\(accuracy)m should debounce degraded poorAccuracy")
          await sut.advance(seconds: 2.0)
          try await waitUntil { sut.service.status.isAlarm }
        }
        #expect(
          sut.service.status.isAlarm,
          "radius=\(radius)m, accuracy=\(accuracy)m must trigger poorAccuracy alarm (no silent dead zone)"
        )
        if case .poorAccuracy = sut.service.alarmReason {
          // Expected
        } else {
          Issue.record("radius=\(radius)m, accuracy=\(accuracy)m expected .poorAccuracy, got \(String(describing: sut.service.alarmReason))")
        }
        #expect(sut.audio.startSirenCallCount == 1)
      }
    }
  }
}

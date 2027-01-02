//
//  AnchorServiceDegradedGPSTests.swift
//  Alcyone Sillage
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
@Suite("AnchorService Degraded GPS Debounce Tests")
struct AnchorServiceDegradedGPSTests {

  @Test("Degraded GPS debounces and cancels without alarming if signal recovers before delay")
  func degradedGPS_debouncesAndCancelsOnRecovery() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.advance(by: .milliseconds(1_500))

    // Must NOT trigger immediate dragging/poorAccuracy alarm during 2 s debounce window
    #expect(fixture.service.status == .armed)
    #expect(fixture.audio.startSirenCallCount == 0)
    #expect(fixture.notifications.sentNotifications.isEmpty)

    // Recover before debounce expires
    fixture.gps.locationContinuation?.yield(
      .active(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0))
    )
    try await waitUntil { !fixture.service.isSensorDegraded }
    await fixture.advance(by: .seconds(2))

    #expect(fixture.service.status == .armed)
    #expect(fixture.audio.startSirenCallCount == 0)
    #expect(fixture.notifications.sentNotifications.isEmpty)
  }

  @Test("Sustained degraded GPS triggers poorAccuracy after delay without duplicate notifications")
  func degradedGPS_triggersPoorAccuracyAfterDelay_withoutDuplicateNotification() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.advance(by: .seconds(2))
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }
    await fixture.advance(by: .seconds(2))

    #expect(fixture.audio.startSirenCallCount == 1)
    #expect(fixture.notifications.sentNotifications.count == 1)
    #expect(fixture.notifications.sentNotifications.first?.identifier == NotificationIntent.anchorDragging.rawValue)
    if case .poorAccuracy(let acc, let req) = fixture.service.alarmReason {
      #expect(acc.value == 65.0)
      #expect(req.value == 25.0)
    } else {
      Issue.record("Expected .poorAccuracy alarm reason, got \(String(describing: fixture.service.alarmReason))")
    }
  }

  @Test("Degraded GPS within requiredAccuracy inside a large radius stays armed without notification")
  func degradedGPS_largeRadiusInsideCircle_staysArmedWithoutCriticalNotification() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    // Radius 150 m -> requiredAccuracy 75 m; 65 m accuracy stays within requiredAccuracy while inside circle
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.advance(by: .seconds(3))

    #expect(fixture.service.status == .armed)
    #expect(fixture.service.isSensorDegraded)
    #expect(fixture.audio.startSirenCallCount == 0)
    #expect(fixture.notifications.sentNotifications.isEmpty)
  }

  @Test("Pending degraded GPS timer is cancelled by clear()")
  func degradedGPS_cancelledByClear() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.settle()

    fixture.service.clear()
    await fixture.advance(by: .seconds(3))

    #expect(fixture.service.status == .inactive)
    #expect(fixture.notifications.sentNotifications.isEmpty)
  }

  @Test("GPS .lost cancels pending degraded debounce timer and sends a single signal-loss alarm")
  func degradedGPS_cancelsPendingTimerOnLost() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.settle()

    fixture.gps.locationContinuation?.yield(.lost(AnchorServiceTestSupport.GPSTestError()))
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }
    await fixture.advance(by: .seconds(3))

    #expect(fixture.notifications.sentNotifications.count == 1)
    #expect(fixture.notifications.sentNotifications.first?.identifier == NotificationIntent.anchorDragging.rawValue)
    #expect(fixture.service.status == .alarm(reason: .gpsSignalLost))
  }

  @Test("Worsening degraded accuracy after debounce triggers poorAccuracy and never auto-resolves while degraded")
  func degradedGPS_worseningAccuracyAfterDebounce_triggersPoorAccuracyAlarm() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture(degradedAlertDelay: .seconds(2))
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    // Radius 150 m -> requiredAccuracy 75 m
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    // 1. Enter .degraded with 65 m accuracy (<= 75 m requiredAccuracy) inside circle -> stays armed, no notification
    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.isSensorDegraded }
    await fixture.advance(by: .seconds(3))
    #expect(fixture.service.status == .armed)
    #expect(fixture.notifications.sentNotifications.isEmpty)

    // 2. Subsequent .degraded fix worsens to 120 m (> 75 m requiredAccuracy) -> triggers .poorAccuracy immediately
    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 120.0))
    )
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }

    #expect(fixture.audio.startSirenCallCount == 1)
    #expect(fixture.notifications.sentNotifications.last?.identifier == NotificationIntent.anchorDragging.rawValue)
    if case .poorAccuracy(let acc, let req) = fixture.service.alarmReason {
      #expect(acc.value == 120.0)
      #expect(req.value == 75.0)
    } else {
      Issue.record("Expected .poorAccuracy alarm reason, got \(String(describing: fixture.service.alarmReason))")
    }

    // 3. Degraded fix back <= 75 m inside circle must NOT auto-resolve while still .degraded
    fixture.gps.locationContinuation?.yield(
      .degraded(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { fixture.service.gpsAccuracy?.value == 65.0 }
    await fixture.advance(by: .seconds(1))
    #expect(fixture.service.status.isAlarm)
    #expect(fixture.service.isSensorDegraded)

    // 4. Reliable .active fix inside circle auto-resolves
    for _ in 0..<AnchorService.fixesInsideCircleToResolve {
      fixture.gps.locationContinuation?.yield(
        .active(fixture.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0))
      )
    }
    try await waitUntil { fixture.service.status == .armed }
    #expect(!fixture.service.isSensorDegraded)
  }
}

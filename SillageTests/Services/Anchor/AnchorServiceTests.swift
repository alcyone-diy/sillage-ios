//
//  AnchorServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("AnchorService Alarm, Hysteresis & Audio Tests")
struct AnchorServiceTests {

  // MARK: - Alarm Triggers

  @Test("Invalid accuracy (-1 m) while armed triggers gpsSignalLost alarm")
  func triggersAlarm_InvalidAccuracy_MinusOne() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    // Simulate a fix with INVALID accuracy (-1) while armed
    let badFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0),
      horizontalAccuracyMeters: -1.0
    )

    fixture.gps.simulateFix(badFix)
    try await waitUntil { fixture.service.status.isAlarm }

    #expect(fixture.service.status == .alarm(reason: .gpsSignalLost))
  }

  @Test("Active fix exceeding radius / 2 accuracy while armed triggers poorAccuracy alarm")
  func triggersAlarm_PoorAccuracy() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    // Simulate a fix with DEGRADED accuracy (> 25 m) while armed
    let degradedFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0),
      horizontalAccuracyMeters: 26.0
    )

    fixture.gps.simulateFix(degradedFix)
    try await waitUntil { fixture.service.status.isAlarm }

    #expect(fixture.service.status.isAlarm)
    if case .poorAccuracy(let acc, let req) = fixture.service.alarmReason {
      #expect(acc.value == 26.0)
      #expect(req.value == 25.0)
    } else {
      Issue.record("Expected .poorAccuracy alarm reason")
    }
  }

  @Test("Accurate fix outside guard radius triggers distanceExceeded alarm and notification")
  func triggersAlarm_ValidAccuracy() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    // Simulate a fix OUTSIDE the radius with VALID accuracy (<= 25 m)
    let validFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0), // ~111 m away
      horizontalAccuracyMeters: 10.0
    )

    fixture.gps.simulateFix(validFix)
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }

    #expect(fixture.service.status.isAlarm)
    if case .distanceExceeded(_, let rad) = fixture.service.alarmReason {
      #expect(rad.value == 50.0)
    } else {
      Issue.record("Expected .distanceExceeded alarm reason")
    }
    #expect(fixture.notifications.sentNotifications.count == 1)
    #expect(fixture.notifications.sentNotifications.first?.title == String(localized: "⚓️ DRAGGING ANCHOR!"))
    let body = try #require(fixture.notifications.sentNotifications.first?.body)
    let expectedRadius = Measurement(value: 50, unit: UnitLength.meters).marineAnchorDistanceFormatted()
    #expect(
      body.contains(expectedRadius),
      "Expected notification body '\(body)' to contain formatted radius '\(expectedRadius)'"
    )
  }

  @Test("GPS signal loss while armed triggers gpsSignalLost alarm")
  func triggersAlarm_GPSSignalLost() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    fixture.gps.locationContinuation?.yield(.lost(AnchorServiceTestSupport.GPSTestError()))
    try await waitUntil { fixture.service.status.isAlarm }

    #expect(fixture.service.status == .alarm(reason: .gpsSignalLost))
  }

  // MARK: - Silence & Auto-Resolution Hysteresis

  @Test("Silencing an alarm suppresses duplicate notifications and resets once vessel returns inside radius")
  func silenceAlarm_preventsNotifications_and_resetsOnReturn() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    let validFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0), // ~111 m away
      horizontalAccuracyMeters: 10.0
    )

    fixture.gps.simulateFix(validFix)
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }

    #expect(fixture.service.status.isAlarm)
    #expect(fixture.notifications.sentNotifications.count == 1)

    // Silence the alarm
    fixture.service.silenceAlarm()
    #expect(fixture.service.isMuted)

    // Simulate another fix outside the radius
    let furtherFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.002, longitude: -1.0),
      horizontalAccuracyMeters: 10.0
    )

    fixture.gps.simulateFix(furtherFix)
    try await waitUntil { (fixture.service.currentDistance?.value ?? 0) > 200.0 }

    // Notification must not trigger again because it is muted (and already alarming)
    #expect(fixture.service.status.isAlarm)
    #expect(fixture.notifications.sentNotifications.count == 1)

    // Return inside radius
    let returnFixCoord = CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0) // ~11 m away
    let returnFix = AnchorServiceTestSupport.makeFix(
      coordinate: returnFixCoord,
      horizontalAccuracyMeters: 10.0
    )

    // Hysteresis: fewer consecutive fixes inside the circle than required keep the alarm active.
    // Distinct timestamps so the wait below ends only once the last of these fixes has been processed.
    var lastReturnTimestamp = returnFix.timestamp
    for index in 1..<AnchorService.fixesInsideCircleToResolve {
      lastReturnTimestamp = returnFix.timestamp.addingTimeInterval(Double(index) * 0.001)
      fixture.gps.simulateFix(
        AnchorServiceTestSupport.makeFix(
          coordinate: returnFixCoord,
          horizontalAccuracyMeters: 10.0,
          timestamp: lastReturnTimestamp
        )
      )
    }
    let expectedTimestamp = lastReturnTimestamp
    try await waitUntil { fixture.service.latestFix?.timestamp == expectedTimestamp }
    #expect(fixture.service.status.isAlarm)

    fixture.gps.simulateFix(returnFix)
    try await waitUntil { fixture.service.status == .armed }

    #expect(fixture.service.status == .armed)
    #expect(!fixture.service.isMuted)

    // Go back outside
    fixture.gps.simulateFix(validFix)
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 2 }

    #expect(fixture.service.status.isAlarm)
    #expect(fixture.notifications.sentNotifications.count == 2)
  }

  @Test("silenceAlarm() while armed never pre-mutes or suppresses a future dragging alarm")
  func silenceAlarm_whenArmed_doesNotMuteOrSuppressFutureDragging() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .armed)
    #expect(!fixture.service.isMuted)

    // Simulate a late Lock Screen / notification silence tap arriving after auto-resolution or re-arming.
    fixture.service.silenceAlarm()

    #expect(!fixture.service.isMuted, "silenceAlarm() outside .alarm must never arm a hidden pre-mute")
    #expect(fixture.audio.stopSirenCallCount == 1, "Defensive siren stop should still execute")

    // A subsequent real dragging event must still trigger both siren and critical notification.
    let draggingFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0), // ~111 m away
      horizontalAccuracyMeters: 10.0
    )
    fixture.gps.simulateFix(draggingFix)
    try await waitUntil { fixture.service.status.isAlarm && fixture.notifications.sentNotifications.count == 1 }

    #expect(fixture.service.status.isAlarm)
    #expect(!fixture.service.isMuted)
    #expect(fixture.audio.startSirenCallCount == 1)
    #expect(fixture.audio.isPlaying)
    #expect(fixture.notifications.sentNotifications.count == 1)
  }

  @Test("A fix outside the guard circle resets the auto-resolution consecutive inside-fix count")
  func hysteresis_fixOutsideResetsInsideCount() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    let baseDate = Date()
    func makeOffsetFix(latitude: Double, at offset: TimeInterval) -> NavigationFix {
      AnchorServiceTestSupport.makeFix(
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -1.0),
        horizontalAccuracyMeters: 10.0,
        timestamp: baseDate.addingTimeInterval(offset)
      )
    }

    var offset: TimeInterval = 0
    func next() -> TimeInterval { offset += 0.001; return offset }

    fixture.gps.simulateFix(makeOffsetFix(latitude: 45.001, at: next())) // ~111 m: outside
    try await waitUntil { fixture.service.status.isAlarm }

    let required = AnchorService.fixesInsideCircleToResolve
    for _ in 1..<required {
      fixture.gps.simulateFix(makeOffsetFix(latitude: 45.0001, at: next())) // ~11 m: inside
    }
    let outside = makeOffsetFix(latitude: 45.001, at: next())
    fixture.gps.simulateFix(outside)
    try await waitUntil { fixture.service.latestFix?.timestamp == outside.timestamp }
    #expect(fixture.service.status.isAlarm)

    // The count restarted: one fewer than required still keeps the alarm.
    var lastInside = makeOffsetFix(latitude: 45.0001, at: next())
    for _ in 1..<required {
      lastInside = makeOffsetFix(latitude: 45.0001, at: next())
      fixture.gps.simulateFix(lastInside)
    }
    let lastInsideTimestamp = lastInside.timestamp
    try await waitUntil { fixture.service.latestFix?.timestamp == lastInsideTimestamp }
    #expect(fixture.service.status.isAlarm)

    fixture.gps.simulateFix(makeOffsetFix(latitude: 45.0001, at: next()))
    try await waitUntil { fixture.service.status == .armed }
  }

  // MARK: - Audio Session Preparation & Resume

  @Test("Arming and resuming an armed watch prepare audio session; resuming an alarm starts the siren")
  func armAndResumeArmedWatch_prepareAudioSession() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    #expect(fixture.audio.prepareAudioSessionCallCount == 0)

    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.audio.prepareAudioSessionCallCount == 0)

    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.audio.prepareAudioSessionCallCount == 1)

    let droppedStore = MockAnchorStateStore()
    droppedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .dropped
    )
    let droppedFixture = AnchorServiceTestSupport.makeFixture(stateStore: droppedStore)
    defer { droppedFixture.cleanup() }
    try await waitUntil { droppedFixture.gps.isSubscribed }
    #expect(droppedFixture.service.status == .dropped)
    #expect(droppedFixture.audio.prepareAudioSessionCallCount == 0)

    let persistedStore = MockAnchorStateStore()
    persistedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .armed
    )
    let resumedFixture = AnchorServiceTestSupport.makeFixture(stateStore: persistedStore)
    defer { resumedFixture.cleanup() }
    try await waitUntil { resumedFixture.gps.isSubscribed }

    #expect(resumedFixture.service.status == .armed)
    #expect(resumedFixture.audio.prepareAudioSessionCallCount == 1)
    #expect(resumedFixture.audio.startSirenCallCount == 0)

    let draggingStore = MockAnchorStateStore()
    draggingStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 75, unit: .meters),
          radius: Measurement(value: 50, unit: .meters)
        )
      )
    )
    let draggingFixture = AnchorServiceTestSupport.makeFixture(stateStore: draggingStore)
    defer { draggingFixture.cleanup() }
    try await waitUntil { draggingFixture.gps.isSubscribed }

    #expect(draggingFixture.service.status.isAlarm)
    #expect(draggingFixture.audio.prepareAudioSessionCallCount == 0)
    #expect(draggingFixture.audio.startSirenCallCount == 1)
    #expect(draggingFixture.audio.isPlaying)
  }
}

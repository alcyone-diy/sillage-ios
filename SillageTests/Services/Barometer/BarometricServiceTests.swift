//
//  BarometricServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Synchronization
import Testing
@testable import Sillage

private struct StubAltimeterError: Error, Sendable {}

private final class MutableDateBox: Sendable {
  let mutex: Mutex<Date>
  init(_ initial: Date) {
    self.mutex = Mutex(initial)
  }
  var value: Date {
    get { mutex.withLock { $0 } }
    set { mutex.withLock { $0 = newValue } }
  }
}

private final class QueuedDateBox: Sendable {
  private let state: Mutex<(dates: [Date], index: Int)>

  init(_ dates: [Date]) {
    self.state = Mutex((dates: dates, index: 0))
  }

  func next() -> Date {
    state.withLock { box in
      guard !box.dates.isEmpty else { return Date(timeIntervalSince1970: 0) }
      let idx = min(box.index, box.dates.count - 1)
      box.index += 1
      return box.dates[idx]
    }
  }
}

@MainActor
@Suite("Barometric Service Tests", .serialized)
struct BarometricServiceTests {

  private func makeService(
    altimeter: MockAltimeterProvider,
    barometerOffset: Measurement<UnitPressure> = Measurement(value: 0, unit: .hectopascals),
    now: Date = Date(timeIntervalSince1970: 1_700_000_000)
  ) throws -> BarometricService {
    let dbManager = try DatabaseManager.inMemory()
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { now })
    let preferences = MockPreferencesService()
    preferences.barometerOffset = barometerOffset
    let notifications = MockNotificationService()
    let permissions = PermissionService(
      positioningService: MockPositioningService(),
      notificationService: notifications
    )
    return BarometricService(
      historyStore: store,
      preferencesService: preferences,
      notificationService: notifications,
      permissionService: permissions,
      altimeter: altimeter,
      dateProvider: { now }
    )
  }

  @Test("Unavailable altimeter transitions sensorState to .degraded without starting updates")
  func testUnavailableAltimeterSetsDegradedState() throws {
    let altimeter = MockAltimeterProvider(isAvailable: false)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()

    #expect(service.sensorState == .degraded)
    #expect(altimeter.startCallCount == 0)
  }

  @Test("Pressure update transitions sensorState from .calibrating to .active and updates currentPressure")
  func testPressureUpdateTransitionsToActiveAndUpdatesPressure() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    #expect(service.sensorState == .calibrating)
    #expect(altimeter.startCallCount == 1)

    altimeter.emit(.pressure(Measurement(value: 101.325, unit: .kilopascals)))
    try await waitUntil { service.sensorState == .active }

    let pressureHPa = try #require(service.currentPressure?.converted(to: .hectopascals).value)
    #expect(abs(pressureHPa - 1013.25) < 0.001)
  }

  @Test("Failure update transitions sensorState to .degraded")
  func testFailureUpdateTransitionsToDegraded() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    #expect(service.sensorState == .calibrating)

    altimeter.emit(.failure(StubAltimeterError()))
    try await waitUntil { service.sensorState == .degraded }

    #expect(service.currentPressure == nil)
  }

  @Test("Stale callbacks delivered after stopUpdates are ignored via activeSessionID")
  func testStaleCallbacksAfterStopAreIgnored() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    altimeter.emit(.pressure(Measurement(value: 101.0, unit: .kilopascals)))
    try await waitUntil { service.sensorState == .active }
    let recordedPressure = try #require(service.currentPressure)

    service.stopUpdates()
    #expect(service.sensorState == .idle)
    #expect(altimeter.stopCallCount == 1)

    // Simulate in-flight background callbacks arriving after stopUpdates()
    altimeter.emitStale(.pressure(Measurement(value: 99.0, unit: .kilopascals)))
    altimeter.emitStale(.failure(StubAltimeterError()))

    // Allow any scheduled MainActor tasks to drain
    try await Task.sleep(for: .milliseconds(50))

    #expect(service.sensorState == .idle)
    #expect(service.currentPressure == recordedPressure)
  }

  @Test("Ring buffer maintains 120s sliding window, grows safely, and prevents floating-point drift")
  func testRingBufferSlidingWindowAndZeroDrift() {
    var buffer = BarometricSampleRingBuffer(initialCapacity: 16)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // Emit 2,400 samples (40 minutes at 1 Hz) alternating fractional values that induce IEEE-754 drift
    // without periodic exact re-summation.
    var lastAverage: Double = 0
    for second in 0..<2_400 {
      let pressure = second.isMultiple(of: 2) ? 1013.1 : 1013.3
      lastAverage = buffer.append(
        pressureHPa: pressure,
        at: t0.addingTimeInterval(Double(second)),
        windowDuration: 120
      )
    }

    // Window [2279..2399] inclusive (119s since last re-sum) stays tightly bounded
    let expected2399 = (61.0 * 1013.3 + 60.0 * 1013.1) / 121.0
    #expect(buffer.count == 121)
    #expect(abs(lastAverage - expected2399) < 1e-10)

    // At second = 2400 (exact 120s boundary), periodic exact re-summation resets the running sum
    // to match a fresh exact summation bit-for-bit (zero cumulative drift).
    let exactAverage2400 = buffer.append(
      pressureHPa: 1013.1,
      at: t0.addingTimeInterval(2_400),
      windowDuration: 120
    )
    let freshExactSum2400 = (2_280...2_400).reduce(0.0) { acc, second in
      acc + (second.isMultiple(of: 2) ? 1013.1 : 1013.3)
    }
    let expected2400 = freshExactSum2400 / 121.0
    #expect(buffer.count == 121)
    #expect(exactAverage2400 == expected2400)

    // Backwards clock jump to t=2350 must exclude pre-resync "future" entries (2351...2400)
    // and restore monotonic chronological ordering: kept [2280...2350] (71) + new 2350 (1) = 72.
    let jumpedAverage = buffer.append(
      pressureHPa: 1010.0,
      at: t0.addingTimeInterval(2_350),
      windowDuration: 120
    )
    #expect(jumpedAverage.isFinite)
    #expect(buffer.count == 72)

    // Subsequent tick at t=2475 (cutoff = 2355) must evict t=2350 and everything earlier without
    // any stale future entry (2351...2400) blocking front eviction.
    let postRecoveryAverage = buffer.append(
      pressureHPa: 1005.0,
      at: t0.addingTimeInterval(2_475),
      windowDuration: 120
    )
    #expect(buffer.count == 1)
    #expect(postRecoveryAverage == 1005.0)
  }

  @Test("Sample processor filters sub-deadband noise and aberrant readings without waking MainActor")
  func testSampleProcessorDeadbandAndAberrantFiltering() async throws {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let dbManager = try DatabaseManager.inMemory()
    let storeDateBox = MutableDateBox(t0)
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { storeDateBox.value })

    // Deterministic per-sample timestamps: t0 (initial), t0+1...t0+10 (10 sub-deadband),
    // t0+11 & t0+12 (2 aberrant readings), t0+131 (cutoff = t0+11 > t0+10, evicting all earlier samples).
    var sampleDates: [Date] = [t0]
    for step in 1...12 {
      sampleDates.append(t0.addingTimeInterval(Double(step)))
    }
    sampleDates.append(t0.addingTimeInterval(131))
    let queuedDates = QueuedDateBox(sampleDates)

    let processor = BarometricSampleProcessor(
      historyStore: store,
      initialOffset: Measurement(value: 0, unit: .hectopascals),
      dateProvider: { queuedDates.next() }
    )

    var receivedEvents: [BarometricProcessorEvent] = []
    let (stream, continuation) = AsyncStream<AltimeterUpdate>.makeStream(bufferingPolicy: .unbounded)
    await processor.startSession(
      sessionID: 1,
      stream: stream,
      initialOffset: Measurement(value: 0, unit: .hectopascals),
      offsetGeneration: 1,
      lastPublishedPressure: nil,
      onEvent: { event in
        receivedEvents.append(event)
      }
    )

    // First sample at t0: triggers sensorUpdate (.active + 1013.0) and initial trendUpdate
    continuation.yield(.pressure(Measurement(value: 1013.0, unit: .hectopascals)))
    try await waitUntil { receivedEvents.count == 2 }

    // 10 sub-deadband fluctuations (+0.02 hPa, -0.02 hPa) and 2 aberrant spikes (<800, >1100) within 120s
    for step in 1...10 {
      let delta = step.isMultiple(of: 2) ? 0.02 : -0.02
      continuation.yield(.pressure(Measurement(value: 1013.0 + delta, unit: .hectopascals)))
    }
    continuation.yield(.pressure(Measurement(value: 500.0, unit: .hectopascals)))
    continuation.yield(.pressure(Measurement(value: 1200.0, unit: .hectopascals)))

    // Advance past 120s beyond t0+10 so a single clear pressure jump (+1.0 hPa) crosses deadband and persists
    storeDateBox.value = t0.addingTimeInterval(131)
    continuation.yield(.pressure(Measurement(value: 1014.0, unit: .hectopascals)))
    try await waitUntil { receivedEvents.count == 4 }

    // Verify exact event types and values (all 10 sub-deadband and 2 aberrant samples produced ZERO wakeups)
    #expect(receivedEvents.count == 4)

    guard case .sensorUpdate(let s0, let state0, let p0) = receivedEvents[0] else {
      Issue.record("Expected initial sensorUpdate at index 0")
      return
    }
    #expect(s0 == 1)
    #expect(state0 == .active)
    #expect(abs((try #require(p0?.converted(to: .hectopascals).value)) - 1013.0) < 1e-9)

    guard case .trendUpdate(let s1, let snap1) = receivedEvents[1] else {
      Issue.record("Expected initial trendUpdate at index 1")
      return
    }
    #expect(s1 == 1)
    #expect(snap1.timestamp == t0)

    guard case .sensorUpdate(let s2, let state2, let p2) = receivedEvents[2] else {
      Issue.record("Expected deadband sensorUpdate at index 2")
      return
    }
    #expect(s2 == 1)
    #expect(state2 == nil)
    #expect(abs((try #require(p2?.converted(to: .hectopascals).value)) - 1014.0) < 1e-9)

    guard case .trendUpdate(let s3, let snap3) = receivedEvents[3] else {
      Issue.record("Expected 120s persistence trendUpdate at index 3")
      return
    }
    #expect(s3 == 1)
    #expect(snap3.timestamp == t0.addingTimeInterval(131))

    continuation.finish()
    await processor.stopSession(sessionID: 2)
  }

  @Test("Sample processor resumes persistence and trend updates immediately after backwards clock jump")
  func testSampleProcessorDoesNotStallPersistenceOnBackwardsClockJump() async throws {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let jumpedBack = t0.addingTimeInterval(-600)
    let dbManager = try DatabaseManager.inMemory()
    let storeDateBox = MutableDateBox(t0)
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { storeDateBox.value })
    let queuedDates = QueuedDateBox([t0, jumpedBack])

    let processor = BarometricSampleProcessor(
      historyStore: store,
      initialOffset: Measurement(value: 0, unit: .hectopascals),
      dateProvider: { queuedDates.next() }
    )

    var receivedEvents: [BarometricProcessorEvent] = []
    let (stream, continuation) = AsyncStream<AltimeterUpdate>.makeStream(bufferingPolicy: .unbounded)
    await processor.startSession(
      sessionID: 1,
      stream: stream,
      initialOffset: Measurement(value: 0, unit: .hectopascals),
      offsetGeneration: 1,
      lastPublishedPressure: nil,
      onEvent: { event in
        receivedEvents.append(event)
      }
    )

    continuation.yield(.pressure(Measurement(value: 1018.0, unit: .hectopascals)))
    try await waitUntil { receivedEvents.count == 2 }

    storeDateBox.value = jumpedBack
    continuation.yield(.pressure(Measurement(value: 1014.0, unit: .hectopascals)))
    try await waitUntil { receivedEvents.count == 4 }

    guard case .trendUpdate(_, let snap) = receivedEvents[3] else {
      Issue.record("Expected trendUpdate after backwards clock jump")
      return
    }
    #expect(snap.timestamp == jumpedBack)

    continuation.finish()
    await processor.stopSession(sessionID: 2)
  }

  @Test("Dynamic barometerOffset updates and weather alarms fire immediately on persistence window")
  func testDynamicOffsetAndWeatherAlarmTrigger() async throws {
    let nowBox = MutableDateBox(Date(timeIntervalSince1970: 1_700_000_000))
    let dbManager = try DatabaseManager.inMemory()
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { nowBox.value })

    // Seed a 3-hour peak at 1018.0 hPa so a drop to 1014.0 hPa (-4.0 hPa) triggers .gale under .medium sensitivity
    let t0 = nowBox.value
    await store.add(
      reading: BarometricReading(
        timestamp: t0.addingTimeInterval(-3 * 3600),
        pressure: Measurement(value: 1018.0, unit: .hectopascals)
      )
    )
    await store.add(
      reading: BarometricReading(
        timestamp: t0.addingTimeInterval(-1800),
        pressure: Measurement(value: 1016.0, unit: .hectopascals)
      )
    )

    let preferences = MockPreferencesService()
    preferences.isBaroAlarmEnabled = true
    preferences.baroAlarmSensitivity = .medium
    preferences.barometerOffset = Measurement(value: 0, unit: .hectopascals)

    let notifications = MockNotificationService()
    let permissions = PermissionService(
      positioningService: MockPositioningService(),
      notificationService: notifications
    )
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = BarometricService(
      historyStore: store,
      preferencesService: preferences,
      notificationService: notifications,
      permissionService: permissions,
      altimeter: altimeter,
      dateProvider: { nowBox.value }
    )

    service.startUpdates()
    altimeter.emit(.pressure(Measurement(value: 1014.0, unit: .hectopascals)))

    try await waitUntil { service.activeAlarm == .gale && service.trend3Hours != nil }
    #expect(service.activeAlarm == .gale)
    #expect(service.lastHistoryUpdate == t0)

    // Update barometer offset dynamically and deterministically await observation propagation
    preferences.barometerOffset = Measurement(value: 2.0, unit: .hectopascals)
    await service.waitForPendingOffsetSync()
    nowBox.value = t0.addingTimeInterval(130)
    altimeter.emit(.pressure(Measurement(value: 1014.0, unit: .hectopascals)))

    try await waitUntil {
      guard let hPa = service.currentPressure?.converted(to: .hectopascals).value else { return false }
      return abs(hPa - 1016.0) < 0.01
    }

    service.stopUpdates()
  }
}

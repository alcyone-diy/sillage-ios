//
//  TrackSessionTelemetryTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-24.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import CoreLocation
@testable import Sillage

@Suite("Track Session Telemetry Tests")
@MainActor
struct TrackSessionTelemetryTests {
  
  @Test("Initial state")
  func testInit() throws {
    let telemetry = TrackSessionTelemetry()
    #expect(telemetry.startTime == nil)
    #expect(telemetry.lastTimeUpdated == nil)
    #expect(telemetry.totalDistanceOverGround == nil)
    #expect(telemetry.totalDuration == nil)
    #expect(telemetry.geographicBoundingBox == nil)
    #expect(telemetry.maxSpeedOverGround == nil)
    #expect(telemetry.segmentIndex == nil)
    #expect(telemetry.totalPointCount == 0)
    #expect(telemetry.lastRecordedNavigationFix == nil)
    #expect(telemetry.lastReceivedNavigationFix == nil)
  }
  
  @Test("Start telemetry")
  func testStart() throws {
    var telemetry = TrackSessionTelemetry()
    telemetry.start()
    #expect(telemetry.startTime == nil)
    #expect(telemetry.lastTimeUpdated == nil)
    #expect(telemetry.totalDistanceOverGround == nil)
    #expect(telemetry.totalDuration == nil)
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == nil)
    #expect(telemetry.segmentIndex == nil)
    #expect(telemetry.totalPointCount == 0)
    #expect(telemetry.lastRecordedNavigationFix == nil)
    #expect(telemetry.lastReceivedNavigationFix == nil)
    
    let activeTotalDuration = telemetry.activeTotalDuration()
    #expect(activeTotalDuration == nil)
  }
  
  @Test("First fix")
  func testFirstFix() throws {
    var telemetry = TrackSessionTelemetry()
    telemetry.start()
    
    let fix = makeMockFix(timestamp: Date(timeIntervalSince1970: 1000))
    let startMonotonicTime = ContinuousClock().now
    try telemetry.process(fix: fix, filters: .default, now: startMonotonicTime)
    #expect(telemetry.startTime == fix.timestamp)
    #expect(telemetry.lastTimeUpdated == fix.timestamp)
    #expect(telemetry.totalDistanceOverGround?.value == 0)
    #expect(telemetry.totalDuration == .seconds(0))
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == startMonotonicTime)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 1)
    #expect(telemetry.lastRecordedNavigationFix == fix)
    #expect(telemetry.lastReceivedNavigationFix == fix)
  }

  @Test("Second fix")
  func testSecondFix() throws {
    let filters = TrackFilters.default
    let fix1Timestamp: Double = 1000
    let startMonotonicTime = ContinuousClock().now
    var telemetry: TrackSessionTelemetry
    
    // Start with fix1.
    let fix1: NavigationFix
    (telemetry, fix1) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))

    // Second fix.
    let durationForSecondFix = TimeInterval(10)
    let fix2 = makeMockFix(
      longitude: -2.15,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + durationForSecondFix)
    )
    let simulatedFutureNow = startMonotonicTime.advanced(by: .seconds(10))
    try telemetry.process(fix: fix2, filters: filters, now: simulatedFutureNow)
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.lastTimeUpdated == fix2.timestamp)
    #expect(telemetry.totalDistanceOverGround != nil)
    if let distance = telemetry.totalDistanceOverGround {
      #expect(distance.converted(to: .meters).value > 0)
    }
    #expect(telemetry.totalDuration?.components.seconds == Int64(durationForSecondFix))
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == simulatedFutureNow)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 2)
    #expect(telemetry.lastRecordedNavigationFix == fix2)
    #expect(telemetry.lastReceivedNavigationFix == fix2)
  }

  @Test("Stop after second fix")
  func testStopAfterSecondFix() throws {
    let filters = TrackFilters.default
    let fix1Timestamp: Double = 1000
    let startMonotonicTime = ContinuousClock().now
    var telemetry: TrackSessionTelemetry
    
    // Start with fix1.
    let fix1: NavigationFix
    (telemetry, fix1) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))

    // Second fix.
    let durationForSecondFix = TimeInterval(10)
    let fix2 = makeMockFix(
      longitude: -2.15,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + durationForSecondFix)
    )
    let simulatedFutureNow = startMonotonicTime.advanced(by: .seconds(10))
    try telemetry.process(fix: fix2, filters: filters, now: simulatedFutureNow)
    
    // Stop
    let lastFix = telemetry.stop()
    #expect(lastFix == nil)
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.lastTimeUpdated == fix2.timestamp)
    #expect(telemetry.totalDistanceOverGround != nil)
    if let distance = telemetry.totalDistanceOverGround {
      #expect(distance.converted(to: .meters).value > 0)
    }
    #expect(telemetry.totalDuration?.components.seconds == Int64(durationForSecondFix))
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == nil)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 2)
    #expect(telemetry.lastRecordedNavigationFix == fix2)
    #expect(telemetry.lastReceivedNavigationFix == fix2)
  }

  @Test("Second fix ignored")
  func testSecondFixIgnored() throws {
    let filters = TrackFilters.default
    let fix1Timestamp: Double = 1000
    let startMonotonicTime = ContinuousClock().now
    var telemetry: TrackSessionTelemetry

    // Start with fix1.
    let fix1: NavigationFix
    (telemetry, fix1) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))

    // Second fix.
    let durationForSecondFix = TimeInterval(10)
    let fix2 = makeMockFix(
      timestamp: Date(timeIntervalSince1970:fix1Timestamp + durationForSecondFix)
    )
    let simulatedFutureNow = startMonotonicTime.advanced(by: .seconds(10))
    let outcome = try telemetry.process(fix: fix2, filters: filters, now: simulatedFutureNow)
    #expect(outcome == .filteredOut)
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.lastTimeUpdated == fix1.timestamp)
    #expect(telemetry.totalDistanceOverGround?.value == 0)
    #expect(telemetry.totalDuration?.components.seconds == 0)
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == startMonotonicTime)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 1)
    #expect(telemetry.lastReceivedNavigationFix == fix2)
    #expect(telemetry.lastRecordedNavigationFix == fix1)
  }

  @Test("Stop after second fix ignored")
  func testStopAfterSecondFixIgnored() throws {
    let filters = TrackFilters.default
    let fix1Timestamp: Double = 1000
    let startMonotonicTime = ContinuousClock().now
    var telemetry: TrackSessionTelemetry
    
    // Start with fix1.
    let fix1: NavigationFix
    (telemetry, fix1) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))

    // Second fix.
    let durationForSecondFix = TimeInterval(10)
    let fix2 = makeMockFix(
      longitude: -1.1501,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + durationForSecondFix)
    )
    let simulatedFutureNow = startMonotonicTime.advanced(by: .seconds(10))
    let outcome = try telemetry.process(fix: fix2, filters: filters, now: simulatedFutureNow)
    #expect(outcome == .filteredOut)

    // Stop
    let lastFix = telemetry.stop()
    #expect(lastFix == fix2)
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.lastTimeUpdated == fix2.timestamp)
    #expect(telemetry.totalDistanceOverGround != nil)
    if let distance = telemetry.totalDistanceOverGround {
      #expect(distance.converted(to: .meters).value > 0)
    }
    #expect(telemetry.totalDuration?.components.seconds == Int64(durationForSecondFix))
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == nil)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 2)
    #expect(telemetry.lastRecordedNavigationFix == fix2)
    #expect(telemetry.lastReceivedNavigationFix == fix2)
  }
  
  @Test("Test active duration")
  func testActiveDuration() throws {
    var telemetry = TrackSessionTelemetry()
    let startDate = Date()
    
    // Start.
    telemetry.start()
    
    // Step 1.
    // Add first fix after 10s from start.
    let startMonotonicTime = ContinuousClock().now
    let fix1 = makeMockFix(timestamp: startDate + TimeInterval(10))
    _ = try? telemetry.process(fix: fix1, filters: .default, now: startMonotonicTime)
    #expect(telemetry.totalDuration?.components.seconds == 0)
    let activeDuration1 = telemetry.activeTotalDuration(now: startMonotonicTime)
    #expect(activeDuration1?.components.seconds == 0)
    
    // Step 2.
    // Wait 10s after start, and ask for the duration.
    let delay2 = 10
    let simulatedFuture2 = startMonotonicTime.advanced(by: .seconds(delay2))
    #expect(telemetry.totalDuration?.components.seconds == 0)
    let activeDurationFuture2 = telemetry.activeTotalDuration(now: simulatedFuture2)
    #expect(activeDurationFuture2?.components.seconds == Int64(delay2))
    
    // Step 3.
    // Add second fix (valid), after 20s from the start.
    let delay3 = delay2 + 10
    let fix3 = makeMockFix(
      longitude: -2.15,
      timestamp: fix1.timestamp + TimeInterval(delay3)
    )
    let simulatedFuture3 = startMonotonicTime.advanced(by: .seconds(delay3))
    _ = try? telemetry.process(fix: fix3, filters: .default, now: simulatedFuture3)
    #expect(telemetry.totalDuration?.components.seconds == Int64(delay3))
    let activeDuration3 = telemetry.activeTotalDuration(now: simulatedFuture3)
    #expect(activeDuration3?.components.seconds == Int64(delay3))

    // Step 4.
    // Get duration 30s after the start.
    let delay4 = delay2 + 10
    let simulatedFuture4 = startMonotonicTime.advanced(by: .seconds(delay4))
    let activeDurationFuture4 = telemetry.activeTotalDuration(now: simulatedFuture4)
    #expect(activeDurationFuture4?.components.seconds == Int64(delay4))
    
    // Add third fix (valid), after 20s from the start.
    let delay5 = delay4 + 10
    let fix5 = makeMockFix(
      longitude: -2.15,
      timestamp: fix1.timestamp + TimeInterval(delay5)
    )
    let simulatedFuture5 = startMonotonicTime.advanced(by: .seconds(delay5))
    _ = try? telemetry.process(fix: fix5, filters: .default, now: simulatedFuture5)
    let activeDuration5 = telemetry.activeTotalDuration(now: simulatedFuture5)
    #expect(activeDuration5?.components.seconds == Int64(delay5))
  }

  @Test("Stop and start telemetry")
  func testStopAndStart() throws {
    var telemetry = TrackSessionTelemetry()

    // Start.
    telemetry.start()
    
    let fix = makeMockFix(timestamp: Date())
    _ = try? telemetry.process(fix: fix, filters: .default)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 1)

    _ = telemetry.stop()
    telemetry.start()
    
    #expect(telemetry.startTime == nil)
    #expect(telemetry.lastTimeUpdated == nil)
    #expect(telemetry.totalDistanceOverGround == nil)
    #expect(telemetry.totalDuration == nil)
    #expect(telemetry.geographicBoundingBox == nil)
    #expect(telemetry.maxSpeedOverGround == nil)
    #expect(telemetry.segmentIndex == nil)
    #expect(telemetry.totalPointCount == 0)
    #expect(telemetry.lastRecordedNavigationFix == nil)
    #expect(telemetry.lastReceivedNavigationFix == nil)
  }

  @Test("Restore telemetry")
  func testRestore() throws {
    var telemetry = TrackSessionTelemetry()
    let startDate = Date()
    let firstSegmentDuration = Duration.seconds(3600)
    let session = TrackSession(
      id: "test-id",
      startTime: startDate,
      totalDuration: firstSegmentDuration,
      totalDistanceOverGround: Measurement(value: 5000, unit: .meters),
      boundingBox: GeographicBoundingBox(southWest: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0), northEast: CLLocationCoordinate2D(latitude: 46.0, longitude: 1.0)),
      maxSpeedOverGround: Measurement(value: 10, unit: .metersPerSecond),
      totalPointCount: 150
    )
    
    telemetry.restore(from: session, lastSegmentIndex: 0)
    #expect(telemetry.startTime == session.startTime)
    #expect(telemetry.lastTimeUpdated == nil)
    #expect(telemetry.totalDistanceOverGround == session.totalDistanceOverGround)
    #expect(telemetry.totalDuration == session.totalDuration)
    #expect(telemetry.geographicBoundingBox != nil)
    if let boundingBox = telemetry.geographicBoundingBox {
      #expect(boundingBox.southWest.latitude == session.boundingBox?.southWest.latitude)
      #expect(boundingBox.northEast.latitude == session.boundingBox?.northEast.latitude)
      #expect(boundingBox.southWest.longitude == session.boundingBox?.southWest.longitude)
      #expect(boundingBox.northEast.longitude == session.boundingBox?.northEast.longitude)
    }
    #expect(telemetry.maxSpeedOverGround == session.maxSpeedOverGround)
    #expect(telemetry.segmentIndex != nil)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == session.totalPointCount)
    #expect(telemetry.lastReceivedNavigationFix == nil)
    #expect(telemetry.lastRecordedNavigationFix == nil)
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == nil)
    let activeDurationAfterRestore = telemetry.activeTotalDuration()
    #expect(activeDurationAfterRestore == firstSegmentDuration)

    // Resume the track by adding first fix.
    let delay1 = 10
    let date1 = startDate + TimeInterval(firstSegmentDuration.components.seconds) + TimeInterval(delay1)
    let secondSegmentMonotonicTime = ContinuousClock().now
    let fix1 = makeMockFix(
      latitude: 45.16,
      longitude: 0,
      timestamp: date1
    )
    _ = try? telemetry.process(fix: fix1, filters: .default, now: secondSegmentMonotonicTime)
    #expect(telemetry.startTime == session.startTime)
    #expect(telemetry.lastTimeUpdated == date1)
    #expect(telemetry.totalDistanceOverGround == session.totalDistanceOverGround)
    #expect(telemetry.totalDuration == session.totalDuration)
    if let boundingBox = telemetry.geographicBoundingBox {
      #expect(boundingBox.southWest.latitude == session.boundingBox?.southWest.latitude)
      #expect(boundingBox.northEast.latitude == session.boundingBox?.northEast.latitude)
      #expect(boundingBox.southWest.longitude == session.boundingBox?.southWest.longitude)
      #expect(boundingBox.northEast.longitude == session.boundingBox?.northEast.longitude)
    }
    #expect(telemetry.maxSpeedOverGround == session.maxSpeedOverGround)
    #expect(telemetry.segmentIndex != nil)
    #expect(telemetry.segmentIndex ?? -1 == 1)
    #expect(telemetry.totalPointCount == session.totalPointCount + 1)
    #expect(telemetry.lastReceivedNavigationFix == fix1)
    #expect(telemetry.lastRecordedNavigationFix == fix1)
    #expect(telemetry.lastRecordedTimestamp == fix1.timestamp)
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == secondSegmentMonotonicTime)
  }

  @Test("Restore telemetry when lastSegmentIndex is nil initializes first segment at 0")
  func testRestoreWithNilLastSegmentIndex() throws {
    var telemetry = TrackSessionTelemetry()
    let startDate = Date(timeIntervalSince1970: 1000)
    let session = TrackSession(
      id: "test-empty-restore",
      startTime: startDate,
      totalPointCount: 0
    )

    telemetry.restore(from: session, lastSegmentIndex: nil)
    #expect(telemetry.segmentIndex == nil)
    #expect(telemetry.lastRecordedTimestamp == nil)

    let fix1 = makeMockFix(timestamp: startDate.addingTimeInterval(5))
    try telemetry.process(fix: fix1, filters: .default)
    #expect(telemetry.segmentIndex == 0)
    #expect(telemetry.lastRecordedTimestamp == fix1.timestamp)
  }
  
  @Test("Pause and resume")
  func testPauseAndResume() throws {
    var telemetry = TrackSessionTelemetry()
    
    // Start.
    telemetry.start()
    
    let startMonotonicTime = ContinuousClock().now
    let fix1 = makeMockFix(timestamp: Date())
    _ = try? telemetry.process(fix: fix1, filters: .default, now: startMonotonicTime)
    
    let delay2 = 10
    let simulatedFuture2 = startMonotonicTime.advanced(by: .seconds(delay2))
    let fix2 = makeMockFix(
      longitude: -3.15,
      timestamp: fix1.timestamp + TimeInterval(delay2
    ))
    _ = try? telemetry.process(fix: fix2, filters: .default, now: simulatedFuture2)
    
    let distance2 = telemetry.totalDistanceOverGround
    if let distance = distance2 {
      #expect(distance.converted(to: .meters).value > 0)
    }
    #expect(telemetry.totalDuration?.components.seconds == Int64(delay2))

    telemetry.pause()
    #expect(telemetry.lastTimeUpdated == nil)
    #expect(telemetry.lastRecordedNavigationFix == nil)
    #expect(telemetry.lastReceivedNavigationFix == nil)
    #expect(telemetry.lastRecordedNavigationFixMonotonicTime == nil)
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.segmentIndex ?? -1 == 0)
    #expect(telemetry.totalPointCount == 2)
    
    telemetry.resume()
    let delay3 = delay2 + 10
    let dateAtResume = delay3
    let fix3 = makeMockFix(
      longitude: -2.15,
      timestamp: fix1.timestamp + TimeInterval(delay3)
    )
    let simulatedFuture3 = startMonotonicTime.advanced(by: .seconds(delay3))
    _ = try? telemetry.process(fix: fix3, filters: .default, now: simulatedFuture3)
    #expect(telemetry.totalDuration?.components.seconds == Int64(delay2))
    let activeDuration3 = telemetry.activeTotalDuration(now: simulatedFuture3)
    #expect(activeDuration3?.components.seconds == Int64(delay2))
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.segmentIndex ?? -1 == 1)
    #expect(telemetry.totalPointCount == 3)
    #expect(telemetry.lastRecordedNavigationFix == fix3)
    #expect(telemetry.lastReceivedNavigationFix == fix3)
    
    let delay4 = delay3 + 10
    let fix4 = makeMockFix(
      longitude: -15.15,
      timestamp: fix1.timestamp + TimeInterval(delay4)
    )
    let simulatedFuture4 = startMonotonicTime.advanced(by: .seconds(delay4))
    _ = try? telemetry.process(fix: fix4, filters: .default, now: simulatedFuture4)
    #expect(telemetry.totalDuration?.components.seconds == Int64(delay4 - dateAtResume + delay2))
    let activeDuration4 = telemetry.activeTotalDuration(now: simulatedFuture4)
    #expect(activeDuration4?.components.seconds == Int64(delay4 - dateAtResume + delay2))
    #expect(telemetry.startTime == fix1.timestamp)
    #expect(telemetry.segmentIndex ?? -1 == 1)
    #expect(telemetry.totalPointCount == 4)
    #expect(telemetry.lastRecordedNavigationFix == fix4)
    #expect(telemetry.lastReceivedNavigationFix == fix4)
}
  
  @Test("Filter acceptance at Null Island (0,0)")
  func testAppendWithNullIslandEdgeCase() throws {
    var telemetry = TrackSessionTelemetry()
    let fix = makeMockFix(
      latitude: 0,
      longitude: 0,
      speed: 2.0
    )
    
    // Start.
    telemetry.start()
    _ = try? telemetry.process(fix: fix, filters: .default)
    #expect(telemetry.totalPointCount == 1)
    #expect(telemetry.geographicBoundingBox != nil)
    if let boundingBox = telemetry.geographicBoundingBox {
      #expect(boundingBox.southWest.latitude == fix.coordinate.latitude)
      #expect(boundingBox.northEast.latitude == fix.coordinate.latitude)
      #expect(boundingBox.northEast.longitude == fix.coordinate.longitude)
      #expect(boundingBox.southWest.longitude == fix.coordinate.longitude)
    }
  }
  
  @Test("Distance calculation towards Null Island (0,0)")
  func testDistanceCalculationToNullIsland() throws {
    var telemetry = TrackSessionTelemetry()
    let time1 = Date(timeIntervalSince1970: 1000)
    // Start approx 111 meters north of Null Island.
    let fix1 = makeMockFix(latitude: 0.001, longitude: 0, timestamp: time1)
    let filters = TrackFilters(
      minDistance: Measurement(value: 10, unit: .meters),
      minTimeInterval: Measurement(value: 60, unit: .seconds),
      maxHorizontalAccuracy: Measurement(value: 50, unit: .meters)
    )
    
    // Start.
    telemetry.start()
    _ = try? telemetry.process(fix: fix1, filters: filters)
    
    let time2 = time1.addingTimeInterval(5)
    // Move precisely to Null Island.
    let fix2 = makeMockFix(latitude: 0, longitude: 0, timestamp: time2)
    
    _ = try? telemetry.process(fix: fix2, filters: filters)
    #expect(telemetry.totalPointCount == 2)
    
    let distance = try #require(telemetry.totalDistanceOverGround)
    // 0.001 degrees of latitude is roughly 110.57 meters on the WGS 84 ellipsoid.
    #expect(distance.value > 110)
    #expect(distance.value < 112)
  }
  
  @Test("activeDuration returns baseline duration when not recording")
  func testActiveDuration_WhenNotRecording_ReturnsStaticDuration() async throws {
    var telemetry = TrackSessionTelemetry()
    
    // Start.
    telemetry.start()
    
    // Even if some monotonic time is captured, if we are not recording,
    // it should just return the current recorded sessionDuration (which is nil or 0 at start)
    let duration = telemetry.activeTotalDuration()
    
    #expect(duration == nil)
  }
  
  @Test("activeDuration returns nil if session was never started (no monotonic time reference)")
  func testActiveDuration_WhenNeverStarted_ReturnsNil() async throws {
    let telemetry = TrackSessionTelemetry() // Raw empty telemetry
    let simulatedNow = ContinuousClock().now
    
    let duration = telemetry.activeTotalDuration(now: simulatedNow)
    
    #expect(duration == nil)
  }
  
  @Test("activeDuration accumulates elapsed time dynamically when recording")
  func testActiveDuration_WhenRecording_AccumulatesTimeSinceLastMonotonicAnchor() async throws {
    var telemetry = TrackSessionTelemetry()
    
    // Start.
    telemetry.start()
    let initialFix = makeMockFix()
    let startMonotonicTime = ContinuousClock().now
    _ = try? telemetry.process(fix: initialFix, filters: .default, now: startMonotonicTime)

    // The start() method inside telemetry internaly sets `lastRecordedNavigationFixMonotonicTime = .now`.
    // In our test context, `.now` is extremely close to our `startMonotonicTime`.
    // We simulate that 42 seconds have passed in the future.
    let simulatedFutureNow = startMonotonicTime.advanced(by: .seconds(42))
    let duration = telemetry.activeTotalDuration(now: simulatedFutureNow)
    
    // The expected duration should be the 42 seconds that elapsed since start()
    #expect(duration != nil)
    if let duration {
      let expectedDuration = Duration.seconds(42)
      let tolerance = Duration.milliseconds(100)
      
      #expect(duration > expectedDuration - tolerance)
      #expect(duration < expectedDuration + tolerance)
    }
  }
  
  @Test("activeDuration correctly adds elapsed time on top of already existing session duration")
  func testActiveDuration_WithPreExistingDuration_AddsElapsedTime() async throws {
    var telemetry = TrackSessionTelemetry()
    let startTime = Date()
    
    // 1. Start the telemetry.
    let startMonotonicTime = ContinuousClock().now
    telemetry.start()
    // Always call updateTime() with the first fix.
    _ = try? telemetry.process(fix: makeMockFix(timestamp: startTime), filters: .default, now: startMonotonicTime)

    // Simulate a GPS fix update 10 seconds later.
    // This will push 10 seconds into `sessionDuration`
    let simulatedFutureNow1 = startMonotonicTime.advanced(by: .seconds(10))
    let tenSecondsLater = startTime.addingTimeInterval(10)
    _ = try? telemetry.process(fix: makeMockFix(timestamp: tenSecondsLater), filters: .default, now: simulatedFutureNow1)
    
    // Simulate moving 5 seconds further into the future from that anchor point
    let simulatedFutureNow2 = simulatedFutureNow1.advanced(by: .seconds(5))
    let totalDuration = telemetry.activeTotalDuration(now: simulatedFutureNow2)
    
    // Expected: 10 seconds (from the updateTime fix) + 5 seconds (virtual elapsed time) = 15 seconds
    #expect(totalDuration != nil)
    if let totalDuration {
      #expect(totalDuration >= .seconds(15))
      #expect(totalDuration < .seconds(16))
    }
  }
  
  @Test("Out of order timestamps do not negatively affect duration")
  func testOutOfOrderTimestamps() throws {
    let baseTime = ContinuousClock().now
    let time1 = Date(timeIntervalSince1970: 1000)
    var telemetry: TrackSessionTelemetry
    (telemetry, _) = makeStartedTelemetry(baseTime: baseTime, fixTimestamp: time1)
    
    // Add a fix that has an OLDER timestamp than time1
    let time2 = Date(timeIntervalSince1970: 990)
    let fix2 = makeMockFix(latitude: 46.16, longitude: -1.16, timestamp: time2)
    
    let simulatedNow = baseTime.advanced(by: .seconds(5))
    #expect(throws: TrackSessionTelemetry.ProcessError.invalidTimestamp) {
      try telemetry.process(fix: fix2, filters: .default, now: simulatedNow)
    }
    // Equal timestamp (timeSinceLast == 0) must also throw invalidTimestamp.
    let fixSameTime = makeMockFix(latitude: 46.20, longitude: -1.20, timestamp: time1)
    #expect(throws: TrackSessionTelemetry.ProcessError.invalidTimestamp) {
      try telemetry.process(fix: fixSameTime, filters: .default, now: simulatedNow)
    }
    #expect(telemetry.totalDuration == .seconds(0))
    #expect(telemetry.totalPointCount == 1)
  }

  @Test("Processing a fix while stopped throws invalidState")
  func testProcessWhileStoppedThrowsInvalidState() {
    var telemetry = TrackSessionTelemetry()
    let fix = makeMockFix(timestamp: Date(timeIntervalSince1970: 1000))
    #expect(throws: TrackSessionTelemetry.ProcessError.invalidState) {
      try telemetry.process(fix: fix, filters: .default)
    }
  }

  @Test("Bounding box expands correctly across multiple quadrants")
  func testBoundingBoxExpansion() throws {
    var telemetry = TrackSessionTelemetry()
    telemetry.start()
    
    let baseTimestamp = Date(timeIntervalSince1970: 1000)

    // Fix 1: Origin
    let fix1 = makeMockFix(latitude: 45.0, longitude: -1.0, timestamp: baseTimestamp)
    try telemetry.process(fix: fix1, filters: nil)
    
    // Fix 2: Further North and East
    let fix2 = makeMockFix(latitude: 46.0, longitude: 0.0, timestamp: baseTimestamp.addingTimeInterval(1))
    try telemetry.process(fix: fix2, filters: nil)
    
    let box1 = try #require(telemetry.geographicBoundingBox)
    #expect(box1.southWest.latitude == 45.0)
    #expect(box1.northEast.latitude == 46.0)
    #expect(box1.southWest.longitude == -1.0)
    #expect(box1.northEast.longitude == 0.0)
    
    // Fix 3: Further South and West than initial
    let fix3 = makeMockFix(latitude: 44.0, longitude: -2.0, timestamp: baseTimestamp.addingTimeInterval(2))
    try telemetry.process(fix: fix3, filters: nil)
    
    let box2 = try #require(telemetry.geographicBoundingBox)
    #expect(box2.southWest.latitude == 44.0)
    #expect(box2.northEast.latitude == 46.0)
    #expect(box2.southWest.longitude == -2.0)
    #expect(box2.northEast.longitude == 0.0)
  }

  @Test("Time filter only (distance disabled)")
  func testTimeFilterOnly() throws {
    let filters = TrackFilters(
      minDistance: Measurement(value: 0, unit: .meters),
      minTimeInterval: Measurement(value: 60, unit: .seconds),
      maxHorizontalAccuracy: Measurement(value: 50, unit: .meters)
    )
    
    let startMonotonicTime = ContinuousClock().now
    let fix1Timestamp: Double = 1000
    var telemetry: TrackSessionTelemetry
    
    (telemetry, _) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))
    
    // Fix 2: distance moved, but time < 60s -> should be REJECTED.
    let fix2 = makeMockFix(
      latitude: 47.0,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + 10)
    )
    let outcome2 = try telemetry.process(fix: fix2, filters: filters, now: startMonotonicTime.advanced(by: .seconds(10)))
    #expect(outcome2 == .filteredOut)
    
    // Fix 3: time > 60s -> should be ACCEPTED.
    let fix3 = makeMockFix(
      latitude: 47.0,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + 61)
    )
    let outcome3 = try telemetry.process(fix: fix3, filters: filters, now: startMonotonicTime.advanced(by: .seconds(61)))
    #expect(outcome3 == .recorded)
  }

  @Test("Distance filter only (time disabled)")
  func testDistanceFilterOnly() throws {
    let filters = TrackFilters(
      minDistance: Measurement(value: 10, unit: .meters),
      minTimeInterval: Measurement(value: 0, unit: .seconds),
      maxHorizontalAccuracy: Measurement(value: 50, unit: .meters)
    )
    
    let startMonotonicTime = ContinuousClock().now
    let fix1Timestamp: Double = 1000
    var telemetry: TrackSessionTelemetry
    
    (telemetry, _) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))
    
    // Fix 2: time passed, but distance < 10m -> should be REJECTED.
    let fix2 = makeMockFix(
      latitude: 46.16, longitude: -1.15,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + 100)
    )
    let outcome2 = try telemetry.process(fix: fix2, filters: filters, now: startMonotonicTime.advanced(by: .seconds(100)))
    #expect(outcome2 == .filteredOut)
    
    // Fix 3: distance > 10m -> should be ACCEPTED.
    let fix3 = makeMockFix(
      latitude: 47.0,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + 101)
    )
    let outcome3 = try telemetry.process(fix: fix3, filters: filters, now: startMonotonicTime.advanced(by: .seconds(101)))
    #expect(outcome3 == .recorded)
  }

  @Test("No filters (distance and time disabled)")
  func testNoFilters() throws {
    let filters = TrackFilters(
      minDistance: Measurement(value: 0, unit: .meters),
      minTimeInterval: Measurement(value: 0, unit: .seconds),
      maxHorizontalAccuracy: Measurement(value: 50, unit: .meters)
    )
    
    let startMonotonicTime = ContinuousClock().now
    let fix1Timestamp: Double = 1000
    var telemetry: TrackSessionTelemetry
    
    (telemetry, _) = makeStartedTelemetry(baseTime: startMonotonicTime, fixTimestamp: Date(timeIntervalSince1970: fix1Timestamp))
    
    // Fix 2: minimal distance, minimal time -> should be ACCEPTED.
    let fix2 = makeMockFix(
      latitude: 46.16, longitude: -1.15,
      timestamp: Date(timeIntervalSince1970: fix1Timestamp + 1)
    )
    try telemetry.process(fix: fix2, filters: filters, now: startMonotonicTime.advanced(by: .seconds(1)))
  }

  // MARK: - Helpers
  
  private func makeMockFix(
    latitude: CLLocationDegrees = 46.16,
    longitude: CLLocationDegrees = -1.15,
    speed: Double = 0,
    timestamp: Date = Date()
  ) -> NavigationFix {
    return NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: speed, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  private func makeStartedTelemetry(
    baseTime: ContinuousClock.Instant,
    fixTimestamp: Date
  ) -> (telemetry: TrackSessionTelemetry, fix: NavigationFix) {
    var telemetry = TrackSessionTelemetry()
    telemetry.start()
    let fix = makeMockFix(timestamp: fixTimestamp)
    _ = try? telemetry.process(fix: fix, filters: .default, now: baseTime)
    return (telemetry, fix)
  }
}

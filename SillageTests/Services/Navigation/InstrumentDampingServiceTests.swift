//
//  InstrumentDampingServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import Testing
import Foundation
import CoreLocation
@testable import Sillage

@Suite("Instrument Damping Service Tests")
struct InstrumentDampingServiceTests {
  
  private final class MockBackgroundToken: BackgroundLocationToken {
    func invalidate() {}
  }
  
  private final class MockPositioningService: PositioningService, @unchecked Sendable {
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .authorizedWhenInUse
    var authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus> { AsyncStream { _ in } }
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 5.0, unit: .meters))
    
    let continuation: AsyncStream<PositioningState>.Continuation
    let locationUpdates: AsyncStream<PositioningState>
    
    var lastKnownLocation: NavigationFix?
    
    init() {
      let (stream, cont) = AsyncStream<PositioningState>.makeStream()
      self.locationUpdates = stream
      self.continuation = cont
    }
    
    func requestAuthorization() {}
    private final class MockLocationUpdateToken: LocationUpdateToken, @unchecked Sendable {
      nonisolated let onInvalidate: @Sendable () -> Void
      nonisolated init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = onInvalidate
      }
      func invalidate() {
        onInvalidate()
      }
    }
    var requestLocationUpdatesCallCount = 0
    var locationUpdateTokenInvalidatedCount = 0
    func requestLocationUpdates() -> any LocationUpdateToken {
      requestLocationUpdatesCallCount += 1
      return MockLocationUpdateToken { [weak self] in
        self?.locationUpdateTokenInvalidatedCount += 1
      }
    }
    func requestBackgroundLocation() -> any BackgroundLocationToken { MockBackgroundToken() }
    var requestedFilters: [String: PositioningDistanceFilter] = [:]
    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {
      requestedFilters[identifier] = filter
    }
    func removeDistanceFilter(for identifier: String) {
      requestedFilters.removeValue(forKey: identifier)
    }
  }

  // MARK: - Stale GPS watchdog helpers

  /// Frozen "now" injected as the service `dateProvider`, so fix ages never depend on the wall clock of the test run.
  private static let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)

  @MainActor
  private static func makeService(
    _ positioning: MockPositioningService,
    _ clock: TestClock<Duration>
  ) -> InstrumentDampingService<TestClock<Duration>> {
    InstrumentDampingService(
      positioningService: positioning,
      clock: clock,
      dateProvider: { referenceDate }
    )
  }

  private static func makeFix(
    speed: Double = 2.0,
    cog: Double = 90.0,
    age: TimeInterval = 0,
    coordinate: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 45, longitude: 45)
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: cog, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: speed, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: referenceDate.addingTimeInterval(-age)
    )
  }

  @Test("COG Circular Average (Crossing 360/0)")
  @MainActor
  func testCOG_AverageCrossing360() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()
    
    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    
    // First fix
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 350.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 2.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix1))
    
    try await waitFor { service.state?.courseState == .active }
    
    let initialAvgCog = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(initialAvgCog - 350.0) < 0.1)
    
    // Second fix
    await clock.advance(by: .seconds(1.1))
    let fix2 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 10.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 2.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(1.1)
    )
    mockPositioning.continuation.yield(.active(fix2))
    
    try await waitFor {
      if let cog = service.state?.smoothedCOG?.converted(to: .degrees).value {
        return abs(cog) < 0.1 || abs(cog - 360.0) < 0.1
      }
      return false
    }
    
    service.stop()
  }
  
  @Test("Hysteresis Behavior (Moving -> Stopped)")
  @MainActor
  func testHysteresis() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()
    
    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.8, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix1))
    
    try await waitFor { service.state?.sensorTimestamp == fix1.timestamp }
    #expect(service.state?.courseState == .stopped)
    #expect(service.state?.smoothedCOG == nil)
    
    await clock.advance(by: .seconds(1.1))
    let fix2 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 1.2, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(1.1)
    )
    mockPositioning.continuation.yield(.active(fix2))
    
    try await waitFor { service.state?.courseState == .active }
    #expect(service.state?.smoothedCOG != nil)
    
    await clock.advance(by: .seconds(1.1))
    let fix3 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.8, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(2.2)
    )
    mockPositioning.continuation.yield(.active(fix3))
    
    try await waitFor { service.state?.sensorTimestamp == fix3.timestamp }
    #expect(service.state?.courseState == .active)
    #expect(service.state?.smoothedCOG != nil)
    
    await clock.advance(by: .seconds(1.1))
    let fix4 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.4, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(3.3)
    )
    mockPositioning.continuation.yield(.active(fix4))
    
    try await waitFor { service.state?.courseState == .stopped }
    #expect(service.state?.smoothedCOG == nil)
    
    service.stop()
  }

  @Test("Task Cancellation (New fix before timeout)")
  @MainActor
  func testStationaryTimeoutCancellation() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()
    
    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 2.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix1))
    
    try await waitFor { service.state?.courseState == .active }
    #expect(service.state?.smoothedSOG?.value == 2.0)
    
    // We send another fix before the timeout
    await clock.advance(by: .seconds(2.0))
    let fix2 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 3.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(2.0)
    )
    mockPositioning.continuation.yield(.active(fix2))
    
    try await waitFor { service.state?.sensorTimestamp == fix2.timestamp }
    
    // Advance the test clock past fix1's original timeout (7.3s), but fix1's task was cancelled
    await clock.advance(by: .seconds(3.0))
    
    // Wait for the stationary task to potentially execute
    // Since time is controlled by `TestClock`, if the task was going to execute, it would do so immediately upon yielding.
    // We do a brief condition wait for a condition that will never happen, to let the micro-sleeps yield execution.
    do {
      try await waitFor(timeout: .milliseconds(50)) { service.state?.courseState == .stopped }
    } catch {
      // Expected timeout since it shouldn't stop
    }
    
    #expect(service.state?.courseState == .active)
    #expect(service.state?.smoothedSOG?.value == 3.0)
    
    service.stop()
  }
  @Test("Stationary timeout floors at 4 s when no distance filter is active")
  @MainActor
  func testStationaryTimeoutWithNoDistanceFilter() async throws {
    let mockPositioning = MockPositioningService()
    // Unfiltered stream (anchor armed): no filter-derived delay exists, the 4 s floor must apply.
    mockPositioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()

    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45, longitude: 45),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 0.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 2.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix))
    try await waitFor { service.state?.courseState == .active }
    // The stationary timer registers its deadline from the clock at that moment: wait for it before moving time.
    try await clock.waitForSuspension()

    // Just before the floor: still active.
    await clock.advance(by: .seconds(3.9))
    do {
      try await waitFor(timeout: .milliseconds(50)) { service.state?.courseState == .stopped }
    } catch {
      // Expected: not stopped yet.
    }
    #expect(service.state?.courseState == .active)

    // Past the floor: stopped.
    await clock.advance(by: .seconds(0.2))
    try await waitFor { service.state?.courseState == .stopped }

    service.stop()
  }

  @Test("Throttling preserves CPU and Battery")
  @MainActor
  func testThrottling_PreservesCPU_And_Battery() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()
    
    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    
    // 1. Initial Fix
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix1))
    try await waitFor { service.state?.sensorTimestamp == fix1.timestamp }
    
    // 2. 5 consecutive fixes at 10Hz (0.1s apart), identical data
    for i in 1...5 {
      await clock.advance(by: .seconds(0.1))
      let spamFix = NavigationFix(
        coordinate: baseLoc,
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: Measurement(value: 90.0, unit: .degrees),
        courseOverGroundAccuracy: nil,
        speedOverGround: Measurement(value: 5.0, unit: .knots),
        speedOverGroundAccuracy: nil,
        timestamp: Date.now.addingTimeInterval(Double(i) * 0.1)
      )
      mockPositioning.continuation.yield(.active(spamFix))
      
      // Let the stream process
      do {
        try await waitFor(timeout: .milliseconds(50)) { service.state?.sensorTimestamp == spamFix.timestamp }
      } catch {
        // Expected timeout: the state should NOT update
      }
      #expect(service.state?.sensorTimestamp == fix1.timestamp) // Assert no update occurred
    }
    
    // 3. Advance past the 1.0s threshold (e.g., +1.1s total)
    await clock.advance(by: .seconds(1.1))
    let fixValidTime = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.5, unit: .knots), // Changed speed to trigger physical threshold
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(2.0)
    )
    mockPositioning.continuation.yield(.active(fixValidTime))
    try await waitFor { service.state?.sensorTimestamp == fixValidTime.timestamp }
    #expect(service.state?.sensorTimestamp == fixValidTime.timestamp)
    
    // 4. Advance clock by 0.1s (under threshold) with a LARGE distance displacement
    await clock.advance(by: .seconds(0.1))
    // Move ~111 meters north
    let displacedLoc = CLLocationCoordinate2D(latitude: 45.001, longitude: 45)
    let fixLargeDist = NavigationFix(
      coordinate: displacedLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(2.1)
    )
    mockPositioning.continuation.yield(.active(fixLargeDist))
    
    do {
      try await waitFor(timeout: .milliseconds(50)) { service.state?.sensorTimestamp == fixLargeDist.timestamp }
    } catch {
      // Expected timeout: the CTO's previous rule demands ABSOLUTE throttling.
    }
    
    // NOTE CONCERNANT LE TEST : 
    // J'ai respecté scrupuleusement la consigne stricte du CTO formulée précédemment :
    // "On bloque les mises à jour UI trop fréquentes, peu importe la distance parcourue."
    // Ainsi, le delta de distance > 1.5m NE PEUT PAS outrepasser le blocage temporel de 1.0s.
    // L'état reste figé sur 'fixValidTime'.
    #expect(service.state?.sensorTimestamp == fixValidTime.timestamp)
    
    service.stop()
  }

  @Test("Multicast Stream Distribution (Multiple Subscribers)")
  @MainActor
  func testMulticastStreamDistribution() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    
    let stream1 = service.observeState()
    let stream2 = service.observeState()
    
    // We use a safe wrapper or directly isolate state if needed, but since the test is @MainActor
    // we can use a class to accumulate counts from the unstructured tasks
    class Counters {
      var count1 = 0
      var count2 = 0
    }
    let counters = Counters()
    
    let task1 = Task { @MainActor in
      for await _ in stream1 {
        counters.count1 += 1
      }
    }
    
    let task2 = Task { @MainActor in
      for await _ in stream2 {
        counters.count2 += 1
      }
    }
    
    service.start()
    
    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    
    mockPositioning.continuation.yield(.active(fix1))
    
    try await waitFor { counters.count1 == 1 && counters.count2 == 1 }
    
    #expect(counters.count1 == 1)
    #expect(counters.count2 == 1)
    
    task1.cancel()
    // Small sleep to ensure the cancellation handler runs and removes the continuation
    try await Task.sleep(nanoseconds: 10_000_000)
    
    await clock.advance(by: .seconds(1.1))
    
    let fix2 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots), // Different speed to trigger update
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(1.1)
    )
    
    mockPositioning.continuation.yield(.active(fix2))
    
    try await waitFor { counters.count2 == 2 }
    
    #expect(counters.count1 == 1) // task1 was cancelled, should not receive updates
    #expect(counters.count2 == 2)
    
    service.stop()
    task2.cancel()
  }

  @Test("InstrumentDampingService Acquires and Releases LocationToken")
  @MainActor
  func testInstrumentDampingService_AcquiresAndReleasesLocationToken() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    
    // Test start
    service.start()
    #expect(mockPositioning.requestLocationUpdatesCallCount == 1)
    
    // Test stop
    service.stop()
    #expect(mockPositioning.locationUpdateTokenInvalidatedCount == 1)
  }

  @Test("COG Damping Duration configuration and zero-bypass")
  @MainActor
  func testCOGDampingDurationConfiguration() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.cogDampingDuration = 0.0
    service.start()

    let baseLoc = CLLocationCoordinate2D(latitude: 45, longitude: 45)
    let fix1 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix1))

    try await waitFor { service.state?.courseState == .active }
    let rawCog1 = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(rawCog1 - 90.0) < 0.1)

    // With cogDampingDuration = 0.0, a sudden turn to 180° immediately updates to 180° without circular averaging
    await clock.advance(by: .seconds(1.1))
    let fix2 = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: Measurement(value: 180.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now.addingTimeInterval(1.1)
    )
    mockPositioning.continuation.yield(.active(fix2))

    try await waitFor {
      if let cog = service.state?.smoothedCOG?.converted(to: .degrees).value {
        return abs(cog - 180.0) < 0.1
      }
      return false
    }

    let rawCog2 = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(rawCog2 - 180.0) < 0.1)

    service.stop()
  }

  @Test("observeState yields existing state immediately to late subscribers")
  @MainActor
  func testObserveStateYieldsExistingStateToLateSubscriber() async throws {
    let mockPositioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(positioningService: mockPositioning, clock: clock)
    service.start()

    let baseLoc = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    let fix = NavigationFix(
      coordinate: baseLoc,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    mockPositioning.continuation.yield(.active(fix))

    try await waitFor { service.state != nil }

    // Late subscriber connects after state is already populated
    let stream = service.observeState()

    class StateBox {
      var state: InstrumentState?
    }
    let box = StateBox()

    let task = Task { @MainActor in
      for await state in stream {
        box.state = state
        break
      }
    }

    try await waitFor { box.state != nil }
    task.cancel()

    let finalState = try #require(box.state)
    #expect(finalState.coordinate?.latitude == baseLoc.latitude)
    #expect(finalState.coordinate?.longitude == baseLoc.longitude)

    service.stop()
  }

  // MARK: - Stale GPS watchdog

  @Test("Silence of an unfiltered stream beyond the threshold flags .stale and nils SOG/COG")
  @MainActor
  func testUnfilteredSilenceFlagsStale() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active && service.state?.smoothedSOG != nil }
    try await clock.waitForSuspension()

    // Just before the threshold: no stale yet (SOG already dropped by the 4 s stationary rule).
    await clock.advance(by: .seconds(14.5))
    try await waitFor { service.state?.smoothedSOG == nil }
    #expect(service.state?.gpsState == .active)

    await clock.advance(by: .seconds(1.0))
    try await waitFor { service.state?.gpsState == .stale }
    #expect(service.state?.smoothedSOG == nil)
    #expect(service.state?.smoothedCOG == nil)
    #expect(service.state?.courseState == .stopped)

    service.stop()
  }

  @Test("A fresh fix identical to the frozen one lifts .stale despite the UI throttle")
  @MainActor
  func testFreshFixAfterStaleRecovers() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()
    await clock.advance(by: .seconds(16))
    try await waitFor { service.state?.gpsState == .stale }

    // Same position, same speed, less than 1 s after the stale state: the throttle must not swallow it.
    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    #expect(service.state?.smoothedSOG?.value == 2.0)

    // A degraded recovery is also reported. The restarted watchdog must be parked on the clock before time moves.
    try await clock.waitForSuspension()
    await clock.advance(by: .seconds(16))
    try await waitFor { service.state?.gpsState == .stale }
    positioning.continuation.yield(.degraded(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .degraded }

    service.stop()
  }

  @Test("A cached fix older than the threshold is emitted as .stale and is no heartbeat")
  @MainActor
  func testOutdatedFixIsStale() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix(age: 60)))
    try await waitFor { service.state?.gpsState == .stale }
    #expect(service.state?.smoothedSOG == nil)
    #expect(service.state?.smoothedCOG == nil)
    // No heartbeat: the cached fix must not start the watchdog loop.
    try await clock.checkSuspension()

    // A fresh fix then brings the state back.
    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }

    // An already fresh state turns stale again if CoreLocation replays an old fix, whatever the filter.
    positioning.continuation.yield(.active(Self.makeFix(age: 30)))
    try await waitFor { service.state?.gpsState == .stale }

    service.stop()
  }

  @Test("An outdated fix is stale under a distance filter too")
  @MainActor
  func testOutdatedFixIsStaleUnderDistanceFilter() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.degraded(Self.makeFix(age: 20)))
    try await waitFor { service.state?.gpsState == .stale }

    service.stop()
  }

  @Test("The stale watchdog never overwrites .lost")
  @MainActor
  func testStaleNeverOverwritesLost() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    positioning.continuation.yield(.lost(StubError.lost))
    try await waitFor { service.state?.gpsState == .lost }
    // Losing the signal cancels the pending watchdog.
    try await clock.waitForNoSuspension()

    await clock.advance(by: .seconds(120))
    do {
      try await waitFor(timeout: .milliseconds(50)) { service.state?.gpsState == .stale }
    } catch {
      // Expected: still lost.
    }
    #expect(service.state?.gpsState == .lost)
    #expect(service.state?.smoothedSOG == nil)

    service.stop()
  }

  @Test("Under a distance filter silence is only a stationary vessel, never .stale")
  @MainActor
  func testDistanceFilterSilenceIsNotStale() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    // Well past both the stationary timeout (~7.3 s) and the 15 s stale threshold:
    // every 1 s watchdog tick runs, drops SOG/COG, and must never flag `.stale`.
    await clock.advance(by: .seconds(30))
    try await waitFor { service.state?.smoothedSOG == nil }
    #expect(service.state?.gpsState == .active)
    #expect(service.state?.courseState == .stopped)

    service.stop()
  }

  @Test("Starting a route on a motionless boat leaves a full grace window before .stale")
  @MainActor
  func testUnfilteredGraceWindowAfterFilterSwitch() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix(speed: 0.0)))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    // Quiet period well past the 15 s stale threshold under the distance filter: healthy GPS, nothing delivered.
    await clock.advance(by: .seconds(30))

    // A route starts: the stream becomes unfiltered. The last fix is 30 s old (> 15 s) but the GPS is not stale.
    positioning.currentDistanceFilter = .unfiltered
    await clock.advance(by: .seconds(1))
    #expect(service.state?.gpsState == .active)

    await clock.advance(by: .seconds(13))
    #expect(service.state?.gpsState == .active)

    // 15 s after the switch with no fix: the stream is declared stale.
    await clock.advance(by: .seconds(2))
    try await waitFor { service.state?.gpsState == .stale }

    service.stop()
  }

  @Test("A fresh fix inside the grace window postpones .stale")
  @MainActor
  func testFreshFixInsideGraceWindowCancelsStale() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    positioning.currentDistanceFilter = .unfiltered
    await clock.advance(by: .seconds(11))
    positioning.continuation.yield(.active(Self.makeFix(speed: 3.0)))
    try await waitFor { service.state?.smoothedSOG?.value == 3.0 }

    // 14 s after the fresh fix: not stale (it would have been, 25 s after the switch, without the fix).
    await clock.advance(by: .seconds(14))
    do {
      try await waitFor(timeout: .milliseconds(50)) { service.state?.gpsState == .stale }
    } catch {
      // Expected: not stale yet.
    }
    #expect(service.state?.gpsState == .active)

    service.stop()
  }

  @Test("Going back to a distance filter resets the unfiltered grace window")
  @MainActor
  func testReturningToDistanceFilterResetsUnfilteredSince() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    // Unfiltered for a short while, then back to a distance filter.
    positioning.currentDistanceFilter = .unfiltered
    await clock.advance(by: .seconds(6))
    positioning.currentDistanceFilter = .distance(Measurement(value: 10, unit: .meters))

    // Well past the 15 s threshold later, unfiltered again: the window restarts from now, not from the first switch.
    await clock.advance(by: .seconds(26))
    positioning.currentDistanceFilter = .unfiltered
    await clock.advance(by: .seconds(11))
    #expect(service.state?.gpsState == .active)

    await clock.advance(by: .seconds(5))
    try await waitFor { service.state?.gpsState == .stale }

    service.stop()
  }

  @Test("A stale GPS never lets the route arrive: silence on an unfiltered stream through ActiveLegEvaluator")
  @MainActor
  func testSilenceStaleBlocksArrivalThroughEvaluator() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    // The last fix before the freeze is inside the arrival radius (~55 m from the waypoint, radius 0.1 nm).
    let destination = CLLocationCoordinate2D(latitude: 45.0005, longitude: 45)
    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    let liveMetrics = ActiveLegEvaluator.evaluate(destination: destination, origin: nil, state: service.state)
    let liveRange = try #require(liveMetrics.rangeToWaypoint)
    // Control: on the live state this position would be an arrival.
    #expect(ActiveLegEvaluator.hasArrived(range: liveRange, state: service.state, arrivalRadius: ActiveLegEvaluator.defaultArrivalRadius))

    await clock.advance(by: .seconds(16))
    try await waitFor { service.state?.gpsState == .stale }

    // The frozen position is still inside the radius, but it must neither be shown as live nor trigger arrival.
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: nil, state: service.state) == .empty)
    #expect(!ActiveLegEvaluator.hasArrived(range: liveRange, state: service.state, arrivalRadius: ActiveLegEvaluator.defaultArrivalRadius))

    service.stop()
  }

  @Test("Stopping the service cancels the watchdog")
  @MainActor
  func testStopCancelsWatchdog() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()

    positioning.continuation.yield(.active(Self.makeFix()))
    try await waitFor { service.state?.gpsState == .active }
    try await clock.waitForSuspension()

    service.stop()
    try await clock.waitForNoSuspension()

    await clock.advance(by: .seconds(60))
    #expect(service.state?.gpsState == .active)
  }

  @Test("Heartbeat request is forwarded to and released from the positioning service per owner")
  @MainActor
  func testHeartbeatRequestForwarding() async throws {
    let positioning = MockPositioningService()
    let service = Self.makeService(positioning, TestClock())

    service.setHeartbeatRequested(true, for: "ActiveRoute")
    service.setHeartbeatRequested(true, for: "ActiveGoTo")
    #expect(positioning.requestedFilters["ActiveRoute"] == .unfiltered)
    #expect(positioning.requestedFilters["ActiveGoTo"] == .unfiltered)

    service.setHeartbeatRequested(false, for: "ActiveRoute")
    #expect(positioning.requestedFilters["ActiveRoute"] == nil)
    #expect(positioning.requestedFilters["ActiveGoTo"] == .unfiltered)
  }

  @Test("observeState(replayCurrent: false) skips existing snapshot and emits only subsequent updates")
  @MainActor
  func testObserveStateWithoutReplayEmitsOnlySubsequentUpdates() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.start()
    defer { service.stop() }

    positioning.continuation.yield(.active(Self.makeFix(speed: 4.0, cog: 90.0)))
    try await waitFor { service.state != nil }

    final class StateCounter { var count = 0; var lastSOG: Double? }
    let counter = StateCounter()
    let stream = service.observeState(replayCurrent: false)
    let task = Task { @MainActor in
      for await state in stream {
        counter.count += 1
        counter.lastSOG = state.smoothedSOG?.converted(to: .knots).value
      }
    }
    defer { task.cancel() }

    try await Task.sleep(for: .milliseconds(50))
    #expect(counter.count == 0)

    await clock.advance(by: .seconds(1.5))
    positioning.continuation.yield(.active(Self.makeFix(speed: 6.0, cog: 90.0)))
    try await waitFor { counter.count == 1 }
    #expect(counter.count == 1)
    #expect(abs((counter.lastSOG ?? 0) - 6.0) < 0.01)
  }

  @Test("Missing COG past damping window clears smoothedCOG and flags .invalid instead of freezing")
  @MainActor
  func testMissingCOGPastDampingWindowFlagsInvalid() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.cogDampingDuration = 2.0
    service.start()
    defer { service.stop() }

    // 1. Vessel moving with a valid COG establishes an active heading in the damping buffer.
    positioning.continuation.yield(.active(Self.makeFix(speed: 5.0, cog: 90.0)))
    try await waitFor { service.state?.courseState == .active }
    let initialCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(initialCOG - 90.0) < 0.1)

    // 2. Brief single-fix COG glitch inside the 2 s damping window coasts on the buffered heading.
    // Use a distinct speed so the UI throttle emits an updated state, proving the nil-COG fix was processed.
    await clock.advance(by: .seconds(1.1))
    let transientNilCOGFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45, longitude: 45),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Self.referenceDate
    )
    positioning.continuation.yield(.active(transientNilCOGFix))
    try await waitFor {
      guard let sog = service.state?.smoothedSOG?.converted(to: .knots).value else { return false }
      return abs(sog - 6.0) < 0.01
    }
    #expect(service.state?.courseState == .active)
    let coastedCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(coastedCOG - 90.0) < 0.1)

    // 3. Past the 2 s damping window with still no valid COG, the buffer ages out: COG must become nil (.invalid), not stay frozen at 90°.
    await clock.advance(by: .seconds(1.5))
    positioning.continuation.yield(.active(transientNilCOGFix))
    try await waitFor { service.state?.courseState == .invalid }
    #expect(service.state?.smoothedCOG == nil)

    // 4. Once a fresh valid COG arrives, courseState returns to .active with the new heading.
    await clock.advance(by: .seconds(1.1))
    positioning.continuation.yield(.active(Self.makeFix(speed: 5.0, cog: 210.0)))
    try await waitFor { service.state?.courseState == .active }
    let recoveredCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(recoveredCOG - 210.0) < 0.1)
  }

  @Test("Signal loss clears smoothedCOG and COG buffer so rapid recovery is not polluted")
  @MainActor
  func testLostSignalClearsCOGAndBuffer() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.cogDampingDuration = 2.0
    service.start()
    defer { service.stop() }

    positioning.continuation.yield(.active(Self.makeFix(speed: 5.0, cog: 245.0)))
    try await waitFor { service.state?.courseState == .active }
    let initialCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(initialCOG - 245.0) < 0.1)

    // GPS signal lost: SOG and COG must both clear immediately.
    await clock.advance(by: .seconds(0.3))
    positioning.continuation.yield(.lost(StubError.lost))
    try await waitFor { service.state?.gpsState == .lost }
    #expect(service.state?.courseState == .stopped)
    #expect(service.state?.smoothedSOG == nil)
    #expect(service.state?.smoothedCOG == nil)

    // Rapid GPS recovery inside the 2 s damping window: the cleared buffer must not blend with 245°.
    await clock.advance(by: .seconds(0.3))
    positioning.continuation.yield(.active(Self.makeFix(speed: 5.0, cog: 65.0)))
    try await waitFor { service.state?.gpsState == .active && service.state?.courseState == .active }
    let recoveredCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(recoveredCOG - 65.0) < 0.1)
  }

  @Test("Stationary timeout clears smoothedCOG and COG buffer so recovery is not polluted")
  @MainActor
  func testStationaryTimeoutClearsCOGAndBuffer() async throws {
    let positioning = MockPositioningService()
    positioning.currentDistanceFilter = .unfiltered
    let clock = TestClock()
    let service = Self.makeService(positioning, clock)
    service.cogDampingDuration = 10.0
    service.start()
    defer { service.stop() }

    positioning.continuation.yield(.active(Self.makeFix(speed: 4.0, cog: 245.0)))
    try await waitFor { service.state?.courseState == .active }
    try await clock.waitForSuspension()

    // 4.5 s silence triggers the 4 s unfiltered stationary timeout (still inside the 10 s COG damping window).
    await clock.advance(by: .seconds(4.5))
    try await waitFor { service.state?.courseState == .stopped }
    #expect(service.state?.gpsState == .active)
    #expect(service.state?.smoothedSOG == nil)
    #expect(service.state?.smoothedCOG == nil)

    // Moving fix inside the 10 s damping window must not average with the pre-stop 245° sample.
    await clock.advance(by: .seconds(0.5))
    positioning.continuation.yield(.active(Self.makeFix(speed: 4.0, cog: 120.0)))
    try await waitFor { service.state?.courseState == .active }
    let recoveredCOG = try #require(service.state?.smoothedCOG?.converted(to: .degrees).value)
    #expect(abs(recoveredCOG - 120.0) < 0.1)
  }

  private enum StubError: Error { case lost }
}

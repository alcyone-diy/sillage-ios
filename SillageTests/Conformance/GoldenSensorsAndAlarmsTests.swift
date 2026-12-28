//
//  GoldenSensorsAndAlarmsTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-27.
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

@MainActor
@Suite("Golden Conformance — Sensors, Tracking & Alarms", .serialized)
struct GoldenSensorsAndAlarmsTests {

  private final class VirtualDateBox: Sendable {
    private let mutex: Mutex<Date>
    init(_ date: Date) {
      self.mutex = Mutex(date)
    }
    var date: Date {
      get { mutex.withLock { $0 } }
      set { mutex.withLock { $0 = newValue } }
    }
  }

  // MARK: - Active Navigation Scenarios (Manual Commands vs Arrival Radius)

  @Test("Active navigation scenarios (manual route commands & arrival auto-advance)")
  func activeNavigationScenarios() async throws {
    let scenarios = try GoldenTestVectorsFixture.load().suites.activeNavigationScenarios
    #expect(!scenarios.isEmpty)

    for scenario in scenarios {
      if scenario.conformanceBasis == .safetyInvariantTarget {
        await withKnownIssue(Comment(rawValue: scenario.divergenceNote ?? "Known SAFETY_INVARIANTS.md §4 divergence")) {
          try await runActiveNavigationScenario(scenario)
        }
      } else {
        try await runActiveNavigationScenario(scenario)
      }
    }
  }

  private func runActiveNavigationScenario(_ scenario: GoldenActiveNavigationScenarioVector) async throws {
    final class StateBox { var state: InstrumentState? }
    let stateBox = StateBox()
    let db = try DatabaseManager.inMemory()
    let (stream, continuation) = AsyncStream<InstrumentState>.makeStream()
    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { stateBox.state },
      observeInstrumentState: { stream },
      setPositioningHeartbeat: { _ in }
    )
    await service.start()
    defer {
      service.stop()
      routeService.stop()
    }

    let points = scenario.routePoints.map { RoutePoint(coordinate: $0.clCoordinate) }
    let route = try await routeService.createRoute(name: "GoldenRoute", points: points)
    let refDate = Date(timeIntervalSince1970: 1_700_000_000)

    for (index, step) in scenario.steps.enumerated() {
      switch step.eventType {
      case "instrument_update":
        let vessel = try #require(step.vessel, "[\(scenario.id) step \(index)] missing vessel")
        let gpsState: GPSState = switch vessel.gpsState {
        case "active": .active
        case "degraded": .degraded
        case "stale": .stale
        default: .lost
        }
        let state = InstrumentState(
          coordinate: CLLocationCoordinate2D(latitude: vessel.latDeg, longitude: vessel.lonDeg),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
          smoothedSOG: Measurement(value: 5.0, unit: .knots),
          smoothedCOG: Measurement(value: 90.0, unit: .degrees),
          courseState: .active,
          gpsState: gpsState,
          sensorTimestamp: refDate,
          systemDate: refDate
        )
        stateBox.state = state
        continuation.yield(state)
        await settle()
      case "start_route":
        let dir: RouteDirection = step.direction == "backward" ? .backward : .forward
        let startIdx = try #require(step.targetIndex)
        try await service.startRoute(routeID: route.id, direction: dir, startIndex: startIdx, replacingActiveNavigation: true)
        await settle()
      case "direct_to":
        let targetIdx = try #require(step.targetIndex)
        _ = service.directTo(index: targetIdx)
        await settle()
      case "previous_waypoint":
        _ = service.previousWaypoint()
        await settle()
      case "reverse":
        _ = service.reverse()
        await settle()
      default:
        Issue.record("[\(scenario.id)] unsupported event_type \(step.eventType)")
      }

      #expect(service.isActive == step.expected.isActive, "[\(scenario.id) step \(index)] isActive mismatch")
      let actualDir = service.activeRoute.map { $0.direction == .backward ? "backward" : "forward" }
      #expect(actualDir == step.expected.direction, "[\(scenario.id) step \(index)] direction mismatch")
      #expect(service.activeRoute?.targetIndex == step.expected.targetIndex, "[\(scenario.id) step \(index)] targetIndex expected \(String(describing: step.expected.targetIndex)), got \(String(describing: service.activeRoute?.targetIndex))")
    }
    await service.flushPersistence()
  }

  // MARK: - Instrument Damping & Watchdogs

  @Test("Instrument damping & silence watchdog scenarios")
  func instrumentDampingScenarios() async throws {
    let scenarios = try GoldenTestVectorsFixture.load().suites.instrumentDampingScenarios
    #expect(!scenarios.isEmpty)

    for scenario in scenarios {
      if scenario.conformanceBasis == .safetyInvariantTarget {
        await withKnownIssue(Comment(rawValue: scenario.divergenceNote ?? "Known SAFETY_INVARIANTS.md divergence")) {
          try await runInstrumentDampingScenario(scenario)
        }
      } else {
        try await runInstrumentDampingScenario(scenario)
      }
    }
  }

  private func runInstrumentDampingScenario(_ scenario: GoldenInstrumentDampingScenarioVector) async throws {
    let positioning = MockPositioningService()
    if scenario.config.unfilteredHeartbeat {
      positioning.currentDistanceFilter = .unfiltered
    }
    let clock = TestClock<Duration>()
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let dateBox = VirtualDateBox(baseDate)

    let service = InstrumentDampingService(
      positioningService: positioning,
      clock: clock,
      staleThreshold: .seconds(scenario.config.staleThresholdS),
      watchdogTickInterval: .seconds(1),
      dateProvider: { dateBox.date }
    )
    service.cogDampingDuration = scenario.config.cogDampingDurationS
    service.start()
    defer { service.stop() }
    await settle()

    var currentT = 0.0
    for (index, step) in scenario.steps.enumerated() {
      let delta = step.tSeconds - currentT
      if delta > 0 {
        await advanceClock(clock, dateBox: dateBox, by: delta)
        currentT = step.tSeconds
      }

      switch step.eventType {
      case "fix":
        let fixSpec = try #require(step.fix, "[\(scenario.id) step \(index)] missing fix")
        let fix = NavigationFix(
          coordinate: CLLocationCoordinate2D(latitude: fixSpec.latDeg, longitude: fixSpec.lonDeg),
          horizontalAccuracy: Measurement(value: fixSpec.horizontalAccuracyM, unit: .meters),
          courseOverGround: fixSpec.cogDegTrue.map { Measurement(value: $0, unit: .degrees) },
          courseOverGroundAccuracy: nil,
          speedOverGround: fixSpec.sogKt.map { Measurement(value: $0, unit: .knots) },
          speedOverGroundAccuracy: nil,
          timestamp: dateBox.date.addingTimeInterval(-fixSpec.fixAgeS)
        )
        let state: PositioningState = fixSpec.signalState == "degraded" ? .degraded(fix) : .active(fix)
        positioning.yieldLocation(state)
        await settle()
      case "advance_time":
        await settle()
      case "signal_lost":
        positioning.yieldLocation(.lost(NSError(domain: "GoldenConformance", code: 1)))
        await settle()
      default:
        Issue.record("[\(scenario.id)] unsupported event_type \(step.eventType)")
      }

      let actual = try #require(service.state, "[\(scenario.id) step \(index)] InstrumentState is nil")
      #expect(gpsStateCode(actual.gpsState) == step.expected.gpsState, "[\(scenario.id) step \(index)] gps_state mismatch")
      #expect(courseStateCode(actual.courseState) == step.expected.courseState, "[\(scenario.id) step \(index)] course_state mismatch")

      if let expectedCog = step.expected.smoothedCogDegTrue, let tol = step.expected.cogToleranceDeg {
        let cog = try #require(actual.smoothedCOG?.converted(to: .degrees).value, "[\(scenario.id) step \(index)] expected smoothedCOG")
        let wrappedDiff = abs(((cog - expectedCog + 540.0).truncatingRemainder(dividingBy: 360.0)) - 180.0)
        #expect(wrappedDiff <= tol, "[\(scenario.id) step \(index)] COG expected \(expectedCog)°, got \(cog)°")
      } else {
        #expect(actual.smoothedCOG == nil, "[\(scenario.id) step \(index)] expected nil COG, got \(String(describing: actual.smoothedCOG))")
      }

      if let expectedSog = step.expected.smoothedSogKt, let tol = step.expected.sogToleranceKt {
        let sog = try #require(actual.smoothedSOG?.converted(to: .knots).value, "[\(scenario.id) step \(index)] expected smoothedSOG")
        #expect(abs(sog - expectedSog) <= tol, "[\(scenario.id) step \(index)] SOG expected \(expectedSog) kt, got \(sog) kt")
      } else {
        #expect(actual.smoothedSOG == nil, "[\(scenario.id) step \(index)] expected nil SOG")
      }
    }
  }

  // MARK: - Track Telemetry & Filters

  @Test("Track session telemetry & software filter scenarios")
  func trackTelemetryScenarios() throws {
    let scenarios = try GoldenTestVectorsFixture.load().suites.trackTelemetryScenarios
    #expect(!scenarios.isEmpty)

    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    for scenario in scenarios {
      var telemetry = TrackSessionTelemetry()
      let filters = TrackFilters(
        minDistance: Measurement(value: scenario.filters.minDistanceM, unit: .meters),
        minTimeInterval: Measurement(value: scenario.filters.minTimeIntervalS, unit: .seconds),
        maxHorizontalAccuracy: Measurement(value: 50.0, unit: .meters)
      )

      for (index, step) in scenario.steps.enumerated() {
        var outcome: String? = nil
        switch step.eventType {
        case "start":
          telemetry.start()
        case "pause":
          telemetry.pause()
        case "resume":
          telemetry.resume()
        case "stop":
          _ = telemetry.stop()
        case "fix":
          let f = try #require(step.fix, "[\(scenario.id) step \(index)] missing fix")
          let fix = NavigationFix(
            coordinate: CLLocationCoordinate2D(latitude: f.latDeg, longitude: f.lonDeg),
            horizontalAccuracy: Measurement(value: f.horizontalAccuracyM, unit: .meters),
            courseOverGround: nil,
            courseOverGroundAccuracy: nil,
            speedOverGround: f.sogKt.map { Measurement(value: $0, unit: .knots) },
            speedOverGroundAccuracy: nil,
            timestamp: baseDate.addingTimeInterval(step.tSeconds)
          )
          do {
            let result = try telemetry.process(fix: fix, filters: filters)
            outcome = result == .recorded ? "recorded" : "filtered_out"
          } catch TrackSessionTelemetry.ProcessError.invalidTimestamp {
            outcome = "invalid_timestamp"
          } catch TrackSessionTelemetry.ProcessError.invalidState {
            outcome = "invalid_state"
          }
        default:
          Issue.record("[\(scenario.id)] unsupported event_type \(step.eventType)")
        }

        #expect(outcome == step.expected.outcome, "[\(scenario.id) step \(index)] outcome mismatch")
        #expect(trackStateCode(telemetry.state) == step.expected.state, "[\(scenario.id) step \(index)] state mismatch")
        #expect(telemetry.totalPointCount == step.expected.totalPointCount, "[\(scenario.id) step \(index)] totalPointCount mismatch")

        if let expectedDist = step.expected.totalDistanceM, let tol = step.expected.distanceToleranceM {
          let dist = try #require(telemetry.totalDistanceOverGround?.converted(to: .meters).value)
          #expect(abs(dist - expectedDist) <= tol, "[\(scenario.id) step \(index)] distance mismatch: expected \(expectedDist), got \(dist)")
        } else {
          #expect(telemetry.totalDistanceOverGround == nil, "[\(scenario.id) step \(index)] expected nil distance")
        }

        if let expectedDur = step.expected.totalDurationS, let tol = step.expected.durationToleranceS {
          let dur = try #require(telemetry.totalDuration?.timeInterval)
          #expect(abs(dur - expectedDur) <= tol, "[\(scenario.id) step \(index)] duration mismatch: expected \(expectedDur), got \(dur)")
        } else {
          #expect(telemetry.totalDuration == nil, "[\(scenario.id) step \(index)] expected nil duration")
        }
      }
    }
  }

  // MARK: - Anchor Watch Scenarios

  @Test("Anchor watch scenarios (verified + tracked safety_invariant_target)")
  func anchorWatchScenarios() async throws {
    let scenarios = try GoldenTestVectorsFixture.load().suites.anchorWatchScenarios
    #expect(!scenarios.isEmpty)

    for scenario in scenarios {
      if scenario.conformanceBasis == .safetyInvariantTarget {
        await withKnownIssue(Comment(rawValue: scenario.divergenceNote ?? "Known SAFETY_INVARIANTS.md divergence")) {
          try await runAnchorScenario(scenario)
        }
      } else {
        try await runAnchorScenario(scenario)
      }
    }
  }

  private func runAnchorScenario(_ scenario: GoldenAnchorWatchScenarioVector) async throws {
    let gps = MockPositioningService()
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let notifications = MockNotificationService()
    let permissions = MockPermissionService()
    let monitoring = MockBackgroundMonitoringService()
    let audio = MockAlarmAudioService()
    let store = MockAnchorStateStore()
    let clock = TestClock<Duration>()
    let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
    let dateBox = VirtualDateBox(baseDate)

    // Keep monotonic time synchronized with virtual `t_seconds` for pending-drop cadence checks.
    let baseMonotonic = ContinuousClock.now
    let monotonicOffset = Mutex<Double>(0.0)

    let service = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: monitoring,
      alarmAudioService: audio,
      stateStore: store,
      clock: clock,
      now: { dateBox.date },
      monotonicNow: {
        let sec = monotonicOffset.withLock { $0 }
        return baseMonotonic.advanced(by: .seconds(sec))
      }
    )

    var currentT = 0.0
    for (index, step) in scenario.steps.enumerated() {
      let prevNotificationCount = notifications.sentNotifications.count
      let delta = step.tSeconds - currentT
      if delta > 0 {
        monotonicOffset.withLock { $0 = step.tSeconds }
        await advanceClock(clock, dateBox: dateBox, by: delta)
        currentT = step.tSeconds
      }

      switch step.eventType {
      case "drop_without_coordinate":
        service.drop(coordinate: nil, radius: Measurement(value: scenario.config.radiusM, unit: .meters))
        await settle()
      case "arm":
        let anchor = try #require(scenario.config.anchor, "[\(scenario.id)] arm requires anchor coordinate")
        service.arm(coordinate: anchor.clCoordinate, radius: Measurement(value: scenario.config.radiusM, unit: .meters))
        await settle()
      case "user_silence_alarm":
        service.silenceAlarm()
        await settle()
      case "advance_time":
        await settle()
      case "signal_lost":
        gps.yieldLocation(.lost(NSError(domain: "GoldenConformance", code: 1)))
        await settle()
      case "fix":
        let f = try #require(step.fix, "[\(scenario.id) step \(index)] missing fix")
        let fix = NavigationFix(
          coordinate: CLLocationCoordinate2D(latitude: f.latDeg, longitude: f.lonDeg),
          horizontalAccuracy: Measurement(value: f.horizontalAccuracyM, unit: .meters),
          courseOverGround: nil,
          courseOverGroundAccuracy: nil,
          speedOverGround: nil,
          speedOverGroundAccuracy: nil,
          timestamp: dateBox.date.addingTimeInterval(-f.fixAgeS)
        )
        gps.yieldLocation(f.signalState == "degraded" ? .degraded(fix) : .active(fix))
        await settle()
      default:
        Issue.record("[\(scenario.id)] unsupported event_type \(step.eventType)")
      }

      // Zero-wildcard assertions: every field is checked strictly, and null always asserts nil.
      let exp = step.expected
      #expect(anchorStatusCode(service.status) == exp.status, "[\(scenario.id) step \(index)] status expected \(exp.status), got \(service.status)")

      if let expectedAnchor = exp.anchorCoordinate {
        let actualCoord = try #require(service.activeWatch?.coordinate, "[\(scenario.id) step \(index)] expected anchor coordinate")
        #expect(abs(actualCoord.latitude - expectedAnchor.latDeg) <= 1e-6)
        #expect(abs(actualCoord.longitude - expectedAnchor.lonDeg) <= 1e-6)
      } else {
        #expect(service.activeWatch?.coordinate == nil, "[\(scenario.id) step \(index)] expected nil anchor_coordinate")
      }

      #expect(anchorTriggerCode(service.triggerReason) == exp.triggerReason, "[\(scenario.id) step \(index)] triggerReason expected \(String(describing: exp.triggerReason)), got \(String(describing: service.triggerReason))")
      #expect(service.isMuted == exp.isMuted, "[\(scenario.id) step \(index)] isMuted expected \(exp.isMuted), got \(service.isMuted)")
      #expect(service.isSensorDegraded == exp.isSensorDegraded, "[\(scenario.id) step \(index)] isSensorDegraded expected \(exp.isSensorDegraded), got \(service.isSensorDegraded)")
      #expect(service.isSignalUncertain == exp.isSignalUncertain, "[\(scenario.id) step \(index)] isSignalUncertain expected \(exp.isSignalUncertain), got \(service.isSignalUncertain)")
      #expect(audio.isPlaying == exp.sirenActive, "[\(scenario.id) step \(index)] sirenActive expected \(exp.sirenActive), got \(audio.isPlaying)")

      let didSendCritical = notifications.sentNotifications.count > prevNotificationCount
      #expect(didSendCritical == exp.criticalNotificationSent, "[\(scenario.id) step \(index)] criticalNotificationSent (per-step delta) expected \(exp.criticalNotificationSent), got \(didSendCritical)")

      if let expectedDist = exp.distanceM, let tol = exp.distanceToleranceM {
        let dist = try #require(service.currentDistance?.converted(to: .meters).value, "[\(scenario.id) step \(index)] missing currentDistance")
        #expect(abs(dist - expectedDist) <= tol, "[\(scenario.id) step \(index)] distance expected \(expectedDist) m, got \(dist) m")
      } else {
        #expect(service.currentDistance == nil, "[\(scenario.id) step \(index)] expected nil currentDistance, got \(String(describing: service.currentDistance))")
      }
    }

    service.disarm()
    await settle()
  }

  // MARK: - Barometer Pure Evaluation & OLS Regression

  @Test("Barometer OLS regression vectors")
  func barometerOlsRegression() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.barometerOlsRegression
    #expect(!vectors.isEmpty)

    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    for v in vectors {
      let readings = v.samples.map {
        BarometricReading(
          timestamp: baseDate.addingTimeInterval($0.tSeconds),
          pressure: Measurement(value: $0.pressureHpa, unit: .hectopascals)
        )
      }
      let actual = LinearRegressionCalculator.calculateTrend(from: readings, over: v.windowDurationS)?
        .converted(to: .hectopascals).value

      if let expected = v.expectedTrendHpa, let tol = v.toleranceHpa {
        let trend = try #require(actual, "[\(v.id)] expected trend \(expected), got nil")
        #expect(abs(trend - expected) <= tol, "[\(v.id)] expected \(expected) hPa, got \(trend) hPa")
      } else {
        #expect(actual == nil, "[\(v.id)] expected nil trend, got \(String(describing: actual))")
      }
    }
  }

  @Test("Barometer drop metrics & alarm sensitivity classification vectors")
  func barometerEvaluation() async throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.barometerEvaluation
    #expect(!vectors.isEmpty)

    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    for v in vectors {
      let readings3h = v.samples.map {
        BarometricReading(
          timestamp: baseDate.addingTimeInterval($0.tSeconds),
          pressure: Measurement(value: $0.pressureHpa, unit: .hectopascals)
        )
      }
      let readings1h = readings3h.filter { $0.timestamp >= baseDate.addingTimeInterval(-3600.0) }

      let drop1h = PressureDropCalculator.calculateMaxDrop(from: readings1h)?.converted(to: .hectopascals).value
      let drop3h = PressureDropCalculator.calculateMaxDrop(from: readings3h)?.converted(to: .hectopascals).value
      let trend3h = LinearRegressionCalculator.calculateTrend(from: readings3h, over: 10800.0)?.converted(to: .hectopascals).value

      if let expected1h = v.expectedMaxDrop1hHpa {
        let actual1h = try #require(drop1h, "[\(v.id)] expected drop1h \(expected1h), got nil")
        #expect(abs(actual1h - expected1h) <= v.toleranceHpa, "[\(v.id)] drop1h mismatch")
      } else {
        #expect(drop1h == nil, "[\(v.id)] expected nil drop1h, got \(String(describing: drop1h))")
      }

      if let expected3h = v.expectedMaxDrop3hHpa {
        let actual3h = try #require(drop3h, "[\(v.id)] expected drop3h \(expected3h), got nil")
        #expect(abs(actual3h - expected3h) <= v.toleranceHpa, "[\(v.id)] drop3h mismatch")
      } else {
        #expect(drop3h == nil, "[\(v.id)] expected nil drop3h")
      }

      if let expectedTrend = v.expectedTrend3hHpa {
        let actualTrend = try #require(trend3h, "[\(v.id)] expected trend3h \(expectedTrend), got nil")
        #expect(abs(actualTrend - expectedTrend) <= v.toleranceHpa, "[\(v.id)] trend3h mismatch: expected \(expectedTrend), got \(actualTrend)")
      } else {
        #expect(trend3h == nil, "[\(v.id)] expected nil trend3h")
      }

      let checkSensitivities: @MainActor () async throws -> Void = {
        for (sensitivity, expectedLevel) in [
          (BaroAlarmSensitivity.high, v.expectedAlarmBySensitivity.high),
          (BaroAlarmSensitivity.medium, v.expectedAlarmBySensitivity.medium),
          (BaroAlarmSensitivity.low, v.expectedAlarmBySensitivity.low)
        ] {
          let actualLevel = try await evaluateBarometerAlarm(readings: readings3h, now: baseDate, sensitivity: sensitivity)
          #expect(actualLevel == expectedLevel, "[\(v.id) sensitivity=\(sensitivity)] expected \(String(describing: expectedLevel)), got \(String(describing: actualLevel))")
        }
      }

      if v.conformanceBasis == .safetyInvariantTarget {
        await withKnownIssue(Comment(rawValue: v.divergenceNote ?? "Known SAFETY_INVARIANTS.md §5 divergence")) {
          try await checkSensitivities()
        }
      } else {
        try await checkSensitivities()
      }
    }
  }

  private func evaluateBarometerAlarm(
    readings: [BarometricReading],
    now: Date,
    sensitivity: BaroAlarmSensitivity
  ) async throws -> String? {
    let sorted = readings.sorted { $0.timestamp < $1.timestamp }
    let latest = try #require(sorted.last)
    let dbManager = try DatabaseManager.inMemory()
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { now })
    for reading in sorted.dropLast() {
      await store.add(reading: reading)
    }

    let preferences = MockPreferencesService()
    preferences.isBaroAlarmEnabled = true
    preferences.baroAlarmSensitivity = sensitivity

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
      dateProvider: { now }
    )
    service.startUpdates()
    defer { service.stopUpdates() }
    altimeter.emit(.pressure(latest.pressure))
    try await waitUntil { service.lastHistoryUpdate == now }
    return service.activeAlarm.map(weatherAlarmCode)
  }

  @Test("Barometer stateful scenarios (deadband, outliers, calibration, gap recovery)")
  func barometerScenarios() async throws {
    let scenarios = try GoldenTestVectorsFixture.load().suites.barometerScenarios
    #expect(!scenarios.isEmpty)

    for scenario in scenarios {
      if scenario.conformanceBasis == .safetyInvariantTarget {
        await withKnownIssue(Comment(rawValue: scenario.divergenceNote ?? "Known SAFETY_INVARIANTS.md §5 divergence")) {
          try await runBarometerScenario(scenario)
        }
      } else {
        try await runBarometerScenario(scenario)
      }
    }
  }

  private func runBarometerScenario(_ scenario: GoldenBarometerScenarioVector) async throws {
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let dateBox = VirtualDateBox(baseDate)
    let dbManager = try DatabaseManager.inMemory()
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { dateBox.date })

    let preferences = MockPreferencesService()
    preferences.isBaroAlarmEnabled = scenario.config.alarmEnabled
    preferences.baroAlarmSensitivity = switch scenario.config.sensitivity {
    case "high": .high
    case "low": .low
    default: .medium
    }
    preferences.barometerOffset = Measurement(value: scenario.config.initialOffsetHpa, unit: .hectopascals)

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
      dateProvider: { dateBox.date }
    )
    service.startUpdates()
    defer { service.stopUpdates() }
    await settle()

    for (index, step) in scenario.steps.enumerated() {
      dateBox.date = baseDate.addingTimeInterval(step.tSeconds)
      let prevPressure = service.currentPressure
      let prevNotificationCount = notifications.sentNotifications.count

      switch step.eventType {
      case "sample":
        let rawHpa = try #require(step.rawPressureHpa, "[\(scenario.id) step \(index)] missing raw_pressure_hpa")
        altimeter.emit(.pressure(Measurement(value: rawHpa, unit: .hectopascals)))
        await settle()
        try await Task.sleep(for: .milliseconds(30))
        await settle()
      case "set_calibration_offset":
        let newOffset = try #require(step.offsetHpa, "[\(scenario.id) step \(index)] missing offset_hpa")
        preferences.barometerOffset = Measurement(value: newOffset, unit: .hectopascals)
        await service.waitForPendingOffsetSync()
        await settle()
      case "set_sensitivity":
        let newSens = try #require(step.sensitivity, "[\(scenario.id) step \(index)] missing sensitivity")
        preferences.baroAlarmSensitivity = switch newSens {
        case "high": .high
        case "low": .low
        default: .medium
        }
        await settle()
      case "set_alarm_enabled":
        let enabled = try #require(step.alarmEnabled, "[\(scenario.id) step \(index)] missing alarm_enabled")
        preferences.isBaroAlarmEnabled = enabled
        await settle()
      default:
        Issue.record("[\(scenario.id)] unsupported event_type \(step.eventType)")
      }

      // Zero-wildcard assertions: every field is checked strictly, and null always asserts nil.
      let exp = step.expected
      let didPublish = service.currentPressure != prevPressure
      #expect(didPublish == exp.published, "[\(scenario.id) step \(index)] published expected \(exp.published), got \(didPublish)")

      if let expectedPressure = exp.currentPressureHpa, let tol = exp.pressureToleranceHpa {
        let actualPressure = try #require(service.currentPressure?.converted(to: .hectopascals).value, "[\(scenario.id) step \(index)] missing currentPressure")
        #expect(abs(actualPressure - expectedPressure) <= tol, "[\(scenario.id) step \(index)] pressure expected \(expectedPressure) hPa, got \(actualPressure) hPa")
      } else {
        #expect(service.currentPressure == nil, "[\(scenario.id) step \(index)] expected nil currentPressure, got \(String(describing: service.currentPressure))")
      }

      #expect(service.sensorState.rawValue == exp.sensorState, "[\(scenario.id) step \(index)] sensorState expected \(exp.sensorState), got \(service.sensorState.rawValue)")
      #expect(service.activeAlarm.map(weatherAlarmCode) == exp.alarmLevel, "[\(scenario.id) step \(index)] alarm expected \(String(describing: exp.alarmLevel)), got \(String(describing: service.activeAlarm))")

      let didNotify = notifications.sentNotifications.count > prevNotificationCount
      #expect(didNotify == exp.notificationSent, "[\(scenario.id) step \(index)] notificationSent expected \(exp.notificationSent), got \(didNotify)")
    }
  }

  // MARK: - Helpers

  private func settle(iterations: Int = 15) async {
    for _ in 0..<iterations { await Task.yield() }
  }

  private func advanceClock(
    _ clock: TestClock<Duration>,
    dateBox: VirtualDateBox,
    by seconds: Double
  ) async {
    var remaining = seconds
    while remaining > 0 {
      let step = min(1.0, remaining)
      dateBox.date = dateBox.date.addingTimeInterval(step)
      await clock.advance(by: .seconds(step))
      await settle(iterations: 8)
      remaining -= step
    }
  }

  private func gpsStateCode(_ state: GPSState) -> String {
    switch state {
    case .active: return "active"
    case .degraded: return "degraded"
    case .stale: return "stale"
    case .lost: return "lost"
    }
  }

  private func courseStateCode(_ state: CourseState) -> String {
    switch state {
    case .active: return "active"
    case .stopped: return "stopped"
    case .invalid: return "invalid"
    }
  }

  private func trackStateCode(_ state: TrackSessionTelemetry.State) -> String {
    switch state {
    case .stopped: return "stopped"
    case .pending: return "pending"
    case .recording: return "recording"
    case .paused: return "paused"
    }
  }

  private func anchorStatusCode(_ status: AnchorStatus) -> String {
    switch status {
    case .inactive: return "inactive"
    case .droppedPendingPosition: return "dropped_pending_position"
    case .dropped: return "dropped"
    case .armed: return "armed"
    case .dragging: return "dragging"
    }
  }

  private func anchorTriggerCode(_ reason: AnchorTriggerReason?) -> String? {
    guard let reason else { return nil }
    switch reason {
    case .distanceExceeded: return "distance_exceeded"
    case .poorAccuracy: return "poor_accuracy"
    case .gpsSignalLost: return "gps_signal_lost"
    case .debugSimulation: return "debug_simulation"
    }
  }

  private func weatherAlarmCode(_ level: WeatherAlarmLevel) -> String {
    switch level {
    case .vigilance: return "vigilance"
    case .squall: return "squall"
    case .gale: return "gale"
    case .storm: return "storm"
    }
  }
}

//
//  AnchorServiceAlarmEscalationTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import SillageLiveActivityShared
import Synchronization
import Testing
@testable import Sillage

/// Cross-layer safety tests verifying that confirmed physical dragging (`.distanceExceeded`) always overrides
/// a previously silenced (or active) GPS sensor alarm (`.poorAccuracy` or `.gpsSignalLost`) across the real
/// `CoreLocationPositioningService -> AnchorService -> AnchorEvaluator -> AnchorViewModel / LiveActivity` chain.
///
/// Safety invariant (`SAFETY_INVARIANTS.md` §1):
/// - Real dragging always overrides a muted GPS alarm (siren unmuted + alert screen presented).
/// - No silent dead zone & no silent visible drag across `50 m < accuracy <= radius / 2`.
/// - No false auto-resolution on degraded GPS data.
@MainActor
@Suite
struct AnchorServiceAlarmEscalationTests {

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
  private final class EscalationSystemAlarmSpy: AnchorSystemAlarmClientProtocol {
    var isSupportedAndAuthorized: Bool = true
    private(set) var activeAlarmIDs: [UUID] = []
    private(set) var scheduledRequests: [AnchorSystemAlarmRequest] = []
    private(set) var stopOrCancelAllCount: Int = 0

    func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws {
      scheduledRequests.append(request)
      activeAlarmIDs.append(request.id)
    }

    func stopOrCancelAlarm(id: UUID) {
      activeAlarmIDs.removeAll { $0 == id }
    }

    @discardableResult
    func stopOrCancelAllAlarms() -> [UUID] {
      stopOrCancelAllCount += 1
      let removed = activeAlarmIDs
      activeAlarmIDs.removeAll()
      return removed
    }

    func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
      AsyncStream { _ in }
    }
  }

  @MainActor
  private final class RealChainEscalationSUT {
    let positioning: CoreLocationPositioningService
    let notifications = MockNotificationService()
    let audio = MockAlarmAudioService()
    let stateStore = MockAnchorStateStore()
    let systemAlarmClient = EscalationSystemAlarmSpy()
    let liveActivityClient = MockAnchorLiveActivityClient()
    let clock = TestClock<Duration>()
    let currentDate = AtomicDate()
    var isAppActive: Bool
    let orchestrator: AnchorAlertOrchestrator
    let service: AnchorService
    let viewModel: AnchorViewModel
    let liveActivityController: AnchorLiveActivityController
    let defaultAnchor = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)

    init(
      positioning: CoreLocationPositioningService,
      isAppActive: Bool = true,
      alarmKitAuthorized: Bool = true
    ) {
      self.positioning = positioning
      self.isAppActive = isAppActive
      self.systemAlarmClient.isSupportedAndAuthorized = alarmKitAuthorized

      let prefs = MockPreferencesService()
      prefs.clearAll()
      let date = currentDate
      var activeCheck: (@MainActor () -> Bool)?

      self.orchestrator = AnchorAlertOrchestrator(
        alarmAudioService: audio,
        notificationService: notifications,
        systemAlarmClient: systemAlarmClient,
        isAppActive: { activeCheck?() ?? true },
        now: { date.current },
        acquireBackgroundTask: { _ in nil }
      )

      let anchorService = AnchorService(
        positioningService: positioning,
        preferencesService: prefs,
        notificationService: notifications,
        permissionService: MockPermissionService(),
        backgroundMonitoringService: MockBackgroundMonitoringService(),
        alarmAudioService: audio,
        stateStore: stateStore,
        alertOrchestrator: orchestrator,
        degradedAlertDelay: .seconds(2),
        clock: clock,
        now: { date.current }
      )
      self.service = anchorService
      self.viewModel = AnchorViewModel(anchorService: anchorService)
      self.liveActivityController = AnchorLiveActivityController(
        anchorService: anchorService,
        client: liveActivityClient,
        clock: clock,
        now: { date.current },
        isAppActive: { activeCheck?() ?? true }
      )

      activeCheck = { [weak self] in self?.isAppActive ?? true }
    }

    static func makeSettledPositioning() async -> CoreLocationPositioningService {
      let positioning = CoreLocationPositioningService(initialAccuracyMode: .best)
      var authIterator = positioning.authorizationStatusStream.makeAsyncIterator()
      _ = await authIterator.next()
      return positioning
    }

    static func makeSettled(
      isAppActive: Bool = true,
      alarmKitAuthorized: Bool = true
    ) async -> RealChainEscalationSUT {
      let positioning = await makeSettledPositioning()
      let sut = RealChainEscalationSUT(
        positioning: positioning,
        isAppActive: isAppActive,
        alarmKitAuthorized: alarmKitAuthorized
      )
      await sut.liveActivityController.reconcileActivities(for: sut.service.currentState)
      sut.liveActivityController.start()
      await sut.settle()
      return sut
    }

    func tearDown() {
      liveActivityController.stop()
      orchestrator.stop()
      service.clear()
    }

    func settle(iterations: Int = 25) async {
      for _ in 0..<iterations { await Task.yield() }
    }

    func arm(
      coordinate: CLLocationCoordinate2D? = nil,
      radiusMeters: Double
    ) async {
      service.arm(
        coordinate: coordinate ?? defaultAnchor,
        radius: Measurement(value: radiusMeters, unit: .meters)
      )
      await settle()
    }

    func advance(seconds: Double) async {
      var remaining = seconds
      while remaining > 0 {
        let step = min(1.0, remaining)
        currentDate.advance(by: step)
        await clock.advance(by: .seconds(step))
        await settle()
        remaining -= step
      }
    }

    /// Advances virtual time directly to a known timer deadline in a single `TestClock` jump.
    func jump(seconds: Double) async {
      currentDate.advance(by: seconds)
      await clock.advance(by: .seconds(seconds))
      await settle(iterations: 10)
    }

    func deliverCoordinate(
      _ coordinate: CLLocationCoordinate2D,
      horizontalAccuracyMeters: Double,
      speedMetersPerSecond: Double = -1.0,
      speedAccuracyMetersPerSecond: Double = -1.0
    ) async throws {
      let timestamp = currentDate.advance(by: 0.001)
      var stateIterator = service.observeStateUpdates(replayCurrent: false).makeAsyncIterator()
      let location = CLLocation(
        coordinate: coordinate,
        altitude: 0,
        horizontalAccuracy: horizontalAccuracyMeters,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: speedMetersPerSecond,
        speedAccuracy: speedAccuracyMetersPerSecond,
        timestamp: timestamp
      )
      positioning.processLocation(location)
      _ = await stateIterator.next()
      await settle()
    }

    func deliverLocation(
      from anchor: CLLocationCoordinate2D? = nil,
      distanceMeters: Double,
      bearingDegrees: Double = 0.0,
      horizontalAccuracyMeters: Double,
      speedMetersPerSecond: Double = -1.0,
      speedAccuracyMetersPerSecond: Double = -1.0
    ) async throws {
      let origin = anchor ?? defaultAnchor
      let coordinate: CLLocationCoordinate2D
      if distanceMeters == 0 {
        coordinate = origin
      } else {
        coordinate = try #require(
          origin.greatCircleCoordinate(
            atDistance: Measurement(value: distanceMeters, unit: .meters),
            bearing: Measurement(value: bearingDegrees, unit: .degrees)
          )
        )
      }
      try await deliverCoordinate(
        coordinate,
        horizontalAccuracyMeters: horizontalAccuracyMeters,
        speedMetersPerSecond: speedMetersPerSecond,
        speedAccuracyMetersPerSecond: speedAccuracyMetersPerSecond
      )
    }
  }

  // MARK: - P0.2 Core Escalation Paths

  @Test("Silenced poorAccuracy alarm escalates immediately to distanceExceeded when GPS recovers outside circle")
  func silencedPoorAccuracyEscalatesToDistanceExceededOnAccurateFixOutsideCircle() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0)
    try await waitUntil { sut.liveActivityClient.requests.count == 1 }

    // 1. Poor accuracy (30 m > 25 m required, <= 50 m active stream) triggers `.poorAccuracy`.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 30.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }

    #expect(sut.service.status.isAlarm)
    if case .poorAccuracy = sut.service.alarmReason {} else {
      Issue.record("Expected .poorAccuracy, got \(String(describing: sut.service.alarmReason))")
    }
    #expect(sut.audio.isPlaying == true)
    #expect(MainPresentationPolicy.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == true)

    // 2. Skipper silences the poor-accuracy siren.
    sut.service.silenceAlarm()
    try await waitUntil {
      sut.viewModel.isAlertSilenced == true
        && sut.liveActivityClient.updates.last?.contentState.isMuted == true
    }
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(MainPresentationPolicy.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == false)
    #expect(sut.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .poorAccuracy))

    // 3. GPS recovers (5 m accuracy) while the vessel has drifted 110 m outside the 50 m circle.
    try await sut.deliverLocation(distanceMeters: 110.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil {
      sut.service.isMuted == false
        && sut.notifications.sentNotifications.count == 2
        && sut.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .distanceExceeded)
    }

    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.audio.startSirenCallCount == 2)

    if case .distanceExceeded(let distance, let radius) = sut.service.alarmReason {
      #expect(abs(distance.converted(to: .meters).value - 110.0) < 1.0)
      #expect(radius == Measurement(value: 50.0, unit: .meters))
    } else {
      Issue.record("Expected .distanceExceeded after escalation, got \(String(describing: sut.service.alarmReason))")
    }

    // Persisted session, ViewModel, full-screen alert presentation, notification, and Live Activity must all reflect real dragging.
    if case .distanceExceeded = sut.stateStore.session.status.alarmReason {} else {
      Issue.record("Persisted session must update status.alarmReason to .distanceExceeded")
    }
    #expect(sut.viewModel.isAlertSilenced == false)
    if case .distanceExceeded = sut.viewModel.alarmReason {} else {
      Issue.record("ViewModel alarmReason must update to .distanceExceeded")
    }
    #expect(MainPresentationPolicy.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == true)
    #expect(sut.notifications.sentNotifications.last?.title == String(localized: "⚓️ DRAGGING ANCHOR!"))

    let escalatedLiveState = try #require(sut.liveActivityClient.updates.last?.contentState)
    #expect(escalatedLiveState.watchStatus == .alarm(reason: .distanceExceeded))
    #expect(escalatedLiveState.isMuted == false)
    #expect(escalatedLiveState.canSilenceAlarm == true)
    #expect(escalatedLiveState.signalHealth == .nominal)

    // 4. Subsequent 1 Hz fixes outside the circle must NOT re-trigger duplicate notifications.
    try await sut.deliverLocation(distanceMeters: 125.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.audio.startSirenCallCount == 2)
    #expect(sut.notifications.sentNotifications.count == 2)
  }

  @Test("Silenced 60 s GNSS silence gpsSignalLost alarm escalates to distanceExceeded and schedules AlarmKit when locked")
  func silencedWatchdogGpsSignalLostEscalatesToDistanceExceededInBackground() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: true)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 4.0)
    try await waitUntil { sut.liveActivityClient.requests.count == 1 }

    // Phone locked; advance across the real 10 s uncertainty + 50 s silence watchdog thresholds (60 s total)
    // in two threshold-aligned TestClock jumps so the second `clock.sleep` registers deterministically without
    // 61 × 25 MainActor yields risking the 60 s suite timeout under heavy CI concurrency.
    sut.isAppActive = false
    await sut.jump(seconds: 10.0)
    #expect(sut.service.isSignalUncertain == true)
    await sut.jump(seconds: 51.0)
    try await waitUntil {
      sut.service.status == .alarm(reason: .gpsSignalLost)
        && sut.systemAlarmClient.scheduledRequests.count == 1
    }

    // Skipper silences the GPS-lost alarm from Lock Screen.
    sut.service.silenceAlarm()
    try await waitUntil { sut.liveActivityClient.updates.last?.contentState.isMuted == true }
    #expect(sut.service.isMuted == true)
    #expect(sut.systemAlarmClient.activeAlarmIDs.isEmpty)

    // GNSS recovers outside the 40 m circle while still locked -> must schedule a new AlarmKit `.distanceExceeded` alarm!
    try await sut.deliverLocation(distanceMeters: 85.0, bearingDegrees: 135.0, horizontalAccuracyMeters: 6.0)
    try await waitUntil {
      sut.service.isMuted == false
        && sut.systemAlarmClient.scheduledRequests.count == 2
        && sut.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .distanceExceeded)
    }

    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isMuted == false)
    let latestAlarm = try #require(sut.systemAlarmClient.scheduledRequests.last)
    if case .distanceExceeded = latestAlarm.reason {} else {
      Issue.record("Expected AlarmKit request with .distanceExceeded, got \(String(describing: latestAlarm.reason))")
    }
    let liveState = try #require(sut.liveActivityClient.updates.last?.contentState)
    #expect(liveState.isMuted == false)
    #expect(liveState.canSilenceAlarm == true)
  }

  @Test("Cross-layer large-radius escalation: silenced poorAccuracy or gpsSignalLost escalates immediately on 50 m..radius/2 degraded fix outside circle")
  func largeRadiusSilencedGpsAlarmEscalatesOnDegradedButTrustworthyFixOutsideCircle() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    // Radius 150 m -> requiredAccuracy = 75 m.
    await sut.arm(radiusMeters: 150.0)

    // 1. Degraded 120 m accuracy (> 75 m) triggers `.poorAccuracy` after 2 s debounce.
    try await sut.deliverLocation(distanceMeters: 20.0, horizontalAccuracyMeters: 120.0)
    await sut.advance(seconds: 2.0)
    try await waitUntil { sut.service.status.isAlarm && sut.notifications.sentNotifications.count == 1 }
    if case .poorAccuracy = sut.service.alarmReason {} else {
      Issue.record("Expected .poorAccuracy, got \(String(describing: sut.service.alarmReason))")
    }

    // 2. Skipper silences the poor-accuracy alarm.
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)

    // 3. GPS improves to 60 m accuracy: CoreLocationPositioningService still emits `.degraded` (> 50 m),
    //    but 60 m <= 75 m (`AnchorEvaluator.requiredAccuracy`) while vessel is at 260 m (> 150 m).
    //    Must escalate IMMEDIATELY (zero debounce) to `.distanceExceeded` and unmute!
    try await sut.deliverLocation(distanceMeters: 260.0, horizontalAccuracyMeters: 60.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 2 }

    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isMuted == false)
    #expect(sut.service.isSensorDegraded == true)
    #expect(sut.audio.isPlaying == true)
    if case .distanceExceeded(let distance, let radius) = sut.service.alarmReason {
      #expect(distance.converted(to: .meters).value > 255.0)
      #expect(radius == Measurement(value: 150.0, unit: .meters))
    } else {
      Issue.record("Expected .distanceExceeded on 60 m degraded fix for 150 m radius, got \(String(describing: sut.service.alarmReason))")
    }
  }

  @Test("Anti-meridian (±180°) crossing with nil SOG/COG escalates silenced GPS-lost alarm to distanceExceeded")
  func antiMeridianSilencedGpsLostEscalatesWithNilSogAndCog() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    let eastOfDateLine = CLLocationCoordinate2D(latitude: -16.8, longitude: 179.9997)
    let westOfDateLine = CLLocationCoordinate2D(latitude: -16.8, longitude: -179.9993) // ~106 m east across ±180°

    await sut.arm(coordinate: eastOfDateLine, radiusMeters: 45.0)

    // Trigger `.gpsSignalLost` through the real CoreLocation terminal-error `.lost` stream path.
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }

    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    // Recover across ±180° with nil SOG and nil COG (-1 course/speed in CLLocation).
    try await sut.deliverCoordinate(westOfDateLine, horizontalAccuracyMeters: 5.0)

    #expect(sut.service.status.isAlarm)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.service.latestFix?.speedOverGround == nil)
    #expect(sut.service.latestFix?.courseOverGround == nil)
    if case .distanceExceeded(let distance, _) = sut.service.alarmReason {
      #expect(distance.converted(to: .meters).value > 95.0)
      #expect(distance.converted(to: .meters).value < 120.0)
    } else {
      Issue.record("Expected .distanceExceeded across ±180°, got \(String(describing: sut.service.alarmReason))")
    }
  }

  // MARK: - Non-Escalation & Hysteresis Invariants

  @Test("Silenced distanceExceeded updates peak distance quietly, re-alerts on GPS loss transition, and debugSimulation stays muted outside")
  func silencedDistanceExceededAndDebugSimulationDoNotReEscalate() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0)

    // 1. Real `.distanceExceeded` -> silenced -> further drift updates peak distance WITHOUT unmuting, mutating status, or re-notifying.
    try await sut.deliverLocation(distanceMeters: 90.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    let initialStatus = sut.service.status
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    try await sut.deliverLocation(distanceMeters: 140.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.status == initialStatus)
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(sut.notifications.sentNotifications.count == 1)
    let peakDistance = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(peakDistance.converted(to: .meters).value - 140.0) < 1.0)

    // 2. Losing GPS while in silenced `.distanceExceeded` transitions to `.gpsSignalLost`, clears distance, and re-alerts.
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil {
      sut.service.status == .alarm(reason: .gpsSignalLost)
        && sut.notifications.sentNotifications.count == 2
    }
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.service.currentDistance == nil)

    // Silence GPS-lost, then recover outside circle -> transitions back to `.distanceExceeded`, re-alerts, and preserves episode peak!
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    try await sut.deliverLocation(distanceMeters: 110.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil {
      sut.service.isMuted == false
        && sut.notifications.sentNotifications.count == 3
    }
    if case .distanceExceeded = sut.service.alarmReason {} else {
      Issue.record("Expected .distanceExceeded after recovering outside circle")
    }
    let preservedPeak = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(preservedPeak.converted(to: .meters).value - 140.0) < 1.0)

    // 3. `.debugSimulation` -> silenced -> accurate fix outside simulated offset anchor stays muted.
    sut.service.clear()
    await sut.settle()
    let seedTimestamp = sut.currentDate.advance(by: 0.001)
    sut.positioning.processLocation(
      CLLocation(
        coordinate: sut.defaultAnchor,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: seedTimestamp
      )
    )
    sut.service.simulateDebugDragging()
    await sut.settle()
    #expect(sut.service.status == .alarm(reason: .debugSimulation))

    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    let sirenStartsAfterDebug = sut.audio.startSirenCallCount

    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.status == .alarm(reason: .debugSimulation))
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.startSirenCallCount == sirenStartsAfterDebug)
  }

  @Test("Unmuted GPS alarm recovering outside circle upgrades alarmReason to distanceExceeded once with a single state emission")
  func unmutedGpsAlarmUpgradesTriggerReasonOnceWithSingleStateEmission() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0)

    // Trigger `.gpsSignalLost` via 0 m accuracy and leave it UNMUTED.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 0.0)
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) && sut.notifications.sentNotifications.count == 1 }
    #expect(sut.service.isMuted == false)

    var emittedSnapshots: [AnchorState] = []
    let stream = sut.service.observeStateUpdates(replayCurrent: false)
    let collector = Task { @MainActor in
      for await state in stream {
        emittedSnapshots.append(state)
      }
    }
    defer { collector.cancel() }

    // Accurate fix outside circle upgrades reason to `.distanceExceeded` and emits exactly one state update.
    try await sut.deliverLocation(distanceMeters: 105.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 2 }

    #expect(emittedSnapshots.count == 1)
    if case .distanceExceeded = sut.service.alarmReason {} else {
      Issue.record("Expected unmuted .gpsSignalLost to upgrade to .distanceExceeded")
    }
    #expect(sut.notifications.sentNotifications.last?.title == String(localized: "⚓️ DRAGGING ANCHOR!"))

    // Next 1 Hz fix outside circle does not re-trigger notification.
    try await sut.deliverLocation(distanceMeters: 112.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.notifications.sentNotifications.count == 2)
  }

  // MARK: - Cross-Layer Escalation Matrix (Real CoreLocationPositioningService -> AnchorService)

  @Test(
    "Cross-layer invariant matrix: silenced GPS alarm escalates across all (radius, accuracy <= radius/2) regimes when outside circle",
    arguments: [50.0, 100.0, 150.0, 300.0, 500.0]
  )
  func crossLayerEscalationFromSilencedGpsAlarmMatrix(radius: Double) async throws {
    let positioning = await RealChainEscalationSUT.makeSettledPositioning()
    let accuraciesMeters: [Double] = [5.0, 25.0, 26.0, 50.0, 51.0, 60.0, 75.0, 76.0, 150.0, 250.0, 251.0]
    let requiredAccuracy = radius / 2.0

    for accuracy in accuraciesMeters {
      let sut = RealChainEscalationSUT(
        positioning: positioning,
        isAppActive: true,
        alarmKitAuthorized: false
      )
      defer { sut.tearDown() }

      await sut.arm(radiusMeters: radius)

      // Enter `.alarm(reason: .gpsSignalLost)` and silence it.
      try await sut.deliverLocation(distanceMeters: 5.0, horizontalAccuracyMeters: 0.0)
      #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
      sut.service.silenceAlarm()
      #expect(sut.service.isMuted == true)
      #expect(sut.audio.isPlaying == false)

      // Deliver fix outside guard circle with `accuracy`.
      try await sut.deliverLocation(
        distanceMeters: radius + 45.0,
        horizontalAccuracyMeters: accuracy
      )

      if accuracy <= requiredAccuracy {
        // Trustworthy fix (both `<= 50 m` active and `50 m < accuracy <= radius / 2` degraded):
        // must immediately escalate to `.distanceExceeded` and unmute the siren!
        #expect(
          sut.service.isMuted == false,
          "radius=\(radius)m, accuracy=\(accuracy)m must unmute and escalate silenced GPS alarm"
        )
        #expect(sut.audio.isPlaying == true)
        if case .distanceExceeded = sut.service.alarmReason {
          // Expected
        } else {
          Issue.record("radius=\(radius)m, accuracy=\(accuracy)m expected .distanceExceeded, got \(String(describing: sut.service.alarmReason))")
        }
      } else {
        // Untrustworthy fix (`accuracy > radius / 2`) arriving while in silenced `.gpsSignalLost`:
        // must NOT unmute, must keep status `.gpsSignalLost` before the 2 s quiet debounce, and must keep `currentDistance == nil`.
        #expect(
          sut.service.isMuted == true,
          "radius=\(radius)m, accuracy=\(accuracy)m (> \(requiredAccuracy)m) must not unmute on untrustworthy fix"
        )
        #expect(sut.audio.isPlaying == false)
        #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
        #expect(sut.service.currentDistance == nil)
      }
    }
  }

  @Test("Silenced GPS alarm does not escalate on inaccurate outside fix, and auto-resolves quietly after 5 accurate fixes inside circle")
  func silencedGpsAlarmIgnoresInaccurateOutsideFixAndAutoResolvesQuietlyInside() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0) // requiredAccuracy = 25 m

    // Trigger `.poorAccuracy` and silence it.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 35.0)
    try await waitUntil { sut.service.status.isAlarm }
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    // Outside circle (120 m) with still-untrustworthy accuracy (35 m > 25 m) must NOT unmute or escalate.
    try await sut.deliverLocation(distanceMeters: 120.0, horizontalAccuracyMeters: 35.0)
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    if case .poorAccuracy = sut.service.alarmReason {} else {
      Issue.record("Expected .poorAccuracy to remain until an accurate fix proves physical drag")
    }

    // 5 consecutive accurate fixes inside the circle resolve back to `.armed` without ever sounding the siren,
    // publishing live countdown progress (1/5..4/5) along the way.
    let sirenStartsBeforeRecovery = sut.audio.startSirenCallCount
    for step in 0..<AnchorService.fixesInsideCircleToResolve {
      try await sut.deliverLocation(distanceMeters: 12.0 + Double(step) * 0.1, horizontalAccuracyMeters: 5.0)
      if step + 1 < AnchorService.fixesInsideCircleToResolve {
        #expect(
          sut.service.autoResolveProgress == AnchorAutoResolveProgress(
            currentFixes: step + 1,
            requiredFixes: AnchorService.fixesInsideCircleToResolve
          )
        )
        #expect(sut.viewModel.autoResolveProgress == sut.service.autoResolveProgress)
        #expect(sut.viewModel.autoResolveDescription != nil)
      }
    }

    #expect(sut.service.status == .armed)
    #expect(sut.service.alarmReason == nil)
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.viewModel.autoResolveProgress == nil)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.startSirenCallCount == sirenStartsBeforeRecovery)
    #expect(sut.audio.isPlaying == false)
  }

  // MARK: - Peak Telemetry, Return Countdown, & Safety Regression Tests

  @Test("Peak max distance and max degradation track worst values without mutating status, and stay preserved during return countdown")
  func peakValuesAndAutoResolveCountdownAcrossAllModes() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0) // requiredAccuracy = 20 m

    // 1. Drag alarm: peak climbs 60 m -> 95 m, holds at 95 m when vessel moves to 70 m,
    //    without mutating `status`, then counts down 1/5..4/5 when vessel returns to 10 m while preserving max 95 m.
    try await sut.deliverLocation(distanceMeters: 60.0, horizontalAccuracyMeters: 5.0)
    let initialDragStatus = sut.service.status
    try await sut.deliverLocation(distanceMeters: 95.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 70.0, horizontalAccuracyMeters: 5.0)

    #expect(sut.service.status == initialDragStatus)
    let peakDist = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(peakDist.converted(to: .meters).value - 95.0) < 1.0)
    #expect(sut.notifications.sentNotifications.count == 1)

    for step in 1..<AnchorService.fixesInsideCircleToResolve {
      try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
      #expect(sut.service.autoResolveProgress?.currentFixes == step)
      #expect(sut.service.autoResolveProgress?.remainingFixes == AnchorService.fixesInsideCircleToResolve - step)
      #expect(sut.viewModel.compactAutoResolveDescription != nil)
      // Live distance reflects 10 m while peak stays at 95 m.
      #expect(abs((sut.service.currentDistance?.converted(to: .meters).value ?? -1) - 10.0) < 1.0)
      let currentPeak = try #require(sut.service.alarmPeaks.maxDistance)
      #expect(abs(currentPeak.converted(to: .meters).value - 95.0) < 1.0)
    }
    // 5th fix auto-resolves back to `.armed` and clears peaks.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.status == .armed)
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.service.alarmPeaks.isEmpty)

    // 2. Poor-accuracy alarm: peak degradation climbs 28 m -> 45 m -> 90 m (degraded stream), holds at 90 m when 30 m arrives.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 28.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 2 }
    let initialPoorStatus = sut.service.status
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 45.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 90.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 30.0)

    #expect(sut.service.status == initialPoorStatus)
    #expect(sut.service.alarmPeaks.maxAccuracy == Measurement(value: 90.0, unit: .meters))
    #expect(sut.notifications.sentNotifications.count == 2)
  }

  @Test("Oscillating 11 m <-> 14 m accuracy around 25 m radius (12.5 m threshold) never unmutes silenced drag or downgrades status")
  func accuracyOscillationAroundRadiusHalfNeverUnmutesSilencedDrag() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    // Default radius = 25 m -> requiredAccuracy = 12.5 m (both 11 m and 14 m are on the `.active` <= 50 m stream).
    await sut.arm(radiusMeters: 25.0)

    try await sut.deliverLocation(distanceMeters: 40.0, horizontalAccuracyMeters: 11.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    let dragStatus = sut.service.status
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    let sirenCountAfterSilence = sut.audio.startSirenCallCount

    // Oscillate 14 m <-> 11 m at 1 Hz for 6 seconds: must stay `.distanceExceeded`, stay muted, preserve 40 m peak,
    // and surface secondary degraded-GPS warning on 14 m fixes.
    for tick in 0..<6 {
      await sut.advance(seconds: 1.0)
      let acc = tick.isMultiple(of: 2) ? 14.0 : 11.0
      try await sut.deliverLocation(distanceMeters: 40.0, horizontalAccuracyMeters: acc)
      #expect(sut.service.status == dragStatus)
      #expect(sut.service.isMuted == true)
      #expect(sut.audio.isPlaying == false)
      #expect(sut.audio.startSirenCallCount == sirenCountAfterSilence)
      #expect(sut.notifications.sentNotifications.count == 1)
      let peak = try #require(sut.service.alarmPeaks.maxDistance)
      #expect(abs(peak.converted(to: .meters).value - 40.0) < 1.0)
      if acc > 12.5 {
        #expect(sut.viewModel.dragDegradedGpsDescription != nil)
      } else {
        #expect(sut.viewModel.dragDegradedGpsDescription == nil)
      }
    }
  }

  @Test("Continuous 1 Hz outward drift updates peak distance without bypassing Live Activity 30 s throttle or mutating status")
  func continuousOutwardDriftRespectsLiveActivityThrottleAndKeepsStatusDiscrete() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)
    try await waitUntil { sut.liveActivityClient.requests.count == 1 }

    // Trigger drag at 60 m -> immediate Live Activity update for `.armed -> .alarm`.
    try await sut.deliverLocation(distanceMeters: 60.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil {
      sut.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .distanceExceeded)
    }
    let dragStatus = sut.service.status
    let updatesAfterTrigger = sut.liveActivityClient.updates.count

    // Deliver 10 consecutive 1 Hz fixes drifting outward from 65 m to 110 m (10 s < 30 s throttle window).
    for step in 1...10 {
      await sut.advance(seconds: 1.0)
      try await sut.deliverLocation(distanceMeters: 60.0 + Double(step) * 5.0, horizontalAccuracyMeters: 5.0)
      #expect(sut.service.status == dragStatus)
    }

    let peakDist = try #require(sut.service.alarmPeaks.maxDistance)
    #expect(abs(peakDist.converted(to: .meters).value - 110.0) < 1.0)
    #expect(sut.liveActivityClient.updates.count == updatesAfterTrigger)
  }

  @Test("Silence watchdog transitions active alarms to gpsLost, quiet gpsLost -> poorAccuracy preserves mute, and all gpsLost distance breaches stay closed")
  func silenceWatchdogQuietTransitionAndGpsLostDistanceGuards() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    // Radius 150 m -> requiredAccuracy = 75 m.
    await sut.arm(radiusMeters: 150.0)

    // 1. Trigger drag, silence it, then freeze GPS silently for 60 s -> transitions to `.gpsSignalLost`, unmutes, clears distance.
    try await sut.deliverLocation(distanceMeters: 220.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    await sut.jump(seconds: 10.0)
    #expect(sut.service.isSignalUncertain == true)
    await sut.jump(seconds: 51.0)
    try await waitUntil {
      sut.service.status == .alarm(reason: .gpsSignalLost)
        && sut.notifications.sentNotifications.count == 2
    }
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.liveActivityClient.updates.last?.contentState.vesselPoint == nil)
    #expect(sut.liveActivityClient.updates.last?.contentState.gpsAccuracy == nil)
    let swingCountAtGpsLoss = sut.service.activeWatch?.swingHistory.count ?? 0

    // 2. Breach #1: Degraded 60 m fix (<= 75 m) inside 150 m circle during `.gpsSignalLost` must keep
    //    `latestFix`, `gpsAccuracy`, and `currentDistance` all `nil` (no bogus Lock Screen mini-radar dot).
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.service.activeWatch?.swingHistory.count == swingCountAtGpsLoss)
    #expect(sut.liveActivityClient.updates.last?.contentState.vesselPoint == nil)
    #expect(sut.liveActivityClient.updates.last?.contentState.gpsAccuracy == nil)

    // 3. Breach #3: HAL glitch `0.0 m` accuracy while ALREADY in `.gpsSignalLost` must keep `currentDistance == nil`, `latestFix == nil`, `gpsAccuracy == nil`, and not re-alert.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 0.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.notifications.sentNotifications.count == 2)

    // 4. Breach #2: Stale cached fix (age 300 s) inside circle during `.gpsSignalLost` must NOT set `latestFix`, `gpsAccuracy`, `currentDistance`, or increment countdown.
    let staleCoord = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 10.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    let staleTimestamp = sut.currentDate.current.addingTimeInterval(-300.0)
    sut.positioning.processLocation(
      CLLocation(
        coordinate: staleCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: staleTimestamp
      )
    )
    await sut.settle()
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.service.activeWatch?.swingHistory.count == swingCountAtGpsLoss)

    // 5. C1/C2 check: 2 live fixes start recovery watchdog -> 10 s silence immediately aborts `.gpsSignalLost`
    //    recovery (clears countdown, distance, latestFix, gpsAccuracy, and leaves `isSignalUncertain == false`
    //    rather than showing a contradictory "GPS-loss alarm imminent" under "GPS LOST").
    try await sut.deliverLocation(distanceMeters: 8.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 8.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.autoResolveProgress?.currentFixes == 2)
    await sut.jump(seconds: 10.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.isSignalUncertain == false)
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.service.isSensorDegraded == false)
    #expect(sut.notifications.sentNotifications.count == 2)

    // 6. Single isolated multipath blip (120 m > 75 m) while `.gpsSignalLost` is silenced must NOT transition
    //    to `.poorAccuracy` on its own or trigger a phantom wakeup 62 s later!
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 120.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.service.isMuted == true)

    await sut.advance(seconds: 2.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.latestFix == nil)
    await sut.jump(seconds: 61.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.isMuted == true)
    #expect(sut.notifications.sentNotifications.count == 2)

    // 7. Sustained poor accuracy (>= 2 live fixes separated by >= 2 s) transitions quietly to `.poorAccuracy`
    //    while preserving mute; subsequent 60 s GPS loss returns to `.gpsSignalLost` WITHOUT phantom unmute
    //    because `.gpsSignalLost` was already silenced in this unresolved GPS-alarm episode!
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 120.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.latestFix == nil)

    await sut.advance(seconds: 2.0)
    try await sut.deliverLocation(distanceMeters: 12.0, horizontalAccuracyMeters: 135.0)
    if case .poorAccuracy = sut.service.alarmReason {} else {
      Issue.record("Expected quiet transition to .poorAccuracy on 2nd sustained poor-accuracy fix, got \(String(describing: sut.service.alarmReason))")
    }
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(sut.notifications.sentNotifications.count == 2)
    #expect(sut.service.alarmPeaks.maxAccuracy == Measurement(value: 135.0, unit: .meters))
    #expect(sut.service.latestFix != nil)
    #expect(sut.service.currentDistance != nil)

    // 8. Watchdog runs after quiet transition to `.poorAccuracy`: 60 s silence returns to `.gpsSignalLost`,
    //    clears `latestFix`/`gpsAccuracy`/`currentDistance`, and preserves prior GPS-lost silence (0 phantom wakeups),
    //    whereas a subsequent confirmed drag outside the circle ALWAYS unmutes immediately!
    await sut.jump(seconds: 10.0)
    await sut.jump(seconds: 51.0)
    try await waitUntil {
      sut.service.status == .alarm(reason: .gpsSignalLost)
    }
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(sut.notifications.sentNotifications.count == 2)
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)

    try await sut.deliverLocation(distanceMeters: 220.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil {
      sut.service.isMuted == false && sut.notifications.sentNotifications.count == 3
    }
    if case .distanceExceeded = sut.service.alarmReason {} else {
      Issue.record("Expected confirmed drag to override silenced GPS episode")
    }
    #expect(sut.audio.isPlaying == true)
  }

  @Test("Offset system clock: progressing stale-timestamp fixes inside circle still auto-resolve an active alarm")
  func offsetClockProgressingFixesAutoResolveAlarm() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }

    // Simulate an iPad clock 5 minutes ahead of GNSS time: 1st fix establishes watermark (ignored),
    // next 5 strictly progressing fixes prove a live stream and auto-resolve to `.armed`.
    let insideCoord = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 8.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    let gnssStart = sut.currentDate.current.addingTimeInterval(-300.0)

    for step in 0...AnchorService.fixesInsideCircleToResolve {
      let timestamp = gnssStart.addingTimeInterval(Double(step))
      sut.positioning.processLocation(
        CLLocation(
          coordinate: insideCoord,
          altitude: 0,
          horizontalAccuracy: 5.0,
          verticalAccuracy: -1.0,
          course: -1.0,
          courseAccuracy: -1.0,
          speed: -1.0,
          speedAccuracy: -1.0,
          timestamp: timestamp
        )
      )
      await sut.settle()
      if step == 0 {
        #expect(sut.service.autoResolveProgress == nil)
        #expect(sut.service.currentDistance == nil)
      }
    }

    #expect(sut.service.status == .armed)
    #expect(sut.service.autoResolveProgress == nil)
  }

  @Test("AnchorSessionData decodes legacy snapshots without alarmPeaks and round-trips peak telemetry")
  func anchorSessionDataBackwardsCompatiblePeaksCodable() throws {
    let watch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      radius: Measurement(value: 40.0, unit: .meters)
    )
    let original = AnchorSessionData(
      activeWatch: watch,
      status: .alarm(reason: .distanceExceeded(
        distance: Measurement(value: 65.0, unit: .meters),
        radius: Measurement(value: 40.0, unit: .meters)
      )),
      alarmPeaks: AnchorAlarmPeaks(
        maxDistance: Measurement(value: 112.0, unit: .meters),
        maxAccuracy: Measurement(value: 85.0, unit: .meters)
      )
    )
    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(AnchorSessionData.self, from: encoded)
    #expect(decoded == original)

    // Pre-update persisted snapshot without `"alarmPeaks"` key must hydrate `maxDistance` from `.distanceExceeded`.
    let watchJSON = try String(decoding: JSONEncoder().encode(watch), as: UTF8.self)
    let statusJSON = try String(
      decoding: JSONEncoder().encode(
        AnchorStatus.alarm(reason: .distanceExceeded(
          distance: Measurement(value: 72.0, unit: .meters),
          radius: Measurement(value: 40.0, unit: .meters)
        ))
      ),
      as: UTF8.self
    )
    let legacyJSON = Data("{\"activeWatch\":\(watchJSON),\"status\":\(statusJSON)}".utf8)
    let hydrated = try JSONDecoder().decode(AnchorSessionData.self, from: legacyJSON)
    #expect(hydrated.alarmPeaks.maxDistance == Measurement(value: 72.0, unit: .meters))
    #expect(hydrated.alarmPeaks.maxAccuracy == nil)

    // C3 fail-safe: a corrupted optional `alarmPeaks` payload or negative measurement must NEVER
    // fail session decoding and disarm an active watch to `.inactive` (`SAFETY_INVARIANTS.md` §1).
    let corruptedPeaksJSON = Data("{\"activeWatch\":\(watchJSON),\"status\":\(statusJSON),\"alarmPeaks\":\"corrupted\"}".utf8)
    let survivedCorrupt = try JSONDecoder().decode(AnchorSessionData.self, from: corruptedPeaksJSON)
    #expect(survivedCorrupt.status.isAlarm)
    #expect(survivedCorrupt.activeWatch?.coordinate?.latitude == 45.0)
    #expect(survivedCorrupt.alarmPeaks.maxDistance == Measurement(value: 72.0, unit: .meters))

    let negativePeaks = AnchorAlarmPeaks(
      maxDistance: Measurement(value: -10.0, unit: .meters),
      maxAccuracy: Measurement(value: -5.0, unit: .meters)
    )
    let negativePeaksJSONString = try String(decoding: JSONEncoder().encode(negativePeaks), as: UTF8.self)
    let negativePayloadJSON = Data("{\"activeWatch\":\(watchJSON),\"status\":\(statusJSON),\"alarmPeaks\":\(negativePeaksJSONString)}".utf8)
    let sanitizedNegative = try JSONDecoder().decode(AnchorSessionData.self, from: negativePayloadJSON)
    #expect(sanitizedNegative.alarmPeaks.maxDistance == Measurement(value: 72.0, unit: .meters))
    #expect(sanitizedNegative.alarmPeaks.maxAccuracy == nil)

    // Partial corruption (`maxDistance: -10`, `maxAccuracy: 85`) must still re-hydrate `maxDistance` from status,
    // while non-alarm statuses (`.armed`) must purge any residual persisted peaks.
    let partialPeaks = AnchorAlarmPeaks(
      maxDistance: Measurement(value: -10.0, unit: .meters),
      maxAccuracy: Measurement(value: 85.0, unit: .meters)
    )
    let partialPeaksJSONString = try String(decoding: JSONEncoder().encode(partialPeaks), as: UTF8.self)
    let partialPayloadJSON = Data("{\"activeWatch\":\(watchJSON),\"status\":\(statusJSON),\"alarmPeaks\":\(partialPeaksJSONString)}".utf8)
    let hydratedPartial = try JSONDecoder().decode(AnchorSessionData.self, from: partialPayloadJSON)
    #expect(hydratedPartial.alarmPeaks.maxDistance == Measurement(value: 72.0, unit: .meters))
    #expect(hydratedPartial.alarmPeaks.maxAccuracy == Measurement(value: 85.0, unit: .meters))

    let armedResidualJSON = Data("{\"activeWatch\":\(watchJSON),\"status\":\"armed\",\"alarmPeaks\":\(partialPeaksJSONString)}".utf8)
    let hydratedArmed = try JSONDecoder().decode(AnchorSessionData.self, from: armedResidualJSON)
    #expect(hydratedArmed.alarmPeaks.isEmpty)
  }

  @Test("isSignalUncertain masks ViewModel distance/SOG at 10 s while capsule formats locale overshoot safely")
  func uncertainSignalMasksViewModelDistanceAndSogAndCapsuleFormatsLocaleOvershoot() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)

    // 1. Live fix while armed populates ViewModel distance and SOG; 10 s GNSS silence masks both in UI (`---`)
    //    while preserving domain `service.currentDistance` until the 60 s GPS-lost threshold (`anchor_seq_05b`).
    try await sut.deliverLocation(
      distanceMeters: 12.0,
      horizontalAccuracyMeters: 5.0,
      speedMetersPerSecond: 2.0,
      speedAccuracyMetersPerSecond: 0.4
    )
    #expect(sut.viewModel.currentDistance != nil)
    #expect(sut.viewModel.sog != nil)

    await sut.jump(seconds: 10.0)
    #expect(sut.service.isSignalUncertain == true)
    #expect(sut.service.currentDistance != nil)
    #expect(sut.viewModel.currentDistance == nil)
    #expect(sut.viewModel.sog == nil)

    // 2. Drag outside 40 m circle (55 m -> +15 m overshoot), then silence: capsule formats locale-aware overshoot.
    try await sut.deliverLocation(
      distanceMeters: 55.0,
      horizontalAccuracyMeters: 5.0,
      speedMetersPerSecond: 1.5,
      speedAccuracyMetersPerSecond: 0.4
    )
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    sut.service.silenceAlarm()

    let metricSubtitle = try #require(sut.viewModel.silencedCapsuleSubtitle(locale: Locale(identifier: "fr_FR")))
    let imperialSubtitle = try #require(sut.viewModel.silencedCapsuleSubtitle(locale: Locale(identifier: "en_US")))
    #expect(metricSubtitle.contains("+"))
    #expect(metricSubtitle.contains("m"))
    #expect(imperialSubtitle.contains("+"))
    #expect(imperialSubtitle.contains("ft"))

    // 3. 10 s silence during drag masks ViewModel distance/SOG and switches capsule to "Waiting for GPS...".
    await sut.jump(seconds: 10.0)
    #expect(sut.viewModel.isSignalUncertain == true)
    #expect(sut.viewModel.currentDistance == nil)
    #expect(sut.viewModel.sog == nil)
    #expect(sut.viewModel.silencedCapsuleSubtitle() == String(localized: "Waiting for GPS..."))

    // 4. Degraded GPS in `radius / 2 < accuracy <= 50 m` band (30 m > 20 m, <= 50 m active stream):
    //    both outside circle (70 m) and inside circle (12 m), Live Activity must map `signalHealth == .degraded`
    //    and the silenced capsule must prioritize the degraded-GPS warning over any noisy overshoot.
    try await sut.deliverLocation(distanceMeters: 70.0, horizontalAccuracyMeters: 30.0)
    #expect(sut.service.isSensorDegraded == false)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .degraded)
    #expect(sut.viewModel.silencedCapsuleSubtitle() == sut.viewModel.dragDegradedGpsDescription)

    try await sut.deliverLocation(distanceMeters: 12.0, horizontalAccuracyMeters: 30.0)
    #expect(sut.viewModel.currentDistance != nil)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .degraded)
    #expect(sut.viewModel.silencedCapsuleSubtitle() == sut.viewModel.dragDegradedGpsDescription)

    // 5. Accurate fix inside circle switches capsule to compact auto-resolve countdown ("1/5").
    try await sut.deliverLocation(distanceMeters: 12.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.viewModel.silencedCapsuleSubtitle() == sut.viewModel.compactAutoResolveDescription)
    #expect(sut.viewModel.silencedCapsuleSubtitle()?.contains("1/5") == true)
  }

  @Test("Manual anchor adjustment during active alarm resets countdown, recalculates drag peak, and preserves nil distance on GPS loss")
  func manualAnchorAdjustmentDuringAlarmResetsCountdownAndUpdatesPeaksSafely() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)

    // Trigger drag at 95 m, then deliver 2 accurate fixes back inside (10 m north) so countdown is at 2/5.
    try await sut.deliverLocation(distanceMeters: 95.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.autoResolveProgress?.currentFixes == 2)
    #expect(abs((sut.service.alarmPeaks.maxDistance?.converted(to: .meters).value ?? 0) - 95.0) < 1.0)

    // Move anchor 55 m south -> vessel (at 10 m north of original anchor) is now ~65 m from new anchor:
    // countdown must reset to nil and peak distance must reflect ~65 m relative to the new anchor (not stale 95 m).
    let shiftedAnchor = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 55.0, unit: .meters),
        bearing: Measurement(value: 180.0, unit: .degrees)
      )
    )
    sut.service.adjustAnchorPosition(to: shiftedAnchor)
    await sut.settle()

    #expect(sut.service.autoResolveProgress == nil)
    let newDistance = try #require(sut.service.currentDistance?.converted(to: .meters).value)
    let newPeak = try #require(sut.service.alarmPeaks.maxDistance?.converted(to: .meters).value)
    #expect(abs(newDistance - 65.0) < 1.5)
    #expect(abs(newPeak - 65.0) < 1.5)

    // Move anchor directly under the vessel (10 m north of original anchor) -> distance is now ~0 m <= 40 m:
    // peak must be cleared to nil (never clamped to nonsensical `max 40 m / 40 m`).
    let vesselCoord = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 10.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    sut.service.adjustAnchorPosition(to: vesselCoord)
    await sut.settle()
    #expect(sut.service.alarmPeaks.maxDistance == nil)

    // C2 check: Lose GPS, start mid-recovery countdown (2 fixes), then adjust anchor -> must discard
    // `latestFix`, `gpsAccuracy`, and `currentDistance` AND stop the recovery watchdog so `isSignalUncertain`
    // can never get stuck at `true` (`SAFETY_INVARIANTS.md` §1).
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }
    try await sut.deliverLocation(distanceMeters: 5.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 5.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.autoResolveProgress?.currentFixes == 2)
    sut.service.adjustAnchorPosition(to: sut.defaultAnchor)
    await sut.settle()
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
    #expect(sut.service.isSignalUncertain == false)
    await sut.jump(seconds: 65.0)
    #expect(sut.service.isSignalUncertain == false)
  }

  @Test("Debounced peak persistence avoids 1 Hz disk writes and flushes on background hook or 300 s TestClock timer")
  func debouncedPeakPersistenceFlushesOnBackgroundAndTimer() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)

    // Initial drag trigger at 60 m persists immediately.
    try await sut.deliverLocation(distanceMeters: 60.0, horizontalAccuracyMeters: 5.0)
    let initialSavedPeak = try #require(sut.stateStore.session.alarmPeaks.maxDistance?.converted(to: .meters).value)
    #expect(abs(initialSavedPeak - 60.0) < 1.0)

    // Outward drift to 85 m (delta > 2 m) updates in-memory peak immediately while deferring disk write.
    try await sut.deliverLocation(distanceMeters: 85.0, horizontalAccuracyMeters: 5.0)
    let inMemoryPeak = try #require(sut.service.alarmPeaks.maxDistance?.converted(to: .meters).value)
    #expect(abs(inMemoryPeak - 85.0) < 1.0)
    let preFlushSavedPeak = try #require(sut.stateStore.session.alarmPeaks.maxDistance?.converted(to: .meters).value)
    #expect(abs(preFlushSavedPeak - 60.0) < 1.0)

    // Background emergency flush writes pending peak and awaits store flush immediately.
    await sut.service.emergencyFlushAsync()
    let flushedSavedPeak = try #require(sut.stateStore.session.alarmPeaks.maxDistance?.converted(to: .meters).value)
    #expect(abs(flushedSavedPeak - 85.0) < 1.0)

    // Subsequent drift to 112 m flushes deterministically when `TestClock` advances 300 s.
    try await sut.deliverLocation(distanceMeters: 112.0, horizontalAccuracyMeters: 5.0)
    await sut.jump(seconds: 300.0)
    try await waitUntil {
      abs((sut.stateStore.session.alarmPeaks.maxDistance?.converted(to: .meters).value ?? 0) - 112.0) < 1.0
    }
  }

  @Test("C1/M2/M5: 10 s GNSS silence resets 4/5 auto-resolve streak, surfaces Live Activity .uncertain over degraded, and clears isSensorDegraded on 60 s GPS loss")
  func silenceDuringAutoResolveResetsStreakAndUpdatesLiveActivitySignalHealth() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)

    // 1. Trigger drag (70 m), silence it, then return inside for 4 consecutive fixes (4/5).
    try await sut.deliverLocation(distanceMeters: 70.0, horizontalAccuracyMeters: 5.0)
    sut.service.silenceAlarm()
    for _ in 0..<4 {
      try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    }
    #expect(sut.service.autoResolveProgress?.currentFixes == 4)

    // 2. 10 s of GNSS silence must reset the consecutive streak to 0 (`autoResolveProgress == nil`)
    //    and switch the silenced capsule to "Waiting for GPS..." (never "In zone — 4/5").
    await sut.jump(seconds: 10.0)
    #expect(sut.service.isSignalUncertain == true)
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.viewModel.autoResolveProgress == nil)
    #expect(sut.viewModel.silencedCapsuleSubtitle() == String(localized: "Waiting for GPS..."))

    // 3. 45 s more silence (55 s total) + ONE fix inside circle must NOT auto-resolve (must start back at 1/5)!
    await sut.jump(seconds: 45.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.status.isAlarm)
    #expect(sut.service.autoResolveProgress?.currentFixes == 1)

    // 4. M2 + M5: Degraded fix during drag (60 m acc > 50 m stream threshold), then 10 s silence:
    //    Live Activity `mapSignalHealth` must report `.uncertain` (so Lock Screen starts relative timer),
    //    and 60 s silence must transition to `.gpsSignalLost` with `isSensorDegraded == false`.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.isSensorDegraded == true)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .degraded)

    await sut.jump(seconds: 10.0)
    #expect(sut.service.isSignalUncertain == true)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .uncertain)

    await sut.jump(seconds: 51.0)
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }
    #expect(sut.service.isSensorDegraded == false)
    #expect(sut.service.currentDistance == nil)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.gpsAccuracy == nil)
  }

  @Test("C4: Stale cached fix outside circle during gpsSignalLost never falsely escalates, while offset-clock iPad escalates on 2nd progressing fix")
  func staleCachedFixNeverFalselyEscalatesGpsLostAndOffsetClockEscalatesOnSecondFix() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }
    sut.service.silenceAlarm()

    // 1. Replayed 5-minute-old cached fix OUTSIDE the circle (100 m) must NOT escalate or overwrite telemetry.
    let outsideCoord = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 100.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    let gnssT0 = sut.currentDate.current.addingTimeInterval(-300.0)
    sut.positioning.processLocation(
      CLLocation(
        coordinate: outsideCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: gnssT0
      )
    )
    await sut.settle()
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.isMuted == true)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.currentDistance == nil)

    // 2. On an offset-clock iPad, a 2nd fix 1 s later with strictly advancing timestamp proves a live stream
    //    and immediately escalates to `.distanceExceeded` and unmutes!
    sut.positioning.processLocation(
      CLLocation(
        coordinate: outsideCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: gnssT0.addingTimeInterval(1.0)
      )
    )
    try await waitUntil { sut.service.isMuted == false }
    if case .distanceExceeded = sut.service.alarmReason {} else {
      Issue.record("Expected 2nd progressing fix on offset clock to escalate to .distanceExceeded")
    }

    // 3. Stale replay during `.drag` with active 2/5 return streak resets countdown and does NOT overwrite `currentDistance`.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.autoResolveProgress?.currentFixes == 2)
    let distanceBeforeStale = try #require(sut.service.currentDistance)

    sut.positioning.processLocation(
      CLLocation(
        coordinate: outsideCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: gnssT0
      )
    )
    await sut.settle()
    #expect(sut.service.autoResolveProgress == nil)
    #expect(sut.service.currentDistance == distanceBeforeStale)

    // 4. Stale `.active` cached replay during degraded `.drag` must NOT clear `isSensorDegraded`
    //    or flip Live Activity `signalHealth` back to `.nominal`.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 60.0)
    #expect(sut.service.isSensorDegraded == true)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .degraded)

    sut.positioning.processLocation(
      CLLocation(
        coordinate: outsideCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: gnssT0
      )
    )
    await sut.settle()
    #expect(sut.service.isSensorDegraded == true)
    #expect(AnchorLiveActivityContentBuilder.mapSignalHealth(from: sut.service.currentState) == .degraded)
  }

  @Test("M4 & Minor #3/#4: debugSimulation ignores silence watchdog, descriptions respect explicit locale, and 15 s recovery window expires")
  func debugSimulationAndLocaleDescriptionsAndRecoveryWindowExpiry() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    // 1. M4: `simulateDebugDragging()` from `.inactive` must NOT degrade into `.gpsSignalLost` after 65 s of silence.
    sut.service.simulateDebugDragging()
    await sut.settle()
    #expect(sut.service.status == .alarm(reason: .debugSimulation))
    await sut.jump(seconds: 65.0)
    #expect(sut.service.status == .alarm(reason: .debugSimulation))
    #expect(sut.service.isSignalUncertain == false)

    // 2. Minor #3: `alarmReasonDescription(locale:)` and `dragDegradedGpsDescription(locale:)` respect explicit locale.
    sut.service.clear()
    await sut.arm(radiusMeters: 40.0)
    try await sut.deliverLocation(distanceMeters: 70.0, horizontalAccuracyMeters: 5.0)
    try await sut.deliverLocation(distanceMeters: 70.0, horizontalAccuracyMeters: 30.0)
    let reasonMetric = try #require(sut.viewModel.alarmReasonDescription(locale: Locale(identifier: "fr_FR")))
    let reasonImperial = try #require(sut.viewModel.alarmReasonDescription(locale: Locale(identifier: "en_US")))
    #expect(reasonMetric.contains("m"))
    #expect(reasonImperial.contains("ft"))
    let degradedMetric = try #require(sut.viewModel.dragDegradedGpsDescription(locale: Locale(identifier: "fr_FR")))
    let degradedImperial = try #require(sut.viewModel.dragDegradedGpsDescription(locale: Locale(identifier: "en_US")))
    #expect(degradedMetric.contains("m"))
    #expect(degradedImperial.contains("ft"))

    // 3. Pass 3 Medium #1 + Minor #4: An isolated 500 m multipath blip during `.gpsSignalLost` must NOT pollute
    //    `alarmPeaks.maxAccuracy`; once the 15 s recovery window expires, a later sustained 80 m -> 90 m recovery
    //    must record max 90 m (never the rejected 500 m blip).
    sut.service.clear()
    await sut.arm(radiusMeters: 40.0)
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }
    sut.service.silenceAlarm()

    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 500.0)
    #expect(sut.service.alarmPeaks.maxAccuracy == nil)
    await sut.jump(seconds: 16.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 80.0)
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.alarmPeaks.maxAccuracy == nil)

    await sut.advance(seconds: 2.0)
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 90.0)
    if case .poorAccuracy = sut.service.alarmReason {} else {
      Issue.record("Expected sustained 80 m -> 90 m fixes to transition to .poorAccuracy")
    }
    #expect(sut.service.alarmPeaks.maxAccuracy == Measurement(value: 90.0, unit: .meters))
  }

  @Test("Pass 3 Medium #2 & Minor #3: watermark survives GPS loss to block older cached batches, and sub-0.5 m overshoot never formats '+0 m'")
  func watermarkSurvivesGpsLossAndTinyOvershootAvoidsPlusZeroCapsule() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 40.0)

    // 1. Minor #3: Vessel at 40.3 m (radius 40.0 m) has +0.3 m overshoot (< 0.5 m):
    //    capsule must NOT display "+0 m outside zone", falling back to `alarmReasonDescription`.
    try await sut.deliverLocation(distanceMeters: 40.3, horizontalAccuracyMeters: 5.0)
    try await waitUntil { sut.service.status.isAlarm }
    sut.service.silenceAlarm()
    let tinyOvershootSubtitle = try #require(sut.viewModel.silencedCapsuleSubtitle(locale: Locale(identifier: "fr_FR")))
    #expect(!tinyOvershootSubtitle.contains("+0"))
    #expect(tinyOvershootSubtitle == sut.viewModel.alarmReasonDescription(locale: Locale(identifier: "fr_FR")))

    // 2. Medium #2: Watermark `lastWatchdogFixTimestamp` was established at `t_live`.
    //    After GPS drops into `.gpsSignalLost`, replaying a multi-fix cached batch OLDER than `t_live`
    //    (e.g. `t_live - 600 s .. t_live - 595 s`) with increasing timestamps must be rejected completely!
    let liveTimestamp = try #require(sut.service.latestFix?.timestamp)
    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    try await waitUntil { sut.service.status == .alarm(reason: .gpsSignalLost) }
    sut.service.silenceAlarm()

    let outsideCoord = try #require(
      sut.defaultAnchor.greatCircleCoordinate(
        atDistance: Measurement(value: 120.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    let olderBatchStart = liveTimestamp.addingTimeInterval(-600.0)
    for offset in 0..<6 {
      sut.positioning.processLocation(
        CLLocation(
          coordinate: outsideCoord,
          altitude: 0,
          horizontalAccuracy: 5.0,
          verticalAccuracy: -1.0,
          course: -1.0,
          courseAccuracy: -1.0,
          speed: -1.0,
          speedAccuracy: -1.0,
          timestamp: olderBatchStart.addingTimeInterval(Double(offset))
        )
      )
      await sut.settle()
    }
    #expect(sut.service.status == .alarm(reason: .gpsSignalLost))
    #expect(sut.service.isMuted == true)
    #expect(sut.service.latestFix == nil)
    #expect(sut.service.currentDistance == nil)

    // 3. Even if the system clock is 5 min ahead of GNSS, the very FIRST fix strictly newer than
    //    `liveTimestamp` immediately proves a live stream and escalates to `.distanceExceeded`!
    sut.currentDate.advance(by: 300.0)
    sut.positioning.processLocation(
      CLLocation(
        coordinate: outsideCoord,
        altitude: 0,
        horizontalAccuracy: 5.0,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: liveTimestamp.addingTimeInterval(5.0)
      )
    )
    try await waitUntil { sut.service.isMuted == false }
    if case .distanceExceeded = sut.service.alarmReason {} else {
      Issue.record("Expected 1st fix strictly newer than pre-loss watermark to escalate immediately")
    }
  }
}

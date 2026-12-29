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
      horizontalAccuracyMeters: Double
    ) async throws {
      let timestamp = currentDate.advance(by: 0.001)
      let location = CLLocation(
        coordinate: coordinate,
        altitude: 0,
        horizontalAccuracy: horizontalAccuracyMeters,
        verticalAccuracy: -1.0,
        course: -1.0,
        courseAccuracy: -1.0,
        speed: -1.0,
        speedAccuracy: -1.0,
        timestamp: timestamp
      )
      positioning.processLocation(location)
      try await waitUntil {
        self.service.latestFix?.timestamp == timestamp
      }
      await settle()
    }

    func deliverLocation(
      from anchor: CLLocationCoordinate2D? = nil,
      distanceMeters: Double,
      bearingDegrees: Double = 0.0,
      horizontalAccuracyMeters: Double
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
      try await deliverCoordinate(coordinate, horizontalAccuracyMeters: horizontalAccuracyMeters)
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

    #expect(sut.service.status == .dragging)
    if case .poorAccuracy = sut.service.triggerReason {} else {
      Issue.record("Expected .poorAccuracy, got \(String(describing: sut.service.triggerReason))")
    }
    #expect(sut.audio.isPlaying == true)
    #expect(ContentView.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == true)

    // 2. Skipper silences the poor-accuracy siren.
    sut.service.silenceAlarm()
    try await waitUntil {
      sut.viewModel.isAlertSilenced == true
        && sut.liveActivityClient.updates.last?.contentState.isMuted == true
    }
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(ContentView.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == false)
    #expect(sut.liveActivityClient.updates.last?.contentState.watchStatus == .dragging(reason: .poorAccuracy))

    // 3. GPS recovers (5 m accuracy) while the vessel has drifted 110 m outside the 50 m circle.
    try await sut.deliverLocation(distanceMeters: 110.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil {
      sut.service.isMuted == false
        && sut.notifications.sentNotifications.count == 2
        && sut.liveActivityClient.updates.last?.contentState.watchStatus == .dragging(reason: .distanceExceeded)
    }

    #expect(sut.service.status == .dragging)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.audio.startSirenCallCount == 2)

    if case .distanceExceeded(let distance, let radius) = sut.service.triggerReason {
      #expect(abs(distance.converted(to: .meters).value - 110.0) < 1.0)
      #expect(radius == Measurement(value: 50.0, unit: .meters))
    } else {
      Issue.record("Expected .distanceExceeded after escalation, got \(String(describing: sut.service.triggerReason))")
    }

    // Persisted session, ViewModel, full-screen alert presentation, notification, and Live Activity must all reflect real dragging.
    if case .distanceExceeded = sut.stateStore.session.triggerReason {} else {
      Issue.record("Persisted session must update triggerReason to .distanceExceeded")
    }
    #expect(sut.viewModel.isAlertSilenced == false)
    if case .distanceExceeded = sut.viewModel.triggerReason {} else {
      Issue.record("ViewModel triggerReason must update to .distanceExceeded")
    }
    #expect(ContentView.isAnchorAlertPresented(status: sut.viewModel.status, isAlertSilenced: sut.viewModel.isAlertSilenced) == true)
    #expect(sut.notifications.sentNotifications.last?.title == String(localized: "⚓️ DRAGGING ANCHOR!"))

    let escalatedLiveState = try #require(sut.liveActivityClient.updates.last?.contentState)
    #expect(escalatedLiveState.watchStatus == .dragging(reason: .distanceExceeded))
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
      sut.service.status == .dragging
        && sut.service.triggerReason == .gpsSignalLost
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
        && sut.liveActivityClient.updates.last?.contentState.watchStatus == .dragging(reason: .distanceExceeded)
    }

    #expect(sut.service.status == .dragging)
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
    try await waitUntil { sut.service.status == .dragging && sut.notifications.sentNotifications.count == 1 }
    if case .poorAccuracy = sut.service.triggerReason {} else {
      Issue.record("Expected .poorAccuracy, got \(String(describing: sut.service.triggerReason))")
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

    #expect(sut.service.status == .dragging)
    #expect(sut.service.isMuted == false)
    #expect(sut.service.isSensorDegraded == true)
    #expect(sut.audio.isPlaying == true)
    if case .distanceExceeded(let distance, let radius) = sut.service.triggerReason {
      #expect(distance.converted(to: .meters).value > 255.0)
      #expect(radius == Measurement(value: 150.0, unit: .meters))
    } else {
      Issue.record("Expected .distanceExceeded on 60 m degraded fix for 150 m radius, got \(String(describing: sut.service.triggerReason))")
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
    try await waitUntil { sut.service.status == .dragging && sut.service.triggerReason == .gpsSignalLost }

    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    // Recover across ±180° with nil SOG and nil COG (-1 course/speed in CLLocation).
    try await sut.deliverCoordinate(westOfDateLine, horizontalAccuracyMeters: 5.0)

    #expect(sut.service.status == .dragging)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.isPlaying == true)
    #expect(sut.service.latestFix?.speedOverGround == nil)
    #expect(sut.service.latestFix?.courseOverGround == nil)
    if case .distanceExceeded(let distance, _) = sut.service.triggerReason {
      #expect(distance.converted(to: .meters).value > 95.0)
      #expect(distance.converted(to: .meters).value < 120.0)
    } else {
      Issue.record("Expected .distanceExceeded across ±180°, got \(String(describing: sut.service.triggerReason))")
    }
  }

  // MARK: - Non-Escalation & Hysteresis Invariants

  @Test("Silenced distanceExceeded and debugSimulation alarms stay muted on subsequent fixes outside circle")
  func silencedDistanceExceededAndDebugSimulationDoNotReEscalate() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0)

    // 1. Real `.distanceExceeded` -> silenced -> further drift + transient GPS loss + recovery outside stays muted.
    try await sut.deliverLocation(distanceMeters: 90.0, horizontalAccuracyMeters: 5.0)
    try await waitUntil { sut.notifications.sentNotifications.count == 1 }
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    sut.positioning.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))
    await sut.settle()
    try await sut.deliverLocation(distanceMeters: 140.0, horizontalAccuracyMeters: 5.0)

    #expect(sut.service.status == .dragging)
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    #expect(sut.notifications.sentNotifications.count == 1)

    // 2. `.debugSimulation` -> silenced -> accurate fix outside simulated offset anchor stays muted.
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
    #expect(sut.service.triggerReason == .debugSimulation)

    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)
    let sirenStartsAfterDebug = sut.audio.startSirenCallCount

    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 5.0)
    #expect(sut.service.triggerReason == .debugSimulation)
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.startSirenCallCount == sirenStartsAfterDebug)
  }

  @Test("Unmuted GPS alarm recovering outside circle upgrades triggerReason to distanceExceeded once with a single state emission")
  func unmutedGpsAlarmUpgradesTriggerReasonOnceWithSingleStateEmission() async throws {
    let sut = await RealChainEscalationSUT.makeSettled(isAppActive: true, alarmKitAuthorized: false)
    defer { sut.tearDown() }

    await sut.arm(radiusMeters: 50.0)

    // Trigger `.gpsSignalLost` via 0 m accuracy and leave it UNMUTED.
    try await sut.deliverLocation(distanceMeters: 10.0, horizontalAccuracyMeters: 0.0)
    try await waitUntil { sut.service.status == .dragging && sut.notifications.sentNotifications.count == 1 }
    #expect(sut.service.triggerReason == .gpsSignalLost)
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
    if case .distanceExceeded = sut.service.triggerReason {} else {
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

      // Enter `.dragging(.gpsSignalLost)` and silence it.
      try await sut.deliverLocation(distanceMeters: 5.0, horizontalAccuracyMeters: 0.0)
      #expect(sut.service.status == .dragging)
      #expect(sut.service.triggerReason == .gpsSignalLost)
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
        if case .distanceExceeded = sut.service.triggerReason {
          // Expected
        } else {
          Issue.record("radius=\(radius)m, accuracy=\(accuracy)m expected .distanceExceeded, got \(String(describing: sut.service.triggerReason))")
        }
      } else {
        // Untrustworthy fix (`accuracy > radius / 2`): position cannot prove physical drag yet; stays muted.
        #expect(
          sut.service.isMuted == true,
          "radius=\(radius)m, accuracy=\(accuracy)m (> \(requiredAccuracy)m) must not unmute on untrustworthy fix"
        )
        #expect(sut.audio.isPlaying == false)
        #expect(sut.service.triggerReason == .gpsSignalLost)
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
    try await waitUntil { sut.service.status == .dragging }
    sut.service.silenceAlarm()
    #expect(sut.service.isMuted == true)

    // Outside circle (120 m) with still-untrustworthy accuracy (35 m > 25 m) must NOT unmute or escalate.
    try await sut.deliverLocation(distanceMeters: 120.0, horizontalAccuracyMeters: 35.0)
    #expect(sut.service.isMuted == true)
    #expect(sut.audio.isPlaying == false)
    if case .poorAccuracy = sut.service.triggerReason {} else {
      Issue.record("Expected .poorAccuracy to remain until an accurate fix proves physical drag")
    }

    // 5 consecutive accurate fixes inside the circle resolve back to `.armed` without ever sounding the siren.
    let sirenStartsBeforeRecovery = sut.audio.startSirenCallCount
    for step in 0..<AnchorService.fixesInsideCircleToResolve {
      try await sut.deliverLocation(distanceMeters: 12.0 + Double(step) * 0.1, horizontalAccuracyMeters: 5.0)
    }

    #expect(sut.service.status == .armed)
    #expect(sut.service.triggerReason == nil)
    #expect(sut.service.isMuted == false)
    #expect(sut.audio.startSirenCallCount == sirenStartsBeforeRecovery)
    #expect(sut.audio.isPlaying == false)
  }
}

//
//  AnchorLiveActivityFieldSafetyTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AppIntents
import Clocks
import CoreLocation
import Foundation
import os
import SillageLiveActivityShared
import Testing
@testable import Sillage

// MARK: - Local Test Doubles

private nonisolated final class FieldSafetyNotificationSpy: NotificationService, @unchecked Sendable {
  struct Sent: Equatable, Sendable {
    let title: String
    let body: String
    let identifier: String
    let isCritical: Bool
  }

  private struct State {
    var sent: [Sent] = []
    var clearAllCount: Int = 0
  }

  private let lock = OSAllocatedUnfairLock(initialState: State())

  var sent: [Sent] { lock.withLock { $0.sent } }
  var clearAllCount: Int { lock.withLock { $0.clearAllCount } }

  func sendNotification(title: String, body: String, identifier: String, delay: TimeInterval?) async throws {
    lock.withLock { $0.sent.append(Sent(title: title, body: body, identifier: identifier, isCritical: false)) }
  }

  func sendCriticalNotification(title: String, body: String, identifier: String, delay: TimeInterval?) async throws {
    lock.withLock { $0.sent.append(Sent(title: title, body: body, identifier: identifier, isCritical: true)) }
  }

  func clearAllNotifications() {
    lock.withLock { $0.clearAllCount += 1 }
  }

  func cancelNotification(identifier: String) {}
}

@MainActor
private final class FieldSafetySystemAlarmClient: AnchorSystemAlarmClientProtocol {
  var isSupportedAndAuthorized: Bool = true
  var activeAlarmIDs: [UUID] = []

  private(set) var scheduledRequests: [AnchorSystemAlarmRequest] = []
  private(set) var stoppedOrCancelledIDs: [UUID] = []
  private(set) var stopOrCancelAllCount: Int = 0

  func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws {
    scheduledRequests.append(request)
    activeAlarmIDs.append(request.id)
  }

  func stopOrCancelAlarm(id: UUID) {
    stoppedOrCancelledIDs.append(id)
    activeAlarmIDs.removeAll { $0 == id }
  }

  @discardableResult
  func stopOrCancelAllAlarms() -> [UUID] {
    stopOrCancelAllCount += 1
    let ids = activeAlarmIDs
    activeAlarmIDs.removeAll()
    return ids
  }

  func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
    AsyncStream { _ in }
  }
}

// MARK: - End-to-End Anchor Watch Harness

@MainActor
private final class FieldSafetyHarness {
  private final class DateBox: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
  }

  let gps = MockPositioningService()
  let prefs = MockPreferencesService()
  let notifications = FieldSafetyNotificationSpy()
  let permissions = MockPermissionService()
  let backgroundMonitoring = MockBackgroundMonitoringService()
  let audio = MockAlarmAudioService()
  let stateStore = MockAnchorStateStore()
  let systemAlarmClient = FieldSafetySystemAlarmClient()
  let liveActivityClient = MockAnchorLiveActivityClient()
  let clock = TestClock<Duration>()

  let anchorCoordinate = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
  var isAppActive: Bool = true

  private let dateBox = DateBox()
  let orchestrator: AnchorAlertOrchestrator
  let anchorService: AnchorService
  let liveActivityController: AnchorLiveActivityController

  var currentDate: Date {
    get { dateBox.date }
    set { dateBox.date = newValue }
  }

  init(
    initialSession: AnchorSessionData? = nil,
    isAppActive: Bool = true,
    alarmKitAuthorized: Bool = true,
    degradedAlertDelay: Duration = .seconds(2),
    signalSilenceTimeout: Duration = AnchorService.defaultSignalSilenceTimeout,
    signalUncertainAfter: Duration = AnchorService.defaultSignalUncertainAfter
  ) {
    self.isAppActive = isAppActive
    self.systemAlarmClient.isSupportedAndAuthorized = alarmKitAuthorized
    self.prefs.clearAll()
    if let initialSession {
      self.stateStore.session = initialSession
    }

    let box = dateBox
    var activeBox: (() -> Bool)?

    self.orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: systemAlarmClient,
      isAppActive: { activeBox?() ?? true },
      now: { box.date },
      acquireBackgroundTask: { _ in nil }
    )

    self.anchorService = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: backgroundMonitoring,
      alarmAudioService: audio,
      stateStore: stateStore,
      alertOrchestrator: orchestrator,
      degradedAlertDelay: degradedAlertDelay,
      signalSilenceTimeout: signalSilenceTimeout,
      signalUncertainAfter: signalUncertainAfter,
      clock: clock,
      now: { box.date }
    )

    self.liveActivityController = AnchorLiveActivityController(
      anchorService: anchorService,
      client: liveActivityClient,
      clock: clock,
      now: { box.date },
      isAppActive: { activeBox?() ?? true }
    )

    activeBox = { [weak self] in self?.isAppActive ?? true }
  }

  func start() async throws {
    liveActivityController.start()
    if anchorService.status != .inactive {
      try await waitUntil { self.gps.isSubscribed }
    }
    await settle()
  }

  func stop() {
    liveActivityController.stop()
    orchestrator.stop()
  }

  func settle(yields: Int = 25) async {
    for _ in 0..<yields {
      await Task.yield()
    }
  }

  /// Advances virtual time in small deterministic steps so chained clock sleeps
  /// (signal watchdog 10 s -> 60 s, degraded alert delay, 3 min Live Activity heartbeat)
  /// register and fire at their exact boundaries.
  func advance(seconds: Double, stepSeconds: Double = 1.0) async {
    var remaining = seconds
    while remaining > 0 {
      let step = min(stepSeconds, remaining)
      dateBox.date = dateBox.date.addingTimeInterval(step)
      await clock.advance(by: .seconds(step))
      await settle(yields: 15)
      remaining -= step
    }
  }

  func coordinate(
    distanceMeters: Double,
    bearingDegrees: Double,
    from origin: CLLocationCoordinate2D? = nil
  ) throws -> CLLocationCoordinate2D {
    let base = origin ?? anchorCoordinate
    if distanceMeters == 0 {
      return base
    }
    return try #require(
      base.greatCircleCoordinate(
        atDistance: Measurement(value: distanceMeters, unit: .meters),
        bearing: Measurement(value: bearingDegrees, unit: .degrees)
      )
    )
  }

  func makeFix(
    distanceMeters: Double = 10,
    bearingDegrees: Double = 0,
    accuracyMeters: Double = 4,
    from origin: CLLocationCoordinate2D? = nil
  ) throws -> NavigationFix {
    let coord = try coordinate(distanceMeters: distanceMeters, bearingDegrees: bearingDegrees, from: origin)
    return NavigationFix(
      coordinate: coord,
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0, unit: .knots),
      speedOverGroundAccuracy: Measurement(value: 0.5, unit: .knots),
      timestamp: currentDate
    )
  }

  func deliverActiveFix(_ fix: NavigationFix, settleYields: Int = 25) async throws {
    gps.simulateFix(fix)
    for _ in 0..<4 {
      if anchorService.latestFix?.coordinate.latitude == fix.coordinate.latitude
        && anchorService.latestFix?.coordinate.longitude == fix.coordinate.longitude
        && anchorService.latestFix?.timestamp == fix.timestamp {
        break
      }
      await Task.yield()
    }
    if anchorService.latestFix?.timestamp != fix.timestamp {
      try await waitUntil {
        self.anchorService.latestFix?.coordinate.latitude == fix.coordinate.latitude
          && self.anchorService.latestFix?.coordinate.longitude == fix.coordinate.longitude
          && self.anchorService.latestFix?.timestamp == fix.timestamp
      }
    }
    await settle(yields: settleYields)
  }

  func deliverDegradedFix(_ fix: NavigationFix) async throws {
    gps.yieldLocation(.degraded(fix))
    for _ in 0..<4 {
      if anchorService.latestFix?.timestamp == fix.timestamp
        && anchorService.latestFix?.horizontalAccuracy == fix.horizontalAccuracy {
        break
      }
      await Task.yield()
    }
    if anchorService.latestFix?.timestamp != fix.timestamp {
      try await waitUntil {
        self.anchorService.latestFix?.coordinate.latitude == fix.coordinate.latitude
          && self.anchorService.latestFix?.horizontalAccuracy == fix.horizontalAccuracy
          && self.anchorService.latestFix?.timestamp == fix.timestamp
      }
    }
    await settle()
  }
}

// MARK: - Phase 3: Field & Safety Validation Tests

@Suite("Phase 3 — Anchor Live Activity & AlarmKit Field Safety Validation", .serialized)
@MainActor
struct AnchorLiveActivityFieldSafetyTests {

  // MARK: - 3.1 Cold Launch & Lock Screen Interactions

  @Test("Cold launch Live Activity tap routes through SplashView deferment straight to .anchorAlarm")
  func coldLaunchLiveActivityTapRoutesToAnchorAlarm() async throws {
    AnchorLiveActivityCommandBridge.clear()
    defer { AnchorLiveActivityCommandBridge.clear() }

    let isolatedDefaults = IsolatedUserDefaults(prefix: "FieldSafetyDeepLink")
    defer { isolatedDefaults.tearDown() }

    let overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    let env = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: env)

    // 1. User taps the Lock Screen Live Activity on cold launch while AppEnvironment is `.uninitialized`.
    let deepLink = try #require(AnchorLiveActivityDeepLink.anchorURL())
    delegate.routeIncomingURL(deepLink)

    // 2. Bootstrap completes (app is still on SplashView -> `appViewModel.isReady == false`).
    await delegate.bootstrapEnvironmentAndDrainNotifications()
    guard case .ready(let container) = env.state else {
      Issue.record("Expected AppEnvironment to reach .ready")
      return
    }
    #expect(container.appViewModel.pendingNotificationIntent == nil)
    #expect(container.appViewModel.showImportError == false)

    // 3. MainAppView mounts (`isReady = true`) and drains the deferred intent.
    container.appViewModel.isReady = true
    container.appViewModel.processDeferredIntent()
    #expect(container.appViewModel.pendingNotificationIntent == .anchorWatch)

    // 4. Dispatch through PanelManagerViewModel's production notification intent handler (shared with MainView).
    let panelManager = PanelManagerViewModel()
    let intent = try #require(container.appViewModel.pendingNotificationIntent)
    panelManager.dispatchNotificationIntent(intent)
    container.appViewModel.pendingNotificationIntent = nil

    #expect(panelManager.activePanel == .command)
    #expect(panelManager.commandPath == [.anchorAlarm])
    #expect(container.appViewModel.pendingNotificationIntent == nil)
  }

  @Test("Cold launch SilenceAnchorAlarmIntent cancels active AlarmKit alarm, avoids phantom alerts, and preserves critical dragging UI")
  func coldLaunchSilenceIntentCancelsAlarmKitAndKeepsCriticalRed() async throws {
    AnchorLiveActivityCommandBridge.clear()
    defer { AnchorLiveActivityCommandBridge.clear() }

    let isolatedDefaults = IsolatedUserDefaults(prefix: "FieldSafetyColdSilence")
    defer { isolatedDefaults.tearDown() }

    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDragging = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 52, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )

    let mockAudio = MockAlarmAudioService()
    let mockSystemAlarmClient = FieldSafetySystemAlarmClient()
    let activeAlarmID = UUID()
    mockSystemAlarmClient.activeAlarmIDs = [activeAlarmID]
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "lock-screen-dragging-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]

    var overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDragging))
    overrides.alarmAudioService = mockAudio
    overrides.anchorSystemAlarmClient = mockSystemAlarmClient
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)
    delegate.registerLiveActivityCommandHandler()

    // Lock Screen button tapped without unlocking before bootstrap even begins.
    #expect(SilenceAnchorAlarmIntent.openAppWhenRun == false)
    #expect(SilenceAnchorAlarmIntent.authenticationPolicy == .alwaysAllowed)

    let intentTask = Task {
      _ = try await SilenceAnchorAlarmIntent().perform()
    }
    try await waitUntil { coldEnv.readyWaiterCount == 1 }

    await delegate.bootstrapEnvironmentAndDrainNotifications()
    try await intentTask.value

    guard case .ready(let container) = coldEnv.state else {
      Issue.record("Expected AppEnvironment to reach .ready")
      return
    }

    // Active AlarmKit alarm is cancelled, no phantom siren or re-scheduled system alarm fired.
    #expect(mockSystemAlarmClient.stopOrCancelAllCount >= 1)
    #expect(mockSystemAlarmClient.activeAlarmIDs.isEmpty)
    #expect(mockSystemAlarmClient.scheduledRequests.isEmpty)
    #expect(mockAudio.startSirenCallCount == 0)

    // Alarm status stays active while muted, and Live Activity keeps `.critical` red severity.
    #expect(container.anchorService.status.isAlarm)
    #expect(container.anchorService.isMuted == true)

    let published = try #require(mockLiveActivityClient.updates.last)
    #expect(published.id == "lock-screen-dragging-activity")
    #expect(published.contentState.watchStatus == .alarm(reason: .distanceExceeded))
    #expect(published.contentState.isMuted == true)
    #expect(published.contentState.canSilenceAlarm == false)
    #expect(AnchorLiveActivitySeverity.resolve(for: published.contentState, isStale: false) == .critical)
  }

  // MARK: - 3.2 Alarm Scenarios

  @Test("simulateDebugDragging() from .inactive and from .armed preserves critical red when muted and cleans up cleanly")
  func simulateDebugDraggingFromInactiveAndArmed() async throws {
    // Subcase A: From `.inactive` with an existing GPS fix (foreground -> in-app siren + clamped radar).
    let inactiveHarness = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: true)
    try await inactiveHarness.start()
    defer { inactiveHarness.stop() }

    let currentFix = try inactiveHarness.makeFix(distanceMeters: 0, bearingDegrees: 0, accuracyMeters: 4)
    inactiveHarness.gps.lastKnownLocation = currentFix
    #expect(!inactiveHarness.gps.isSubscribed)
    #expect(inactiveHarness.liveActivityClient.requests.isEmpty)

    inactiveHarness.anchorService.simulateDebugDragging()
    try await waitUntil { inactiveHarness.liveActivityClient.requests.count == 1 }

    let started = try #require(inactiveHarness.liveActivityClient.requests.first)
    #expect(started.contentState.watchStatus == .alarm(reason: .debugSimulation))
    #expect(started.contentState.isMuted == false)
    #expect(started.contentState.canSilenceAlarm == true)
    #expect(AnchorLiveActivitySeverity.resolve(for: started.contentState, isStale: false) == .critical)
    #expect(inactiveHarness.audio.startSirenCallCount == 1)
    // Anchor is offset ~165 m north with 30 m radius -> clamped directional marker pointing South.
    let clamped = try #require(started.contentState.vesselPoint?.clamped())
    #expect(clamped.isClamped == true)
    #expect((clamped.unitDirection?.northRatio ?? 0) < -0.95)

    // Muting stops siren while maintaining `.alarm` and `.critical` severity.
    inactiveHarness.anchorService.silenceAlarm()
    try await waitUntil { inactiveHarness.liveActivityClient.updates.last?.contentState.isMuted == true }
    let mutedUpdate = try #require(inactiveHarness.liveActivityClient.updates.last)
    #expect(mutedUpdate.contentState.watchStatus == .alarm(reason: .debugSimulation))
    #expect(mutedUpdate.contentState.canSilenceAlarm == false)
    #expect(AnchorLiveActivitySeverity.resolve(for: mutedUpdate.contentState, isStale: false) == .critical)
    #expect(inactiveHarness.audio.stopSirenCallCount >= 1)

    // Clear dismisses Live Activity immediately.
    inactiveHarness.anchorService.clear()
    try await waitUntil { inactiveHarness.liveActivityClient.ends.count == 1 }
    #expect(inactiveHarness.liveActivityClient.ends.first?.dismissalPolicy == .immediate)

    // Subcase B: From `.armed` -> updates existing Live Activity in place (same sessionId) and routes AlarmKit when locked.
    let armedHarness = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: true)
    try await armedHarness.start()
    defer { armedHarness.stop() }

    armedHarness.anchorService.arm(
      coordinate: armedHarness.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await armedHarness.deliverActiveFix(try armedHarness.makeFix(distanceMeters: 10, bearingDegrees: 45))
    try await waitUntil { armedHarness.liveActivityClient.requests.count == 1 }
    let armedSessionID = try #require(armedHarness.liveActivityClient.requests.first?.attributes.sessionId)

    // Lock screen before triggering debug dragging -> AlarmKit full-screen path (no concurrent siren).
    armedHarness.isAppActive = false
    armedHarness.anchorService.simulateDebugDragging()
    try await waitUntil {
      armedHarness.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .debugSimulation)
        && armedHarness.systemAlarmClient.scheduledRequests.count == 1
    }

    #expect(armedHarness.liveActivityClient.requests.count == 1)
    #expect(armedHarness.liveActivityClient.requests.first?.attributes.sessionId == armedSessionID)
    #expect(armedHarness.audio.startSirenCallCount == 0)

    // Silence cancels AlarmKit and keeps `.critical` red while muted.
    armedHarness.anchorService.silenceAlarm()
    try await waitUntil { armedHarness.liveActivityClient.updates.last?.contentState.isMuted == true }
    #expect(armedHarness.systemAlarmClient.activeAlarmIDs.isEmpty)
    let armedMuted = try #require(armedHarness.liveActivityClient.updates.last)
    #expect(AnchorLiveActivitySeverity.resolve(for: armedMuted.contentState, isStale: false) == .critical)

    // Disarming returns to `.dropped` cleanly without ending the Live Activity.
    armedHarness.anchorService.disarm()
    try await waitUntil { armedHarness.liveActivityClient.updates.last?.contentState.watchStatus == .dropped }
    #expect(armedHarness.liveActivityClient.ends.isEmpty)
  }

  @Test("Auto-resolution (vesselReturnedInCircle) stops AlarmKit, clears mute, and restores nominal Live Activity")
  func autoResolutionVesselReturnedInCircle() async throws {
    let harness = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: true)
    try await harness.start()
    defer { harness.stop() }

    harness.anchorService.arm(
      coordinate: harness.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 12, bearingDegrees: 0))
    try await waitUntil { harness.liveActivityClient.requests.count == 1 }

    // Vessel drags outside 40 m radius while locked -> AlarmKit + `.alarm`.
    harness.isAppActive = false
    harness.currentDate = harness.currentDate.addingTimeInterval(2)
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 52, bearingDegrees: 90))
    try await waitUntil {
      harness.anchorService.status.isAlarm
        && harness.systemAlarmClient.scheduledRequests.count == 1
        && harness.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .distanceExceeded)
    }

    // 4 consecutive fixes inside radius must NOT auto-resolve yet (hysteresis).
    for step in 1..<(AnchorService.fixesInsideCircleToResolve) {
      harness.currentDate = harness.currentDate.addingTimeInterval(1)
      try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 15 + Double(step) * 0.2, bearingDegrees: 90))
      #expect(harness.anchorService.status.isAlarm)
    }

    // 5th consecutive fix inside radius auto-resolves -> cancels AlarmKit and returns Live Activity to `.armed` (`.nominal`).
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 14, bearingDegrees: 90))
    try await waitUntil {
      harness.anchorService.status == .armed
        && harness.liveActivityClient.updates.last?.contentState.watchStatus == .armed
    }

    #expect(harness.anchorService.alarmReason == nil)
    #expect(harness.anchorService.isMuted == false)
    #expect(harness.systemAlarmClient.activeAlarmIDs.isEmpty)
    #expect(harness.systemAlarmClient.stopOrCancelAllCount >= 1)

    let resolvedUpdate = try #require(harness.liveActivityClient.updates.last)
    #expect(resolvedUpdate.contentState.signalHealth == .nominal)
    #expect(resolvedUpdate.contentState.canSilenceAlarm == false)
    #expect(AnchorLiveActivitySeverity.resolve(for: resolvedUpdate.contentState, isStale: false) == .nominal)
  }

  @Test("GNSS silence watchdog transitions Live Activity to signalUncertain at 10 s and gpsSignalLost alarm at 60 s")
  func signalUncertain10sAndGpsSignalLost60sEndToEnd() async throws {
    let harness = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: true)
    try await harness.start()
    defer { harness.stop() }

    harness.anchorService.arm(
      coordinate: harness.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 10, bearingDegrees: 0))
    try await waitUntil { harness.liveActivityClient.requests.count == 1 }

    // Lock phone and let GNSS stream go completely silent.
    harness.isAppActive = false

    await harness.advance(seconds: 9)
    #expect(harness.anchorService.isSignalUncertain == false)
    #expect(harness.anchorService.status == .armed)
    #expect(harness.systemAlarmClient.scheduledRequests.isEmpty)

    // 10 s silence -> `signalUncertain` immediately reflected on Live Activity in `.caution` amber, NO alarm yet.
    await harness.advance(seconds: 2)
    try await waitUntil {
      harness.liveActivityClient.updates.last?.contentState.signalHealth == .uncertain
    }
    let uncertainState = try #require(harness.liveActivityClient.updates.last?.contentState)
    #expect(uncertainState.watchStatus == .armed)
    #expect(AnchorLiveActivitySeverity.resolve(for: uncertainState, isStale: false) == .caution)
    #expect(harness.systemAlarmClient.scheduledRequests.isEmpty)
    #expect(harness.audio.startSirenCallCount == 0)

    // 60 s total silence -> `.alarm(reason: .gpsSignalLost)` + AlarmKit + `.critical` Live Activity.
    await harness.advance(seconds: 50)
    try await waitUntil {
      harness.anchorService.status == .alarm(reason: .gpsSignalLost)
        && harness.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .gpsSignalLost)
        && harness.systemAlarmClient.scheduledRequests.count == 1
    }

    let lostState = try #require(harness.liveActivityClient.updates.last?.contentState)
    #expect(lostState.signalHealth == .degraded)
    #expect(lostState.canSilenceAlarm == true)
    #expect(AnchorLiveActivitySeverity.resolve(for: lostState, isStale: false) == .critical)
  }

  @Test("sensorDegraded updates Live Activity immediately, stays quiet inside tolerance or escalates to poorAccuracy after delay, and recovers cleanly")
  func sensorDegradedEndToEnd() async throws {
    let harness = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: false, degradedAlertDelay: .seconds(2))
    try await harness.start()
    defer { harness.stop() }

    // Radius 40 m -> AnchorEvaluator requires accuracy <= 20 m.
    harness.anchorService.arm(
      coordinate: harness.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 10, bearingDegrees: 0, accuracyMeters: 4))
    try await waitUntil { harness.liveActivityClient.requests.count == 1 }

    // Subcase A: Degraded stream with accuracy 15 m (<= 20 m) inside circle -> immediate `.degraded` caution,
    // stays `.armed` past the 2 s debounce with no siren or spurious critical notification.
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    try await harness.deliverDegradedFix(try harness.makeFix(distanceMeters: 10, bearingDegrees: 0, accuracyMeters: 15))
    try await waitUntil { harness.liveActivityClient.updates.last?.contentState.signalHealth == .degraded }

    let degradedArmed = try #require(harness.liveActivityClient.updates.last?.contentState)
    #expect(degradedArmed.watchStatus == .armed)
    #expect(AnchorLiveActivitySeverity.resolve(for: degradedArmed, isStale: false) == .caution)
    #expect(harness.audio.startSirenCallCount == 0)

    await harness.advance(seconds: 2)
    #expect(harness.anchorService.status == .armed)
    #expect(harness.audio.startSirenCallCount == 0)
    #expect(harness.notifications.sent.isEmpty)

    // Good `.active` fix clears `isSensorDegraded` and restores `.nominal` on Live Activity.
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 10, bearingDegrees: 0, accuracyMeters: 4))
    try await waitUntil { harness.liveActivityClient.updates.last?.contentState.signalHealth == .nominal }

    // Subcase B: Degraded stream with accuracy 28 m (> 20 m) -> escalates after 2 s to `.alarm(.poorAccuracy)`.
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    try await harness.deliverDegradedFix(try harness.makeFix(distanceMeters: 10, bearingDegrees: 0, accuracyMeters: 28))
    try await waitUntil { harness.liveActivityClient.updates.last?.contentState.signalHealth == .degraded }
    #expect(harness.anchorService.status == .armed)

    await harness.advance(seconds: 2)
    try await waitUntil {
      harness.anchorService.status.isAlarm
        && harness.liveActivityClient.updates.last?.contentState.watchStatus == .alarm(reason: .poorAccuracy)
    }

    let poorAccuracyState = try #require(harness.liveActivityClient.updates.last?.contentState)
    #expect(poorAccuracyState.signalHealth == .degraded)
    #expect(poorAccuracyState.canSilenceAlarm == true)
    #expect(AnchorLiveActivitySeverity.resolve(for: poorAccuracyState, isStale: false) == .critical)
    #expect(harness.audio.startSirenCallCount == 1)
  }

  // MARK: - 3.3 Crash / Force-Quit / Overnight > 8 h

  @Test("Force-quit triggers best-effort Live Activity end and relaunch reconciles armed, stale OOM, and inactive states")
  func forceQuitAndRelaunchReconciliation() async throws {
    // 1. Active armed session -> force-quit ends Live Activity immediately.
    let firstLaunch = FieldSafetyHarness(isAppActive: true, alarmKitAuthorized: true)
    try await firstLaunch.start()
    firstLaunch.anchorService.arm(
      coordinate: firstLaunch.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await firstLaunch.deliverActiveFix(try firstLaunch.makeFix(distanceMeters: 10, bearingDegrees: 0))
    try await waitUntil { firstLaunch.liveActivityClient.requests.count == 1 }
    let firstID = try #require(firstLaunch.liveActivityClient.requests.first?.id)
    let persistedSession = firstLaunch.stateStore.loadSession()
    #expect(persistedSession.status == .armed)

    firstLaunch.liveActivityController.handleApplicationWillTerminate()
    try await waitUntil { firstLaunch.liveActivityClient.ends.map(\.id) == [firstID] }
    #expect(firstLaunch.liveActivityClient.ends.first?.dismissalPolicy == .immediate)
    firstLaunch.stop()

    // 2. Relaunch after clean force-quit (no existing ActivityKit activity) -> recreates Live Activity in foreground.
    let relaunchAfterForceQuit = FieldSafetyHarness(initialSession: persistedSession, isAppActive: true)
    try await relaunchAfterForceQuit.start()
    try await waitUntil { relaunchAfterForceQuit.liveActivityClient.requests.count == 1 }
    #expect(relaunchAfterForceQuit.liveActivityClient.requests.first?.contentState.watchStatus == .armed)
    relaunchAfterForceQuit.stop()

    // 3. Relaunch after OOM crash (willTerminate never ran -> stale primary + older duplicate still alive).
    let relaunchAfterOOM = FieldSafetyHarness(initialSession: persistedSession, isAppActive: true)
    let stalePrimary = AnchorLiveActivityDescriptor(
      id: "oom-stale-primary",
      attributes: AnchorLiveActivityAttributes(
        sessionId: UUID(),
        startedAt: relaunchAfterOOM.currentDate.addingTimeInterval(-1200)
      ),
      state: .stale
    )
    let staleDuplicate = AnchorLiveActivityDescriptor(
      id: "oom-duplicate",
      attributes: AnchorLiveActivityAttributes(
        sessionId: UUID(),
        startedAt: relaunchAfterOOM.currentDate.addingTimeInterval(-3600)
      ),
      state: .active
    )
    relaunchAfterOOM.liveActivityClient.activities = [staleDuplicate, stalePrimary]
    try await relaunchAfterOOM.start()
    try await waitUntil {
      relaunchAfterOOM.liveActivityClient.updates.first?.id == "oom-stale-primary"
        && relaunchAfterOOM.liveActivityClient.ends.map(\.id) == ["oom-duplicate"]
    }
    #expect(relaunchAfterOOM.liveActivityClient.requests.isEmpty)
    #expect(relaunchAfterOOM.liveActivityClient.activities.first?.state == .active)
    #expect(
      relaunchAfterOOM.liveActivityClient.updates.first?.staleDate
        == relaunchAfterOOM.currentDate.addingTimeInterval(AnchorLiveActivityController.staleInterval)
    )
    relaunchAfterOOM.stop()

    // 4. Relaunch in `.inactive` with orphaned Live Activity -> immediately dismissed.
    let inactiveRelaunch = FieldSafetyHarness(initialSession: AnchorSessionData(), isAppActive: true)
    inactiveRelaunch.liveActivityClient.activities = [stalePrimary]
    try await inactiveRelaunch.start()
    try await waitUntil { inactiveRelaunch.liveActivityClient.ends.map(\.id) == ["oom-stale-primary"] }
    #expect(inactiveRelaunch.liveActivityClient.requests.isEmpty)
    inactiveRelaunch.stop()
  }

  @Test("Overnight > 8 h watch keeps low update budget, zero false isStale, still triggers drag alarm after 8 h expiry, and renews on foreground return")
  func overnightEightPlusHourWatchSafetyAndBudget() async throws {
    // Use a 45 s fix cadence with a matching 60 s / 120 s silence watchdog so the 8 h 30 min
    // simulation executes in ~2 s while exercising the exact production Live Activity 3 min
    // heartbeat, 8 min staleDate, 30 s / 3 m throttle, and 8 h expiry budget (10 s / 60 s
    // watchdog boundaries are covered separately in `signalUncertain10sAndGpsSignalLost60sEndToEnd`).
    let harness = FieldSafetyHarness(
      isAppActive: true,
      alarmKitAuthorized: true,
      signalSilenceTimeout: .seconds(120),
      signalUncertainAfter: .seconds(60)
    )
    try await harness.start()
    defer { harness.stop() }

    let startDate = harness.currentDate
    harness.anchorService.arm(
      coordinate: harness.anchorCoordinate,
      radius: Measurement(value: 40, unit: .meters)
    )
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 12, bearingDegrees: 0, accuracyMeters: 4))
    try await waitUntil { harness.liveActivityClient.requests.count == 1 }

    let initialRequest = try #require(harness.liveActivityClient.requests.first)
    let sessionId = initialRequest.attributes.sessionId
    #expect(initialRequest.contentState.expiresAt == startDate.addingTimeInterval(8 * 3600))

    // Skipper locks the phone for the night.
    harness.isAppActive = false

    // Simulate 8 full hours (28,800 s) of quiet anchorage:
    // - Fresh GPS fix every 45 s (> 30 s quiet throttle, < 60 s watchdog) with realistic < 2 m GPS jitter.
    // - 3 gentle tidal swing moves (~9 m lateral shift >= 3 m) spaced 2 hours apart.
    var lastPublishTime = startDate
    var maxGapBetweenPublishes: TimeInterval = 0
    var previousUpdateCount = 0
    let fixIntervalSeconds = 45.0
    let totalSteps = Int((8.0 * 3600.0) / fixIntervalSeconds)
    let stepsPerTwoHours = Int((2.0 * 3600.0) / fixIntervalSeconds)

    // Precompute the 4 swing bearings x 2 jitter radii once to keep the 8 h loop fast.
    let precomputedCoords: [[CLLocationCoordinate2D]] = try (0..<4).map { quarter in
      let bearing = Double(quarter) * 45.0
      return [
        try harness.coordinate(distanceMeters: 12.0, bearingDegrees: bearing),
        try harness.coordinate(distanceMeters: 13.2, bearingDegrees: bearing)
      ]
    }
    let accuracy4m = Measurement<UnitLength>(value: 4, unit: .meters)
    let zeroKnots = Measurement<UnitSpeed>(value: 0, unit: .knots)
    let halfKnot = Measurement<UnitSpeed>(value: 0.5, unit: .knots)

    for step in 1...totalSteps {
      harness.currentDate = harness.currentDate.addingTimeInterval(fixIntervalSeconds)
      await harness.clock.advance(by: .seconds(fixIntervalSeconds))

      let swingQuarter = (step - 1) / stepsPerTwoHours
      let coord = precomputedCoords[swingQuarter][step % 2]
      let fix = NavigationFix(
        coordinate: coord,
        horizontalAccuracy: accuracy4m,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: zeroKnots,
        speedOverGroundAccuracy: halfKnot,
        timestamp: harness.currentDate
      )
      try await harness.deliverActiveFix(fix, settleYields: 0)

      // Deterministically wait whenever a 180 s heartbeat boundary is reached so CI scheduling jitter
      // can never skip or delay observing a scheduled heartbeat.
      if harness.currentDate.timeIntervalSince(lastPublishTime) >= 180 {
        for _ in 0..<4 where harness.liveActivityClient.updates.count <= previousUpdateCount {
          await Task.yield()
        }
        if harness.liveActivityClient.updates.count <= previousUpdateCount {
          try await waitUntil { [previousUpdateCount] in
            harness.liveActivityClient.updates.count > previousUpdateCount
          }
        }
      }

      if harness.liveActivityClient.updates.count > previousUpdateCount {
        let gap = harness.currentDate.timeIntervalSince(lastPublishTime)
        maxGapBetweenPublishes = max(maxGapBetweenPublishes, gap)
        lastPublishTime = harness.currentDate
        previousUpdateCount = harness.liveActivityClient.updates.count
      }
    }

    await harness.liveActivityController.synchronizeCurrentState()
    let finalGap = harness.currentDate.timeIntervalSince(lastPublishTime)
    maxGapBetweenPublishes = max(maxGapBetweenPublishes, finalGap)

    // 1. Zero false `isStale`: every gap between ActivityKit refreshes stayed strictly under the 8 min stale window.
    #expect(maxGapBetweenPublishes < AnchorLiveActivityController.staleInterval)

    // 2. Conservative battery/ActivityKit budget (`FrequentUpdates = NO`): ~160 heartbeats + 3 swing updates (< 200 over 8 h).
    let updatesOverEightHours = harness.liveActivityClient.updates.count
    #expect(updatesOverEightHours >= 140)
    #expect(updatesOverEightHours <= 200)
    #expect(harness.anchorService.status == .armed)
    #expect(harness.anchorService.isSignalUncertain == false)
    #expect(harness.systemAlarmClient.scheduledRequests.isEmpty)

    // 3. At t = 8 h, iOS ends the Live Activity in background -> heartbeat stops with zero phantom updates or retries
    //    while normal quiet GPS fixes continue arriving every 45 s (10 min = 14 steps).
    harness.liveActivityClient.setActivityState(id: initialRequest.id, state: .ended)
    let postExpiryCoords = precomputedCoords[3]
    for step in 1...14 {
      harness.currentDate = harness.currentDate.addingTimeInterval(fixIntervalSeconds)
      await harness.clock.advance(by: .seconds(fixIntervalSeconds))
      let fix = NavigationFix(
        coordinate: postExpiryCoords[step % 2],
        horizontalAccuracy: accuracy4m,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: zeroKnots,
        speedOverGroundAccuracy: halfKnot,
        timestamp: harness.currentDate
      )
      try await harness.deliverActiveFix(fix, settleYields: 0)
    }
    await harness.liveActivityController.synchronizeCurrentState()
    #expect(harness.liveActivityClient.updates.count == updatesOverEightHours)
    #expect(harness.liveActivityClient.requests.count == 1)
    #expect(harness.anchorService.status == .armed)
    #expect(harness.systemAlarmClient.scheduledRequests.isEmpty)

    // 4. CRITICAL MARINE SAFETY (t = 8 h 30 min, 30 min AFTER Live Activity ended):
    //    Anchor drags outside radius -> AlarmKit still fires reliably! (20 min = 27 steps)
    for step in 1...27 {
      harness.currentDate = harness.currentDate.addingTimeInterval(fixIntervalSeconds)
      await harness.clock.advance(by: .seconds(fixIntervalSeconds))
      let fix = NavigationFix(
        coordinate: postExpiryCoords[step % 2],
        horizontalAccuracy: accuracy4m,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: zeroKnots,
        speedOverGroundAccuracy: halfKnot,
        timestamp: harness.currentDate
      )
      try await harness.deliverActiveFix(fix, settleYields: 0)
    }
    try await harness.deliverActiveFix(try harness.makeFix(distanceMeters: 55, bearingDegrees: 180, accuracyMeters: 4))
    try await waitUntil {
      harness.anchorService.status.isAlarm
        && harness.systemAlarmClient.scheduledRequests.count == 1
    }
    let dragDistance = try #require(harness.anchorService.currentDistance)
    #expect(dragDistance > Measurement<UnitLength>(value: 50, unit: .meters))
    #expect(harness.anchorService.status == .alarm(reason: .distanceExceeded(
      distance: dragDistance,
      radius: Measurement(value: 40, unit: .meters)
    )))
    // No background Live Activity recreation attempted while screen is still locked.
    #expect(harness.liveActivityClient.requests.count == 1)

    // 5. Skipper opens Sillage -> foreground renewal cleans up `.ended` activity and creates a fresh 8 h activity.
    harness.isAppActive = true
    await harness.liveActivityController.refreshForForeground()
    #expect(harness.liveActivityClient.ends.map(\.id) == [initialRequest.id])
    #expect(harness.liveActivityClient.requests.count == 2)
    let renewed = try #require(harness.liveActivityClient.requests.last)
    #expect(renewed.attributes.sessionId == sessionId)
    #expect(renewed.contentState.watchStatus == .alarm(reason: .distanceExceeded))
    #expect(renewed.contentState.expiresAt == harness.currentDate.addingTimeInterval(8 * 3600))
    #expect(AnchorLiveActivitySeverity.resolve(for: renewed.contentState, isStale: false) == .critical)
  }

  // MARK: - 3.4 Surfaces & Locales

  @Test("AnchorLiveActivitySeverity keeps .critical across all alarm reasons even when muted or stale, and maps caution/standby/nominal accurately")
  func severityResolutionSafetyInvariants() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let expiresAt = now.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit)

    // Active alarm MUST stay `.critical` for every reason regardless of mute or stale state.
    let allReasons: [AnchorLiveActivityAttributes.ContentState.AlarmReason] = [
      .distanceExceeded, .poorAccuracy, .gpsSignalLost, .debugSimulation
    ]
    for reason in allReasons {
      for isMuted in [false, true] {
        for isStale in [false, true] {
          let state = AnchorLiveActivityAttributes.ContentState(
            watchStatus: .alarm(reason: reason),
            isMuted: isMuted,
            signalHealth: reason == .distanceExceeded ? .nominal : .degraded,
            distanceMeters: 50,
            radiusMeters: 35,
            gpsAccuracyMeters: 5,
            lastFixDate: now,
            expiresAt: expiresAt
          )
          #expect(AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale) == .critical)
        }
      }
    }

    // Pending initial drop lock -> `.caution`.
    let pending = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .droppedPendingPosition,
      isMuted: false,
      signalHealth: .uncertain,
      distanceMeters: nil,
      radiusMeters: 35,
      gpsAccuracyMeters: nil,
      lastFixDate: nil,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: pending, isStale: false) == .caution)

    // Dropped with healthy GPS -> `.standby`, but `.caution` when stale or degraded.
    let droppedNominal = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .dropped,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 15,
      radiusMeters: 35,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: droppedNominal, isStale: false) == .standby)
    #expect(AnchorLiveActivitySeverity.resolve(for: droppedNominal, isStale: true) == .caution)

    // Armed nominal -> `.nominal`, approaching >= 75% R / uncertain / degraded / stale -> `.caution`.
    let armedNominal = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 18,
      radiusMeters: 40,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: armedNominal, isStale: false) == .nominal)
    #expect(AnchorLiveActivitySeverity.resolve(for: armedNominal, isStale: true) == .caution)

    let armedApproaching = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 32,
      radiusMeters: 40,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: armedApproaching, isStale: false) == .caution)

    let armedUncertain = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .uncertain,
      distanceMeters: 18,
      radiusMeters: 40,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: armedUncertain, isStale: false) == .caution)

    let armedDegraded = AnchorLiveActivityAttributes.ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .degraded,
      distanceMeters: 18,
      radiusMeters: 40,
      gpsAccuracyMeters: 18,
      lastFixDate: now,
      expiresAt: expiresAt
    )
    #expect(AnchorLiveActivitySeverity.resolve(for: armedDegraded, isStale: false) == .caution)
  }

  @Test("Imperial (US & UK) and metric Dynamic Island compact formatting and EN/FR shared localizations")
  func imperialDynamicIslandAndSharedLocalizations() throws {
    let usLocale = Locale(identifier: "en_US")
    let ukLocale = Locale(identifier: "en_GB")
    let frLocale = Locale(identifier: "fr_FR")

    // Four-digit imperial distance fits Dynamic Island compact without thousands separator.
    let maxImperialDistance = Measurement<UnitLength>(value: 488, unit: .meters) // ~1601 ft
    let usCompact = AnchorLiveActivityFormatters.compactAnchorDistance(maxImperialDistance, locale: usLocale)
    #expect(usCompact == "1601 ft")
    #expect(!usCompact.contains(","))

    let ukCompact = AnchorLiveActivityFormatters.compactAnchorDistance(maxImperialDistance, locale: ukLocale)
    #expect(ukCompact == "1601 ft")
    #expect(!ukCompact.contains(","))

    let frCompact = AnchorLiveActivityFormatters.compactAnchorDistance(maxImperialDistance, locale: frLocale)
    #expect(frCompact.hasPrefix("488"))
    #expect(frCompact.hasSuffix("m"))

    // Distance/radius & GPS accuracy in imperial feet.
    let usRatio = AnchorLiveActivityFormatters.distanceOverRadius(
      distance: Measurement(value: 35, unit: .meters),
      radius: Measurement(value: 50, unit: .meters),
      locale: usLocale
    )
    #expect(usRatio == "115 ft / 164 ft")

    let usAccuracy = try #require(
      AnchorLiveActivityFormatters.gpsAccuracy(Measurement(value: 4, unit: .meters), locale: usLocale)
    )
    #expect(usAccuracy == "±13 ft")

    // Verify critical Live Activity strings are translated in French in `Bundle.sillageLiveActivityShared`.
    let frBundlePath = try #require(
      Bundle.sillageLiveActivityShared.path(forResource: "fr", ofType: "lproj")
    )
    let frBundle = try #require(Bundle(path: frBundlePath))

    let expectedFrenchStrings: [String: String] = [
      "DRAGGING": "CHASSE",
      "DRAGGING — Siren muted": "CHASSE — Sirène coupée",
      "GPS DEGRADED": "GPS DÉGRADÉ",
      "GPS DEGRADED — Siren muted": "GPS DÉGRADÉ — Sirène coupée",
      "GPS LOST": "GPS PERDU",
      "GPS LOST — Siren muted": "GPS PERDU — Sirène coupée",
      "Anchor alarm, GPS degraded": "Alarme de mouillage, GPS dégradé",
      "Anchor alarm, GPS lost": "Alarme de mouillage, GPS perdu",
      "Silence Siren": "Couper la sirène",
      "ANCHOR WATCH": "VEILLE MOUILLAGE",
      "ANCHOR DROPPED": "ANCRE POSÉE",
      "Display paused — open Sillage (watch active)": "Affichage figé — ouvrez Sillage (surveillance active)",
      "Display paused — open Sillage (alarm off)": "Affichage figé — ouvrez Sillage (alarme désactivée)",
      "GPS signal lost": "Signal GPS perdu",
      "GPS degraded": "GPS dégradé",
      "GPS waiting": "GPS en attente",
      "Outside safety radius": "Hors du rayon de sécurité",
      "Poor GPS accuracy": "Précision GPS insuffisante"
    ]

    for (key, expectedFrench) in expectedFrenchStrings {
      let resolved = frBundle.localizedString(forKey: key, value: nil, table: nil)
      #expect(resolved == expectedFrench, "Missing or mismatched FR localization for key '\(key)'")
    }
  }
}

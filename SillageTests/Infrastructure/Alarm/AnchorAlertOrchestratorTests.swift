//
//  AnchorAlertOrchestratorTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import os
import Testing
@testable import Sillage

// MARK: - Test Doubles

private nonisolated final class RecordingNotificationService: NotificationService, @unchecked Sendable {
  struct SentNotification: Sendable, Equatable {
    let title: String
    let body: String
    let identifier: String
    let isCritical: Bool
  }

  private struct State {
    var sent: [SentNotification] = []
    var clearAllCallCount: Int = 0
  }

  private let lock = OSAllocatedUnfairLock(initialState: State())

  var sentNotifications: [SentNotification] {
    lock.withLock { $0.sent }
  }

  var clearAllCallCount: Int {
    lock.withLock { $0.clearAllCallCount }
  }

  func sendNotification(title: String, body: String, identifier: String, delay: TimeInterval?) async throws {
    lock.withLock { $0.sent.append(SentNotification(title: title, body: body, identifier: identifier, isCritical: false)) }
  }

  func sendCriticalNotification(title: String, body: String, identifier: String, delay: TimeInterval?) async throws {
    lock.withLock { $0.sent.append(SentNotification(title: title, body: body, identifier: identifier, isCritical: true)) }
  }

  func clearAllNotifications() {
    lock.withLock { $0.clearAllCallCount += 1 }
  }

  func cancelNotification(identifier: String) {}
}

@MainActor
private final class MockAnchorSystemAlarmClient: AnchorSystemAlarmClientProtocol {
  struct ScheduleError: Error {}

  var isSupportedAndAuthorized: Bool = true
  var shouldThrowOnSchedule: Bool = false
  var suspendScheduleUntilResumed: Bool = false

  private(set) var scheduledRequests: [AnchorSystemAlarmRequest] = []
  private(set) var stoppedOrCancelledIDs: [UUID] = []
  private(set) var stopOrCancelAllCallCount: Int = 0
  var activeAlarmsOnCancelAll: [UUID] = []

  private var scheduleContinuation: CheckedContinuation<Void, any Error>?
  private var alarmUpdatesContinuation: AsyncStream<[AnchorSystemAlarmDescriptor]>.Continuation?

  func scheduleAlarm(_ request: AnchorSystemAlarmRequest) async throws {
    scheduledRequests.append(request)
    if suspendScheduleUntilResumed {
      try await withCheckedThrowingContinuation { continuation in
        self.scheduleContinuation = continuation
      }
      return
    }
    if shouldThrowOnSchedule {
      throw ScheduleError()
    }
  }

  func resumePendingSchedule(throwing error: (any Error)? = nil) {
    guard let continuation = scheduleContinuation else { return }
    scheduleContinuation = nil
    if let error {
      continuation.resume(throwing: error)
    } else {
      continuation.resume(returning: ())
    }
  }

  var hasPendingSchedule: Bool {
    scheduleContinuation != nil
  }

  func stopOrCancelAlarm(id: UUID) {
    stoppedOrCancelledIDs.append(id)
  }

  @discardableResult
  func stopOrCancelAllAlarms() -> [UUID] {
    stopOrCancelAllCallCount += 1
    let ids = activeAlarmsOnCancelAll
    activeAlarmsOnCancelAll.removeAll()
    return ids
  }

  func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
    let (stream, continuation) = AsyncStream.makeStream(of: [AnchorSystemAlarmDescriptor].self)
    self.alarmUpdatesContinuation = continuation
    return stream
  }

  func yieldAlarmUpdates(_ alarms: [AnchorSystemAlarmDescriptor]) {
    alarmUpdatesContinuation?.yield(alarms)
  }
}

// MARK: - AnchorAlertOrchestrator Unit Tests

@Suite("AnchorAlertOrchestrator Arbitration & Lifecycle Tests")
@MainActor
struct AnchorAlertOrchestratorTests {

  private func samplePayload(
    reason: AnchorTriggerReason? = .distanceExceeded(
      distance: Measurement(value: 55, unit: .meters),
      radius: Measurement(value: 35, unit: .meters)
    ),
    isResumed: Bool = false
  ) -> AnchorDraggingAlertPayload {
    AnchorDraggingAlertPayload(
      reason: reason,
      notificationTitle: "⚓️ DRAGGING ANCHOR!",
      notificationBody: "Vessel position is 55 m from anchor point (radius limit: 35 m).",
      isResumed: isResumed
    )
  }

  private func waitUntil(
    maxYields: Int = 100,
    condition: @MainActor () -> Bool
  ) async -> Bool {
    for _ in 0..<maxYields {
      if condition() { return true }
      await Task.yield()
    }
    return condition()
  }

  @Test("Foreground active app keeps AnchorAlertView + AlarmAudioService and skips AlarmKit")
  func foregroundTriggerUsesInAppSirenAndNotificationWithoutAlarmKit() async {
    let audio = MockAlarmAudioService()
    let notifications = RecordingNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { true },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload())

    let sentNotification = await waitUntil { notifications.sentNotifications.count == 1 }
    #expect(sentNotification)
    #expect(audio.startSirenCallCount == 1)
    #expect(audio.isPlaying)
    #expect(client.scheduledRequests.isEmpty)
    #expect(notifications.sentNotifications.first?.identifier == NotificationIntent.anchorDragging.rawValue)
    #expect(notifications.sentNotifications.first?.isCritical == true)
  }

  @Test("Background app with authorized AlarmKit schedules system alarm without starting concurrent siren")
  func backgroundAuthorizedUsesAlarmKitWithoutSiren() async throws {
    let audio = MockAlarmAudioService()
    let notifications = MockNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true
    let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      now: { fixedNow },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload())

    let scheduled = await waitUntil { client.scheduledRequests.count == 1 }
    #expect(scheduled)
    let request = try #require(client.scheduledRequests.first)
    #expect(request.fireDate == fixedNow.addingTimeInterval(AnchorAlertOrchestrator.systemAlarmLeadTime))
    #expect(request.soundName == AnchorAlertOrchestrator.alarmSoundFileName)
    #expect(audio.startSirenCallCount == 0)
    #expect(!audio.isPlaying)
    #expect(notifications.sentNotifications.isEmpty)
  }

  @Test("Background app without AlarmKit authorization uses siren and critical notification immediately")
  func backgroundUnauthorizedUsesInAppSirenAndNotification() async {
    let audio = MockAlarmAudioService()
    let notifications = MockNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = false

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload())

    let sentNotification = await waitUntil { notifications.sentNotifications.count == 1 }
    #expect(sentNotification)
    #expect(audio.startSirenCallCount == 1)
    #expect(client.scheduledRequests.isEmpty)
  }

  @Test("AlarmKit schedule failure falls back immediately to AlarmAudioService and LocalNotificationService")
  func alarmKitScheduleFailureTriggersImmediateFallback() async {
    let audio = MockAlarmAudioService()
    let notifications = RecordingNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true
    client.shouldThrowOnSchedule = true

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload(isResumed: true))

    let fellBack = await waitUntil {
      audio.startSirenCallCount == 1 && notifications.sentNotifications.count == 1
    }
    #expect(fellBack)
    #expect(client.scheduledRequests.count == 1)
    #expect(audio.isPlaying)
    #expect(notifications.sentNotifications.first?.isCritical == true)
  }

  @Test("stopAllAlerts while AlarmKit schedule is in flight cancels the scheduled alarm on completion")
  func stopAllAlertsDuringInFlightScheduleCancelsScheduledAlarm() async throws {
    let audio = MockAlarmAudioService()
    let notifications = MockNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true
    client.suspendScheduleUntilResumed = true

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload())
    let enteredSchedule = await waitUntil { client.hasPendingSchedule }
    #expect(enteredSchedule)
    let scheduledID = try #require(client.scheduledRequests.first?.id)

    // User silences or disarms while XPC schedule is still in flight.
    orchestrator.stopAllAlerts()
    client.resumePendingSchedule()

    let cancelledAfterReturn = await waitUntil {
      client.stoppedOrCancelledIDs.filter { $0 == scheduledID }.count >= 2
    }
    #expect(cancelledAfterReturn)
    #expect(audio.startSirenCallCount == 0)
    #expect(notifications.sentNotifications.isEmpty)
  }

  @Test("stopAllAlerts while AlarmKit schedule fails suppresses fallback siren and notification")
  func stopAllAlertsDuringFailingScheduleSuppressesFallback() async {
    let audio = MockAlarmAudioService()
    let notifications = MockNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true
    client.suspendScheduleUntilResumed = true

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.triggerDraggingAlert(samplePayload())
    let enteredSchedule = await waitUntil { client.hasPendingSchedule }
    #expect(enteredSchedule)

    orchestrator.stopAllAlerts()
    client.resumePendingSchedule(throwing: MockAnchorSystemAlarmClient.ScheduleError())

    for _ in 0..<25 { await Task.yield() }
    #expect(audio.startSirenCallCount == 0)
    #expect(notifications.sentNotifications.isEmpty)
  }

  @Test("alarmUpdates removal syncs user Stop from alerting state but ignores manual cancellations and pre-alert drops")
  func alarmUpdatesExternalStopSyncSemantics() async throws {
    let audio = MockAlarmAudioService()
    let notifications = RecordingNotificationService()
    let client = MockAnchorSystemAlarmClient()
    let clockLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      now: { clockLock.withLock { $0 } },
      acquireBackgroundTask: { _ in nil }
    )

    var externalStopCount = 0
    orchestrator.start {
      externalStopCount += 1
    }

    // 1. Trigger alarm -> enters alerting -> removed by user tapping Stop => triggers callback.
    orchestrator.triggerDraggingAlert(samplePayload())
    #expect(await waitUntil { client.scheduledRequests.count == 1 })
    let alarm1 = try #require(client.scheduledRequests.last?.id)

    client.yieldAlarmUpdates([AnchorSystemAlarmDescriptor(id: alarm1, state: .alerting)])
    for _ in 0..<10 { await Task.yield() }
    client.yieldAlarmUpdates([])
    #expect(await waitUntil { externalStopCount == 1 })

    // 2. Trigger alarm -> manually cancelled via stopAllAlerts() => must NOT trigger callback.
    orchestrator.triggerDraggingAlert(samplePayload())
    #expect(await waitUntil { client.scheduledRequests.count == 2 })
    let alarm2 = try #require(client.scheduledRequests.last?.id)

    client.yieldAlarmUpdates([AnchorSystemAlarmDescriptor(id: alarm2, state: .alerting)])
    for _ in 0..<10 { await Task.yield() }
    client.activeAlarmsOnCancelAll = [alarm2]
    orchestrator.stopAllAlerts()
    client.yieldAlarmUpdates([])
    for _ in 0..<20 { await Task.yield() }
    #expect(externalStopCount == 1)

    // 3. Pre-alert removal before fireDate => must NOT trigger externalStop,
    //    AND must fall back immediately to in-app siren + critical notification on the active generation.
    orchestrator.triggerDraggingAlert(samplePayload())
    #expect(await waitUntil { client.scheduledRequests.count == 3 })
    let alarm3 = try #require(client.scheduledRequests.last?.id)
    client.yieldAlarmUpdates([AnchorSystemAlarmDescriptor(id: alarm3, state: .scheduled)])
    for _ in 0..<10 { await Task.yield() }
    client.yieldAlarmUpdates([])
    let fellBackOnEviction = await waitUntil {
      audio.startSirenCallCount == 1 && notifications.sentNotifications.count == 1
    }
    #expect(fellBackOnEviction)
    #expect(notifications.sentNotifications.last?.isCritical == true)
    #expect(externalStopCount == 1)

    // Duplicate empty update must never trigger the fallback a second time (entry already removed).
    client.yieldAlarmUpdates([])
    for _ in 0..<15 { await Task.yield() }
    #expect(audio.startSirenCallCount == 1)
    #expect(notifications.sentNotifications.count == 1)

    // 4. Stale pre-alert removal after generation moved on (e.g. stopAllAlerts before update arrives)
    //    must NOT trigger fallback.
    orchestrator.triggerDraggingAlert(samplePayload())
    #expect(await waitUntil { client.scheduledRequests.count == 4 })
    let alarm4 = try #require(client.scheduledRequests.last?.id)
    client.yieldAlarmUpdates([AnchorSystemAlarmDescriptor(id: alarm4, state: .scheduled)])
    for _ in 0..<10 { await Task.yield() }
    // Advance generation via a newer trigger without manually cancelling alarm4 in client's update stream:
    // stopAllAlerts increments generation and cancels alarm4.
    orchestrator.stopAllAlerts()
    client.yieldAlarmUpdates([])
    for _ in 0..<15 { await Task.yield() }
    #expect(audio.startSirenCallCount == 1)
    #expect(notifications.sentNotifications.count == 1)

    // 5. Scheduled removal well past fireDate (app suspended while alerting) => triggers callback, no fallback siren.
    orchestrator.triggerDraggingAlert(samplePayload())
    #expect(await waitUntil { client.scheduledRequests.count == 5 })
    let alarm5 = try #require(client.scheduledRequests.last?.id)
    client.yieldAlarmUpdates([AnchorSystemAlarmDescriptor(id: alarm5, state: .scheduled)])
    for _ in 0..<10 { await Task.yield() }
    let elapsedPastFire = AnchorAlertOrchestrator.systemAlarmLeadTime + 5.0
    clockLock.withLock { $0 = $0.addingTimeInterval(elapsedPastFire) }
    client.yieldAlarmUpdates([])
    #expect(await waitUntil { externalStopCount == 2 })
    #expect(audio.startSirenCallCount == 1)

    orchestrator.stop()
  }

  @Test("stopAllAlerts respects clearNotifications flag")
  func stopAllAlertsRespectsClearNotificationsFlag() {
    let audio = MockAlarmAudioService()
    let notifications = RecordingNotificationService()
    let client = MockAnchorSystemAlarmClient()
    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { true },
      acquireBackgroundTask: { _ in nil }
    )

    orchestrator.stopAllAlerts(clearNotifications: false)
    #expect(audio.stopSirenCallCount == 1)
    #expect(client.stopOrCancelAllCallCount == 1)
    #expect(notifications.clearAllCallCount == 0)

    orchestrator.stopAllAlerts(clearNotifications: true)
    #expect(audio.stopSirenCallCount == 2)
    #expect(client.stopOrCancelAllCallCount == 2)
    #expect(notifications.clearAllCallCount == 1)
  }

  @Test("AnchorService integrates orchestrator across arm, trigger, resumeWatch, silence, disarm, clear, and auto-resolve")
  func anchorServiceEndToEndOrchestration() async throws {
    let gps = MockPositioningService()
    let prefs = MockPreferencesService()
    let notifications = MockNotificationService()
    let permissions = MockPermissionService()
    permissions.alarmStatus = .denied
    permissions.requestAlarmAuthorizationResult = false
    let monitoring = MockBackgroundMonitoringService()
    let audio = MockAlarmAudioService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true

    @MainActor
    final class AppState {
      var isActive = false
    }
    let appState = AppState()
    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { appState.isActive },
      acquireBackgroundTask: { _ in nil }
    )

    let store = MockAnchorStateStore()
    let anchorCoord = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
    let radius = Measurement<UnitLength>(value: 30, unit: .meters)

    let service = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: monitoring,
      alarmAudioService: audio,
      stateStore: store,
      alertOrchestrator: orchestrator
    )
    #expect(!gps.isSubscribed)

    // Arming succeeds even when AlarmKit permission is denied and triggers best-effort permission request.
    service.arm(coordinate: anchorCoord, radius: radius)
    #expect(gps.isSubscribed)
    #expect(service.status == .armed)
    #expect(audio.prepareAudioSessionCallCount == 1)
    #expect(await waitUntil { permissions.requestAlarmAuthorizationCallCount == 1 })

    // Trigger drag while in background -> AlarmKit scheduled, siren NOT started.
    let outsideFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.1388, longitude: -1.1792),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0, unit: .knots),
      speedOverGroundAccuracy: Measurement(value: 0.5, unit: .knots),
      timestamp: Date()
    )
    gps.simulateFix(outsideFix)
    #expect(await waitUntil { service.status == .dragging && client.scheduledRequests.count == 1 })
    #expect(audio.startSirenCallCount == 0)

    // Auto-resolve (`vesselReturnedInCircle`) cancels AlarmKit alarm.
    let cancelCountBeforeResolve = client.stopOrCancelAllCallCount
    for i in 0..<AnchorService.fixesInsideCircleToResolve {
      let insideFix = NavigationFix(
        coordinate: anchorCoord,
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: Measurement(value: 0, unit: .knots),
        speedOverGroundAccuracy: Measurement(value: 0.5, unit: .knots),
        timestamp: Date().addingTimeInterval(Double(i + 1))
      )
      gps.simulateFix(insideFix)
      await Task.yield()
    }
    #expect(await waitUntil { service.status == .armed })
    #expect(client.stopOrCancelAllCallCount > cancelCountBeforeResolve)

    // Re-trigger drag, then silenceAlarm() cancels AlarmKit alarm.
    gps.simulateFix(outsideFix)
    #expect(await waitUntil { service.status == .dragging && client.scheduledRequests.count == 2 })
    let cancelCountBeforeSilence = client.stopOrCancelAllCallCount
    service.silenceAlarm()
    #expect(service.isMuted)
    #expect(client.stopOrCancelAllCallCount > cancelCountBeforeSilence)

    // disarm() and clear() both cancel AlarmKit alarms.
    let cancelCountBeforeDisarm = client.stopOrCancelAllCallCount
    service.disarm()
    #expect(service.status == .dropped)
    #expect(client.stopOrCancelAllCallCount > cancelCountBeforeDisarm)

    let cancelCountBeforeClear = client.stopOrCancelAllCallCount
    service.clear()
    #expect(service.status == .inactive)
    #expect(client.stopOrCancelAllCallCount > cancelCountBeforeClear)

    // Relaunching directly into persisted `.dragging` in background schedules AlarmKit via `resumeWatch()`.
    let persistedDraggingStore = MockAnchorStateStore()
    persistedDraggingStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: anchorCoord, radius: radius),
      status: .dragging,
      triggerReason: .distanceExceeded(
        distance: Measurement(value: 60, unit: .meters),
        radius: radius
      )
    )
    let resumedClient = MockAnchorSystemAlarmClient()
    resumedClient.isSupportedAndAuthorized = true
    let resumedAudio = MockAlarmAudioService()
    let resumedOrchestrator = AnchorAlertOrchestrator(
      alarmAudioService: resumedAudio,
      notificationService: MockNotificationService(),
      systemAlarmClient: resumedClient,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )
    let resumedService = AnchorService(
      positioningService: MockPositioningService(),
      preferencesService: prefs,
      notificationService: MockNotificationService(),
      permissionService: permissions,
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      alarmAudioService: resumedAudio,
      stateStore: persistedDraggingStore,
      alertOrchestrator: resumedOrchestrator
    )
    #expect(resumedService.status == .dragging)
    #expect(await waitUntil { resumedClient.scheduledRequests.count == 1 })
    #expect(resumedAudio.startSirenCallCount == 0)

    // Foreground trigger keeps in-app siren and skips AlarmKit.
    appState.isActive = true
    service.arm(coordinate: anchorCoord, radius: radius)
    gps.simulateFix(outsideFix)
    #expect(await waitUntil { service.status == .dragging && audio.startSirenCallCount == 1 })
    #expect(client.scheduledRequests.count == 2)
  }

  @Test("arm() skips requestAlarmAuthorization when notification authorization request returns false")
  func armSkipsAlarmAuthorizationWhenNotificationsDenied() async {
    let permissions = MockPermissionService()
    permissions.notificationStatus = .denied
    permissions.requestCriticalNotificationAuthorizationResult = false
    permissions.alarmStatus = .notDetermined

    let service = AnchorService(
      positioningService: MockPositioningService(),
      preferencesService: MockPreferencesService(),
      notificationService: MockNotificationService(),
      permissionService: permissions,
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      alarmAudioService: MockAlarmAudioService(),
      stateStore: MockAnchorStateStore()
    )

    service.arm(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 30, unit: .meters)
    )
    for _ in 0..<25 { await Task.yield() }

    #expect(service.status == .armed)
    #expect(permissions.requestAlarmAuthorizationCallCount == 0)
  }

  @Test("resumeDraggingAlertIfNeeded does not double-trigger when a fresh drag occurs during bootstrap and is idempotent")
  func resumeDraggingAlertIfNeededSkipsFreshMidBootstrapDragAndIsIdempotent() async {
    let gps = MockPositioningService()
    let audio = MockAlarmAudioService()
    let notifications = RecordingNotificationService()
    let client = MockAnchorSystemAlarmClient()
    client.isSupportedAndAuthorized = true

    let orchestrator = AnchorAlertOrchestrator(
      alarmAudioService: audio,
      notificationService: notifications,
      systemAlarmClient: client,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )

    let anchorCoord = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
    let radius = Measurement<UnitLength>(value: 30, unit: .meters)

    // 1. Cold boot in persisted `.armed` with deferred dragging resume.
    let armedStore = MockAnchorStateStore()
    armedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: anchorCoord, radius: radius),
      status: .armed
    )
    let armedService = AnchorService(
      positioningService: gps,
      preferencesService: MockPreferencesService(),
      notificationService: notifications,
      permissionService: MockPermissionService(),
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      alarmAudioService: audio,
      stateStore: armedStore,
      alertOrchestrator: orchestrator,
      deferDraggingAlertResume: true
    )
    #expect(await waitUntil { gps.isSubscribed })

    // Fresh drag arrives mid-bootstrap before `.ready`.
    let outsideFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.1388, longitude: -1.1792),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0, unit: .knots),
      speedOverGroundAccuracy: Measurement(value: 0.5, unit: .knots),
      timestamp: Date()
    )
    gps.simulateFix(outsideFix)
    #expect(await waitUntil { armedService.status == .dragging && client.scheduledRequests.count == 1 })

    // Bootstrap reaches `.ready` and invokes `resumeDraggingAlertIfNeeded()`: must NOT schedule a second alarm.
    armedService.resumeDraggingAlertIfNeeded()
    for _ in 0..<15 { await Task.yield() }
    #expect(client.scheduledRequests.count == 1)

    // 2. Cold boot in persisted `.dragging` with deferred resume: fires once and ignores a second call.
    let draggingStore = MockAnchorStateStore()
    draggingStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: anchorCoord, radius: radius),
      status: .dragging,
      triggerReason: .gpsSignalLost
    )
    let deferredClient = MockAnchorSystemAlarmClient()
    deferredClient.isSupportedAndAuthorized = true
    let deferredOrchestrator = AnchorAlertOrchestrator(
      alarmAudioService: MockAlarmAudioService(),
      notificationService: RecordingNotificationService(),
      systemAlarmClient: deferredClient,
      isAppActive: { false },
      acquireBackgroundTask: { _ in nil }
    )
    let deferredService = AnchorService(
      positioningService: MockPositioningService(),
      preferencesService: MockPreferencesService(),
      notificationService: RecordingNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      alarmAudioService: MockAlarmAudioService(),
      stateStore: draggingStore,
      alertOrchestrator: deferredOrchestrator,
      deferDraggingAlertResume: true
    )
    #expect(deferredClient.scheduledRequests.isEmpty)

    deferredService.resumeDraggingAlertIfNeeded()
    #expect(await waitUntil { deferredClient.scheduledRequests.count == 1 })
    deferredService.resumeDraggingAlertIfNeeded()
    for _ in 0..<15 { await Task.yield() }
    #expect(deferredClient.scheduledRequests.count == 1)
  }

  @Test("AnchorAlarmView suppresses false Critical Alert / Time Sensitive warnings when AlarmKit is authorized")
  func anchorAlarmViewNotificationCapabilityWarningSemantics() {
    // Setup state never displays warnings.
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .setup,
        notificationStatus: .denied,
        criticalAlertStatus: .disabled,
        timeSensitiveStatus: .disabled,
        alarmStatus: .denied
      ) == nil
    )

    // AlarmKit authorized suppresses Critical Alerts & Time Sensitive warnings on iOS 26+.
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .disabled,
        timeSensitiveStatus: .disabled,
        alarmStatus: .authorized
      ) == nil
    )
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .dropped,
        notificationStatus: .authorized,
        criticalAlertStatus: .disabled,
        timeSensitiveStatus: .enabled,
        alarmStatus: .authorized
      ) == nil
    )

    // Denied notifications still warn even if AlarmKit is authorized (needed for GPS degraded & fallback).
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .denied,
        criticalAlertStatus: .notSupported,
        timeSensitiveStatus: .disabled,
        alarmStatus: .authorized
      ) == .notificationsDenied
    )

    // When AlarmKit is unsupported (iOS < 26) or notDetermined, existing Critical Alert / Time Sensitive warnings remain active.
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .disabled,
        timeSensitiveStatus: .enabled,
        alarmStatus: .unsupported
      ) == .criticalAlertsDisabled
    )
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .notSupported,
        timeSensitiveStatus: .disabled,
        alarmStatus: .notDetermined
      ) == .timeSensitiveDisabled
    )
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .notSupported,
        timeSensitiveStatus: .enabled,
        alarmStatus: .unsupported
      ) == nil
    )

    // When AlarmKit is explicitly denied on iOS 26+ and Critical Alerts are unavailable, warn with actionable banner,
    // prioritized ahead of Time Sensitive because enabling AlarmKit bypasses both Silent Mode and Focus modes.
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .notSupported,
        timeSensitiveStatus: .enabled,
        alarmStatus: .denied
      ) == .systemAlarmsDisabled
    )
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .notSupported,
        timeSensitiveStatus: .disabled,
        alarmStatus: .denied
      ) == .systemAlarmsDisabled
    )

    // Critical Alerts enabled suppresses systemAlarmsDisabled too.
    #expect(
      AnchorAlarmView.resolveNotificationCapabilityWarning(
        state: .armed(isDragging: false),
        notificationStatus: .authorized,
        criticalAlertStatus: .enabled,
        timeSensitiveStatus: .enabled,
        alarmStatus: .denied
      ) == nil
    )
  }

  @Test("NotificationCapabilityWarning routes AlarmKit to app settings and notification warnings to notification settings")
  func notificationCapabilityWarningSettingsDestinations() {
    #expect(AnchorAlarmView.NotificationCapabilityWarning.notificationsDenied.settingsDestination == .notificationSettings)
    #expect(AnchorAlarmView.NotificationCapabilityWarning.timeSensitiveDisabled.settingsDestination == .notificationSettings)
    #expect(AnchorAlarmView.NotificationCapabilityWarning.criticalAlertsDisabled.settingsDestination == .notificationSettings)
    #expect(AnchorAlarmView.NotificationCapabilityWarning.systemAlarmsDisabled.settingsDestination == .appSettings)
  }
}

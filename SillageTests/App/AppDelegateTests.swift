//
//  AppDelegateTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-24.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import os
import SillageLiveActivityShared
import UIKit
import XCTest
@testable import Sillage

@MainActor
final class AppDelegateTests: XCTestCase {

  private var isolatedDefaults: IsolatedUserDefaults!
  private var mockKeychain: MockKeychainManager!
  private var authSession: URLSession!
  private var databaseManager: DatabaseManager!
  private var environment: AppEnvironment!
  private var sut: AppDelegate!

  override func setUp() async throws {
    try await super.setUp()
    AnchorLiveActivityCommandBridge.clear()
    TileProxyURLProtocol.resetForTesting()
    MockURLProtocol.reset()
    MockURLProtocol.setHandler { request in
      let url = request.url ?? URL(fileURLWithPath: "/")
      let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
      return (response, Data())
    }
    authSession = MockURLProtocol.makeMockSession()
    isolatedDefaults = IsolatedUserDefaults(prefix: "AppDelegateTests")
    mockKeychain = MockKeychainManager()
    databaseManager = try DatabaseManager.inMemory()

    environment = AppEnvironment(overrides: try makeFixtureOverrides())
    sut = AppDelegate(environment: environment)
  }

  private func makeFixtureOverrides() throws -> AppEnvironment.Overrides {
    var overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    overrides.authSession = authSession
    overrides.keychainManager = mockKeychain
    overrides.useDatabaseManager(databaseManager)
    return overrides
  }

  override func tearDown() async throws {
    AnchorLiveActivityCommandBridge.clear()
    sut = nil
    environment = nil
    databaseManager = nil
    isolatedDefaults?.tearDown()
    isolatedDefaults = nil
    mockKeychain = nil
    authSession = nil
    MockURLProtocol.reset()
    TileProxyURLProtocol.resetForTesting()
    try await super.tearDown()
  }

  func testHandleEventsForBackgroundURLSession_unknownIdentifier_invokesCompletionImmediately() {
    var completionCount = 0

    sut.application(
      UIApplication.shared,
      handleEventsForBackgroundURLSession: "com.unknown.background.session"
    ) {
      completionCount += 1
    }

    XCTAssertEqual(completionCount, 1, "Unknown session identifiers must invoke completionHandler immediately")
    if case .uninitialized = environment.state {
      // Expected: unknown identifier must not mutate environment state
    } else {
      XCTFail("Environment state must remain .uninitialized")
    }
  }

  func testHandleEventsForBackgroundURLSession_geoGarageIdentifier_routesHandlerThroughBootstrap() async throws {
    let completed = expectation(description: "Background URLSession completion routed from AppDelegate to GeoGarageChartDownloader")
    var completionCount = 0

    sut.application(
      UIApplication.shared,
      handleEventsForBackgroundURLSession: GeoGarageChartDownloader.backgroundSessionIdentifier
    ) {
      completionCount += 1
      completed.fulfill()
    }

    await sut.bootstrapEnvironmentAndDrainNotifications()
    guard case .ready(let container) = environment.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }
    container.geoGarageChartDownloader.urlSessionDidFinishEvents(forBackgroundURLSession: authSession)

    await fulfillment(of: [completed], timeout: 2.0)
    XCTAssertEqual(completionCount, 1)
  }

  func testRouteNotificationIdentifier_bufferedBeforeReady_drainsOnceBootstrapCompletes() async {
    sut.routeNotificationIdentifier(NotificationIntent.barometerDrop.rawValue)

    await sut.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = environment.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    // Navigation intent remains deferred until UI mounts (`isReady = true`)
    XCTAssertNil(container.appViewModel.pendingNotificationIntent)
    container.appViewModel.isReady = true
    container.appViewModel.processDeferredIntent()
    XCTAssertEqual(container.appViewModel.pendingNotificationIntent, .barometerDrop)
  }

  func testRouteNotificationIdentifier_whenAlreadyReady_forwardsDirectlyToAppViewModel() async {
    await sut.bootstrapEnvironmentAndDrainNotifications()
    guard case .ready(let container) = environment.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }
    container.appViewModel.isReady = true

    sut.routeNotificationIdentifier(NotificationIntent.anchorDragging.rawValue)

    XCTAssertEqual(container.appViewModel.pendingNotificationIntent, .anchorDragging)
  }

  func testProcessProtectedDataAvailabilityChange_whenEnvironmentFailedInBFU_retriesBootstrapAndDrainsPendingNotification() async throws {
    struct TransientBFUDatabaseError: Error {}

    let protectedDataAvailable = OSAllocatedUnfairLock<Bool>(initialState: false)
    let shouldFailDBLock = OSAllocatedUnfairLock<Bool>(initialState: true)
    let validDB = try XCTUnwrap(self.databaseManager)
    var overrides = try makeFixtureOverrides()
    overrides.isProtectedDataAvailable = { protectedDataAvailable.withLock { $0 } }
    overrides.databaseManagerFactory = {
      if shouldFailDBLock.withLock({ $0 }) {
        throw TransientBFUDatabaseError()
      }
      return validDB
    }
    let recoverableEnv = AppEnvironment(overrides: overrides)

    let delegate = AppDelegate(environment: recoverableEnv)
    delegate.routeNotificationIdentifier(NotificationIntent.barometerDrop.rawValue)

    // 1. Initial boot fails while locked (`protectedDataAvailable == false`) -> records BFU failure
    await delegate.bootstrapEnvironmentAndDrainNotifications()
    guard case .error = recoverableEnv.state else {
      XCTFail("Expected .error state on initial BFU failure")
      return
    }
    XCTAssertTrue(recoverableEnv.didFailWhileProtectedDataUnavailable)

    // Calling while still locked must be a no-op
    await delegate.processProtectedDataAvailabilityChange()
    if case .error = recoverableEnv.state {
      // Expected: still locked
    } else {
      XCTFail("Must not retry while protected data is still unavailable")
    }

    // 2. Protected data unlocks -> `processProtectedDataAvailabilityChange()` retries bootstrap and drains notification
    protectedDataAvailable.withLock { $0 = true }
    shouldFailDBLock.withLock { $0 = false }
    await delegate.processProtectedDataAvailabilityChange()

    guard case .ready(let container) = recoverableEnv.state else {
      XCTFail("Expected .ready state after protected data unlock retry")
      return
    }

    container.appViewModel.isReady = true
    container.appViewModel.processDeferredIntent()
    XCTAssertEqual(container.appViewModel.pendingNotificationIntent, .barometerDrop)
  }

  func testProcessProtectedDataAvailabilityChange_whenFailedWhileUnlocked_doesNotAutoRetryBootstrap() async throws {
    struct PermanentUnlockedDatabaseError: Error {}

    let attemptCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)
    var overrides = try makeFixtureOverrides()
    overrides.isProtectedDataAvailable = { true }
    overrides.databaseManagerFactory = {
      attemptCountLock.withLock { $0 += 1 }
      throw PermanentUnlockedDatabaseError()
    }
    let unlockedFailingEnv = AppEnvironment(overrides: overrides)

    let delegate = AppDelegate(environment: unlockedFailingEnv)
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .error = unlockedFailingEnv.state else {
      XCTFail("Expected .error state")
      return
    }
    XCTAssertFalse(unlockedFailingEnv.didFailWhileProtectedDataUnavailable)
    XCTAssertEqual(attemptCountLock.withLock({ $0 }), 1)

    // Returning `.active` (e.g. closing Control Center on SplashView) must NOT trigger a retry loop
    await delegate.processProtectedDataAvailabilityChange()
    XCTAssertEqual(attemptCountLock.withLock({ $0 }), 1, "Failures occurring while unlocked must only retry on explicit user tap")
    if case .error = unlockedFailingEnv.state {
      // Expected: remains on SplashView error state
    } else {
      XCTFail("Expected state to remain .error")
    }
  }

  func testRouteIncomingURL_bufferedBeforeReady_drainsOnceBootstrapCompletes() async throws {
    let url = try XCTUnwrap(URL(string: "sillage://anchor"))
    sut.routeIncomingURL(url)

    await sut.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = environment.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    // Navigation intent remains deferred until UI mounts (`isReady = true`)
    XCTAssertNil(container.appViewModel.pendingNotificationIntent)
    XCTAssertFalse(container.appViewModel.showImportError)
    container.appViewModel.isReady = true
    container.appViewModel.processDeferredIntent()
    XCTAssertEqual(container.appViewModel.pendingNotificationIntent, .anchorWatch)
  }

  func testRouteIncomingURL_whenAlreadyReady_forwardsDirectlyToAppViewModel() async throws {
    await sut.bootstrapEnvironmentAndDrainNotifications()
    guard case .ready(let container) = environment.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }
    container.appViewModel.isReady = true

    let url = try XCTUnwrap(URL(string: "sillage-debug://anchor"))
    sut.routeIncomingURL(url)

    XCTAssertEqual(container.appViewModel.pendingNotificationIntent, .anchorWatch)
    XCTAssertFalse(container.appViewModel.showImportError)
  }

  func testSilenceAnchorAlarmIntent_onColdLaunch_waitsForBootstrapAndStopsResumedSiren() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "cold-launch-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)
    delegate.registerLiveActivityCommandHandler()

    // Trigger the Lock Screen LiveActivityIntent BEFORE bootstrap begins (worst-case cold launch race).
    let intentTask = Task {
      _ = try await SilenceAnchorAlarmIntent().perform()
    }
    try await waitFor { coldEnv.readyWaiterCount == 1 }

    await delegate.bootstrapEnvironmentAndDrainNotifications()
    try await intentTask.value

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(
      mockAudio.startSirenCallCount,
      0,
      "Cold launch triggered by SilenceAnchorAlarmIntent must consume the pending silence at .ready instead of starting a phantom resumed alarm"
    )
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1, "Consuming the pending cold-launch silence must defensively stop any residual alerts")
    XCTAssertFalse(mockAudio.isPlaying)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm, "Silencing the siren must never clear the active alarm status")

    // ActivityKit must already have received `isMuted == true` BEFORE `perform()` returns to iOS.
    let publishedBeforeReturn = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(publishedBeforeReturn.id, "cold-launch-activity")
    XCTAssertTrue(publishedBeforeReturn.contentState.isMuted)
    XCTAssertFalse(publishedBeforeReturn.contentState.canSilenceAlarm)
    XCTAssertTrue(publishedBeforeReturn.contentState.watchStatus.isAlarm)

    let updateCountAtReturn = mockLiveActivityClient.updates.count
    // Let buffered `stateUpdates` stream events drain and verify no stale snapshot regresses `isMuted`.
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(
      mockLiveActivityClient.updates.count,
      updateCountAtReturn,
      "Buffered pre-silence snapshots must not emit duplicate or regressed updates after perform() returns"
    )
    XCTAssertEqual(mockLiveActivityClient.updates.last?.contentState.isMuted, true)
  }

  func testSilenceAnchorAlarmIntent_onColdLaunch_whenIntentTaskCancelled_stillConsumesPendingSilence() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)
    delegate.registerLiveActivityCommandHandler()

    // Intent arrives before bootstrap, then its Task is cancelled before `.ready`.
    let intentTask = Task {
      _ = try await SilenceAnchorAlarmIntent().perform()
    }
    try await waitFor { coldEnv.readyWaiterCount == 1 }
    intentTask.cancel()
    _ = try? await intentTask.value

    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    // Safety invariant: pending silence is still consumed deterministically at `.ready`,
    // never leaving `status == .dragging && !isMuted` silently un-alerted.
    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm)
  }

  func testColdLaunchInPersistedDragging_withoutPendingSilence_resumesAlertAndStartsOrchestrator() async throws {
    @MainActor
    final class SpyOrchestrator: AnchorAlertOrchestrating {
      var startCallCount = 0
      var triggerPayloads: [AnchorAlarmAlertPayload] = []
      var stopCallCount = 0
      var externalStopCallback: (@MainActor @Sendable () -> Void)?

      func start(onSystemAlarmStoppedByUser: @escaping @MainActor @Sendable () -> Void) {
        startCallCount += 1
        externalStopCallback = onSystemAlarmStoppedByUser
      }
      func prepareForWatch() {}
      func triggerAlarmAlert(_ payload: AnchorAlarmAlertPayload) {
        triggerPayloads.append(payload)
      }
      func stopAllAlerts(clearNotifications: Bool) {
        stopCallCount += 1
      }
    }

    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(reason: .gpsSignalLost)
    )
    let spyOrchestrator = SpyOrchestrator()
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.anchorAlertOrchestrator = spyOrchestrator

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(spyOrchestrator.startCallCount, 1, "Protocol-level orchestrator.start must run without concrete downcast")
    XCTAssertEqual(spyOrchestrator.triggerPayloads.count, 1)
    XCTAssertEqual(spyOrchestrator.triggerPayloads.first?.isResumed, true)
    XCTAssertEqual(spyOrchestrator.triggerPayloads.first?.reason, .gpsSignalLost)
    XCTAssertFalse(container.anchorService.isMuted)

    // External stop callback wired via protocol silences AnchorService cleanly.
    spyOrchestrator.externalStopCallback?()
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertEqual(spyOrchestrator.stopCallCount, 1)
  }

  func testSilenceAnchorAlarmIntent_whenArmed_doesNotPreMuteAndRefreshesLiveActivity() async throws {
    let armedWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedArmedSession = AnchorSessionData(
      activeWatch: armedWatch,
      status: .armed
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "armed-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedArmedSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let armedEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: armedEnv)
    delegate.registerLiveActivityCommandHandler()
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = armedEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    _ = try await SilenceAnchorAlarmIntent().perform()

    XCTAssertEqual(container.anchorService.status, .armed)
    XCTAssertFalse(container.anchorService.isMuted, "Late Lock Screen tap while armed must never pre-mute future drag alarms")
    let latestUpdate = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(latestUpdate.contentState.watchStatus, .armed)
    XCTAssertFalse(latestUpdate.contentState.isMuted)
    XCTAssertFalse(latestUpdate.contentState.canSilenceAlarm)
  }

  func testSilenceAnchorAlarmIntent_whenAlreadyReady_silencesImmediately() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "warm-launch-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let warmEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: warmEnv)
    delegate.registerLiveActivityCommandHandler()
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = warmEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }
    XCTAssertEqual(mockAudio.startSirenCallCount, 1)
    XCTAssertFalse(container.anchorService.isMuted)

    _ = try await SilenceAnchorAlarmIntent().perform()

    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertFalse(mockAudio.isPlaying)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm)
    let latestUpdate = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertTrue(latestUpdate.contentState.isMuted)
    XCTAssertFalse(latestUpdate.contentState.canSilenceAlarm)
  }

  func testWaitUntilReady_returnsNilWhenBootstrapFails() async throws {
    struct SimulatedBootstrapFailure: Error {}

    var overrides = try makeFixtureOverrides()
    overrides.databaseManagerFactory = {
      throw SimulatedBootstrapFailure()
    }
    let failingEnv = AppEnvironment(overrides: overrides)

    let waiter = Task { @MainActor in
      await failingEnv.waitUntilReady()
    }
    try await waitFor { failingEnv.readyWaiterCount == 1 }

    await failingEnv.bootstrap()
    let resolvedContainer = await waiter.value
    XCTAssertNil(resolvedContainer)
    XCTAssertEqual(failingEnv.readyWaiterCount, 0)
  }

  func testWaitUntilReady_returnsNilWhenCancelled() async throws {
    let waiter = Task { @MainActor in
      await environment.waitUntilReady()
    }
    try await waitFor { self.environment.readyWaiterCount == 1 }
    waiter.cancel()

    let resolvedContainer = await waiter.value
    XCTAssertNil(resolvedContainer)
    XCTAssertEqual(environment.readyWaiterCount, 0)
  }

  // MARK: - Lock Screen Notification Silence Action

  @MainActor
  private final class SpySystemAlarmClient: AnchorSystemAlarmClientProtocol {
    var isSupportedAndAuthorized: Bool = true
    var activeAlarmIDs: [UUID] = []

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
      let ids = activeAlarmIDs
      activeAlarmIDs.removeAll()
      return ids
    }

    func alarmUpdates() -> AsyncStream<[AnchorSystemAlarmDescriptor]> {
      AsyncStream { _ in }
    }
  }

  func testNotificationSilenceAction_onColdLaunch_waitsForBootstrapPreventsPhantomAlarmAndSyncsLiveActivity() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 48, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    let mockSystemAlarmClient = SpySystemAlarmClient()
    mockSystemAlarmClient.activeAlarmIDs = [UUID()]
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "cold-notif-silence-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorSystemAlarmClient = mockSystemAlarmClient
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)

    // Simulate iOS invoking `userNotificationCenter(_:didReceive:)` for the background Lock Screen
    // `🔇 Silence` action BEFORE bootstrap finishes (worst-case cold-launch race).
    let responseTask = Task {
      await delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { coldEnv.readyWaiterCount == 1 }

    await delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(
      mockAudio.startSirenCallCount,
      0,
      "Cold launch from Lock Screen Silence notification must not trigger a phantom resumed siren"
    )
    XCTAssertTrue(
      mockSystemAlarmClient.scheduledRequests.isEmpty,
      "Cold launch from Lock Screen Silence notification must not schedule a phantom resumed AlarmKit alarm"
    )
    XCTAssertGreaterThanOrEqual(mockSystemAlarmClient.stopOrCancelAllCount, 1)
    XCTAssertTrue(mockSystemAlarmClient.activeAlarmIDs.isEmpty)
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertFalse(mockAudio.isPlaying)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm, "Silencing must never clear the active alarm status")
    XCTAssertNil(container.appViewModel.pendingNotificationIntent)

    // Live Activity must already have received `isMuted == true` BEFORE `didReceive` returns to iOS.
    let publishedBeforeReturn = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(publishedBeforeReturn.id, "cold-notif-silence-activity")
    XCTAssertTrue(publishedBeforeReturn.contentState.isMuted)
    XCTAssertFalse(publishedBeforeReturn.contentState.canSilenceAlarm)
    XCTAssertTrue(publishedBeforeReturn.contentState.watchStatus.isAlarm)

    let updateCountAtReturn = mockLiveActivityClient.updates.count
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(
      mockLiveActivityClient.updates.count,
      updateCountAtReturn,
      "Buffered pre-silence snapshots must not emit duplicate or regressed updates after didReceive returns"
    )
    XCTAssertEqual(mockLiveActivityClient.updates.last?.contentState.isMuted, true)
  }

  func testNotificationSilenceAction_onColdLaunch_whenTaskCancelled_stillConsumesPendingSilence() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)

    let responseTask = Task {
      await delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { coldEnv.readyWaiterCount == 1 }
    responseTask.cancel()
    await responseTask.value

    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm)
  }

  func testNotificationSilenceAction_onColdLaunch_whenArmed_doesNotPreMuteAndSyncsLiveActivity() async throws {
    let armedWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedArmedSession = AnchorSessionData(
      activeWatch: armedWatch,
      status: .armed
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "cold-armed-notif-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedArmedSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)

    let responseTask = Task {
      await delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { coldEnv.readyWaiterCount == 1 }

    await delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertEqual(container.anchorService.status, .armed)
    XCTAssertFalse(container.anchorService.isMuted, "Late Lock Screen notification silence while armed must never pre-mute future alarms")
    let latestUpdate = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(latestUpdate.contentState.watchStatus, .armed)
    XCTAssertFalse(latestUpdate.contentState.isMuted)
    XCTAssertFalse(latestUpdate.contentState.canSilenceAlarm)
  }

  func testNotificationSilenceAction_whenAlreadyReady_silencesAndSyncsLiveActivityBeforeReturning() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "warm-notif-silence-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let warmEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: warmEnv)
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = warmEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }
    XCTAssertEqual(mockAudio.startSirenCallCount, 1)
    XCTAssertFalse(container.anchorService.isMuted)

    await delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
    )

    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertFalse(mockAudio.isPlaying)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm)
    // Live Activity update must have completed BEFORE `handleNotificationResponse` returned.
    let latestUpdate = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(latestUpdate.id, "warm-notif-silence-activity")
    XCTAssertTrue(latestUpdate.contentState.isMuted)
    XCTAssertFalse(latestUpdate.contentState.canSilenceAlarm)
  }

  func testNotificationSilenceAction_whenAlreadyReadyAndArmed_doesNotPreMuteAndSyncsLiveActivity() async throws {
    let armedWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedArmedSession = AnchorSessionData(
      activeWatch: armedWatch,
      status: .armed
    )
    let mockAudio = MockAlarmAudioService()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    mockLiveActivityClient.activities = [
      AnchorLiveActivityDescriptor(
        id: "warm-armed-notif-activity",
        attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
        state: .active
      )
    ]
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedArmedSession))
    overrides.alarmAudioService = mockAudio
    overrides.anchorLiveActivityClient = mockLiveActivityClient

    let warmEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: warmEnv)
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = warmEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    await delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
    )

    XCTAssertEqual(container.anchorService.status, .armed)
    XCTAssertFalse(container.anchorService.isMuted, "Late Lock Screen notification silence while armed must never pre-mute future alarms")
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    let latestUpdate = try XCTUnwrap(mockLiveActivityClient.updates.last)
    XCTAssertEqual(latestUpdate.contentState.watchStatus, .armed)
    XCTAssertFalse(latestUpdate.contentState.isMuted)
    XCTAssertFalse(latestUpdate.contentState.canSilenceAlarm)
  }

  func testRouteNotificationIdentifier_silenceBeforeReady_marksPendingSilenceAndPreventsPhantomResume() async throws {
    let draggingWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      radius: Measurement(value: 35, unit: .meters)
    )
    let persistedDraggingSession = AnchorSessionData(
      activeWatch: draggingWatch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 35, unit: .meters)
        )
      )
    )
    let mockAudio = MockAlarmAudioService()
    var overrides = try makeFixtureOverrides()
    overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: persistedDraggingSession))
    overrides.alarmAudioService = mockAudio

    let coldEnv = AppEnvironment(overrides: overrides)
    let delegate = AppDelegate(environment: coldEnv)

    delegate.routeNotificationIdentifier(NotificationIntent.anchorActionSilence.rawValue)
    await delegate.bootstrapEnvironmentAndDrainNotifications()

    guard case .ready(let container) = coldEnv.state else {
      XCTFail("Expected environment to reach .ready")
      return
    }

    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1)
    XCTAssertTrue(container.anchorService.isMuted)
    XCTAssertTrue(container.anchorService.status.isAlarm)
    XCTAssertNil(container.appViewModel.pendingNotificationIntent)
  }
}

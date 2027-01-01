//
//  LockScreenAnchorSilenceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2027-01-01.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import SillageLiveActivityShared
import Testing
import UserNotifications
@testable import Sillage

@MainActor
@Suite("Lock Screen Anchor Silence & Notification Routing", .serialized)
struct LockScreenAnchorSilenceTests {

  private static let anchorCoordinate = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
  private static let outsideCoordinate = CLLocationCoordinate2D(latitude: 46.1384, longitude: -1.1792)
  private static let watchRadius = Measurement<UnitLength>(value: 35, unit: .meters)

  // MARK: - Test Spies & Fixture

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

  @MainActor
  private final class SilenceHarness {
    let isolatedDefaults: IsolatedUserDefaults
    let mockAudio = MockAlarmAudioService()
    let mockSystemAlarmClient = SpySystemAlarmClient()
    let mockLiveActivityClient = MockAnchorLiveActivityClient()
    let mockGPS = MockPositioningService()
    let environment: AppEnvironment
    let delegate: AppDelegate

    init(
      status: AnchorStatus,
      activityID: String? = "lock-screen-activity",
      activeSystemAlarmIDs: [UUID] = []
    ) throws {
      AnchorLiveActivityCommandBridge.clear()
      TileProxyURLProtocol.resetForTesting()
      MockURLProtocol.reset()
      MockURLProtocol.setHandler { request in
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
        return (response, Data())
      }

      self.isolatedDefaults = IsolatedUserDefaults(prefix: "LockScreenAnchorSilenceTests")
      let watch = AnchorWatch(
        coordinate: LockScreenAnchorSilenceTests.anchorCoordinate,
        radius: LockScreenAnchorSilenceTests.watchRadius
      )
      let session = AnchorSessionData(activeWatch: watch, status: status)

      mockSystemAlarmClient.activeAlarmIDs = activeSystemAlarmIDs
      if let activityID {
        mockLiveActivityClient.activities = [
          AnchorLiveActivityDescriptor(
            id: activityID,
            attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: Date()),
            state: .active
          )
        ]
      }

      var overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
      overrides.authSession = MockURLProtocol.makeMockSession()
      overrides.keychainManager = MockKeychainManager()
      overrides.useDatabaseManager(try DatabaseManager.inMemory())
      overrides.positioningService = mockGPS
      overrides.useAnchorStateStore(MockAppEnvironmentAnchorStateStore(initialSession: session))
      overrides.alarmAudioService = mockAudio
      overrides.anchorSystemAlarmClient = mockSystemAlarmClient
      overrides.anchorLiveActivityClient = mockLiveActivityClient

      self.environment = AppEnvironment(overrides: overrides)
      self.delegate = AppDelegate(environment: environment)
      self.delegate.registerLiveActivityCommandHandler()
    }

    func tearDown() {
      AnchorLiveActivityCommandBridge.clear()
      isolatedDefaults.tearDown()
      MockURLProtocol.reset()
      TileProxyURLProtocol.resetForTesting()
    }

    func readyContainer() throws -> AppEnvironment.AppContainer {
      guard case .ready(let container) = environment.state else {
        Issue.record("Expected AppEnvironment to reach .ready")
        throw CancellationError()
      }
      return container
    }
  }

  private static func makeFix(at coordinate: CLLocationCoordinate2D, timestamp: Date = Date()) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: 4, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  // MARK: - Cold-Launch Notification Silence

  @Test("Cold-launch notification silence awaits bootstrap, avoids phantom alarm, and syncs Live Activity before returning")
  func coldLaunchNotificationSilenceAwaitsBootstrapAndSyncsLiveActivity() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 48, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: "cold-notif-silence-activity",
      activeSystemAlarmIDs: [UUID()]
    )
    defer { harness.tearDown() }

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    let container = try harness.readyContainer()
    #expect(harness.mockAudio.startSirenCallCount == 0)
    #expect(harness.mockSystemAlarmClient.scheduledRequests.isEmpty)
    #expect(harness.mockSystemAlarmClient.stopOrCancelAllCount >= 1)
    #expect(harness.mockSystemAlarmClient.activeAlarmIDs.isEmpty)
    #expect(harness.mockAudio.stopSirenCallCount == 1)
    #expect(!harness.mockAudio.isPlaying)
    #expect(container.anchorService.isMuted)
    #expect(container.anchorService.status.isAlarm)
    #expect(container.appViewModel.pendingNotificationIntent == nil)

    let publishedBeforeReturn = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(publishedBeforeReturn.id == "cold-notif-silence-activity")
    #expect(publishedBeforeReturn.contentState.isMuted)
    #expect(!publishedBeforeReturn.contentState.canSilenceAlarm)
    #expect(publishedBeforeReturn.contentState.watchStatus.isAlarm)

    let updateCountAtReturn = harness.mockLiveActivityClient.updates.count
    for _ in 0..<20 { await Task.yield() }
    #expect(harness.mockLiveActivityClient.updates.count == updateCountAtReturn)
    #expect(harness.mockLiveActivityClient.updates.last?.contentState.isMuted == true)
  }

  @Test("Cold-launch notification silence still consumes pending silence when caller task is cancelled before ready")
  func coldLaunchNotificationSilenceWhenCancelledStillConsumesPendingSilence() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: nil
    )
    defer { harness.tearDown() }

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }
    responseTask.cancel()
    await responseTask.value

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()

    let container = try harness.readyContainer()
    #expect(harness.mockAudio.startSirenCallCount == 0)
    #expect(harness.mockAudio.stopSirenCallCount == 1)
    #expect(container.anchorService.isMuted)
    #expect(container.anchorService.status.isAlarm)
  }

  @Test("Cold-launch notification silence while armed does not pre-mute and syncs Live Activity")
  func coldLaunchNotificationSilenceWhenArmedDoesNotPreMute() async throws {
    let harness = try SilenceHarness(status: .armed, activityID: "cold-armed-notif-activity")
    defer { harness.tearDown() }

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    let container = try harness.readyContainer()
    #expect(harness.mockAudio.startSirenCallCount == 0)
    #expect(harness.mockAudio.stopSirenCallCount == 1)
    #expect(container.anchorService.status == .armed)
    #expect(!container.anchorService.isMuted)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.contentState.watchStatus == .armed)
    #expect(!latestUpdate.contentState.isMuted)
    #expect(!latestUpdate.contentState.canSilenceAlarm)
  }

  // MARK: - Warm-Launch Notification Silence

  @Test("Warm-launch notification silence silences active alarm and syncs Live Activity before returning")
  func warmLaunchNotificationSilenceSilencesAndSyncsLiveActivity() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: "warm-notif-silence-activity"
    )
    defer { harness.tearDown() }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    let container = try harness.readyContainer()
    #expect(harness.mockAudio.startSirenCallCount == 1)
    #expect(!container.anchorService.isMuted)

    await harness.delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
    )

    #expect(harness.mockAudio.stopSirenCallCount == 1)
    #expect(!harness.mockAudio.isPlaying)
    #expect(container.anchorService.isMuted)
    #expect(container.anchorService.status.isAlarm)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.id == "warm-notif-silence-activity")
    #expect(latestUpdate.contentState.isMuted)
    #expect(!latestUpdate.contentState.canSilenceAlarm)
  }

  @Test("Warm-launch notification silence after auto-resolve clears stale Live Activity alarm button without pre-muting")
  func warmLaunchNotificationSilenceAfterAutoResolveClearsStaleLiveActivityWithoutPreMute() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: "warm-autoresolve-activity"
    )
    defer { harness.tearDown() }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    let container = try harness.readyContainer()
    // Ensure the Live Activity initially reflects the active alarm with Silence enabled.
    await container.anchorLiveActivityController.synchronizeCurrentState()
    let beforeResolve = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(beforeResolve.contentState.watchStatus.isAlarm)
    #expect(beforeResolve.contentState.canSilenceAlarm)

    // Auto-resolve back to `.armed` with sustained accurate fixes inside the guard circle.
    let baseTime = Date()
    for step in 0..<AnchorService.fixesInsideCircleToResolve {
      harness.mockGPS.yieldLocation(
        .active(Self.makeFix(at: Self.anchorCoordinate, timestamp: baseTime.addingTimeInterval(Double(step))))
      )
    }
    try await waitFor { container.anchorService.status == .armed }
    let stopCountBeforeTap = harness.mockAudio.stopSirenCallCount

    await harness.delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
    )

    #expect(container.anchorService.status == .armed)
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.stopSirenCallCount == stopCountBeforeTap + 1)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.contentState.watchStatus == .armed)
    #expect(!latestUpdate.contentState.isMuted)
    #expect(!latestUpdate.contentState.canSilenceAlarm)
  }

  @Test("Warm-launch notification silence on already-muted alarm still defensively stops residual alerts")
  func warmLaunchNotificationSilenceWhenAlreadyMutedStopsResidualAlerts() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: "warm-muted-activity"
    )
    defer { harness.tearDown() }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    let container = try harness.readyContainer()
    container.anchorService.silenceAlarm()
    let stopCountAfterFirstSilence = harness.mockAudio.stopSirenCallCount

    await harness.delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
    )

    #expect(container.anchorService.isMuted)
    #expect(harness.mockAudio.stopSirenCallCount == stopCountAfterFirstSilence + 1)
  }

  // MARK: - Safety Race Regressions (Post-.ready & Mid-Bootstrap)

  @Test("Post-.ready race: fresh drag alarm firing before waitUntilReady() resumes is never muted by stale cold-launch silence")
  func postReadyFreshDragAlarmFromArmedIsNotMutedBeforeWaitUntilReadyResumes() async throws {
    let harness = try SilenceHarness(status: .armed, activityID: "post-ready-armed-race")
    defer { harness.tearDown() }

    var silenceFinished = false
    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
      silenceFinished = true
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    // Bootstrap reaches `.ready`, consumes the stale pending silence (without pre-muting),
    // and schedules `responseTask`'s resumption on `@MainActor`.
    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    let container = try harness.readyContainer()
    #expect(!silenceFinished, "Test requires responseTask to remain suspended until after fresh drag fires")
    #expect(container.anchorService.status == .armed)
    #expect(!container.anchorService.isMuted)

    // Before `responseTask` resumes, a real drag alarm fires on `@MainActor`.
    container.anchorService.simulateDebugDragging()
    #expect(container.anchorService.status.isAlarm)
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)

    // Now let `responseTask` resume: because `markedPending == true`, it must NEVER re-silence.
    await responseTask.value
    #expect(silenceFinished)

    #expect(container.anchorService.status.isAlarm)
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.contentState.watchStatus.isAlarm)
    #expect(!latestUpdate.contentState.isMuted)
    #expect(latestUpdate.contentState.canSilenceAlarm)
  }

  @Test("Post-.ready race: real drag escalation from muted GPS-loss before waitUntilReady() resumes is never re-muted")
  func postReadyDragEscalationFromGpsLossIsNotReMutedBeforeWaitUntilReadyResumes() async throws {
    let harness = try SilenceHarness(
      status: .alarm(reason: .gpsSignalLost),
      activityID: "post-ready-escalation-race"
    )
    defer { harness.tearDown() }

    var silenceFinished = false
    let intentTask = Task {
      _ = try await SilenceAnchorAlarmIntent().perform()
      silenceFinished = true
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    // `.ready` consumes the pending silence for `.gpsSignalLost` (`isMuted = true`).
    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    let container = try harness.readyContainer()
    #expect(!silenceFinished, "Test requires intentTask to remain suspended until after drag escalation fires")
    #expect(container.anchorService.status == .alarm(reason: .gpsSignalLost))
    #expect(container.anchorService.isMuted)

    // Before `intentTask` resumes, GPS recovers outside the circle and escalates to a real drag.
    container.anchorService.simulateDebugDragging()
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)

    try await intentTask.value
    #expect(silenceFinished)

    // Real dragging must override the prior muted GPS alarm and stay unmuted.
    #expect(container.anchorService.status.isAlarm)
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(!latestUpdate.contentState.isMuted)
    #expect(latestUpdate.contentState.canSilenceAlarm)
  }

  @Test("Mid-bootstrap race: real drag escalation during bootstrap awaits is never muted when consuming cold-launch silence")
  func midBootstrapDragEscalationFromGpsLossIsNotMutedAtReady() async throws {
    let harness = try SilenceHarness(
      status: .alarm(reason: .gpsSignalLost),
      activityID: "mid-bootstrap-escalation-race"
    )
    defer { harness.tearDown() }

    // Buffer an accurate outside-circle fix so `AnchorService.locationUpdateTask` processes it
    // during `AppEnvironment.bootstrap()`'s post-`makeAnchorService` `await`s.
    harness.mockGPS.yieldLocation(.active(Self.makeFix(at: Self.outsideCoordinate)))

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    let container = try harness.readyContainer()
    if case .alarm(reason: .distanceExceeded) = container.anchorService.status {
      // Expected live escalation during bootstrap.
    } else {
      Issue.record("Expected live escalation to .alarm(.distanceExceeded), got \(container.anchorService.status)")
    }
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.contentState.watchStatus == .alarm(reason: .distanceExceeded))
    #expect(!latestUpdate.contentState.isMuted)
    #expect(latestUpdate.contentState.canSilenceAlarm)
  }

  @Test("Mid-bootstrap race: fresh drag from armed during bootstrap awaits is never muted by stale cold-launch silence")
  func midBootstrapFreshDragFromArmedIsNotMutedAtReady() async throws {
    let harness = try SilenceHarness(status: .armed, activityID: "mid-bootstrap-armed-race")
    defer { harness.tearDown() }

    harness.mockGPS.yieldLocation(.active(Self.makeFix(at: Self.outsideCoordinate)))

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    let container = try harness.readyContainer()
    if case .alarm(reason: .distanceExceeded) = container.anchorService.status {
      // Expected live drag alarm during bootstrap.
    } else {
      Issue.record("Expected live .alarm(.distanceExceeded), got \(container.anchorService.status)")
    }
    #expect(!container.anchorService.isMuted)
    #expect(harness.mockAudio.isPlaying)
  }

  @Test("Mid-bootstrap symmetric check: persisted drag receiving outside fix during bootstrap awaits is still silenced at ready")
  func midBootstrapPersistedDistanceExceededWithOutsideFixIsStillSilencedAtReady() async throws {
    let harness = try SilenceHarness(
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 48, unit: .meters),
          radius: Self.watchRadius
        )
      ),
      activityID: "mid-bootstrap-persisted-drag"
    )
    defer { harness.tearDown() }

    // Outside fix arrives mid-bootstrap while already in `.alarm(.distanceExceeded)`:
    // evaluator returns `.maintainState`, preserving `hasPendingDeferredAlarmAlert == true`.
    harness.mockGPS.yieldLocation(.active(Self.makeFix(at: Self.outsideCoordinate)))

    let responseTask = Task {
      await harness.delegate.handleNotificationResponse(
        identifier: NotificationIntent.anchorDragging.rawValue,
        actionIdentifier: NotificationIntent.anchorActionSilence.rawValue
      )
    }
    try await waitFor { harness.environment.readyWaiterCount == 1 }

    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()
    await responseTask.value

    let container = try harness.readyContainer()
    #expect(container.anchorService.status.isAlarm)
    #expect(container.anchorService.isMuted)
    #expect(harness.mockAudio.startSirenCallCount == 0)
    #expect(harness.mockAudio.stopSirenCallCount == 1)
    #expect(!harness.mockAudio.isPlaying)
    let latestUpdate = try #require(harness.mockLiveActivityClient.updates.last)
    #expect(latestUpdate.contentState.isMuted)
    #expect(!latestUpdate.contentState.canSilenceAlarm)
  }

  // MARK: - Notification Dismiss Handling

  @Test("Swiping away a notification (UNNotificationDismissActionIdentifier) is ignored before and after ready")
  func dismissActionIdentifierIsIgnoredBeforeAndAfterReady() async throws {
    let harness = try SilenceHarness(status: .armed, activityID: nil)
    defer { harness.tearDown() }

    // Cold launch dismiss must not buffer `pendingNotificationID`.
    await harness.delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: UNNotificationDismissActionIdentifier
    )
    await harness.delegate.bootstrapEnvironmentAndDrainNotifications()

    let container = try harness.readyContainer()
    container.appViewModel.isReady = true
    container.appViewModel.processDeferredIntent()
    #expect(container.appViewModel.pendingNotificationIntent == nil)
    #expect(!container.anchorService.isMuted)

    // Warm launch dismiss must also be ignored.
    await harness.delegate.handleNotificationResponse(
      identifier: NotificationIntent.anchorDragging.rawValue,
      actionIdentifier: UNNotificationDismissActionIdentifier
    )
    #expect(container.appViewModel.pendingNotificationIntent == nil)
    #expect(!container.anchorService.isMuted)
  }
}

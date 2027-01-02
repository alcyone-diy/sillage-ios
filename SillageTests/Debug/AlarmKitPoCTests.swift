//
//  AlarmKitPoCTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import ActivityKit
import Clocks
import CoreLocation
import Foundation
import SillageLiveActivityShared
import Synchronization
import Testing
@testable import Sillage

@Suite("AlarmKit PoC Tests", .serialized)
@MainActor
struct AlarmKitPoCTests {

  // MARK: - Test Doubles

  private final class RecordingCommandHandler: AnchorLiveActivityCommandHandling {
    private let counter = Counter()

    private actor Counter {
      var silenceCount = 0
      func increment() { silenceCount += 1 }
    }

    func silenceAnchorAlarm() async {
      await counter.increment()
    }

    func silenceCallCount() async -> Int {
      await counter.silenceCount
    }
  }

  private final class StubLocationUpdateToken: LocationUpdateToken {
    var invalidateCallCount = 0
    func invalidate() { invalidateCallCount += 1 }
  }

  private final class StubBackgroundLocationToken: BackgroundLocationToken {
    var invalidateCallCount = 0
    func invalidate() { invalidateCallCount += 1 }
  }

  @MainActor
  private final class StubPositioningService: PositioningService {
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .authorizedAlways
    let authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus>
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 10, unit: .meters))
    var lastKnownLocation: NavigationFix?

    private var locationContinuations: [UUID: AsyncStream<PositioningState>.Continuation] = [:]
    var activeLocationSubscriberCount: Int { locationContinuations.count }
    var terminatedLocationSubscriberCount = 0

    var requestedFilters: [String: PositioningDistanceFilter] = [:]
    var lastBackgroundToken: StubBackgroundLocationToken?
    var lastUpdateToken: StubLocationUpdateToken?
    var backgroundTokens: [StubBackgroundLocationToken] = []
    var updateTokens: [StubLocationUpdateToken] = []

    init() {
      let (authStream, _) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
      self.authorizationStatusStream = authStream
    }

    var locationUpdates: AsyncStream<PositioningState> {
      let (stream, continuation) = AsyncStream.makeStream(of: PositioningState.self)
      let id = UUID()
      locationContinuations[id] = continuation
      continuation.onTermination = { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if self.locationContinuations.removeValue(forKey: id) != nil {
            self.terminatedLocationSubscriberCount += 1
          }
        }
      }
      return stream
    }

    func yieldLocation(_ state: PositioningState) {
      for continuation in locationContinuations.values {
        continuation.yield(state)
      }
    }

    func finishLocationStream() {
      let count = locationContinuations.count
      for continuation in locationContinuations.values {
        continuation.finish()
      }
      locationContinuations.removeAll()
      terminatedLocationSubscriberCount += count
    }

    func requestAuthorization() {}

    func requestBackgroundLocation() -> any BackgroundLocationToken {
      let token = StubBackgroundLocationToken()
      lastBackgroundToken = token
      backgroundTokens.append(token)
      return token
    }

    func requestLocationUpdates() -> any LocationUpdateToken {
      let token = StubLocationUpdateToken()
      lastUpdateToken = token
      updateTokens.append(token)
      return token
    }

    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {
      requestedFilters[identifier] = filter
    }

    func removeDistanceFilter(for identifier: String) {
      requestedFilters.removeValue(forKey: identifier)
    }
  }

  private enum StubAlarmError: Error, LocalizedError {
    case scheduleRejected

    var errorDescription: String? {
      switch self {
      case .scheduleRejected:
        return "Simulated AlarmKit schedule failure."
      }
    }
  }

  @MainActor
  private final class StubAlarmClient: AlarmKitPoCAlarmClientProtocol {
    var isAvailable: Bool = true
    var currentAuthorizationStateLabel: String = "authorized"
    var alarms: [AlarmKitPoCActiveAlarmSummary] = []
    var scheduledRequests: [AlarmKitPoCScheduleRequest] = []
    var stoppedOrCancelledCalls: [(id: UUID, isAlerting: Bool)] = []
    var nextScheduleState: AlarmKitPoCAlarmState = .scheduled
    var scheduleError: (any Error)?
    var stopOrCancelError: (any Error)?
    var scheduleHandler: (@MainActor (AlarmKitPoCScheduleRequest) async throws -> AlarmKitPoCScheduleResult)?

    private let authStream: AsyncStream<String>
    private let authContinuation: AsyncStream<String>.Continuation
    private let updatesStream: AsyncStream<[AlarmKitPoCActiveAlarmSummary]>
    private let updatesContinuation: AsyncStream<[AlarmKitPoCActiveAlarmSummary]>.Continuation

    init() {
      let (authStream, authContinuation) = AsyncStream.makeStream(of: String.self)
      self.authStream = authStream
      self.authContinuation = authContinuation
      let (updatesStream, updatesContinuation) = AsyncStream.makeStream(of: [AlarmKitPoCActiveAlarmSummary].self)
      self.updatesStream = updatesStream
      self.updatesContinuation = updatesContinuation
    }

    func yieldAlarms(_ snapshot: [AlarmKitPoCActiveAlarmSummary]) {
      alarms = snapshot
      updatesContinuation.yield(snapshot)
    }

    func requestAuthorization() async throws -> String {
      currentAuthorizationStateLabel
    }

    func authorizationUpdates() -> AsyncStream<String> {
      authStream
    }

    func currentAlarms() throws -> [AlarmKitPoCActiveAlarmSummary] {
      alarms
    }

    func alarmUpdates() -> AsyncStream<[AlarmKitPoCActiveAlarmSummary]> {
      updatesStream
    }

    func schedule(_ request: AlarmKitPoCScheduleRequest) async throws -> AlarmKitPoCScheduleResult {
      scheduledRequests.append(request)
      if let scheduleHandler {
        return try await scheduleHandler(request)
      }
      if let scheduleError {
        throw scheduleError
      }
      let summary = AlarmKitPoCActiveAlarmSummary(
        id: request.alarmID,
        state: nextScheduleState,
        scheduleLabel: request.strategy.rawValue
      )
      alarms.append(summary)
      return AlarmKitPoCScheduleResult(
        alarmID: request.alarmID,
        state: nextScheduleState,
        elapsedMs: 12
      )
    }

    func stopOrCancel(id: UUID, isAlerting: Bool) throws {
      stoppedOrCancelledCalls.append((id: id, isAlerting: isAlerting))
      if let stopOrCancelError {
        throw stopOrCancelError
      }
      alarms.removeAll { $0.id == id }
    }
  }

  private struct StubSoundAuditor: AlarmKitPoCSoundAuditing {
    var entries: [AlarmKitPoCSoundAuditEntry] = []

    func audit() async -> [AlarmKitPoCSoundAuditEntry] {
      entries
    }

    func copyEscalationWavToLibrarySounds() async throws -> AlarmKitPoCSoundCopyResult {
      AlarmKitPoCSoundCopyResult(fileName: "AnchorAlarm_CleanEscalation_27s.wav", entries: entries)
    }

    func removeEscalationWavFromLibrarySounds() async throws -> AlarmKitPoCSoundRemoveResult {
      AlarmKitPoCSoundRemoveResult(removedFileName: "AnchorAlarm_CleanEscalation_27s.wav", entries: entries)
    }
  }

  private struct StubAudioSessionMonitor: AlarmKitPoCAudioSessionMonitoring {
    func diagnosticEvents() -> AsyncStream<String> {
      AsyncStream { $0.finish() }
    }
  }

  private final class AtomicDate: Sendable {
    private let storage: Mutex<Date>

    init(_ initial: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
      self.storage = Mutex(initial)
    }

    var current: Date {
      storage.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
      storage.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
  }

  private func makeFix(timestamp: Date, accuracyMeters: Double = 5.0) -> NavigationFix {
    NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  private func makeAnchorService(positioning: PositioningService) -> AnchorService {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    return AnchorService(
      positioningService: positioning,
      preferencesService: prefs,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      stateStore: MockAnchorStateStore()
    )
  }

  // MARK: - Stop Bridge & Intents

  @Test("AlarmKitPoCStopBridge buffers events when unobserved and delivers immediately when observed")
  func stopBridgeBufferingAndDelivery() async throws {
    AlarmKitPoCStopBridge.reset()
    defer { AlarmKitPoCStopBridge.reset() }

    let bufferedEvent = AlarmKitPoCStopIntentEvent(alarmID: "alarm-1", applicationState: "background")
    await AlarmKitPoCStopBridge.notifyStopIntentInvoked(bufferedEvent)

    let drained = AlarmKitPoCStopBridge.drainBufferedEvents()
    #expect(drained == [bufferedEvent])
    #expect(AlarmKitPoCStopBridge.drainBufferedEvents().isEmpty)

    var receivedEvents: [AlarmKitPoCStopIntentEvent] = []
    AlarmKitPoCStopBridge.setObserver { event in
      receivedEvents.append(event)
    }

    let liveEvent = AlarmKitPoCStopIntentEvent(alarmID: "alarm-2", applicationState: "active")
    await AlarmKitPoCStopBridge.notifyStopIntentInvoked(liveEvent)

    #expect(receivedEvents == [liveEvent])
    #expect(AlarmKitPoCStopBridge.drainBufferedEvents().isEmpty)
  }

  @Test("StopAnchorAlarmPoCIntent records event and forwards silence command without mutating global bridge")
  func stopIntentForwardsToInjectedHandler() async {
    AlarmKitPoCStopBridge.reset()
    defer { AlarmKitPoCStopBridge.reset() }

    let handler = RecordingCommandHandler()
    let intent = StopAnchorAlarmPoCIntent(alarmID: "test-alarm-uuid")
    await intent.perform(handlerProvider: { handler })

    let events = AlarmKitPoCStopBridge.drainBufferedEvents()
    #expect(events.count == 1)
    #expect(events.first?.alarmID == "test-alarm-uuid")
    #expect(await handler.silenceCallCount() == 1)
  }

  // MARK: - Configuration & Models

  @Test("Switching launchContext to delayedBackgroundTask clamps delaySeconds to 20 s")
  func launchContextClampsDelaySeconds() {
    let viewModel = AlarmKitPoCViewModel()
    viewModel.launchContext = .nextBackgroundGPSFix
    viewModel.delaySeconds = 45
    #expect(viewModel.delaySeconds == 45)
    #expect(viewModel.maxDelaySeconds == 60)

    viewModel.launchContext = .delayedBackgroundTask
    #expect(viewModel.maxDelaySeconds == 20)
    #expect(viewModel.delaySeconds == 20)
  }

  @Test("ScheduleStrategy computes expected fire dates for immediate vs +1 s strategies")
  func scheduleStrategyExpectedFireDates() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(AlarmKitPoCScheduleStrategy.fixedNow.expectedFireDate(from: base) == base)
    #expect(AlarmKitPoCScheduleStrategy.unscheduledNil.expectedFireDate(from: base) == base)
    #expect(AlarmKitPoCScheduleStrategy.fixedPlusOneSecond.expectedFireDate(from: base) == base.addingTimeInterval(1.0))
    #expect(AlarmKitPoCScheduleStrategy.shortTimerOneSecond.expectedFireDate(from: base) == base.addingTimeInterval(1.0))
  }

  @Test("SoundOption maps to expected ActivityKit AlertSound values")
  func soundOptionMapping() {
    #expect(AlarmKitPoCSoundOption.systemDefault.alertSound == .default)
    #expect(AlarmKitPoCSoundOption.escalationWav.alertSound == .named("AnchorAlarm_CleanEscalation_27s.wav"))
    #expect(AlarmKitPoCSoundOption.escalationNoExt.alertSound == .named("AnchorAlarm_CleanEscalation_27s"))
    #expect(AlarmKitPoCSoundOption.sirenWav.alertSound == .named("SirenAlarm.wav"))
    #expect(AlarmKitPoCSoundOption.escalationSubdir.alertSound == .named("Sounds/AnchorAlarm_CleanEscalation_27s.wav"))
  }

  // MARK: - Sound Auditor Actor (Section 2.1 Item 4)

  @Test("Sound bundle audit locates app escalation WAV and detects Library/Sounds files")
  func soundBundleAudit() throws {
    let tempLibrarySounds = FileManager.default.temporaryDirectory
      .appendingPathComponent("AlarmKitPoCTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempLibrarySounds, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempLibrarySounds) }

    let beforeCopy = AlarmKitPoCSoundAuditor.auditSoundFiles(
      bundle: .main,
      librarySoundsDirectory: tempLibrarySounds
    )
    let appBundleHasEscalation = beforeCopy.contains { entry in
      (entry.id == "bundle_root_escalation" || entry.id == "bundle_sounds_escalation") && entry.exists
    }
    let libraryEntryBefore = try #require(beforeCopy.first { $0.id == "library_sounds_escalation" })
    #expect(appBundleHasEscalation)
    #expect(!libraryEntryBefore.exists)

    let dummyWav = tempLibrarySounds.appendingPathComponent("AnchorAlarm_CleanEscalation_27s.wav")
    try Data("RIFF".utf8).write(to: dummyWav)

    let afterCopy = AlarmKitPoCSoundAuditor.auditSoundFiles(
      bundle: .main,
      librarySoundsDirectory: tempLibrarySounds
    )
    let libraryEntryAfter = try #require(afterCopy.first { $0.id == "library_sounds_escalation" })
    #expect(libraryEntryAfter.exists)
    #expect(libraryEntryAfter.fileSizeBytes == 4)
  }

  @Test("SoundAuditor copies and removes escalation WAV cleanly in target directory")
  func soundAuditorCopyAndRemoveLifecycle() async throws {
    let tempLibrarySounds = FileManager.default.temporaryDirectory
      .appendingPathComponent("AlarmKitPoCSoundAuditor-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempLibrarySounds) }

    let auditor = AlarmKitPoCSoundAuditor(
      bundle: .main,
      librarySoundsDirectoryProvider: { tempLibrarySounds }
    )

    let copyResult = try await auditor.copyEscalationWavToLibrarySounds()
    #expect(copyResult.fileName == "AnchorAlarm_CleanEscalation_27s.wav")
    let copiedEntry = try #require(copyResult.entries.first { $0.id == "library_sounds_escalation" })
    #expect(copiedEntry.exists)
    #expect((copiedEntry.fileSizeBytes ?? 0) > 0)

    let firstRemove = try await auditor.removeEscalationWavFromLibrarySounds()
    #expect(firstRemove.removedFileName == "AnchorAlarm_CleanEscalation_27s.wav")
    let removedEntry = try #require(firstRemove.entries.first { $0.id == "library_sounds_escalation" })
    #expect(!removedEntry.exists)

    let secondRemove = try await auditor.removeEscalationWavFromLibrarySounds()
    #expect(secondRemove.removedFileName == nil)
  }

  @Test("SoundAuditor throws typed error when Library/Sounds directory is unavailable")
  func soundAuditorThrowsWhenDirectoryUnavailable() async {
    let auditor = AlarmKitPoCSoundAuditor(
      bundle: .main,
      librarySoundsDirectoryProvider: { nil }
    )

    await #expect(throws: AlarmKitPoCSoundAuditError.librarySoundsDirectoryUnavailable) {
      _ = try await auditor.copyEscalationWavToLibrarySounds()
    }
    await #expect(throws: AlarmKitPoCSoundAuditError.librarySoundsDirectoryUnavailable) {
      _ = try await auditor.removeEscalationWavFromLibrarySounds()
    }
  }

  @Test("SoundAuditor respects task cancellation before touching the filesystem")
  func soundAuditorHonorsTaskCancellation() async {
    let tempLibrarySounds = FileManager.default.temporaryDirectory
      .appendingPathComponent("AlarmKitPoCCancelled-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempLibrarySounds) }

    let auditor = AlarmKitPoCSoundAuditor(
      bundle: .main,
      librarySoundsDirectoryProvider: { tempLibrarySounds }
    )

    let cancelledAuditTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await auditor.audit()
    }
    #expect(await cancelledAuditTask.value.isEmpty)

    let cancelledCopyTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try await auditor.copyEscalationWavToLibrarySounds()
    }
    await #expect(throws: CancellationError.self) {
      try await cancelledCopyTask.value
    }
    #expect(!FileManager.default.fileExists(atPath: tempLibrarySounds.path))
  }

  // MARK: - Alarm Lifecycle & Removal Tracker

  @Test("AlarmTracker syncs silence on alerting removal and suspended post-fire removal, but ignores pre-alert drops")
  func alarmTrackerRemovalClassification() {
    var tracker = AlarmKitPoCAlarmTracker(suspendedStopMinimumPostFireInterval: 1.5)
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    // 1. Alerting alarm removed -> probable user Stop -> shouldSyncSilence = true.
    let alertingID = UUID()
    tracker.recordScheduled(id: alertingID, scheduledAt: base, expectedFireDate: base.addingTimeInterval(1.0))
    let firstUpdate = tracker.processUpdate(
      [AlarmKitPoCActiveAlarmSummary(id: alertingID, state: .alerting, scheduleLabel: "fixed")],
      now: base.addingTimeInterval(1.2)
    )
    #expect(!firstUpdate.shouldSyncSilence)
    #expect(firstUpdate.logMessages.first?.contains("new -> alerting (+1200 ms since schedule)") == true)

    let alertingRemoved = tracker.processUpdate([], now: base.addingTimeInterval(3.0))
    #expect(alertingRemoved.shouldSyncSilence)
    #expect(alertingRemoved.logMessages.first?.contains("was alerting") == true)

    // 2. Scheduled alarm dropped 1.4 s after expectedFireDate (< 1.5 s) -> pre-alert drop -> shouldSyncSilence = false.
    let droppedID = UUID()
    let dropFireDate = base.addingTimeInterval(10.0)
    tracker.recordScheduled(id: droppedID, scheduledAt: base.addingTimeInterval(9.0), expectedFireDate: dropFireDate)
    _ = tracker.processUpdate(
      [AlarmKitPoCActiveAlarmSummary(id: droppedID, state: .scheduled, scheduleLabel: "fixed")],
      now: base.addingTimeInterval(9.1)
    )
    let droppedOutcome = tracker.processUpdate([], now: dropFireDate.addingTimeInterval(1.4))
    #expect(!droppedOutcome.shouldSyncSilence)
    #expect(droppedOutcome.logMessages.first?.contains("dropped before alerting") == true)

    // 3. Countdown alarm removed at exactly 1.5 s after expectedFireDate -> probable Stop while suspended.
    let suspendedID = UUID()
    let suspendedFireDate = base.addingTimeInterval(20.0)
    tracker.recordScheduled(id: suspendedID, scheduledAt: base.addingTimeInterval(19.0), expectedFireDate: suspendedFireDate)
    _ = tracker.processUpdate(
      [AlarmKitPoCActiveAlarmSummary(id: suspendedID, state: .countdown, scheduleLabel: "timer")],
      now: base.addingTimeInterval(19.1)
    )
    let suspendedOutcome = tracker.processUpdate([], now: suspendedFireDate.addingTimeInterval(1.5))
    #expect(suspendedOutcome.shouldSyncSilence)
    #expect(suspendedOutcome.logMessages.first?.contains("probable stop while suspended") == true)
  }

  @Test("AlarmTracker ignores manually cancelled alarms and purges stale IDs once all alarms clear")
  func alarmTrackerManualCancellationAndPurge() {
    var tracker = AlarmKitPoCAlarmTracker()
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let alarmID = UUID()

    tracker.recordScheduled(id: alarmID, scheduledAt: base, expectedFireDate: base)
    _ = tracker.processUpdate(
      [AlarmKitPoCActiveAlarmSummary(id: alarmID, state: .alerting, scheduleLabel: "fixed")],
      now: base.addingTimeInterval(0.5)
    )

    tracker.markManuallyCancelled(id: alarmID)
    tracker.clearScheduledTimestampsAfterManualCancel(id: alarmID)

    let outcome = tracker.processUpdate([], now: base.addingTimeInterval(1.0))
    #expect(!outcome.shouldSyncSilence)
    #expect(outcome.logMessages.first?.contains("manually cancelled") == true)

    // Mark an ID cancelled before it ever entered `previousAlarmStates`, then clear with empty snapshot;
    // the purge ensures a hypothetical later re-appearance of that ID is treated normally, not as pre-cancelled.
    let earlyID = UUID()
    tracker.markManuallyCancelled(id: earlyID)
    _ = tracker.processUpdate([], now: base.addingTimeInterval(2.0))
    _ = tracker.processUpdate(
      [AlarmKitPoCActiveAlarmSummary(id: earlyID, state: .alerting, scheduleLabel: "fixed")],
      now: base.addingTimeInterval(3.0)
    )
    let laterRemoval = tracker.processUpdate([], now: base.addingTimeInterval(4.0))
    #expect(laterRemoval.shouldSyncSilence)
  }

  // MARK: - Trigger Runner & Background GPS Lifecycle

  @Test("TriggerRunner delayedBackgroundTask waits on clock and fires once")
  func triggerRunnerDelayedBackgroundTaskFiresAfterDelay() async throws {
    let clock = TestClock<Duration>()
    let positioning = StubPositioningService()
    let runner = AlarmKitPoCTriggerRunner(
      clock: clock,
      applicationStateLabel: { "background" },
      acquireBackgroundTask: { _ in nil }
    )

    var preparedCount = 0
    var statusHistory: [String?] = []
    var firedOrigins: [String] = []

    runner.arm(
      context: .delayedBackgroundTask,
      delaySeconds: 5,
      positioningService: positioning,
      prepareAudioSession: { preparedCount += 1 },
      onStatusChange: { statusHistory.append($0) },
      onLog: { _, _ in },
      onFire: { firedOrigins.append($0) }
    )

    #expect(preparedCount == 1)
    #expect(runner.hasPendingWork)
    try await clock.waitForSuspension()

    await clock.advance(by: .seconds(4))
    #expect(firedOrigins.isEmpty)

    await clock.advance(by: .seconds(1))
    try await waitUntil { !runner.hasPendingWork }
    #expect(firedOrigins == ["delayedBGTask(background)"])
    #expect(statusHistory.last == Optional<String>.none)
  }

  @Test("TriggerRunner nextBackgroundGPSFix fires on first fix past target delay and releases BG monitoring")
  func triggerRunnerBackgroundGPSFixLifecycle() async throws {
    let positioning = StubPositioningService()
    let clockDate = AtomicDate()
    let runner = AlarmKitPoCTriggerRunner(
      now: { clockDate.current },
      applicationStateLabel: { "background" },
      acquireBackgroundTask: { _ in nil }
    )

    var firedOrigins: [String] = []
    var loggedMessages: [String] = []

    runner.arm(
      context: .nextBackgroundGPSFix,
      delaySeconds: 10,
      positioningService: positioning,
      prepareAudioSession: {},
      onStatusChange: { _ in },
      onLog: { _, message in loggedMessages.append(message) },
      onFire: { firedOrigins.append($0) }
    )

    let bgToken = try #require(positioning.lastBackgroundToken)
    let updateToken = try #require(positioning.lastUpdateToken)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)
    try await waitUntil { positioning.activeLocationSubscriberCount == 1 }

    // Early fix before delay expires is logged and skipped.
    clockDate.advance(by: 4)
    positioning.yieldLocation(.active(makeFix(timestamp: clockDate.current)))
    try await waitUntil { loggedMessages.contains { $0.contains("Fix #1 received") } }
    #expect(firedOrigins.isEmpty)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)

    // Fix once delay has elapsed triggers fire and releases background tokens immediately.
    clockDate.advance(by: 6)
    positioning.yieldLocation(.active(makeFix(timestamp: clockDate.current)))
    try await waitUntil { !runner.hasPendingWork }

    #expect(firedOrigins == ["bgGPS(background)"])
    #expect(bgToken.invalidateCallCount == 1)
    #expect(updateToken.invalidateCallCount == 1)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
    #expect(loggedMessages.contains { $0.contains("BG GPS wake-up fix matched") })
  }

  @Test("Re-arming TriggerRunner in nextBackgroundGPSFix mode never lets cancelled task revoke the new BG lease")
  func triggerRunnerRearmingPreservesNewMonitoringLease() async throws {
    let positioning = StubPositioningService()
    let clockDate = AtomicDate()
    let runner = AlarmKitPoCTriggerRunner(
      now: { clockDate.current },
      applicationStateLabel: { "background" },
      acquireBackgroundTask: { _ in nil }
    )

    runner.arm(
      context: .nextBackgroundGPSFix,
      delaySeconds: 10,
      positioningService: positioning,
      prepareAudioSession: {},
      onStatusChange: { _ in },
      onLog: { _, _ in },
      onFire: { _ in }
    )
    let firstBGToken = try #require(positioning.lastBackgroundToken)
    try await waitUntil { positioning.activeLocationSubscriberCount == 1 }

    var secondFired = false
    // Re-arm immediately before the first task finishes cancelling.
    runner.arm(
      context: .nextBackgroundGPSFix,
      delaySeconds: 10,
      positioningService: positioning,
      prepareAudioSession: {},
      onStatusChange: { _ in },
      onLog: { _, _ in },
      onFire: { _ in secondFired = true }
    )
    let secondBGToken = try #require(positioning.lastBackgroundToken)

    // Wait for the positive observable signal that the cancelled first task terminated its stream
    // and the second task is actively subscribed before asserting the new lease stayed intact.
    try await waitUntil {
      positioning.terminatedLocationSubscriberCount == 1
        && positioning.activeLocationSubscriberCount == 1
    }

    #expect(firstBGToken.invalidateCallCount == 1)
    #expect(secondBGToken.invalidateCallCount == 0)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)

    // Confirm the second armed trigger still fires and cleanly releases its lease on completion.
    clockDate.advance(by: 10)
    positioning.yieldLocation(.active(makeFix(timestamp: clockDate.current)))
    try await waitUntil { !runner.hasPendingWork }

    #expect(secondFired)
    #expect(secondBGToken.invalidateCallCount == 1)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
  }

  @Test("Deallocating TriggerRunner without cancel releases .unfiltered GPS filter via isolated deinit")
  func triggerRunnerDeinitReleasesBackgroundMonitoring() throws {
    let positioning = StubPositioningService()
    var runner: AlarmKitPoCTriggerRunner? = AlarmKitPoCTriggerRunner()

    runner?.acquireBackgroundMonitoring(using: positioning)
    let bgToken = try #require(positioning.lastBackgroundToken)
    let updateToken = try #require(positioning.lastUpdateToken)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)

    runner = nil

    #expect(bgToken.invalidateCallCount == 1)
    #expect(updateToken.invalidateCallCount == 1)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
  }

  // MARK: - ViewModel End-to-End Orchestration

  @Test("ViewModel runSelectedScenario in nextBackgroundGPSFix mode acquires and releases .unfiltered filter cleanly")
  func viewModelBackgroundGPSMonitoringLifecycle() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()
    let clockDate = AtomicDate()
    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(),
      audioSessionMonitor: StubAudioSessionMonitor(),
      now: { clockDate.current },
      applicationStateLabel: { "background" }
    )
    viewModel.launchContext = .nextBackgroundGPSFix
    viewModel.delaySeconds = 15

    viewModel.runSelectedScenario(positioningService: positioning, anchorService: anchorService)

    let bgToken = try #require(positioning.lastBackgroundToken)
    let updateToken = try #require(positioning.lastUpdateToken)
    #expect(bgToken.invalidateCallCount == 0)
    #expect(updateToken.invalidateCallCount == 0)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)
    #expect(viewModel.pendingTriggerDescription != nil)

    viewModel.cancelPendingTrigger(logCancellation: false)

    #expect(bgToken.invalidateCallCount == 1)
    #expect(updateToken.invalidateCallCount == 1)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
    #expect(viewModel.pendingTriggerDescription == nil)

    // Re-arm and confirm the default `triggerRunner` received ViewModel's injected `now` & `applicationStateLabel`.
    viewModel.runSelectedScenario(positioningService: positioning, anchorService: anchorService)
    try await waitUntil { positioning.activeLocationSubscriberCount == 1 }

    clockDate.advance(by: 15)
    positioning.yieldLocation(.active(makeFix(timestamp: clockDate.current)))
    try await waitUntil { viewModel.pendingTriggerDescription == nil && alarmClient.scheduledRequests.count == 1 }

    let request = try #require(alarmClient.scheduledRequests.first)
    #expect(request.triggerOrigin == "bgGPS(background)")
    #expect(request.scheduledAt == clockDate.current)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
  }

  @Test("ViewModel runSelectedScenario stages audio on injected clock and forwards scenario configuration")
  func viewModelRunSelectedScenarioStagesAudioAndForwardsConfiguration() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()
    let clock = TestClock<Duration>()
    let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(),
      audioSessionMonitor: StubAudioSessionMonitor(),
      clock: clock,
      now: { fixedDate },
      applicationStateLabel: { "active" }
    )
    viewModel.launchContext = .immediateForeground
    viewModel.scheduleStrategy = .fixedPlusOneSecond
    viewModel.audioCoExecutionMode = .sirenThenAlarmKitAfter3s
    viewModel.stopSyncMode = .productionSilenceIntent
    viewModel.soundOption = .escalationWav

    viewModel.runSelectedScenario(positioningService: positioning, anchorService: anchorService)

    // Siren triggers immediately, then scenario waits 3 s on the injected TestClock before scheduling AlarmKit.
    try await clock.waitForSuspension()
    #expect(anchorService.status.isAlarm)
    #expect(alarmClient.scheduledRequests.isEmpty)

    await clock.advance(by: .seconds(3))
    try await waitUntil { viewModel.pendingTriggerDescription == nil && alarmClient.scheduledRequests.count == 1 }

    let request = try #require(alarmClient.scheduledRequests.first)
    #expect(request.scheduledAt == fixedDate)
    #expect(request.strategy == .fixedPlusOneSecond)
    #expect(request.stopMode == .productionSilenceIntent)
    #expect(request.sound == .escalationWav)
    #expect(request.triggerOrigin == "foreground")
    #expect(viewModel.activeAlarms.count == 1)
    #expect(viewModel.lastErrorMessage == nil)
  }

  @Test("ViewModel runSelectedScenario clears tracker state and records error when schedule throws")
  func viewModelRunSelectedScenarioHandlesScheduleFailure() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()
    alarmClient.scheduleError = StubAlarmError.scheduleRejected
    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(),
      audioSessionMonitor: StubAudioSessionMonitor(),
      applicationStateLabel: { "active" }
    )
    viewModel.launchContext = .immediateForeground

    viewModel.runSelectedScenario(positioningService: positioning, anchorService: anchorService)

    try await waitUntil { viewModel.pendingTriggerDescription == nil && viewModel.lastErrorMessage != nil }

    #expect(viewModel.lastErrorMessage == StubAlarmError.scheduleRejected.localizedDescription)
    #expect(viewModel.logs.contains { $0.category == "ERROR" && $0.message.contains("schedule() threw") })
    #expect(viewModel.activeAlarms.isEmpty)
  }

  @Test("Cancelling pending trigger while schedule() is in flight revokes the alarm without logging an error")
  func viewModelCancelsInFlightScheduleCleanly() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()

    var resumeSchedule: CheckedContinuation<Void, Never>?
    var scheduleEntered = false
    alarmClient.scheduleHandler = { request in
      scheduleEntered = true
      await withCheckedContinuation { continuation in
        resumeSchedule = continuation
      }
      return AlarmKitPoCScheduleResult(
        alarmID: request.alarmID,
        state: .scheduled,
        elapsedMs: 15
      )
    }

    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(),
      audioSessionMonitor: StubAudioSessionMonitor(),
      applicationStateLabel: { "active" }
    )
    viewModel.launchContext = .immediateForeground

    viewModel.runSelectedScenario(positioningService: positioning, anchorService: anchorService)
    try await waitUntil { scheduleEntered }

    // Cancel trigger while `schedule()` is suspended in flight, then let `schedule()` return.
    viewModel.cancelPendingTrigger(logCancellation: false)
    resumeSchedule?.resume()

    try await waitUntil { alarmClient.stoppedOrCancelledCalls.count == 1 }
    let scheduledID = try #require(alarmClient.scheduledRequests.first?.alarmID)
    #expect(alarmClient.stoppedOrCancelledCalls.first?.id == scheduledID)
    #expect(alarmClient.stoppedOrCancelledCalls.first?.isAlerting == false)
    #expect(viewModel.lastErrorMessage == nil)
    #expect(!viewModel.logs.contains { $0.category == "ERROR" })
  }

  @Test("ViewModel syncs alerting alarmUpdates removal only when enabled, active, and not manually cancelled")
  func viewModelSyncsExternalAlarmRemovalOnly() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()
    let clockDate = AtomicDate()
    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(),
      audioSessionMonitor: StubAudioSessionMonitor(),
      now: { clockDate.current },
      applicationStateLabel: { "active" }
    )

    viewModel.startObserving(anchorService: anchorService)
    defer { viewModel.stopObserving() }
    try await waitUntil { viewModel.logs.contains { $0.category == "SYS" && $0.message.contains("PoC attached") } }

    // Case 1: External Stop (alerting alarm removed) silences active anchor alarm.
    anchorService.simulateDebugDragging()
    #expect(anchorService.status.isAlarm)
    #expect(!anchorService.isMuted)

    let externalID = UUID()
    alarmClient.yieldAlarms([AlarmKitPoCActiveAlarmSummary(id: externalID, state: .alerting, scheduleLabel: "fixed")])
    try await waitUntil { viewModel.activeAlarms.map(\.id) == [externalID] }
    alarmClient.yieldAlarms([])
    try await waitUntil { anchorService.isMuted }
    #expect(anchorService.isMuted)

    // Case 2: Manual cancelAllAlarms() must NOT silence an unmuted anchor alarm.
    anchorService.disarm()
    anchorService.simulateDebugDragging()
    #expect(anchorService.status.isAlarm)
    #expect(!anchorService.isMuted)

    let manualID = UUID()
    alarmClient.yieldAlarms([AlarmKitPoCActiveAlarmSummary(id: manualID, state: .alerting, scheduleLabel: "fixed")])
    try await waitUntil { viewModel.activeAlarms.map(\.id) == [manualID] }

    viewModel.cancelAllAlarms()
    #expect(alarmClient.stoppedOrCancelledCalls.count == 1)
    #expect(alarmClient.stoppedOrCancelledCalls.first?.id == manualID)
    #expect(alarmClient.stoppedOrCancelledCalls.first?.isAlerting == true)

    alarmClient.yieldAlarms([])
    try await waitUntil {
      viewModel.activeAlarms.isEmpty
        && viewModel.logs.contains { $0.category == "UPDATES" && $0.message.contains("manually cancelled") }
    }
    #expect(!anchorService.isMuted)

    // Case 3: syncAlarmUpdatesToSilence == false must NOT silence an active anchor alarm.
    viewModel.syncAlarmUpdatesToSilence = false
    let unsyncedID = UUID()
    let unsyncedShortID = AlarmKitPoCDiagnosticReportFormatter.shortID(unsyncedID)
    alarmClient.yieldAlarms([AlarmKitPoCActiveAlarmSummary(id: unsyncedID, state: .alerting, scheduleLabel: "fixed")])
    try await waitUntil { viewModel.activeAlarms.map(\.id) == [unsyncedID] }

    alarmClient.yieldAlarms([])
    try await waitUntil {
      viewModel.activeAlarms.isEmpty
        && viewModel.logs.contains { $0.category == "UPDATES" && $0.message.contains("Alarm \(unsyncedShortID) removed (was alerting)") }
    }
    #expect(!anchorService.isMuted)

    // Case 4: SAFETY_INVARIANTS.md §1 ("No hidden pre-mute") — removal while disarmed must never arm a hidden mute.
    viewModel.syncAlarmUpdatesToSilence = true
    anchorService.disarm()
    let disarmedID = UUID()
    let disarmedShortID = AlarmKitPoCDiagnosticReportFormatter.shortID(disarmedID)
    alarmClient.yieldAlarms([AlarmKitPoCActiveAlarmSummary(id: disarmedID, state: .alerting, scheduleLabel: "fixed")])
    try await waitUntil { viewModel.activeAlarms.map(\.id) == [disarmedID] }

    alarmClient.yieldAlarms([])
    try await waitUntil {
      viewModel.activeAlarms.isEmpty
        && viewModel.logs.contains { $0.category == "UPDATES" && $0.message.contains("Alarm \(disarmedShortID) removed (was alerting)") }
    }
    anchorService.simulateDebugDragging()
    #expect(anchorService.status.isAlarm)
    #expect(!anchorService.isMuted)
  }

  @Test("ViewModel formattedDiagnosticReport includes authorization, sound audit entries, and event timeline")
  func viewModelFormatsDiagnosticReport() async throws {
    let positioning = StubPositioningService()
    let anchorService = makeAnchorService(positioning: positioning)
    let alarmClient = StubAlarmClient()
    let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
    let auditEntry = AlarmKitPoCSoundAuditEntry(
      id: "bundle_root_escalation",
      label: "Bundle root (Escalation 27s)",
      exists: true,
      resolvedPath: "AnchorAlarm_CleanEscalation_27s.wav",
      fileSizeBytes: 1234
    )
    let viewModel = AlarmKitPoCViewModel(
      alarmClient: alarmClient,
      soundAuditor: StubSoundAuditor(entries: [auditEntry]),
      audioSessionMonitor: StubAudioSessionMonitor(),
      now: { fixedDate },
      applicationStateLabel: { "active" }
    )

    viewModel.startObserving(anchorService: anchorService)
    defer { viewModel.stopObserving() }
    try await waitUntil { !viewModel.soundAuditEntries.isEmpty }

    let report = viewModel.formattedDiagnosticReport()
    #expect(report.contains("=== Sillage AlarmKit PoC Report (Section 2.1) ==="))
    #expect(report.contains("Authorization: authorized"))
    #expect(report.contains("Bundle root (Escalation 27s): FOUND -> AnchorAlarm_CleanEscalation_27s.wav (1234 bytes)"))
    #expect(report.contains("[SYS] PoC attached"))
  }
}
#endif

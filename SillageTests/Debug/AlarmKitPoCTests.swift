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
import Foundation
import SillageLiveActivityShared
import Testing
@testable import Sillage

@Suite("AlarmKit PoC Tests", .serialized)
@MainActor
struct AlarmKitPoCTests {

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

  private final class StubPositioningService: PositioningService {
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .authorizedAlways
    let locationUpdates: AsyncStream<PositioningState>
    let authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus>
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 10, unit: .meters))
    var lastKnownLocation: NavigationFix?

    var requestedFilters: [String: PositioningDistanceFilter] = [:]
    var lastBackgroundToken: StubBackgroundLocationToken?
    var lastUpdateToken: StubLocationUpdateToken?

    init() {
      let (locStream, _) = AsyncStream.makeStream(of: PositioningState.self)
      self.locationUpdates = locStream
      let (authStream, _) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
      self.authorizationStatusStream = authStream
    }

    func requestAuthorization() {}

    func requestBackgroundLocation() -> any BackgroundLocationToken {
      let token = StubBackgroundLocationToken()
      lastBackgroundToken = token
      return token
    }

    func requestLocationUpdates() -> any LocationUpdateToken {
      let token = StubLocationUpdateToken()
      lastUpdateToken = token
      return token
    }

    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {
      requestedFilters[identifier] = filter
    }

    func removeDistanceFilter(for identifier: String) {
      requestedFilters.removeValue(forKey: identifier)
    }
  }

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

  @Test("Background GPS monitoring retains service while armed and removes .unfiltered filter on release")
  func backgroundMonitoringLifecycleDoesNotLeakFilter() throws {
    let positioning = StubPositioningService()
    let viewModel = AlarmKitPoCViewModel()

    viewModel.acquireBackgroundMonitoring(using: positioning)

    let bgToken = try #require(positioning.lastBackgroundToken)
    let updateToken = try #require(positioning.lastUpdateToken)
    #expect(bgToken.invalidateCallCount == 0)
    #expect(updateToken.invalidateCallCount == 0)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == .unfiltered)

    viewModel.cancelPendingTrigger(logCancellation: false)

    #expect(bgToken.invalidateCallCount == 1)
    #expect(updateToken.invalidateCallCount == 1)
    #expect(positioning.requestedFilters["AlarmKitPoC"] == nil)
  }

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

  @Test("Sound bundle audit locates app escalation WAV and detects Library/Sounds files")
  func soundBundleAudit() throws {
    let tempLibrarySounds = FileManager.default.temporaryDirectory
      .appendingPathComponent("AlarmKitPoCTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempLibrarySounds, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempLibrarySounds) }

    let beforeCopy = AlarmKitPoCViewModel.auditSoundFiles(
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

    let afterCopy = AlarmKitPoCViewModel.auditSoundFiles(
      bundle: .main,
      librarySoundsDirectory: tempLibrarySounds
    )
    let libraryEntryAfter = try #require(afterCopy.first { $0.id == "library_sounds_escalation" })
    #expect(libraryEntryAfter.exists)
    #expect(libraryEntryAfter.fileSizeBytes == 4)
  }

  @Test("SoundOption maps to expected ActivityKit AlertSound values")
  func soundOptionMapping() {
    #expect(AlarmKitPoCViewModel.SoundOption.systemDefault.alertSound == .default)
    #expect(AlarmKitPoCViewModel.SoundOption.escalationWav.alertSound == .named("AnchorAlarm_CleanEscalation_27s.wav"))
    #expect(AlarmKitPoCViewModel.SoundOption.escalationNoExt.alertSound == .named("AnchorAlarm_CleanEscalation_27s"))
    #expect(AlarmKitPoCViewModel.SoundOption.sirenWav.alertSound == .named("SirenAlarm.wav"))
    #expect(AlarmKitPoCViewModel.SoundOption.escalationSubdir.alertSound == .named("Sounds/AnchorAlarm_CleanEscalation_27s.wav"))
  }
}
#endif

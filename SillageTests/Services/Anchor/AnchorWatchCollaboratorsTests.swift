//
//  AnchorWatchCollaboratorsTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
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
@Suite("Anchor Watch Timer Scheduler & Persistence Coordinator")
struct AnchorWatchCollaboratorsTests {

  private final class RecordingAnchorStateStore: AnchorStateStoreProtocol {
    private struct Storage: Sendable {
      var savedSessions: [AnchorSessionData] = []
      var flushCount: Int = 0
      var initialSession: AnchorSessionData = AnchorSessionData()
    }

    private let storage = Mutex(Storage())

    init(initialSession: AnchorSessionData = AnchorSessionData()) {
      storage.withLock { $0.initialSession = initialSession }
    }

    var savedSessions: [AnchorSessionData] {
      storage.withLock { $0.savedSessions }
    }

    var flushCount: Int {
      storage.withLock { $0.flushCount }
    }

    func loadSession() -> AnchorSessionData {
      storage.withLock { $0.initialSession }
    }

    func saveSession(_ session: AnchorSessionData) {
      storage.withLock { $0.savedSessions.append(session) }
    }

    func flush() async {
      storage.withLock { $0.flushCount += 1 }
    }
  }

  private func settle() async {
    for _ in 0..<4 { await Task.yield() }
  }

  // MARK: - AnchorWatchTimerScheduler

  @Test("Signal watchdog fires uncertain at 10 s and expired at 60 s in .monitoring mode, then clears task handle")
  func signalWatchdogMonitoringStages() async {
    let clock = TestClock<Duration>()
    let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
    var events: [AnchorWatchTimerScheduler.Event] = []
    scheduler.setEventHandler { events.append($0) }

    scheduler.restartSignalWatchdog(mode: .monitoring)
    #expect(scheduler.isSignalWatchdogRunning)
    await settle()

    await clock.advance(by: .seconds(9))
    await settle()
    #expect(events.isEmpty)

    await clock.advance(by: .seconds(1))
    await settle()
    #expect(events == [.signalWatchdogUncertain])
    #expect(scheduler.isSignalWatchdogRunning)

    await clock.advance(by: .seconds(49))
    await settle()
    #expect(events == [.signalWatchdogUncertain])

    await clock.advance(by: .seconds(1))
    await settle()
    #expect(events == [.signalWatchdogUncertain, .signalWatchdogExpired])
    #expect(!scheduler.isSignalWatchdogRunning)
  }

  @Test("Signal watchdog in .gpsLostRecovery mode aborts at 10 s without waiting for 60 s expiry")
  func signalWatchdogGpsLostRecoveryMode() async {
    let clock = TestClock<Duration>()
    let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
    var events: [AnchorWatchTimerScheduler.Event] = []
    scheduler.setEventHandler { events.append($0) }

    scheduler.restartSignalWatchdog(mode: .gpsLostRecovery)
    await settle()

    await clock.advance(by: .seconds(10))
    await settle()
    #expect(events == [.signalWatchdogRecoveryInterrupted])
    #expect(!scheduler.isSignalWatchdogRunning)

    await clock.advance(by: .seconds(60))
    await settle()
    #expect(events == [.signalWatchdogRecoveryInterrupted])
  }

  @Test("Rapid signal watchdog restarts invalidate prior generations and stop inside callback prevents expiry")
  func signalWatchdogGenerationInvalidation() async {
    let clock = TestClock<Duration>()
    let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
    var events: [AnchorWatchTimerScheduler.Event] = []
    scheduler.setEventHandler { event in
      events.append(event)
      if event == .signalWatchdogUncertain {
        scheduler.stopSignalWatchdog()
      }
    }

    scheduler.restartSignalWatchdog(mode: .monitoring)
    await settle()

    await clock.advance(by: .seconds(9))
    await settle()
    scheduler.restartSignalWatchdog(mode: .monitoring)
    await settle()

    // Prior generation would have fired at +1 s (10 s total); it must be ignored.
    await clock.advance(by: .seconds(5))
    await settle()
    #expect(events.isEmpty)

    // New generation fires uncertain at +5 s more (10 s since restart), callback stops watchdog.
    await clock.advance(by: .seconds(5))
    await settle()
    #expect(events == [.signalWatchdogUncertain])
    #expect(!scheduler.isSignalWatchdogRunning)

    // Advancing past 60 s must not emit `.signalWatchdogExpired`.
    await clock.advance(by: .seconds(60))
    await settle()
    #expect(events == [.signalWatchdogUncertain])
  }

  @Test("Degraded debounce fires at degradedAlertDelay and respects cancellation")
  func degradedDebounceTimer() async {
    let clock = TestClock<Duration>()
    let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
    var events: [AnchorWatchTimerScheduler.Event] = []
    scheduler.setEventHandler { events.append($0) }

    scheduler.startDegradedDebounce()
    await settle()
    await clock.advance(by: .seconds(1))
    await settle()
    scheduler.cancelDegradedDebounce()

    await clock.advance(by: .seconds(5))
    await settle()
    #expect(events.isEmpty)

    scheduler.startDegradedDebounce()
    await settle()
    await clock.advance(by: .seconds(2))
    await settle()
    #expect(events == [.degradedDebounceExpired])
  }

  @Test("GPS-lost recovery window emits ready then expired and clears task handle even when expirationWindow <= 0")
  func gpsLostRecoveryWindowAndZeroExpiration() async {
    let clock = TestClock<Duration>()
    let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
    var events: [AnchorWatchTimerScheduler.Event] = []
    scheduler.setEventHandler { events.append($0) }

    scheduler.startGpsLostRecoveryWindowIfNeeded()
    #expect(scheduler.isGpsLostRecoveryRunning)
    await settle()

    await clock.advance(by: .seconds(2))
    await settle()
    #expect(events == [.gpsLostRecoveryWindowReady])
    #expect(scheduler.isGpsLostRecoveryRunning)

    await clock.advance(by: .seconds(13))
    await settle()
    #expect(events == [.gpsLostRecoveryWindowReady, .gpsLostRecoveryWindowExpired])
    #expect(!scheduler.isGpsLostRecoveryRunning)

    // Edge case: degradedAlertDelay >= recoveryExpirationCeiling (expirationWindow <= 0) must still clear handle.
    let edgeTiming = AnchorWatchTimingConfig(
      degradedAlertDelay: .seconds(20),
      gpsLostRecoveryExpirationCeiling: .seconds(15)
    )
    let edgeScheduler = AnchorWatchTimerScheduler(clock: clock, timing: edgeTiming)
    var edgeEvents: [AnchorWatchTimerScheduler.Event] = []
    var wasRunningInsideReadyCallback: Bool?
    edgeScheduler.setEventHandler { event in
      edgeEvents.append(event)
      if event == .gpsLostRecoveryWindowReady {
        wasRunningInsideReadyCallback = edgeScheduler.isGpsLostRecoveryRunning
      }
    }

    edgeScheduler.startGpsLostRecoveryWindowIfNeeded()
    #expect(edgeScheduler.isGpsLostRecoveryRunning)
    await settle()

    await clock.advance(by: .seconds(20))
    await settle()
    #expect(edgeEvents == [.gpsLostRecoveryWindowReady])
    #expect(wasRunningInsideReadyCallback == false)
    #expect(!edgeScheduler.isGpsLostRecoveryRunning)
  }

  @Test("Scheduler deallocation cancels running tasks without retaining self")
  func schedulerDeinitCancelsTasks() async {
    let clock = TestClock<Duration>()
    var events: [AnchorWatchTimerScheduler.Event] = []
    weak var weakScheduler: AnchorWatchTimerScheduler?

    do {
      let scheduler = AnchorWatchTimerScheduler(clock: clock, timing: .default)
      weakScheduler = scheduler
      scheduler.setEventHandler { events.append($0) }
      scheduler.restartSignalWatchdog(mode: .monitoring)
      scheduler.startDegradedDebounce()
      scheduler.startGpsLostRecoveryWindowIfNeeded()
      await settle()
    }

    #expect(weakScheduler == nil)
    await clock.advance(by: .seconds(120))
    await settle()
    #expect(events.isEmpty)
  }

  // MARK: - AnchorSessionPersistenceCoordinator

  @Test("Debounced persistence coalesces writes and skips saving when sessionProvider returns nil")
  func persistenceDebounceAndNilProviderSafety() async {
    let clock = TestClock<Duration>()
    let store = RecordingAnchorStateStore()
    let coordinator = AnchorSessionPersistenceCoordinator(
      stateStore: store,
      clock: clock,
      debounceInterval: .seconds(300)
    )
    let armedSession = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -1.5),
        radius: Measurement(value: 40, unit: .meters)
      ),
      status: .armed
    )

    // Coalesce multiple debounced requests into a single disk save.
    coordinator.scheduleDebouncedPersist { armedSession }
    coordinator.scheduleDebouncedPersist { armedSession }
    await settle()

    await clock.advance(by: .seconds(299))
    await settle()
    #expect(store.savedSessions.isEmpty)

    await clock.advance(by: .seconds(1))
    await settle()
    #expect(store.savedSessions == [armedSession])

    // Nil provider (e.g. deallocated owner) must skip writing rather than overwriting disk with `.inactive`.
    coordinator.scheduleDebouncedPersist { nil }
    await settle()
    await clock.advance(by: .seconds(300))
    await settle()
    #expect(store.savedSessions.count == 1)
  }

  @Test("persistImmediately, flushIfNeeded, and emergencyFlushAsync maintain exact durability and flush semantics")
  func persistenceFlushAndEmergencySemantics() async {
    let clock = TestClock<Duration>()
    let store = RecordingAnchorStateStore()
    let coordinator = AnchorSessionPersistenceCoordinator(
      stateStore: store,
      clock: clock,
      debounceInterval: .seconds(300)
    )
    let sessionA = AnchorSessionData(status: .dropped)
    let sessionB = AnchorSessionData(status: .armed)

    // flushIfNeeded is a no-op when no debounced write is pending.
    coordinator.flushIfNeeded { sessionA }
    #expect(store.savedSessions.isEmpty)

    // Debounced write followed by flushIfNeeded persists immediately and cancels timer.
    coordinator.scheduleDebouncedPersist { sessionA }
    await settle()
    coordinator.flushIfNeeded { sessionB }
    #expect(store.savedSessions == [sessionB])

    await clock.advance(by: .seconds(300))
    await settle()
    #expect(store.savedSessions.count == 1)

    // emergencyFlushAsync flushes pending debounced snapshot AND awaits `stateStore.flush()`.
    coordinator.scheduleDebouncedPersist { sessionA }
    await settle()
    await coordinator.emergencyFlushAsync { sessionB }
    #expect(store.savedSessions == [sessionB, sessionB])
    #expect(store.flushCount == 1)

    // persistImmediately cancels pending debounce so it does not double-save later.
    coordinator.scheduleDebouncedPersist { sessionA }
    await settle()
    coordinator.persistImmediately(sessionA)
    #expect(store.savedSessions.count == 3)

    await clock.advance(by: .seconds(300))
    await settle()
    #expect(store.savedSessions.count == 3)
  }
}

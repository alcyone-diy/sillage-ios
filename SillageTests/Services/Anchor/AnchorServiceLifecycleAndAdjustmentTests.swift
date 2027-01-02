//
//  AnchorServiceLifecycleAndAdjustmentTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("AnchorService Lifecycle, Adjustment & Setup Subscription Tests")
struct AnchorServiceLifecycleAndAdjustmentTests {

  // MARK: - Watch Lifecycle & Persistence

  @Test("disarm() reverts to .dropped preserving watch; clear() reverts to .inactive removing watch")
  func disarmRevertsToDropped_clearRevertsToInactive() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)

    // 1. Drop anchor
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch != nil)

    // 2. Arm alarm
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .armed)
    #expect(fixture.service.activeWatch != nil)

    // 3. Disarm alarm
    fixture.service.disarm()
    #expect(fixture.service.status == .dropped, "Disarming should revert status to .dropped")
    #expect(fixture.service.activeWatch != nil, "Disarming should keep the active watch (coordinate and radius)")
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 45.0)

    // 4. Clear anchor drop
    fixture.service.clear()
    #expect(fixture.service.status == .inactive, "Clearing should revert status to .inactive")
    #expect(fixture.service.activeWatch == nil, "Clearing should remove the active watch")
  }

  @Test("update(radius:) modifies activeWatch radius without altering status or coordinate")
  func updateRadius_modifiesActiveWatchWithoutChangingStatus() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .dropped)

    let newRadius = Measurement(value: 100, unit: UnitLength.meters)
    fixture.service.update(radius: newRadius)

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.radius.value == 100)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 45.0)
  }

  @Test("Dropped state tracks live distance outside radius but never triggers an alarm")
  func droppedState_updatesDistanceButNeverTriggersAlarm() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    let fix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0),
      horizontalAccuracyMeters: 10.0
    )
    fixture.gps.locationContinuation?.yield(.active(fix))
    try await waitUntil { fixture.service.currentDistance != nil }

    let distance = try #require(fixture.service.currentDistance)
    #expect(distance.value > 50.0)
    #expect(fixture.service.status == .dropped)
    #expect(fixture.notifications.sentNotifications.isEmpty)
  }

  @Test("Initialization resumes a persisted .dropped watch and requests background monitoring")
  func initialization_resumesDroppedStateCorrectly() async throws {
    let savedCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    let stateStore = MockAnchorStateStore()
    stateStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: savedCoord, radius: Measurement(value: 60, unit: .meters)),
      status: .dropped
    )

    let fixture = AnchorServiceTestSupport.makeFixture(stateStore: stateStore)
    defer { fixture.cleanup() }

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch != nil)
    #expect(fixture.service.activeWatch?.radius.value == 60)
    #expect(fixture.monitoring.requestedToken != nil)
  }

  @Test("Arming clears initialAccuracy and disarming does not resurface the pre-arm warning")
  func armingClearsInitialAccuracy_andDoesNotRestoreOnDisarm() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let degradedFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracyMeters: 25.0
    )

    // 1. Drop with degraded accuracy -> initialAccuracy is preserved before arming.
    fixture.service.drop(
      coordinate: degradedFix.coordinate,
      radius: Measurement(value: 100, unit: .meters),
      initialAccuracy: degradedFix.horizontalAccuracy
    )
    fixture.gps.simulateFix(degradedFix)
    try await waitUntil { fixture.service.gpsAccuracy == degradedFix.horizontalAccuracy }
    #expect(fixture.service.activeWatch?.initialAccuracy == degradedFix.horizontalAccuracy)

    // 2. Arming validates the anchor point and clears initialAccuracy even while live GPS is degraded.
    fixture.service.arm(coordinate: degradedFix.coordinate, radius: Measurement(value: 100, unit: .meters))
    #expect(fixture.service.status == .armed)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.stateStore.loadSession().activeWatch?.initialAccuracy == nil)

    // 3. Disarming back to .dropped must not resurface the pre-arm degraded-drop warning.
    fixture.service.disarm()
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.stateStore.loadSession().activeWatch?.initialAccuracy == nil)
  }

  @Test("Disarming clears legacy persisted initialAccuracy while preserving createdAt and swingHistory")
  func disarmClearsLegacyPersistedInitialAccuracy_preservingCreatedAtAndSwingHistory() async throws {
    let originalCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let swingPoint = AnchorSwingPoint(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0001),
      timestamp: originalCreatedAt.addingTimeInterval(60)
    )
    let legacyWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      radius: Measurement(value: 80, unit: .meters),
      initialAccuracy: Measurement(value: 25, unit: .meters),
      createdAt: originalCreatedAt,
      swingHistory: [swingPoint]
    )
    let legacyStore = MockAnchorStateStore()
    legacyStore.saveSession(AnchorSessionData(activeWatch: legacyWatch, status: .armed))

    let fixture = AnchorServiceTestSupport.makeFixture(stateStore: legacyStore)
    defer { fixture.cleanup() }

    #expect(fixture.service.status == .armed)
    #expect(fixture.service.activeWatch?.initialAccuracy == Measurement(value: 25, unit: .meters))

    fixture.service.disarm()
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.service.activeWatch?.createdAt == originalCreatedAt)
    #expect(fixture.service.activeWatch?.swingHistory == [swingPoint])

    let persistedWatch = legacyStore.loadSession().activeWatch
    #expect(persistedWatch?.initialAccuracy == nil)
    #expect(persistedWatch?.createdAt == originalCreatedAt)
    #expect(persistedWatch?.swingHistory == [swingPoint])
  }

  // MARK: - Manual Anchor Position Adjustment

  @Test("adjustAnchorPosition updates coordinate, clears initialAccuracy, and recalculates distance")
  func adjustAnchorPosition_updatesCoordinate_clearsInitialAccuracy_andRecalculatesDistance() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let initialFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracyMeters: 30.0
    )

    fixture.service.drop(
      coordinate: initialFix.coordinate,
      radius: Measurement(value: 50, unit: .meters),
      initialAccuracy: initialFix.horizontalAccuracy
    )
    fixture.gps.simulateFix(initialFix)
    try await waitUntil { fixture.service.status == .dropped && fixture.service.currentDistance != nil }
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.initialAccuracy == initialFix.horizontalAccuracy)

    let newCoord = CLLocationCoordinate2D(latitude: 45.0005, longitude: -1.0)
    fixture.service.adjustAnchorPosition(to: newCoord)

    #expect(fixture.service.activeWatch?.coordinate?.latitude == 45.0005)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.currentDistance != nil)
  }

  @Test("adjustAnchorPosition while armed maintains armed status and recalculates distance")
  func adjustAnchorPosition_whenArmed_maintainsArmedStatus_andRecalculatesDistance() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    let fix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0),
      horizontalAccuracyMeters: 5.0
    )
    fixture.gps.simulateFix(fix)
    try await waitUntil { fixture.service.status == .armed && fixture.service.currentDistance != nil }
    #expect(fixture.service.status == .armed)

    let adjustedCoord = CLLocationCoordinate2D(latitude: 45.0002, longitude: -1.0)
    fixture.service.adjustAnchorPosition(to: adjustedCoord)

    #expect(fixture.service.status == .armed, "Status must remain .armed after manual adjustment")
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 45.0002)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.service.currentDistance != nil)
  }

  @Test("adjustAnchorPosition without a GPS fix updates coordinate and leaves distance nil")
  func adjustAnchorPosition_whenNoGPSFix_updatesCoordinate_andLeavesDistanceNil() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .dropped)

    let adjustedCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0)
    fixture.service.adjustAnchorPosition(to: adjustedCoord)

    #expect(fixture.service.activeWatch?.coordinate?.latitude == 45.001)
    #expect(fixture.service.activeWatch?.initialAccuracy == nil)
    #expect(fixture.service.currentDistance == nil)
  }

  // MARK: - GPS Subscription, Setup Updates & State Broadcasts

  @Test("Stopping setup location updates while inactive invalidates the token and stays inactive")
  func cancelsLocationTask_whenSetupStopsAndInactive() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    fixture.service.startSetupLocationUpdates()
    #expect(fixture.gps.requestLocationUpdatesCallCount == 1)

    fixture.service.stopSetupLocationUpdates()
    #expect(fixture.gps.lastUpdateToken?.invalidateCallCount == 1)
    #expect(fixture.service.status == .inactive)
  }

  @Test("drop() and arm() both restart GPS listening after clear()")
  func dropAndArmRestartGPSListening_afterClear() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.clear()
    try await waitUntil { !fixture.gps.isSubscribed }

    // 1. drop() must restart GPS listening after clear()
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    try await waitUntil { fixture.gps.isSubscribed }

    let droppedFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0),
      horizontalAccuracyMeters: 5.0
    )
    fixture.gps.simulateFix(droppedFix)
    try await waitUntil { fixture.service.currentDistance != nil }

    // 2. arm() must also restart GPS listening after clear()
    fixture.service.clear()
    try await waitUntil { !fixture.gps.isSubscribed }

    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    try await waitUntil { fixture.gps.isSubscribed }

    let draggingFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0),
      horizontalAccuracyMeters: 5.0
    )
    fixture.gps.simulateFix(draggingFix)
    try await waitUntil { fixture.service.status.isAlarm }
    #expect(fixture.service.status.isAlarm)
  }

  @Test("clear() while setup updates are active keeps the setup token and GPS listening alive")
  func clearPreservingSetupUpdates_keepsTokenAndGPSListeningActive() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.startSetupLocationUpdates()
    let setupToken = fixture.gps.lastUpdateToken
    #expect(fixture.gps.requestLocationUpdatesCallCount == 1)
    #expect(setupToken != nil)

    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    fixture.service.clear()

    #expect(fixture.service.status == .inactive)
    #expect(fixture.service.activeWatch == nil)
    #expect(setupToken?.invalidateCallCount == 0)
    #expect(fixture.gps.isSubscribed)

    let updatedFix = AnchorServiceTestSupport.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 4.0)
    fixture.gps.simulateFix(updatedFix)
    try await waitUntil { fixture.service.gpsAccuracy == Measurement(value: 4.0, unit: .meters) }

    fixture.service.stopSetupLocationUpdates()
    try await waitUntil { !fixture.gps.isSubscribed }
    #expect(setupToken?.invalidateCallCount == 1)
  }

  @Test("Processing a location fix emits a single coalesced state update per fix across modes")
  func processLocationFix_emitsSingleStateUpdatePerFix() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    var emittedStates: [AnchorState] = []

    let observationTask = Task { @MainActor in
      for await state in fixture.service.stateUpdates {
        emittedStates.append(state)
      }
    }
    defer { observationTask.cancel() }

    try await waitUntil { emittedStates.count == 1 }
    emittedStates.removeAll()

    // 1. Setup (.inactive) fix emits exactly once
    fixture.service.startSetupLocationUpdates()
    fixture.gps.simulateFix(AnchorServiceTestSupport.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 6.0))
    try await waitUntil { !emittedStates.isEmpty }
    try await Task.sleep(for: .milliseconds(30))
    #expect(emittedStates.count == 1)
    #expect(emittedStates.first?.gpsAccuracy == Measurement(value: 6.0, unit: .meters))
    emittedStates.removeAll()

    // 2. .droppedPendingPosition -> .dropped fulfillment emits exactly once with coordinate + distance populated
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 50.0, unit: .meters))
    try await waitUntil { emittedStates.count == 1 }
    emittedStates.removeAll()

    fixture.gps.simulateFix(AnchorServiceTestSupport.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0))
    try await waitUntil { !emittedStates.isEmpty }
    try await Task.sleep(for: .milliseconds(30))
    #expect(emittedStates.count == 1)
    #expect(emittedStates.first?.status == .dropped)
    #expect(emittedStates.first?.activeWatch?.coordinate != nil)
    #expect(emittedStates.first?.currentDistance != nil)
    emittedStates.removeAll()

    // 3. .degraded fix in .armed emits exactly once (including updated isSensorDegraded flag)
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 150.0, unit: .meters))
    try await waitUntil { emittedStates.count == 1 }
    emittedStates.removeAll()

    fixture.gps.locationContinuation?.yield(
      .degraded(AnchorServiceTestSupport.makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0))
    )
    try await waitUntil { !emittedStates.isEmpty }
    try await Task.sleep(for: .milliseconds(30))
    #expect(emittedStates.count == 1)
    #expect(emittedStates.first?.isSensorDegraded == true)
    emittedStates.removeAll()

    // 4. .active fix triggering .alarm in .armed emits exactly once
    fixture.service.arm(coordinate: anchorCoord, radius: Measurement(value: 50.0, unit: .meters))
    try await waitUntil { emittedStates.count == 1 }
    emittedStates.removeAll()

    let outsideCoord = CLLocationCoordinate2D(latitude: 45.002, longitude: -1.0)
    fixture.gps.simulateFix(AnchorServiceTestSupport.makeFix(coordinate: outsideCoord, horizontalAccuracyMeters: 5.0))
    try await waitUntil { !emittedStates.isEmpty }
    try await Task.sleep(for: .milliseconds(30))
    #expect(emittedStates.count == 1)
    #expect(emittedStates.first?.status.isAlarm == true)
  }

  @Test("setSetupPreview broadcasts changes via stateUpdates and deduplicates identical previews")
  func setSetupPreview_broadcastsViaStateUpdatesAndDeduplicates() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }
    let service = fixture.service

    #expect(service.currentState.setupPreview == nil)

    var receivedPreviews: [AnchorSetupPreview?] = []
    let stream = service.stateUpdates
    let collector = Task { @MainActor in
      for await state in stream {
        receivedPreviews.append(state.setupPreview)
      }
    }
    defer { collector.cancel() }

    try await waitUntil { receivedPreviews.count == 1 }
    #expect(receivedPreviews[0] == nil)

    let preview = AnchorSetupPreview(
      radius: Measurement(value: 45, unit: .meters),
      isAdjustingAnchor: false,
      isPreparingDropAnchor: true
    )
    service.setSetupPreview(preview)
    #expect(service.currentState.setupPreview == preview)

    // Setting an identical preview must not emit a duplicate broadcast
    service.setSetupPreview(preview)

    try await waitUntil { receivedPreviews.count == 2 }
    #expect(receivedPreviews[1] == preview)

    service.setSetupPreview(nil)
    #expect(service.currentState.setupPreview == nil)

    try await waitUntil { receivedPreviews.count == 3 }
    #expect(receivedPreviews[2] == nil)
  }

  @Test("Lazy GPS subscription stays idle when inactive and subscribes on setup, drop, or restored watch")
  func lazyGPSSubscription_staysIdleWhenInactive_andSubscribesWhenActive() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    #expect(fixture.service.status == .inactive)
    #expect(!fixture.gps.isSubscribed)
    #expect(fixture.gps.locationUpdatesAccessCount == 0)

    // Setup updates subscribe immediately and stop cleanly when closed while inactive.
    fixture.service.startSetupLocationUpdates()
    #expect(fixture.gps.isSubscribed)
    #expect(fixture.gps.locationUpdatesAccessCount == 1)

    fixture.service.stopSetupLocationUpdates()
    try await waitUntil { !fixture.gps.isSubscribed }

    // Drop and arm subscribe lazily when transitioning out of `.inactive`.
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    fixture.service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.gps.isSubscribed)

    fixture.service.clear()
    try await waitUntil { !fixture.gps.isSubscribed }

    // Restoring a persisted non-inactive session subscribes on init.
    let persistedStore = MockAnchorStateStore()
    persistedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters)),
      status: .dropped
    )
    let resumedFixture = AnchorServiceTestSupport.makeFixture(stateStore: persistedStore)
    defer { resumedFixture.cleanup() }

    #expect(resumedFixture.service.status == .dropped)
    #expect(resumedFixture.gps.isSubscribed)
  }

  @Test("startSetupLocationUpdates hydrates a fresh degraded lastKnownLocation while ignoring stale fixes")
  func startSetupLocationUpdates_hydratesFreshDegradedFixWhenInactive() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    var emittedAccuracies: [Measurement<UnitLength>?] = []
    let collector = Task { @MainActor in
      for await state in fixture.service.stateUpdates {
        emittedAccuracies.append(state.gpsAccuracy)
      }
    }
    defer { collector.cancel() }

    try await waitUntil { emittedAccuracies.count == 1 }
    #expect(emittedAccuracies[0] == nil)
    emittedAccuracies.removeAll()

    // 1. Stale lastKnownLocation (> 15 s) must not hydrate setup UI or emit a spurious update.
    fixture.gps.lastKnownLocation = fixture.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0),
      horizontalAccuracyMeters: 35.0,
      ageSeconds: 30
    )
    fixture.service.startSetupLocationUpdates()
    #expect(fixture.service.latestFix == nil)
    #expect(fixture.service.gpsAccuracy == nil)
    for _ in 0..<5 { await Task.yield() }
    #expect(emittedAccuracies.isEmpty)

    fixture.service.stopSetupLocationUpdates()
    try await waitUntil { emittedAccuracies.count == 1 }
    emittedAccuracies.removeAll()

    // 2. Fresh degraded lastKnownLocation (<= 15 s) hydrates immediately so the warning banner shows while stationary.
    let freshDegradedFix = fixture.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.1, longitude: -2.1),
      horizontalAccuracyMeters: 35.0,
      ageSeconds: 4
    )
    fixture.gps.lastKnownLocation = freshDegradedFix

    fixture.service.startSetupLocationUpdates()
    #expect(fixture.service.latestFix?.coordinate.latitude == 47.1)
    #expect(fixture.service.gpsAccuracy == Measurement(value: 35.0, unit: .meters))

    try await waitUntil { emittedAccuracies.count == 1 }
    #expect(emittedAccuracies[0] == Measurement(value: 35.0, unit: .meters))

    // Closing setup clears the hydrated fix again while inactive.
    fixture.service.stopSetupLocationUpdates()
    #expect(fixture.service.latestFix == nil)
    #expect(fixture.service.gpsAccuracy == nil)
  }
}

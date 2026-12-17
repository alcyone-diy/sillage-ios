//
//  AnchorLiveActivityControllerTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import SillageLiveActivityShared
import Testing
@testable import Sillage

// MARK: - Mock ActivityKit Client

@MainActor
final class MockAnchorLiveActivityClient: AnchorLiveActivityClientProtocol {
  struct RequestRecord {
    let id: String
    let attributes: AnchorLiveActivityAttributes
    let contentState: AnchorLiveActivityAttributes.ContentState
    let staleDate: Date?
  }

  struct UpdateRecord: Equatable {
    let id: String
    let contentState: AnchorLiveActivityAttributes.ContentState
    let staleDate: Date?
  }

  struct EndRecord: Equatable {
    let id: String
    let finalContentState: AnchorLiveActivityAttributes.ContentState?
    let staleDate: Date?
    let dismissalPolicy: AnchorLiveActivityDismissalPolicy
  }

  struct StubError: Error {}

  var areActivitiesEnabled: Bool = true
  var shouldThrowOnRequest: Bool = false
  var activities: [AnchorLiveActivityDescriptor] = []
  var onBeforeUpdateActivity: (@MainActor () async -> Void)?

  private(set) var existingActivitiesCallCount: Int = 0
  private(set) var requests: [RequestRecord] = []
  private(set) var updates: [UpdateRecord] = []
  private(set) var ends: [EndRecord] = []
  private var nextIDNumber: Int = 1

  func existingActivities() -> [AnchorLiveActivityDescriptor] {
    existingActivitiesCallCount += 1
    return activities
  }

  func requestActivity(
    attributes: AnchorLiveActivityAttributes,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) throws -> String {
    if shouldThrowOnRequest {
      throw StubError()
    }
    let id = "activity-\(nextIDNumber)"
    nextIDNumber += 1
    let descriptor = AnchorLiveActivityDescriptor(
      id: id,
      attributes: attributes,
      state: .active
    )
    activities.append(descriptor)
    requests.append(RequestRecord(
      id: id,
      attributes: attributes,
      contentState: contentState,
      staleDate: staleDate
    ))
    return id
  }

  func updateActivity(
    id: String,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) async -> Bool {
    if let onBeforeUpdateActivity {
      await onBeforeUpdateActivity()
    }
    guard let index = activities.firstIndex(where: { $0.id == id }),
          activities[index].state.isLive else {
      return false
    }
    updates.append(UpdateRecord(
      id: id,
      contentState: contentState,
      staleDate: staleDate
    ))
    if activities[index].state == .stale {
      let current = activities[index]
      activities[index] = AnchorLiveActivityDescriptor(
        id: current.id,
        attributes: current.attributes,
        state: .active
      )
    }
    return true
  }

  func endActivity(
    id: String,
    finalContentState: AnchorLiveActivityAttributes.ContentState?,
    staleDate: Date?,
    dismissalPolicy: AnchorLiveActivityDismissalPolicy
  ) async {
    ends.append(EndRecord(
      id: id,
      finalContentState: finalContentState,
      staleDate: staleDate,
      dismissalPolicy: dismissalPolicy
    ))
    activities.removeAll { $0.id == id }
  }

  func setActivityState(id: String, state: AnchorLiveActivityLifecycleState) {
    guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
    let current = activities[index]
    activities[index] = AnchorLiveActivityDescriptor(
      id: current.id,
      attributes: current.attributes,
      state: state
    )
  }
}

// MARK: - Test Harness

@MainActor
private final class ControllerTestHarness {
  private final class DateBox: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
  }

  let client = MockAnchorLiveActivityClient()
  let clock = TestClock<Duration>()
  let anchorCoordinate = CLLocationCoordinate2D(latitude: 47.6582, longitude: -2.7608)
  var isAppActive: Bool = true

  private let dateBox = DateBox()
  let controller: AnchorLiveActivityController

  var currentDate: Date {
    get { dateBox.date }
    set { dateBox.date = newValue }
  }

  init(initialState: AnchorState = AnchorState()) {
    let box = dateBox
    var activeBox: (() -> Bool)?
    let (stream, _) = AsyncStream.makeStream(of: AnchorState.self)
    controller = AnchorLiveActivityController(
      initialState: initialState,
      makeStateUpdates: { stream },
      client: client,
      clock: clock,
      now: { box.date },
      isAppActive: { activeBox?() ?? true }
    )
    activeBox = { [weak self] in self?.isAppActive ?? true }
  }

  func advanceDate(seconds: TimeInterval) {
    dateBox.date = dateBox.date.addingTimeInterval(seconds)
  }

  func advance(seconds: TimeInterval) async {
    dateBox.date = dateBox.date.addingTimeInterval(seconds)
    await clock.advance(by: .seconds(seconds))
    await Task.yield()
  }

  func settle() async {
    for _ in 0..<5 {
      await Task.yield()
    }
  }

  func coordinate(
    distanceMeters: Double,
    bearingDegrees: Double,
    from origin: CLLocationCoordinate2D? = nil
  ) throws -> CLLocationCoordinate2D {
    let base = origin ?? anchorCoordinate
    return try #require(
      base.greatCircleCoordinate(
        atDistance: Measurement(value: distanceMeters, unit: .meters),
        bearing: Measurement(value: bearingDegrees, unit: .degrees)
      )
    )
  }

  func makeState(
    status: AnchorStatus = .armed,
    anchor: CLLocationCoordinate2D? = nil,
    radiusMeters: Double = 40,
    vesselCoordinate: CLLocationCoordinate2D? = nil,
    distanceMeters: Double? = 10,
    accuracyMeters: Double? = 4,
    triggerReason: AnchorTriggerReason? = nil,
    isMuted: Bool = false,
    isSensorDegraded: Bool = false,
    isSignalUncertain: Bool = false,
    swingHistory: [AnchorSwingPoint] = []
  ) -> AnchorState {
    let resolvedAnchor = anchor ?? anchorCoordinate
    let watch = AnchorWatch(
      coordinate: resolvedAnchor,
      radius: Measurement(value: radiusMeters, unit: .meters),
      initialAccuracy: accuracyMeters.map { Measurement(value: $0, unit: .meters) },
      createdAt: currentDate,
      swingHistory: swingHistory
    )
    let fix: NavigationFix? = vesselCoordinate.map { coord in
      NavigationFix(
        coordinate: coord,
        horizontalAccuracy: Measurement(value: accuracyMeters ?? 4, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: currentDate
      )
    }
    return AnchorState(
      activeWatch: status == .inactive ? nil : watch,
      status: status,
      triggerReason: triggerReason,
      currentDistance: distanceMeters.map { Measurement(value: $0, unit: .meters) },
      latestFix: fix,
      gpsAccuracy: accuracyMeters.map { Measurement(value: $0, unit: .meters) },
      isMuted: isMuted,
      isSensorDegraded: isSensorDegraded,
      isSignalUncertain: isSignalUncertain
    )
  }
}

// MARK: - Content Builder & ENU Projection Tests

@Suite("AnchorLiveActivityContentBuilder")
@MainActor
struct AnchorLiveActivityContentBuilderTests {
  private let anchor = CLLocationCoordinate2D(latitude: 47.6582, longitude: -2.7608)

  @Test("Returns nil only for inactive status or invalid radius, and builds dropped / pending states with GPS health")
  func ineligibleAndDroppedStatuses() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let watch = AnchorWatch(coordinate: anchor, radius: Measurement(value: 35, unit: .meters))

    let inactiveState = AnchorState(activeWatch: watch, status: .inactive)
    #expect(AnchorLiveActivityContentBuilder.makeContentState(from: inactiveState, startedAt: now) == nil)

    let invalidWatch = AnchorWatch(coordinate: anchor, radius: Measurement(value: 0, unit: .meters))
    let invalidState = AnchorState(activeWatch: invalidWatch, status: .armed)
    #expect(AnchorLiveActivityContentBuilder.makeContentState(from: invalidState, startedAt: now) == nil)

    // `.droppedPendingPosition` with no fix -> `.uncertain` GPS health, nil distance & vesselPoint.
    let pendingWatch = AnchorWatch(coordinate: nil, radius: Measurement(value: 35, unit: .meters))
    let pendingNoFix = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(activeWatch: pendingWatch, status: .droppedPendingPosition),
        startedAt: now
      )
    )
    #expect(pendingNoFix.watchStatus == .droppedPendingPosition)
    #expect(pendingNoFix.signalHealth == .uncertain)
    #expect(pendingNoFix.distance == nil)
    #expect(pendingNoFix.vesselPoint == nil)

    // `.droppedPendingPosition` with poor-accuracy fix (> radius / 2) -> `.degraded`.
    let poorFix = NavigationFix(
      coordinate: anchor,
      horizontalAccuracy: Measurement(value: 30, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: now
    )
    let pendingDegraded = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(
          activeWatch: pendingWatch,
          status: .droppedPendingPosition,
          latestFix: poorFix,
          gpsAccuracy: poorFix.horizontalAccuracy
        ),
        startedAt: now
      )
    )
    #expect(pendingDegraded.watchStatus == .droppedPendingPosition)
    #expect(pendingDegraded.signalHealth == .degraded)
    #expect(pendingDegraded.gpsAccuracy == Measurement(value: 30, unit: .meters))

    // `.droppedPendingPosition` with an accurate-but-rejected (stale) fix must stay `.uncertain`, never `.nominal`.
    let staleAccurateFix = NavigationFix(
      coordinate: anchor,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: now.addingTimeInterval(-120)
    )
    let pendingStaleAccurate = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(
          activeWatch: pendingWatch,
          status: .droppedPendingPosition,
          latestFix: staleAccurateFix,
          gpsAccuracy: staleAccurateFix.horizontalAccuracy
        ),
        startedAt: now
      )
    )
    #expect(pendingStaleAccurate.watchStatus == .droppedPendingPosition)
    #expect(pendingStaleAccurate.signalHealth == .uncertain)

    // `.dropped` with healthy fix -> `.nominal`; poor accuracy (> R/2) -> `.degraded`; without fix -> `.uncertain`.
    let goodFix = NavigationFix(
      coordinate: anchor,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: now
    )
    let droppedHealthy = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(
          activeWatch: watch,
          status: .dropped,
          currentDistance: Measurement(value: 12, unit: .meters),
          latestFix: goodFix,
          gpsAccuracy: goodFix.horizontalAccuracy
        ),
        startedAt: now
      )
    )
    #expect(droppedHealthy.watchStatus == .dropped)
    #expect(droppedHealthy.signalHealth == .nominal)
    #expect(droppedHealthy.distance == Measurement(value: 12, unit: .meters))

    let droppedDegraded = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(
          activeWatch: watch,
          status: .dropped,
          currentDistance: Measurement(value: 12, unit: .meters),
          latestFix: poorFix,
          gpsAccuracy: poorFix.horizontalAccuracy
        ),
        startedAt: now
      )
    )
    #expect(droppedDegraded.watchStatus == .dropped)
    #expect(droppedDegraded.signalHealth == .degraded)

    let droppedLostFix = try #require(
      AnchorLiveActivityContentBuilder.makeContentState(
        from: AnchorState(activeWatch: watch, status: .dropped, latestFix: nil, gpsAccuracy: nil),
        startedAt: now
      )
    )
    #expect(droppedLostFix.watchStatus == .dropped)
    #expect(droppedLostFix.signalHealth == .uncertain)
  }

  @Test("Geodesic ENU projection maps cardinal bearings accurately via NavigationMath")
  func geodesicENUProjectionCardinals() throws {
    let radius = Measurement<UnitLength>(value: 40, unit: .meters)
    let halfRadius = Measurement<UnitLength>(value: 20, unit: .meters)

    let northCoord = try #require(anchor.greatCircleCoordinate(atDistance: halfRadius, bearing: Measurement(value: 0, unit: .degrees)))
    let eastCoord = try #require(anchor.greatCircleCoordinate(atDistance: halfRadius, bearing: Measurement(value: 90, unit: .degrees)))
    let southCoord = try #require(anchor.greatCircleCoordinate(atDistance: halfRadius, bearing: Measurement(value: 180, unit: .degrees)))
    let westCoord = try #require(anchor.greatCircleCoordinate(atDistance: halfRadius, bearing: Measurement(value: 270, unit: .degrees)))

    let north = try #require(AnchorLiveActivityContentBuilder.projectToNormalizedENU(coordinate: northCoord, relativeTo: anchor, radius: radius))
    #expect(abs(north.eastRatio) < 0.01)
    #expect(abs(north.northRatio - 0.5) < 0.01)

    let east = try #require(AnchorLiveActivityContentBuilder.projectToNormalizedENU(coordinate: eastCoord, relativeTo: anchor, radius: radius))
    #expect(abs(east.eastRatio - 0.5) < 0.01)
    #expect(abs(east.northRatio) < 0.01)

    let south = try #require(AnchorLiveActivityContentBuilder.projectToNormalizedENU(coordinate: southCoord, relativeTo: anchor, radius: radius))
    #expect(abs(south.eastRatio) < 0.01)
    #expect(abs(south.northRatio + 0.5) < 0.01)

    let west = try #require(AnchorLiveActivityContentBuilder.projectToNormalizedENU(coordinate: westCoord, relativeTo: anchor, radius: radius))
    #expect(abs(west.eastRatio + 0.5) < 0.01)
    #expect(abs(west.northRatio) < 0.01)

    let origin = try #require(AnchorLiveActivityContentBuilder.projectToNormalizedENU(coordinate: anchor, relativeTo: anchor, radius: radius))
    #expect(origin.eastRatio == 0)
    #expect(origin.northRatio == 0)
  }

  @Test("Swing trail sub-samples long histories to 16 points preserving endpoints")
  func swingTrailSubSampling() throws {
    let radius = Measurement<UnitLength>(value: 50, unit: .meters)
    let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

    var history: [AnchorSwingPoint] = []
    for index in 0..<40 {
      let bearing = Double(index) * 4.5
      let coord = try #require(
        anchor.greatCircleCoordinate(
          atDistance: Measurement(value: 25, unit: .meters),
          bearing: Measurement(value: bearing, unit: .degrees)
        )
      )
      history.append(AnchorSwingPoint(coordinate: coord, timestamp: baseDate.addingTimeInterval(Double(index) * 60)))
    }

    let trail = AnchorLiveActivityContentBuilder.makeSwingTrail(
      from: history,
      anchorCoordinate: anchor,
      radius: radius
    )

    #expect(trail.count == AnchorLiveActivityContentBuilder.maxSwingTrailPoints)
    let firstCoordinate = try #require(history.first?.coordinate)
    let lastCoordinate = try #require(history.last?.coordinate)
    let expectedFirst = try #require(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: firstCoordinate,
        relativeTo: anchor,
        radius: radius
      )
    )
    let expectedLast = try #require(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: lastCoordinate,
        relativeTo: anchor,
        radius: radius
      )
    )
    #expect(trail.first == expectedFirst)
    #expect(trail.last == expectedLast)
  }

  @Test("ENU projection reuses precomputedDistance identically and rejects invalid coordinates or distances")
  func precomputedDistanceMatchesVincentyAndValidatesInputs() throws {
    let radius = Measurement<UnitLength>(value: 40, unit: .meters)
    let distance = Measurement<UnitLength>(value: 20, unit: .meters)
    let neCoord = try #require(
      anchor.greatCircleCoordinate(atDistance: distance, bearing: Measurement(value: 45, unit: .degrees))
    )
    let exactDistance = try #require(anchor.geodesicDistance(to: neCoord))

    let computed = try #require(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: neCoord,
        relativeTo: anchor,
        radius: radius
      )
    )
    let precomputed = try #require(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: neCoord,
        relativeTo: anchor,
        radius: radius,
        precomputedDistance: exactDistance
      )
    )
    #expect(precomputed == computed)

    // Zero precomputed distance maps cleanly to origin without invoking bearing.
    let atOrigin = try #require(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: anchor,
        relativeTo: anchor,
        radius: radius,
        precomputedDistance: Measurement(value: 0, unit: .meters)
      )
    )
    #expect(atOrigin == AnchorLiveActivityAttributes.ContentState.RadarPoint(eastRatio: 0, northRatio: 0))

    // Invalid coordinates or negative/non-finite precomputed distances still return nil.
    let invalidCoord = CLLocationCoordinate2D(latitude: 95, longitude: 0)
    #expect(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: invalidCoord,
        relativeTo: anchor,
        radius: radius,
        precomputedDistance: distance
      ) == nil
    )
    #expect(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: neCoord,
        relativeTo: anchor,
        radius: radius,
        precomputedDistance: Measurement(value: -1, unit: .meters)
      ) == nil
    )
    #expect(
      AnchorLiveActivityContentBuilder.projectToNormalizedENU(
        coordinate: neCoord,
        relativeTo: anchor,
        radius: radius,
        precomputedDistance: Measurement(value: .nan, unit: .meters)
      ) == nil
    )
  }
}

// MARK: - Controller Lifecycle, Throttling, Heartbeat & Reconciliation Tests

@Suite("AnchorLiveActivityController")
@MainActor
struct AnchorLiveActivityControllerTests {

  @Test("Never creates Live Activity for inactive, and starts immediately for droppedPendingPosition and dropped")
  func inactiveDoesNotStartAndDroppedStartsImmediately() async throws {
    let harness = ControllerTestHarness()

    await harness.controller.handleState(harness.makeState(status: .inactive))
    #expect(harness.client.requests.isEmpty)
    #expect(harness.client.updates.isEmpty)

    // 1. Drop without GPS fix -> starts immediately in `.droppedPendingPosition` with `.uncertain` GPS health
    let pendingState = AnchorState(
      activeWatch: AnchorWatch(coordinate: nil, radius: Measurement(value: 40, unit: .meters)),
      status: .droppedPendingPosition
    )
    await harness.controller.handleState(pendingState)
    #expect(harness.client.requests.count == 1)
    let started = try #require(harness.client.requests.first)
    #expect(started.contentState.watchStatus == .droppedPendingPosition)
    #expect(started.contentState.signalHealth == .uncertain)

    // 2. First GPS fix locks anchor -> immediate in-place transition to `.dropped`
    harness.advanceDate(seconds: 3)
    let vessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 45)
    await harness.controller.handleState(
      harness.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 12)
    )
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dropped)
    #expect(harness.client.updates.last?.contentState.signalHealth == .nominal)

    // 3. Backing down past 75% radius while still `.dropped` must NOT bypass the 30 s quiet throttle
    harness.advanceDate(seconds: 2)
    let backedDown = try harness.coordinate(distanceMeters: 35, bearingDegrees: 45)
    await harness.controller.handleState(
      harness.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: backedDown, distanceMeters: 35)
    )
    #expect(harness.client.updates.count == 1)

    // 4. Quick arm (< 15 min) updates in place without activity churn
    harness.advanceDate(seconds: 5)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 12)
    )
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.updates.count == 2)
    #expect(harness.client.updates.last?.contentState.watchStatus == .armed)

    // 5. Disarm keeps the Live Activity active in `.dropped` (only weighing ends it)
    harness.advanceDate(seconds: 5)
    await harness.controller.handleState(
      harness.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 12)
    )
    #expect(harness.client.ends.isEmpty)
    #expect(harness.client.updates.count == 3)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dropped)

    // 6. Weigh anchor (`.inactive`) ends immediately
    await harness.controller.handleState(harness.makeState(status: .inactive))
    #expect(harness.client.ends.map(\.id) == [started.id])
    #expect(harness.client.ends.first?.dismissalPolicy == .immediate)
  }

  @Test("Arming after >= 15 min in dropped proactively renews the 8-hour Live Activity budget, and updates in place on renewal failure")
  func armingAfterExtendedDroppedRenewsOrFallsBackToUpdate() async throws {
    let harness = ControllerTestHarness()
    let vessel = try harness.coordinate(distanceMeters: 15, bearingDegrees: 90)
    await harness.controller.handleState(
      harness.makeState(status: .dropped, radiusMeters: 45, vesselCoordinate: vessel, distanceMeters: 15)
    )
    let first = try #require(harness.client.requests.first)
    let sessionId = first.attributes.sessionId

    // Arm 2 hours later -> creates fresh 8-hour activity first, then ends the old one
    harness.currentDate = first.attributes.startedAt.addingTimeInterval(2 * 3600)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 45, vesselCoordinate: vessel, distanceMeters: 15)
    )
    #expect(harness.client.requests.count == 2)
    #expect(harness.client.ends.map(\.id) == [first.id])
    let renewed = try #require(harness.client.requests.last)
    #expect(renewed.attributes.sessionId == sessionId)
    #expect(renewed.contentState.watchStatus == .armed)
    #expect(renewed.contentState.expiresAt == harness.currentDate.addingTimeInterval(8 * 3600))

    // Subcase: if renewal fails when arming, fallback must still push `.armed` to the existing activity
    let fallbackHarness = ControllerTestHarness()
    await fallbackHarness.controller.handleState(
      fallbackHarness.makeState(status: .dropped, radiusMeters: 45, vesselCoordinate: vessel, distanceMeters: 15)
    )
    let original = try #require(fallbackHarness.client.requests.first)
    fallbackHarness.currentDate = original.attributes.startedAt.addingTimeInterval(2 * 3600)
    fallbackHarness.client.shouldThrowOnRequest = true

    await fallbackHarness.controller.handleState(
      fallbackHarness.makeState(status: .armed, radiusMeters: 45, vesselCoordinate: vessel, distanceMeters: 15)
    )
    #expect(fallbackHarness.client.ends.isEmpty)
    #expect(fallbackHarness.client.requests.count == 1)
    #expect(fallbackHarness.client.updates.count == 1)
    #expect(fallbackHarness.client.updates.last?.id == original.id)
    #expect(fallbackHarness.client.updates.last?.contentState.watchStatus == .armed)
  }

  @Test("Arming resets creationSuppressed when the dropped Live Activity was dismissed or failed in foreground")
  func armingResetsCreationSuppressedAfterDroppedDismissalOrFailure() async throws {
    // Subcase A: user swiped away the `.dropped` Live Activity while in foreground, then taps Arm
    let harnessA = ControllerTestHarness()
    let vessel = try harnessA.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harnessA.controller.handleState(
      harnessA.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    let droppedID = try #require(harnessA.client.requests.first?.id)

    // Simulate dismissal detected during an update -> sets `activeSession = nil` and `creationSuppressed = true`
    harnessA.client.setActivityState(id: droppedID, state: .dismissed)
    harnessA.advanceDate(seconds: 40)
    let moved = try harnessA.coordinate(distanceMeters: 16, bearingDegrees: 0)
    await harnessA.controller.handleState(
      harnessA.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: moved, distanceMeters: 16)
    )
    #expect(harnessA.client.requests.count == 1)

    // Arming in the same foreground session must reset suppression and start a fresh armed Live Activity
    harnessA.advanceDate(seconds: 5)
    await harnessA.controller.handleState(
      harnessA.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: moved, distanceMeters: 16)
    )
    #expect(harnessA.client.requests.count == 2)
    #expect(harnessA.client.requests.last?.contentState.watchStatus == .armed)

    // Subcase B: initial `requestActivity` failed at `.dropped`, then succeeds when arming
    let harnessB = ControllerTestHarness()
    harnessB.client.shouldThrowOnRequest = true
    await harnessB.controller.handleState(
      harnessB.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    #expect(harnessB.client.requests.isEmpty)

    harnessB.client.shouldThrowOnRequest = false
    harnessB.advanceDate(seconds: 2)
    await harnessB.controller.handleState(
      harnessB.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    #expect(harnessB.client.requests.count == 1)
    #expect(harnessB.client.requests.first?.contentState.watchStatus == .armed)
  }

  @Test("Silent no-op without retry loop when Live Activities are disabled")
  func disabledPermissionDoesNotRetryOn1HzFixes() async throws {
    let harness = ControllerTestHarness()
    harness.client.areActivitiesEnabled = false

    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 45)
    await harness.controller.handleState(harness.makeState(status: .armed, vesselCoordinate: vessel))

    for second in 1...10 {
      harness.advanceDate(seconds: 1)
      let moved = try harness.coordinate(distanceMeters: 10 + Double(second), bearingDegrees: 45)
      await harness.controller.handleState(
        harness.makeState(status: .armed, vesselCoordinate: moved, distanceMeters: 10 + Double(second))
      )
    }

    #expect(harness.client.requests.isEmpty)

    // If the user enables Live Activities in Settings and returns to foreground, start cleanly.
    harness.client.areActivitiesEnabled = true
    await harness.controller.refreshForForeground()

    #expect(harness.client.requests.count == 1)
  }

  @Test("Immediate updates on critical transitions including dragging + isMuted, signalHealth, radius, anchor move, and 75% threshold")
  func criticalTransitionsPublishImmediately() async throws {
    let harness = ControllerTestHarness()
    let vessel10m = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel10m, distanceMeters: 10)
    )

    let request = try #require(harness.client.requests.first)
    let sessionId = request.attributes.sessionId
    #expect(request.contentState.watchStatus == .armed)
    #expect(request.staleDate == harness.currentDate.addingTimeInterval(AnchorLiveActivityController.staleInterval))

    // 1. Attention threshold crossing (>= 75% of 40 m = 30 m) after only 2 s -> immediate update
    harness.advanceDate(seconds: 2)
    let vessel32m = try harness.coordinate(distanceMeters: 32, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel32m, distanceMeters: 32)
    )
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.last?.contentState.distance == Measurement(value: 32, unit: .meters))

    // Staying inside attention zone (>= 75%) 1 s later should NOT spam immediate updates
    harness.advanceDate(seconds: 1)
    let vessel33m = try harness.coordinate(distanceMeters: 33, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel33m, distanceMeters: 33)
    )
    #expect(harness.client.updates.count == 1)

    // 2. Signal uncertain (10 s silence hint) -> immediate update
    harness.advanceDate(seconds: 1)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel33m, distanceMeters: 33, isSignalUncertain: true)
    )
    #expect(harness.client.updates.count == 2)
    #expect(harness.client.updates.last?.contentState.signalHealth == .uncertain)

    // 3. Dragging triggered -> immediate update
    harness.advanceDate(seconds: 1)
    let vessel45m = try harness.coordinate(distanceMeters: 45, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 40,
        vesselCoordinate: vessel45m,
        distanceMeters: 45,
        triggerReason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 40, unit: .meters)
        ),
        isMuted: false
      )
    )
    #expect(harness.client.updates.count == 3)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dragging(reason: .distanceExceeded))
    #expect(harness.client.updates.last?.contentState.isMuted == false)
    #expect(harness.client.updates.last?.contentState.canSilenceAlarm == true)

    // 4. Silencing siren while dragging -> immediate update keeping `.dragging` status orthogonal to `isMuted`
    harness.advanceDate(seconds: 1)
    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 40,
        vesselCoordinate: vessel45m,
        distanceMeters: 45,
        triggerReason: .distanceExceeded(
          distance: Measurement(value: 45, unit: .meters),
          radius: Measurement(value: 40, unit: .meters)
        ),
        isMuted: true
      )
    )
    #expect(harness.client.updates.count == 4)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dragging(reason: .distanceExceeded))
    #expect(harness.client.updates.last?.contentState.isMuted == true)
    #expect(harness.client.updates.last?.contentState.canSilenceAlarm == false)

    // 5. Radius change -> immediate update keeping same activity & sessionId
    harness.advanceDate(seconds: 1)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 55, vesselCoordinate: vessel10m, distanceMeters: 10)
    )
    let updatesBeforeRadiusOnly = harness.client.updates.count
    harness.advanceDate(seconds: 1)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 65, vesselCoordinate: vessel10m, distanceMeters: 10)
    )
    #expect(harness.client.updates.count == updatesBeforeRadiusOnly + 1)
    #expect(harness.client.updates.last?.contentState.radius == Measurement(value: 65, unit: .meters))

    // 6. Manual anchor position adjustment -> immediate update keeping same activity & sessionId
    harness.advanceDate(seconds: 1)
    let shiftedAnchor = try harness.coordinate(distanceMeters: 8, bearingDegrees: 90)
    await harness.controller.handleState(
      harness.makeState(status: .armed, anchor: shiftedAnchor, radiusMeters: 65, vesselCoordinate: vessel10m, distanceMeters: 12)
    )
    #expect(harness.client.updates.count == updatesBeforeRadiusOnly + 2)
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.requests.first?.attributes.sessionId == sessionId)
  }

  @Test("Filters 1 Hz GPS noise and enforces both >= 3 m geodesic displacement and >= 30 s interval")
  func quietWatchThrottlingByMeasurementAndTime() async throws {
    let harness = ControllerTestHarness()
    let startVessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: startVessel, distanceMeters: 12)
    )
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.updates.isEmpty)

    // 1 Hz jitter < 3 m over 40 s -> zero throttled updates
    for second in 1...40 {
      harness.advanceDate(seconds: 1)
      let jitterMeters = (second % 2 == 0) ? 1.5 : 2.2
      let jitterCoord = try harness.coordinate(distanceMeters: jitterMeters, bearingDegrees: 90, from: startVessel)
      await harness.controller.handleState(
        harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: jitterCoord, distanceMeters: 12.2)
      )
    }
    #expect(harness.client.updates.isEmpty)

    // Lateral swing >= 3 m (at same 12 m radial distance from anchor) after >= 30 s -> publishes
    let swungVessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 30)
    let displacement = try #require(startVessel.geodesicDistance(to: swungVessel))
    #expect(displacement >= AnchorLiveActivityController.movementThreshold)

    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: swungVessel, distanceMeters: 12)
    )
    #expect(harness.client.updates.count == 1)

    // Move >= 3 m again after only 20 s (< 30 s) -> still throttled
    harness.advanceDate(seconds: 20)
    let furtherSwung = try harness.coordinate(distanceMeters: 12, bearingDegrees: 60)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: furtherSwung, distanceMeters: 12)
    )
    #expect(harness.client.updates.count == 1)

    // Once 10 more seconds elapse (total 30 s since last publish), next >= 3 m sample publishes
    harness.advanceDate(seconds: 10)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: furtherSwung, distanceMeters: 12)
    )
    #expect(harness.client.updates.count == 2)
  }

  @Test("Anti-OOM heartbeat fires every 3 min with 8 min staleDate and resets on regular updates")
  func heartbeatEvery3MinutesWith8MinuteStaleDate() async throws {
    let harness = ControllerTestHarness()
    let startVessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: startVessel, distanceMeters: 10)
    )
    await harness.settle()
    #expect(harness.client.updates.isEmpty)

    // 179 s -> no heartbeat yet
    await harness.advance(seconds: 179)
    #expect(harness.client.updates.isEmpty)

    // 180 s -> first heartbeat with staleDate = now + 8 min
    await harness.advance(seconds: 1)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.last?.staleDate == harness.currentDate.addingTimeInterval(8 * 60))

    // Send a regular update 60 s later -> heartbeat timer resets to +180 s from this update
    await harness.advance(seconds: 60)
    let movedVessel = try harness.coordinate(distanceMeters: 16, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: movedVessel, distanceMeters: 16)
    )
    #expect(harness.client.updates.count == 2)

    // 179 s after the regular update -> no heartbeat yet
    await harness.advance(seconds: 179)
    #expect(harness.client.updates.count == 2)

    // 180 s after the regular update -> heartbeat fires with refreshed staleDate
    await harness.advance(seconds: 1)
    #expect(harness.client.updates.count == 3)
    #expect(harness.client.updates.last?.staleDate == harness.currentDate.addingTimeInterval(8 * 60))

    // Disarming keeps the Live Activity active in `.dropped`; weighing (`.inactive`) ends it and stops heartbeats
    await harness.controller.handleState(
      harness.makeState(status: .dropped, radiusMeters: 50, vesselCoordinate: movedVessel, distanceMeters: 16)
    )
    #expect(harness.client.ends.isEmpty)
    #expect(harness.client.updates.count == 4)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dropped)

    await harness.controller.handleState(harness.makeState(status: .inactive))
    #expect(harness.client.ends.count == 1)
    #expect(harness.client.ends.first?.dismissalPolicy == .immediate)

    await harness.advance(seconds: 300)
    #expect(harness.client.updates.count == 4)
  }

  @Test("Cold-boot reconciliation immediately dismisses all orphaned activities when inactive")
  func reconcileDismissesOrphansWhenInactive() async {
    let harness = ControllerTestHarness()
    let orphan1 = AnchorLiveActivityDescriptor(
      id: "orphan-1",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-600)),
      state: .active
    )
    let orphan2 = AnchorLiveActivityDescriptor(
      id: "orphan-2",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-1200)),
      state: .stale
    )
    harness.client.activities = [orphan1, orphan2]

    await harness.controller.reconcileActivities(for: harness.makeState(status: .inactive))

    #expect(harness.client.requests.isEmpty)
    #expect(harness.client.ends.count == 2)
    #expect(Set(harness.client.ends.map(\.id)) == ["orphan-1", "orphan-2"])
    #expect(harness.client.ends.allSatisfy { $0.dismissalPolicy == .immediate })
    #expect(harness.client.activities.isEmpty)
  }

  @Test("Cold-boot reconciliation reattaches live activity when dropped")
  func reconcileReattachesWhenDropped() async throws {
    let harness = ControllerTestHarness()
    let live = AnchorLiveActivityDescriptor(
      id: "dropped-live",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-300)),
      state: .active
    )
    harness.client.activities = [live]

    let vessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 45)
    await harness.controller.reconcileActivities(
      for: harness.makeState(status: .dropped, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 12)
    )

    #expect(harness.client.requests.isEmpty)
    #expect(harness.client.ends.isEmpty)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.first?.id == "dropped-live")
    #expect(harness.client.updates.first?.contentState.watchStatus == .dropped)
  }

  @Test("Cold-boot reconciliation reattaches most recent live activity and removes duplicates")
  func reconcileReattachesNewestAndCleansDuplicates() async throws {
    let harness = ControllerTestHarness()
    let newestSessionId = UUID()
    let newestStartedAt = harness.currentDate.addingTimeInterval(-1800)

    let olderLive = AnchorLiveActivityDescriptor(
      id: "older-live",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-3600)),
      state: .active
    )
    let newestLive = AnchorLiveActivityDescriptor(
      id: "newest-live",
      attributes: AnchorLiveActivityAttributes(sessionId: newestSessionId, startedAt: newestStartedAt),
      state: .stale
    )
    let endedOld = AnchorLiveActivityDescriptor(
      id: "ended-old",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-900)),
      state: .ended
    )
    harness.client.activities = [olderLive, newestLive, endedOld]

    let vessel = try harness.coordinate(distanceMeters: 15, bearingDegrees: 90)
    await harness.controller.reconcileActivities(
      for: harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 15)
    )

    #expect(harness.client.requests.isEmpty)
    #expect(Set(harness.client.ends.map(\.id)) == ["older-live", "ended-old"])
    #expect(harness.client.ends.allSatisfy { $0.dismissalPolicy == .immediate })
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.first?.id == "newest-live")
    #expect(harness.client.updates.first?.contentState.expiresAt == newestStartedAt.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit))
  }

  @Test("Cold-boot reconciliation recreates ended activity in foreground, defers in background")
  func reconcileRecreatesEndedOnlyInForeground() async throws {
    let harness = ControllerTestHarness()
    let ended = AnchorLiveActivityDescriptor(
      id: "expired-1",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: harness.currentDate.addingTimeInterval(-9 * 3600)),
      state: .ended
    )
    harness.client.activities = [ended]
    harness.isAppActive = false

    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.reconcileActivities(
      for: harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )

    #expect(harness.client.ends.map(\.id) == ["expired-1"])
    #expect(harness.client.requests.isEmpty)

    // Returning to foreground creates the fresh activity cleanly
    harness.isAppActive = true
    await harness.controller.refreshForForeground()

    #expect(harness.client.requests.count == 1)
  }

  @Test("Foreground return renews Live Activity approaching 7 h 30 min and after 8 h expiration")
  func foregroundRenewalNear7h30AndAfter8hEnd() async throws {
    let harness = ControllerTestHarness()
    let vessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 180)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 45, vesselCoordinate: vessel, distanceMeters: 12)
    )

    let firstRequest = try #require(harness.client.requests.first)
    let originalSessionId = firstRequest.attributes.sessionId

    // At 4 h (< 7 h 30 min) and active -> no renewal on foreground return
    harness.currentDate = harness.currentDate.addingTimeInterval(4 * 3600)
    await harness.controller.refreshForForeground()
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.ends.isEmpty)

    // At 7 h 35 min (>= 7 h 30 min) -> renew preserving sessionId
    harness.currentDate = firstRequest.attributes.startedAt.addingTimeInterval(7.5 * 3600 + 300)
    await harness.controller.refreshForForeground()

    #expect(harness.client.ends.map(\.id) == [firstRequest.id])
    #expect(harness.client.ends.first?.dismissalPolicy == .immediate)
    #expect(harness.client.requests.count == 2)
    let secondRequest = try #require(harness.client.requests.last)
    #expect(secondRequest.attributes.sessionId == originalSessionId)
    #expect(secondRequest.attributes.startedAt == harness.currentDate)
    #expect(secondRequest.contentState.expiresAt == harness.currentDate.addingTimeInterval(8 * 3600))

    // Simulate iOS ending the second activity at 8 h while in background
    harness.currentDate = secondRequest.attributes.startedAt.addingTimeInterval(8 * 3600 + 60)
    harness.client.setActivityState(id: secondRequest.id, state: .ended)
    await harness.controller.refreshForForeground()

    #expect(harness.client.ends.map(\.id) == [firstRequest.id, secondRequest.id])
    #expect(harness.client.requests.count == 3)
    let thirdRequest = try #require(harness.client.requests.last)
    #expect(thirdRequest.attributes.sessionId == originalSessionId)
    #expect(thirdRequest.contentState.expiresAt == harness.currentDate.addingTimeInterval(8 * 3600))
  }

  @Test("Application termination triggers best-effort immediate end")
  func applicationWillTerminateEndsActiveActivity() async throws {
    let harness = ControllerTestHarness()
    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    let activeID = try #require(harness.client.requests.first?.id)

    harness.controller.handleApplicationWillTerminate()
    await harness.settle()

    #expect(harness.client.ends.map(\.id) == [activeID])
    #expect(harness.client.ends.first?.dismissalPolicy == .immediate)
  }

  @Test("Direct start via AnchorService.simulateDebugDragging(), silenceAlarm(), and clear()")
  func integrationWithAnchorServiceSimulateDebugDragging() async throws {
    let gps = MockPositioningService()
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let clock = TestClock<Duration>()
    let anchorService = AnchorService(
      positioningService: gps,
      preferencesService: prefs,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: MockBackgroundMonitoringService(),
      alarmAudioService: MockAlarmAudioService(),
      stateStore: MockAnchorStateStore(),
      clock: clock
    )

    let client = MockAnchorLiveActivityClient()
    let controller = AnchorLiveActivityController(
      anchorService: anchorService,
      client: client,
      clock: clock,
      isAppActive: { true }
    )
    controller.start()
    defer { controller.stop() }

    // Wait for initial `.inactive` reconciliation
    for _ in 0..<20 { await Task.yield() }
    #expect(client.requests.isEmpty)

    // Trigger debug dragging directly from `.inactive`
    anchorService.simulateDebugDragging()
    try await waitFor { client.requests.count == 1 }

    let started = try #require(client.requests.first)
    #expect(started.contentState.watchStatus == .dragging(reason: .debugSimulation))
    #expect(started.contentState.isMuted == false)
    #expect(started.contentState.canSilenceAlarm == true)

    // Silence siren -> immediate update, dragging status remains intact
    anchorService.silenceAlarm()
    try await waitFor { client.updates.count == 1 }
    #expect(client.updates.last?.contentState.watchStatus == .dragging(reason: .debugSimulation))
    #expect(client.updates.last?.contentState.isMuted == true)
    #expect(client.updates.last?.contentState.canSilenceAlarm == false)

    // Clear anchor -> immediately dismiss Live Activity
    anchorService.clear()
    try await waitFor { client.ends.count == 1 }
    #expect(client.ends.first?.id == started.id)
    #expect(client.ends.first?.dismissalPolicy == .immediate)
  }

  @Test("Failed requestActivity suppresses 1 Hz retries and recovers on foreground return")
  func failedRequestSuppressesRetriesUntilForeground() async throws {
    let harness = ControllerTestHarness()
    harness.client.shouldThrowOnRequest = true

    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 45)
    await harness.controller.handleState(harness.makeState(status: .armed, vesselCoordinate: vessel))
    #expect(harness.client.requests.isEmpty)

    // Subsequent 1 Hz fixes do not retry while suppressed
    for second in 1...5 {
      harness.currentDate = harness.currentDate.addingTimeInterval(1)
      let moved = try harness.coordinate(distanceMeters: 10 + Double(second), bearingDegrees: 45)
      await harness.controller.handleState(
        harness.makeState(status: .armed, vesselCoordinate: moved, distanceMeters: 10 + Double(second))
      )
    }
    #expect(harness.client.requests.isEmpty)

    // Foreground return resets suppression and starts cleanly once ActivityKit succeeds
    harness.client.shouldThrowOnRequest = false
    await harness.controller.refreshForForeground()
    #expect(harness.client.requests.count == 1)
  }

  @Test("Failed 7 h 30 min renewal preserves still-live activity without ending it")
  func failedRenewalPreservesExistingLiveActivity() async throws {
    let harness = ControllerTestHarness()
    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    await harness.settle()

    let original = try #require(harness.client.requests.first)
    harness.currentDate = original.attributes.startedAt.addingTimeInterval(7.5 * 3600 + 60)
    harness.client.shouldThrowOnRequest = true

    await harness.controller.refreshForForeground()

    // Old activity must NOT be ended if replacement creation failed
    #expect(harness.client.ends.isEmpty)
    #expect(harness.client.requests.count == 1)

    // Heartbeat on the preserved session remains alive
    await harness.advance(seconds: 180)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.first?.id == original.id)
  }

  @Test("Cold-boot reconciliation reattaches aging live activity if renewal request fails")
  func reconcileFallbackReattachesAgingLiveActivityOnRenewalFailure() async throws {
    let harness = ControllerTestHarness()
    let agingStartedAt = harness.currentDate.addingTimeInterval(-(7.5 * 3600 + 120))
    let agingActivity = AnchorLiveActivityDescriptor(
      id: "aging-live",
      attributes: AnchorLiveActivityAttributes(sessionId: UUID(), startedAt: agingStartedAt),
      state: .active
    )
    harness.client.activities = [agingActivity]
    harness.client.shouldThrowOnRequest = true

    let vessel = try harness.coordinate(distanceMeters: 12, bearingDegrees: 90)
    await harness.controller.reconcileActivities(
      for: harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 12)
    )

    #expect(harness.client.ends.isEmpty)
    #expect(harness.client.requests.isEmpty)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.first?.id == "aging-live")
  }

  @Test("Purged or ended activity stops heartbeat and suppresses forced 1 Hz recreation")
  func purgedOrEndedActivityStopsHeartbeatAndUpdateLoop() async throws {
    // Subcase A: activity purged from ActivityKit before heartbeat fires
    let harnessA = ControllerTestHarness()
    let vessel = try harnessA.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harnessA.controller.handleState(
      harnessA.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    await harnessA.settle()

    harnessA.client.activities.removeAll()
    await harnessA.advance(seconds: 180)
    #expect(harnessA.client.updates.isEmpty)

    // Advancing further sends zero phantom heartbeats
    await harnessA.advance(seconds: 600)
    #expect(harnessA.client.updates.isEmpty)

    // 1 Hz fixes do not force-recreate a user-dismissed activity
    await harnessA.controller.handleState(
      harnessA.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    #expect(harnessA.client.requests.count == 1)

    // Subcase B: activity transitions to `.ended` before a throttled update
    let harnessB = ControllerTestHarness()
    let startPos = try harnessB.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harnessB.controller.handleState(
      harnessB.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: startPos, distanceMeters: 10)
    )
    await harnessB.settle()
    let initialID = try #require(harnessB.client.requests.first?.id)

    harnessB.client.setActivityState(id: initialID, state: .ended)
    harnessB.currentDate = harnessB.currentDate.addingTimeInterval(40)
    let movedPos = try harnessB.coordinate(distanceMeters: 16, bearingDegrees: 0)
    await harnessB.controller.handleState(
      harnessB.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: movedPos, distanceMeters: 16)
    )

    // Update detected `.ended` -> no update sent, heartbeat stopped, no 1 Hz recreation
    #expect(harnessB.client.updates.isEmpty)
    await harnessB.advance(seconds: 360)
    #expect(harnessB.client.updates.isEmpty)
    #expect(harnessB.client.requests.count == 1)

    // Foreground return cleans up `.ended` and starts fresh
    await harnessB.controller.refreshForForeground()
    #expect(harnessB.client.ends.map(\.id) == [initialID])
    #expect(harnessB.client.requests.count == 2)
  }

  @Test("GPS fix loss (non-nil to nil) while dragging publishes immediately to clear stale vessel marker")
  func fixLossWhileDraggingPublishesImmediately() async throws {
    let harness = ControllerTestHarness()
    let draggingPos = try harness.coordinate(distanceMeters: 45, bearingDegrees: 0)
    let dragReason = AnchorTriggerReason.distanceExceeded(
      distance: Measurement(value: 45, unit: .meters),
      radius: Measurement(value: 40, unit: .meters)
    )

    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 40,
        vesselCoordinate: draggingPos,
        distanceMeters: 45,
        accuracyMeters: 5,
        triggerReason: dragReason
      )
    )
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.requests.first?.contentState.vesselPoint != nil)

    // 1 s later, GPS transitions to `.lost` while still `.dragging(.distanceExceeded)`
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 40,
        vesselCoordinate: nil,
        distanceMeters: 45,
        accuracyMeters: nil,
        triggerReason: dragReason
      )
    )

    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.last?.contentState.vesselPoint == nil)
    #expect(harness.client.updates.last?.contentState.gpsAccuracy == nil)
  }

  @Test("Attention threshold hysteresis (0.75 enter / 0.65 exit) prevents 1 Hz flapping and survives throttled updates")
  func attentionThresholdHysteresisPreventsFlapping() async throws {
    let harness = ControllerTestHarness()
    // Radius = 40 m -> enter >= 30 m (0.75 R), exit < 26 m (0.65 R)
    let pos10 = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos10, distanceMeters: 10)
    )
    #expect(harness.client.updates.isEmpty)

    // Enter attention zone at 31 m (2 s later) -> immediate update
    harness.currentDate = harness.currentDate.addingTimeInterval(2)
    let pos31 = try harness.coordinate(distanceMeters: 31, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos31, distanceMeters: 31)
    )
    #expect(harness.client.updates.count == 1)

    // 1 Hz jitter across 30 m (29 -> 31 -> 28 -> 31) -> ZERO immediate updates
    for distance in [29.0, 31.0, 28.0, 31.0] {
      harness.currentDate = harness.currentDate.addingTimeInterval(1)
      let pos = try harness.coordinate(distanceMeters: distance, bearingDegrees: 0)
      await harness.controller.handleState(
        harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos, distanceMeters: distance)
      )
    }
    #expect(harness.client.updates.count == 1)

    // Throttled update inside the [0.65 R, 0.75 R) band at 27.5 m (>= 3 m from 31 m, >= 30 s)
    // must keep `isInAttentionZone == true`
    harness.currentDate = harness.currentDate.addingTimeInterval(35)
    let pos27_5 = try harness.coordinate(distanceMeters: 27.5, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos27_5, distanceMeters: 27.5)
    )
    #expect(harness.client.updates.count == 2)

    // Moving back above 30 m 1 s later must NOT re-trigger immediately (hysteresis band held)
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos31, distanceMeters: 31)
    )
    #expect(harness.client.updates.count == 2)

    // Retreating below 26 m (0.65 R) does NOT bypass throttle
    harness.currentDate = harness.currentDate.addingTimeInterval(1)
    let pos22 = try harness.coordinate(distanceMeters: 22, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos22, distanceMeters: 22)
    )
    #expect(harness.client.updates.count == 2)

    // Once throttled update publishes at 22 m (< 0.65 R), latch resets to false
    harness.currentDate = harness.currentDate.addingTimeInterval(35)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos22, distanceMeters: 22)
    )
    #expect(harness.client.updates.count == 3)

    // Re-approaching >= 30 m 2 s later fires immediately again
    harness.currentDate = harness.currentDate.addingTimeInterval(2)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: pos31, distanceMeters: 31)
    )
    #expect(harness.client.updates.count == 4)
  }

  @Test("Reconciled inactive 1 Hz fixes skip querying ActivityKit while eligible-to-inactive still ends activities")
  func inactiveFastPathSkipsActivityKitQueriesAfterReconciliation() async throws {
    let harness = ControllerTestHarness()

    // Initial reconciliation queries ActivityKit once.
    await harness.controller.handleState(harness.makeState(status: .inactive))
    #expect(harness.client.existingActivitiesCallCount == 1)

    // Subsequent 1 Hz `.inactive` fixes must short-circuit without calling `existingActivities()`.
    for _ in 0..<10 {
      harness.advanceDate(seconds: 1)
      await harness.controller.handleState(harness.makeState(status: .inactive))
    }
    #expect(harness.client.existingActivitiesCallCount == 1)
    #expect(harness.client.requests.isEmpty)
    #expect(harness.client.ends.isEmpty)

    // Arm -> starts activity, then weigh anchor (`.inactive`) -> queries & ends immediately.
    let vessel = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 40, vesselCoordinate: vessel, distanceMeters: 10)
    )
    let activeID = try #require(harness.client.requests.first?.id)

    await harness.controller.handleState(harness.makeState(status: .inactive))
    #expect(harness.client.ends.map(\.id) == [activeID])
    let queriesAfterWeigh = harness.client.existingActivitiesCallCount
    #expect(queriesAfterWeigh == 2)

    // Once back in `.inactive` with no active session, 1 Hz fixes again skip `existingActivities()`.
    for _ in 0..<10 {
      harness.advanceDate(seconds: 1)
      await harness.controller.handleState(harness.makeState(status: .inactive))
    }
    #expect(harness.client.existingActivitiesCallCount == queriesAfterWeigh)
  }

  @Test("Throttled fast-path keeps latestState fresh for heartbeat and never delays dragReason changes")
  func throttledFastPathPreservesLatestStateAndDragReasonUrgency() async throws {
    let harness = ControllerTestHarness()
    let pos10 = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: pos10, distanceMeters: 10)
    )
    await harness.settle()
    #expect(harness.client.updates.isEmpty)

    // Small 2 m move after 5 s -> skipped synchronously by fast-path, but must still update `latestState`.
    harness.advanceDate(seconds: 5)
    let pos12 = try harness.coordinate(distanceMeters: 12, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: pos12, distanceMeters: 12)
    )
    #expect(harness.client.updates.isEmpty)

    // When the 3 min heartbeat fires, it publishes the updated 12 m fix rather than the stale 10 m one.
    await harness.advance(seconds: 180)
    #expect(harness.client.updates.count == 1)
    #expect(harness.client.updates.last?.contentState.distance == Measurement(value: 12, unit: .meters))

    // Enter `.dragging(.distanceExceeded)` -> immediate publish.
    harness.advanceDate(seconds: 1)
    let pos55 = try harness.coordinate(distanceMeters: 55, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 50,
        vesselCoordinate: pos55,
        distanceMeters: 55,
        triggerReason: .distanceExceeded(
          distance: Measurement(value: 55, unit: .meters),
          radius: Measurement(value: 50, unit: .meters)
        )
      )
    )
    #expect(harness.client.updates.count == 2)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dragging(reason: .distanceExceeded))

    // Changing `dragReason` while already `.dragging` (e.g. to `.gpsSignalLost`) 1 s later must bypass throttle.
    harness.advanceDate(seconds: 1)
    await harness.controller.handleState(
      harness.makeState(
        status: .dragging,
        radiusMeters: 50,
        vesselCoordinate: pos55,
        distanceMeters: 55,
        triggerReason: .gpsSignalLost
      )
    )
    #expect(harness.client.updates.count == 3)
    #expect(harness.client.updates.last?.contentState.watchStatus == .dragging(reason: .gpsSignalLost))
  }

  @Test("Incoming state while an ActivityKit update is in flight serializes instead of bypassing via fast-path")
  func inFlightOperationDisablesSynchronousFastPathAndSerializesRecovery() async throws {
    let harness = ControllerTestHarness()
    let pos10 = try harness.coordinate(distanceMeters: 10, bearingDegrees: 0)
    await harness.controller.handleState(
      harness.makeState(status: .armed, radiusMeters: 50, vesselCoordinate: pos10, distanceMeters: 10)
    )
    #expect(harness.client.requests.count == 1)
    #expect(harness.client.updates.isEmpty)

    // Suspend the next `updateActivity` call so `pendingOperation != nil` while in flight.
    var updateEntered = false
    var resumeFirstUpdate: CheckedContinuation<Void, Never>?
    harness.client.onBeforeUpdateActivity = {
      guard !updateEntered else { return }
      updateEntered = true
      await withCheckedContinuation { continuation in
        resumeFirstUpdate = continuation
      }
    }

    // 1. Trigger an immediate `.uncertain` transition and wait until it suspends inside `updateActivity`.
    harness.advanceDate(seconds: 2)
    let firstTask = Task { @MainActor in
      await harness.controller.handleState(
        harness.makeState(
          status: .armed,
          radiusMeters: 50,
          vesselCoordinate: pos10,
          distanceMeters: 10,
          isSignalUncertain: true
        )
      )
    }
    try await waitFor { updateEntered && resumeFirstUpdate != nil }

    // 2. While `.uncertain` is still in flight (`lastPublished.signalHealth` is still `.nominal`),
    //    deliver a recovery back to `.nominal`. If the synchronous fast-path ignored `pendingOperation != nil`,
    //    this recovery would be dropped and the Live Activity would remain stuck on `.uncertain`.
    harness.advanceDate(seconds: 1)
    let secondTask = Task { @MainActor in
      await harness.controller.handleState(
        harness.makeState(
          status: .armed,
          radiusMeters: 50,
          vesselCoordinate: pos10,
          distanceMeters: 10,
          isSignalUncertain: false
        )
      )
    }
    await harness.settle()
    #expect(harness.client.updates.isEmpty)

    // 3. Release the suspended first update and verify both updates publish in strict FIFO order.
    resumeFirstUpdate?.resume()
    await firstTask.value
    await secondTask.value

    #expect(harness.client.updates.map(\.contentState.signalHealth) == [.uncertain, .nominal])
  }
}

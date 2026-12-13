//
//  ChartViewModelLifecycleTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
import Observation
@testable import Sillage

@MainActor
final class ChartViewModelLifecycleTests: XCTestCase {

  private struct Fixture {
    let chartVM: ChartViewModel
    let anchorService: AnchorService
    let waypointService: WaypointService
    let trackRecordingService: TrackRecordingService
    let positioningService: MockPositioningService
    let instrumentDampingService: InstrumentDampingService<ContinuousClock>
    let appVM: AppViewModel
  }

  private func makeFixture(autoStart: Bool) throws -> Fixture {
    let db = try DatabaseManager.inMemory()
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let waypointService = WaypointService(databaseManager: db)
    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: db,
      preferencesService: preferencesService,
      messageService: MessageService()
    )
    let chartVM = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      trackRecordingService: trackRecordingService,
      waypointService: waypointService,
      autoStart: autoStart
    )
    return Fixture(
      chartVM: chartVM,
      anchorService: anchorService,
      waypointService: waypointService,
      trackRecordingService: trackRecordingService,
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      appVM: AppViewModel(preferencesService: preferencesService)
    )
  }

  private func draft(id: String = "draft-1", latitude: CLLocationDegrees = 46.16, longitude: CLLocationDegrees = -1.15) -> Waypoint {
    Waypoint(
      id: id,
      name: "Draft",
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    )
  }

  // MARK: - 1. Pure init + stop()/start()

  func testInitIsPureAndDoesNotObserveBeforeStart() async throws {
    let fixture = try makeFixture(autoStart: false)

    fixture.waypointService.setDraftWaypoint(draft())
    // Give any (forbidden) init-time observation ample opportunity to run.
    try await Task.sleep(for: .milliseconds(150))

    XCTAssertTrue(
      fixture.chartVM.visibleWaypointVisualStates.isEmpty,
      "init must not subscribe to waypoint changes: nothing may react before start()"
    )

    fixture.chartVM.start()
    XCTAssertEqual(
      fixture.chartVM.visibleWaypointVisualStates.map(\.id),
      ["draft-1"],
      "start() must process the initial waypoint state synchronously"
    )
  }

  func testStopInvalidatesPendingObservationLoops() async throws {
    let fixture = try makeFixture(autoStart: true)
    fixture.chartVM.stop()

    fixture.waypointService.setDraftWaypoint(draft())
    try await Task.sleep(for: .milliseconds(150))

    XCTAssertTrue(
      fixture.chartVM.visibleWaypointVisualStates.isEmpty,
      "A stopped ViewModel must ignore observation callbacks still in flight"
    )
  }

  func testStopThenStartResumesWithoutDuplicatingLoops() async throws {
    let fixture = try makeFixture(autoStart: true)
    fixture.chartVM.stop()
    fixture.chartVM.start()
    fixture.chartVM.start() // Idempotent

    var events = 0
    let stream = fixture.chartVM.cameraMoveStream
    let collector = Task { @MainActor in
      for await _ in stream { events += 1 }
    }
    defer { collector.cancel() }

    fixture.waypointService.setDraftWaypoint(draft())
    try await waitFor { fixture.chartVM.visibleWaypointVisualStates.count == 1 }
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(events, 1, "A restarted ViewModel must position the draft exactly once")
  }

  // MARK: - 2. Typed track finalization stream

  func testTrackRecordingServiceEmitsFinalizedSessionOnTypedStream() async throws {
    let fixture = try makeFixture(autoStart: false)
    let service = fixture.trackRecordingService
    var received: [String] = []
    let stream = service.finalizedSessionsStream
    let collector = Task { @MainActor in
      for await sessionID in stream { received.append(sessionID) }
    }
    defer { collector.cancel() }

    service.startRecording()
    try await waitFor { fixture.positioningService.isSubscribed }
    fixture.positioningService.yieldLocation(.active(NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )))
    try await waitFor { service.state == .recording }

    let sessionID = try await service.stopRecording()
    try await waitFor { !received.isEmpty }

    XCTAssertEqual(received, [sessionID])
  }

  func testChartViewModelDisplaysTrackFinalizedAfterStart() async throws {
    let fixture = try makeFixture(autoStart: true)
    let service = fixture.trackRecordingService

    service.startRecording()
    try await waitFor { fixture.positioningService.isSubscribed }
    let start = Date()
    for (index, offset) in [0.0, 0.001, 0.002].enumerated() {
      fixture.positioningService.yieldLocation(.active(NavigationFix(
        coordinate: CLLocationCoordinate2D(latitude: 45.0 + offset, longitude: -1.0 + offset),
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: Measurement(value: 5, unit: .metersPerSecond),
        speedOverGroundAccuracy: nil,
        timestamp: start.addingTimeInterval(Double(index) * 10)
      )))
      try await Task.sleep(for: .milliseconds(30))
    }
    try await waitFor { service.state == .recording }

    let sessionID = try await service.stopRecording()
    try await waitFor { fixture.chartVM.displayedTrackSessionID == sessionID }
  }

  // MARK: - 3. Waypoint adjustment without ViewModel coupling

  func testAdjustmentDoesNotRequireDetailViewModelAndPreservesExactPrecision() async throws {
    let fixture = try makeFixture(autoStart: true)
    let exact = CLLocationCoordinate2D(latitude: 46.123456789012, longitude: -1.987654321098)
    var confirmed: CLLocationCoordinate2D?

    fixture.chartVM.startWaypointPositionAdjustment(
      initialCoordinate: exact,
      onCancel: {},
      onConfirm: { confirmed = $0 }
    )
    XCTAssertEqual(fixture.chartVM.interactionState, .pickingPosition(snapsToWaypoints: false))
    XCTAssertTrue(fixture.chartVM.interactionState.isActionConfirmationCardActive)
    XCTAssertEqual(fixture.chartVM.waypointAdjustmentSession?.initialCoordinate?.latitude, exact.latitude)

    fixture.chartVM.confirmWaypointPositionAdjustment(to: exact)
    XCTAssertEqual(confirmed?.latitude, exact.latitude)
    XCTAssertEqual(confirmed?.longitude, exact.longitude)
    XCTAssertEqual(fixture.chartVM.interactionState, .browsing)
    XCTAssertFalse(fixture.chartVM.interactionState.isActionConfirmationCardActive)
  }

  func testEditPreviewDrivesChartAndClearsWhenEditorIsDismissed() async throws {
    let fixture = try makeFixture(autoStart: true)
    let waypoint = Waypoint(
      id: "wp-1",
      name: "Persisted",
      colorHex: "#0000FF",
      coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.15)
    )
    fixture.waypointService.setEditPreview(nil)
    try await fixture.waypointService.saveWaypoint(waypoint)
    try await waitFor { fixture.chartVM.visibleWaypointVisualStates.count == 1 }

    let preview = WaypointEditPreview(
      waypointID: "wp-1",
      name: "Previewed",
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -2.75),
      colorHex: "#FF0000",
      isVisible: true
    )
    fixture.waypointService.setEditPreview(preview)
    try await waitFor { fixture.chartVM.visibleWaypointVisualStates.first?.name == "Previewed" }
    XCTAssertEqual(fixture.chartVM.visibleWaypointVisualStates.first?.coordinate.latitude, 47.5)

    fixture.waypointService.clearEditPreview(for: "wp-1")
    try await waitFor { fixture.chartVM.visibleWaypointVisualStates.first?.name == "Persisted" }
    XCTAssertEqual(fixture.chartVM.visibleWaypointVisualStates.first?.coordinate.latitude, 46.16)
  }

  // MARK: - 4. Anchor setup preview without ViewModel coupling

  func testAnchorSetupPreviewDrivesChartWithoutAnchorViewModel() async throws {
    let fixture = try makeFixture(autoStart: true)
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    // Wait until both AnchorService and InstrumentDampingService have subscribed to positioning updates.
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 2 }

    let vesselCoord = CLLocationCoordinate2D(latitude: 46.16, longitude: -1.15)
    fixture.positioningService.yieldLocation(.active(NavigationFix(
      coordinate: vesselCoord,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )))
    try await waitFor { fixture.chartVM.vesselVisualState != nil }
    XCTAssertNil(fixture.chartVM.anchorVisualState)

    // 1. Publishing a setup preview renders the setup anchor visual at vessel coordinate with preview radius
    // without invalidating `interactionState` when only the radius changes.
    @MainActor final class ObservationFlag { var triggered = false }
    let radiusOnlyFlag = ObservationFlag()
    withObservationTracking {
      _ = fixture.chartVM.interactionState
    } onChange: {
      Task { @MainActor in
        radiusOnlyFlag.triggered = true
      }
    }

    let initialRadius = Measurement<UnitLength>(value: 40, unit: .meters)
    fixture.anchorService.setSetupPreview(
      AnchorSetupPreview(
        radius: initialRadius,
        isAdjustingAnchor: false,
        isPreparingDropAnchor: false
      )
    )
    try await waitFor { fixture.chartVM.anchorVisualState?.radius == initialRadius }
    XCTAssertEqual(fixture.chartVM.anchorVisualState?.status, .setup)
    XCTAssertEqual(fixture.chartVM.anchorVisualState?.pointCoordinate.latitude, vesselCoord.latitude)
    XCTAssertEqual(fixture.chartVM.interactionState, .browsing)
    XCTAssertFalse(fixture.chartVM.interactionState.isActionConfirmationCardActive)
    XCTAssertFalse(radiusOnlyFlag.triggered, "Radius-only preview changes must not invalidate interactionState observers")

    // 2. Updating radius & enabling drop preparation updates visual state AND invalidates @Observable tracking
    let activateFlag = ObservationFlag()
    withObservationTracking {
      _ = fixture.chartVM.interactionState
    } onChange: {
      Task { @MainActor in
        activateFlag.triggered = true
      }
    }

    let updatedRadius = Measurement<UnitLength>(value: 65, unit: .meters)
    fixture.anchorService.setSetupPreview(
      AnchorSetupPreview(
        radius: updatedRadius,
        isAdjustingAnchor: false,
        isPreparingDropAnchor: true
      )
    )
    try await waitFor {
      fixture.chartVM.anchorVisualState?.radius == updatedRadius && activateFlag.triggered
    }
    XCTAssertEqual(fixture.chartVM.interactionState, .preparingDropAnchor)
    XCTAssertTrue(fixture.chartVM.interactionState.isActionConfirmationCardActive)

    // 3. Clearing the preview removes setup visuals, deactivates the confirmation card, and invalidates @Observable tracking
    let clearFlag = ObservationFlag()
    withObservationTracking {
      _ = fixture.chartVM.interactionState
    } onChange: {
      Task { @MainActor in
        clearFlag.triggered = true
      }
    }

    fixture.anchorService.setSetupPreview(nil)
    try await waitFor {
      fixture.chartVM.anchorVisualState == nil && clearFlag.triggered
    }
    XCTAssertEqual(fixture.chartVM.interactionState, .browsing)
    XCTAssertFalse(fixture.chartVM.interactionState.isActionConfirmationCardActive)
  }
}

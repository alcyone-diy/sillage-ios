//
//  ChartBackgroundPauseTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Chart Background Pause & Resume Tests")
@MainActor
struct ChartBackgroundPauseTests {

  private struct Fixture {
    let overlayVM: ChartOverlayViewModel
    let chartVM: ChartViewModel
    let positioningService: MockPositioningService
    let instrumentDampingService: InstrumentDampingService<TestClock<Duration>>
    /// Drives the damping service 1 s UI throttle and its stationary/stale watchdog: nothing moves unless a test advances it.
    let clock: TestClock<Duration>
    let preferencesService: MockPreferencesService
    let anchorService: AnchorService
    let waypointService: WaypointService
    let routeService: RouteService
    let activeNavigationService: ActiveNavigationService
  }

  private func makeFixture(autoStart: Bool = true) throws -> Fixture {
    let db = try DatabaseManager.inMemory()
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let notificationService = MockNotificationService()
    let permissionService = MockPermissionService()
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let clock = TestClock()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService, clock: clock)
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: instrumentDampingService
    )
    let chartVM = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      autoStart: autoStart
    )
    let overlayVM = ChartOverlayViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      waypointService: waypointService,
      routeService: routeService,
      routeBuilderViewModel: chartVM.routeBuilderViewModel,
      activeNavigationService: activeNavigationService,
      autoStart: autoStart
    )
    return Fixture(
      overlayVM: overlayVM,
      chartVM: chartVM,
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      clock: clock,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: waypointService,
      routeService: routeService,
      activeNavigationService: activeNavigationService
    )
  }

  private func makeFix(
    coordinate: CLLocationCoordinate2D,
    accuracyMeters: Double = 5.0,
    cogDegrees: Double? = nil,
    sogKnots: Double? = nil,
    timestamp: Date = Date()
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: cogDegrees.map { Measurement(value: $0, unit: .degrees) },
      courseOverGroundAccuracy: nil,
      speedOverGround: sogKnots.map { Measurement(value: $0, unit: .knots) },
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  // MARK: - ChartOverlayViewModel

  @Test("ChartOverlayViewModel freezes visual projections in background while domain services stay active, then refreshes synchronously on resume")
  func testOverlayPausesProjectionsAndHydratesSynchronouslyOnResume() async throws {
    let fixture = try makeFixture()
    fixture.preferencesService.isCOGVectorEnabled = true
    await fixture.routeService.start()
    fixture.instrumentDampingService.start()
    defer {
      fixture.anchorService.clear()
      fixture.instrumentDampingService.stop()
      fixture.routeService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let anchorCoord = CLLocationCoordinate2D(latitude: 46.1500, longitude: -1.1500)
    let radius = Measurement<UnitLength>(value: 30, unit: .meters)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: anchorCoord,
      accuracyMeters: 5,
      cogDegrees: 90,
      sogKnots: 4
    )))
    try await waitFor { fixture.overlayVM.vesselVisualState != nil }

    fixture.anchorService.arm(coordinate: anchorCoord, radius: radius)
    try await waitFor { fixture.overlayVM.anchorVisualState?.status == .armed }

    let frozenVessel = try #require(fixture.overlayVM.vesselVisualState)
    let frozenAccuracy = try #require(fixture.overlayVM.gpsAccuracyVisualState)
    let frozenAnchor = try #require(fixture.overlayVM.anchorVisualState)

    // Enter background: pause chart projections while keeping domain services live.
    fixture.overlayVM.pauseForBackground()

    // Simulate overnight anchor drag (active fix appends to swingHistory and triggers `.dragging`)
    // followed by a degraded accuracy fix (lifts throttle via GPS state change) + new waypoint while in background.
    // Exactly the 1 s UI throttle, on the test clock: far below any stationary timeout, so no watchdog publication.
    await fixture.clock.advance(by: .seconds(1))
    let draggedCoord = CLLocationCoordinate2D(latitude: 46.1520, longitude: -1.1500)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: draggedCoord,
      accuracyMeters: 8,
      cogDegrees: 180,
      sogKnots: 2
    )))
    try await waitFor {
      fixture.anchorService.status == .dragging
        && (fixture.anchorService.activeWatch?.swingHistory.count ?? 0) >= 1
    }

    fixture.positioningService.yieldLocation(.degraded(makeFix(
      coordinate: draggedCoord,
      accuracyMeters: 60,
      cogDegrees: 180,
      sogKnots: 2
    )))
    let backgroundWaypoint = Waypoint(
      id: "wp-bg",
      name: "Background WP",
      colorHex: "#00AAFF",
      isVisible: true,
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20)
    )
    try await fixture.waypointService.saveWaypoint(backgroundWaypoint)
    try await fixture.activeNavigationService.setDestination(waypointID: backgroundWaypoint.id)
    let backgroundRoute = try await fixture.routeService.createRoute(
      name: "Background Route",
      points: [
        RoutePoint(id: "rp-bg-1", coordinate: CLLocationCoordinate2D(latitude: 46.21, longitude: -1.21)),
        RoutePoint(id: "rp-bg-2", coordinate: CLLocationCoordinate2D(latitude: 46.22, longitude: -1.22))
      ]
    )

    // Domain services MUST have processed everything uninterrupted.
    try await waitFor {
      fixture.instrumentDampingService.state?.gpsState == .degraded
        && fixture.anchorService.status == .dragging
        && fixture.routeService.currentRoutes.contains(where: { $0.id == backgroundRoute.id })
    }
    try await Task.sleep(for: .milliseconds(50))

    // Visual states must remain completely frozen while paused in background.
    #expect(fixture.overlayVM.vesselVisualState == frozenVessel)
    #expect(fixture.overlayVM.gpsAccuracyVisualState == frozenAccuracy)
    #expect(fixture.overlayVM.anchorVisualState == frozenAnchor)
    #expect(fixture.overlayVM.visibleWaypointVisualStates.isEmpty)
    #expect(fixture.overlayVM.routeVisualStates.isEmpty)
    #expect(fixture.overlayVM.activeTargetVisualState == nil)
    #expect(fixture.overlayVM.bearingLineVisualState == nil)

    // Return to .active: synchronous full refresh BEFORE resumeFromBackground() returns (no await).
    fixture.overlayVM.resumeFromBackground()

    #expect(fixture.overlayVM.vesselVisualState?.coordinate.latitude == draggedCoord.latitude)
    #expect(fixture.overlayVM.vesselVisualState?.isDegraded == true)
    #expect(fixture.overlayVM.gpsAccuracyVisualState != frozenAccuracy)
    #expect(fixture.overlayVM.anchorVisualState?.status == .dragging)
    #expect((fixture.overlayVM.anchorVisualState?.swingCoordinates.count ?? 0) >= 1)
    #expect(fixture.overlayVM.visibleWaypointVisualStates.map(\.id) == ["wp-bg"])
    #expect(fixture.overlayVM.routeVisualStates.map(\.id) == [backgroundRoute.id])
    #expect(fixture.overlayVM.activeTargetVisualState?.visualState.id == "wp-bg")
    #expect(fixture.overlayVM.bearingLineVisualState != nil)

    // Live streaming resumes for subsequent fixes after returning to foreground
    // (`.degraded -> .active` lifts the 1 s UI throttle immediately).
    let resumedCoord = CLLocationCoordinate2D(latitude: 46.1530, longitude: -1.1500)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: resumedCoord, accuracyMeters: 4)))
    try await waitFor {
      abs((fixture.overlayVM.vesselVisualState?.coordinate.latitude ?? 0) - resumedCoord.latitude) < 1e-7
    }
    #expect(fixture.overlayVM.vesselVisualState?.isDegraded == false)
  }

  @Test("ChartOverlayViewModel pauseForBackground before start defers subscriptions until resumeFromBackground")
  func testOverlayPauseBeforeStartDefersSubscriptions() async throws {
    let fixture = try makeFixture(autoStart: false)
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let coord = CLLocationCoordinate2D(latitude: 46.16, longitude: -1.15)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: coord)))
    try await waitFor { fixture.instrumentDampingService.state != nil }

    fixture.overlayVM.pauseForBackground()
    fixture.overlayVM.start()
    #expect(fixture.overlayVM.vesselVisualState == nil)

    // Idempotent second pause and resume
    fixture.overlayVM.pauseForBackground()
    fixture.overlayVM.resumeFromBackground()
    #expect(fixture.overlayVM.vesselVisualState?.coordinate.latitude == coord.latitude)

    // Calling resumeFromBackground when not paused is a safe no-op
    fixture.overlayVM.resumeFromBackground()
    #expect(fixture.overlayVM.vesselVisualState?.coordinate.latitude == coord.latitude)
  }

  // MARK: - ChartViewModel

  @Test("ChartViewModel pauses auto-follow camera moves in background and emits a single sync move on resume")
  func testChartViewModelPausesAutoFollowAndResumesSynchronously() async throws {
    let fixture = try makeFixture()
    fixture.chartVM.trackingMode = .courseUp
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    @MainActor final class EventCollector {
      var centers: [(coordinate: CLLocationCoordinate2D, headingDegrees: Double?)] = []
    }
    let collector = EventCollector()
    let stream = fixture.chartVM.cameraMoveStream
    let streamTask = Task { @MainActor in
      for await event in stream {
        if case .center(let coordinate, _, let heading, let isAutoFollow) = event, isAutoFollow {
          collector.centers.append((coordinate, heading?.converted(to: .degrees).value))
        }
      }
    }
    defer { streamTask.cancel() }

    // Initial foreground fix produces one auto-follow center event.
    let initialCoord = CLLocationCoordinate2D(latitude: 46.1500, longitude: -1.1500)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: initialCoord,
      cogDegrees: 90,
      sogKnots: 5
    )))
    try await waitFor { collector.centers.count >= 1 }
    #expect(collector.centers.count == 1)

    // Pause for background: incoming GPS fixes must keep updating instruments but emit 0 camera events.
    fixture.chartVM.pauseForBackground()

    // Exactly the 1 s UI throttle on the test clock. Why not a real sleep: the watchdog runs on the same clock,
    // and on a loaded machine a real-time stall past the stationary timeout (~4.9 s at 6 kn under the 10 m filter)
    // published a `.stopped` state carrying the background position right after resume (a third center).
    await fixture.clock.advance(by: .seconds(1))
    let bgCoord = CLLocationCoordinate2D(latitude: 46.1600, longitude: -1.1600)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: bgCoord,
      cogDegrees: 180,
      sogKnots: 6
    )))
    try await waitFor {
      abs((fixture.instrumentDampingService.state?.coordinate?.latitude ?? 0) - bgCoord.latitude) < 1e-7
    }
    // Intentional negative wait: lets a (forbidden) background camera event reach the collector.
    try await Task.sleep(for: .milliseconds(80))

    #expect(collector.centers.count == 1, "Auto-follow must not emit camera moves while paused in background")

    // Resume from background: emits exactly ONE camera center event with the latest position (no duplicate replay).
    fixture.chartVM.resumeFromBackground()
    try await waitFor { collector.centers.count >= 2 }
    // Intentional negative wait: a replayed snapshot from the re-subscription would arrive here.
    try await Task.sleep(for: .milliseconds(80))

    #expect(collector.centers.count == 2)
    #expect(abs(collector.centers[1].coordinate.latitude - bgCoord.latitude) < 1e-7)
    #expect(collector.centers[1].headingDegrees != nil)

    // Subsequent foreground fixes resume auto-follow normally.
    await fixture.clock.advance(by: .seconds(1))
    let nextCoord = CLLocationCoordinate2D(latitude: 46.1700, longitude: -1.1700)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: nextCoord,
      cogDegrees: 200,
      sogKnots: 6
    )))
    try await waitFor { collector.centers.count >= 3 }
    #expect(collector.centers.count == 3)
    #expect(abs(collector.centers[2].coordinate.latitude - nextCoord.latitude) < 1e-7)
  }

  @Test("ChartViewModel follows a stationary watchdog publication after resume at the same position, not a replay")
  func testChartViewModelFollowsStationaryWatchdogStateAfterResume() async throws {
    // Documents the source of the extra post-resume center seen with a real clock: it is a genuine new
    // instrument state (vessel declared stopped), recentring on the unchanged position, not a second resume move.
    let fixture = try makeFixture()
    fixture.chartVM.trackingMode = .courseUp
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    @MainActor final class EventCollector {
      var centers: [CLLocationCoordinate2D] = []
    }
    let collector = EventCollector()
    let stream = fixture.chartVM.cameraMoveStream
    let streamTask = Task { @MainActor in
      for await event in stream {
        if case .center(let coordinate, _, _, let isAutoFollow) = event, isAutoFollow {
          collector.centers.append(coordinate)
        }
      }
    }
    defer { streamTask.cancel() }

    fixture.chartVM.pauseForBackground()
    let bgCoord = CLLocationCoordinate2D(latitude: 46.1600, longitude: -1.1600)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: bgCoord, cogDegrees: 180, sogKnots: 6)))
    try await waitFor { fixture.instrumentDampingService.state?.courseState == .active }

    fixture.chartVM.resumeFromBackground()
    try await waitFor { collector.centers.count >= 1 }
    #expect(collector.centers.count == 1)

    // Past the stationary timeout (10 m filter / 6 kn * 1.5 ≈ 4.9 s) once the watchdog is parked on the clock.
    try await fixture.clock.waitForSuspension()
    await fixture.clock.advance(by: .seconds(5))
    try await waitFor { fixture.instrumentDampingService.state?.courseState == .stopped }
    try await waitFor { collector.centers.count >= 2 }

    #expect(collector.centers.count == 2)
    #expect(abs(collector.centers[1].latitude - bgCoord.latitude) < 1e-7)
    #expect(abs(collector.centers[1].longitude - bgCoord.longitude) < 1e-7)
  }

  @Test("ChartViewModel resumeFromBackground does not move camera when trackingMode is free")
  func testChartViewModelResumeDoesNotMoveCameraInFreeMode() async throws {
    let fixture = try makeFixture()
    fixture.chartVM.trackingMode = .free
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    @MainActor final class EventCounter { var count = 0 }
    let counter = EventCounter()
    let stream = fixture.chartVM.cameraMoveStream
    let streamTask = Task { @MainActor in
      for await _ in stream {
        counter.count += 1
      }
    }
    defer { streamTask.cancel() }

    fixture.chartVM.pauseForBackground()
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16)
    )))
    try await waitFor { fixture.instrumentDampingService.state != nil }

    fixture.chartVM.resumeFromBackground()
    try await Task.sleep(for: .milliseconds(80))

    #expect(counter.count == 0)
  }

  @Test("ChartViewModel pauseForBackground before start defers auto-follow and anchor preview observation until resume")
  func testChartViewModelPauseBeforeStartDefersSubscriptionsAndUpdatesViewportWithoutSubscriber() async throws {
    let fixture = try makeFixture(autoStart: false)
    fixture.chartVM.trackingMode = .courseUp
    fixture.instrumentDampingService.start()
    defer {
      fixture.anchorService.clear()
      fixture.instrumentDampingService.stop()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let savedCenter = fixture.chartVM.centerCoordinate
    let vesselCoord = CLLocationCoordinate2D(latitude: 46.2500, longitude: -1.2500)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: vesselCoord,
      cogDegrees: 135,
      sogKnots: 6
    )))
    try await waitFor { fixture.instrumentDampingService.state?.smoothedCOG != nil }

    // Headless background launch order: pause BEFORE start, no MapLibreView subscribed to cameraMoveStream.
    fixture.chartVM.pauseForBackground()
    fixture.chartVM.start()
    try await Task.sleep(for: .milliseconds(50))

    #expect(fixture.chartVM.centerCoordinate.latitude == savedCenter.latitude)

    // Returning to foreground before MapLibreView mounts updates centerCoordinate and chartDirection directly
    // so `applyInitialViewportCamera` / `restoreCameraAfterStyleLoad` open at the vessel's latest position.
    fixture.chartVM.resumeFromBackground()

    #expect(abs(fixture.chartVM.centerCoordinate.latitude - vesselCoord.latitude) < 1e-7)
    #expect(abs(fixture.chartVM.centerCoordinate.longitude - vesselCoord.longitude) < 1e-7)
    #expect(abs(fixture.chartVM.chartDirection.converted(to: .degrees).value - 135.0) < 0.5)
  }

  @Test("ChartViewModel pauses and resumes anchor setup preview observation cleanly")
  func testChartViewModelPausesAndResumesAnchorPreviewObservation() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.anchorService.clear()
      fixture.overlayVM.stop()
      fixture.chartVM.stop()
    }

    // Start a measure tool so we can verify preemption when anchor preview transitions to active.
    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    fixture.chartVM.startMeasuring(from: coord)
    #expect(fixture.chartVM.measureToolViewModel.isActive)

    // Pause in background: anchor setup preview mutations must not preempt while paused.
    fixture.chartVM.pauseForBackground()
    fixture.anchorService.setSetupPreview(AnchorSetupPreview(
      radius: Measurement(value: 40, unit: .meters),
      isAdjustingAnchor: false,
      isPreparingDropAnchor: true
    ))
    try await Task.sleep(for: .milliseconds(50))
    #expect(fixture.chartVM.measureToolViewModel.isActive)

    // Resume: synchronously syncs anchor interaction phase and preempts transient measure tool.
    fixture.chartVM.resumeFromBackground()
    #expect(!fixture.chartVM.measureToolViewModel.isActive)
    #expect(fixture.chartVM.interactionState == .preparingDropAnchor)

    // Live observation continues after resume: clearing preview returns to browsing.
    fixture.anchorService.setSetupPreview(nil)
    try await waitFor { fixture.chartVM.interactionState == .browsing }
    #expect(fixture.chartVM.interactionState == .browsing)
  }
}

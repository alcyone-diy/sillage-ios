//
//  ChartOverlayViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
import Observation
@testable import Sillage

@MainActor
final class ChartOverlayViewModelTests: XCTestCase {

  private struct Fixture {
    let sut: ChartOverlayViewModel
    let positioningService: MockPositioningService
    let instrumentDampingService: InstrumentDampingService<ContinuousClock>
    let preferencesService: MockPreferencesService
    let anchorService: AnchorService
    let waypointService: WaypointService
    let activeNavigationService: ActiveNavigationService
    let routeService: RouteService
    let routeBuilderViewModel: RouteBuilderViewModel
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
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let routeBuilderViewModel = RouteBuilderViewModel()
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: instrumentDampingService
    )
    let sut = ChartOverlayViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: waypointService,
      routeService: routeService,
      routeBuilderViewModel: routeBuilderViewModel,
      activeNavigationService: activeNavigationService
    )
    if autoStart {
      sut.start()
    }
    return Fixture(
      sut: sut,
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      routeService: routeService,
      routeBuilderViewModel: routeBuilderViewModel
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

  // MARK: - Initial Hydration & GPS States

  func testStartHydratesExistingInstrumentStateSynchronously() async throws {
    let fixture = try makeFixture(autoStart: false)
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: coord)))
    try await waitFor { fixture.instrumentDampingService.state != nil }

    // Pure init: nothing hydrated before start()
    XCTAssertNil(fixture.sut.vesselVisualState)
    XCTAssertTrue(fixture.sut.isDataStale)

    // Synchronous hydration inside start() without needing to await a Task tick
    fixture.sut.start()
    XCTAssertEqual(fixture.sut.vesselVisualState?.coordinate.latitude, coord.latitude)
    XCTAssertEqual(fixture.sut.vesselVisualState?.coordinate.longitude, coord.longitude)
    XCTAssertFalse(fixture.sut.isDataStale)
    XCTAssertNotNil(fixture.sut.gpsAccuracyVisualState)
  }

  func testVesselVisualStateReflectsDegradedStaleAndLostGPSStates() async throws {
    let fixture = try makeFixture()
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)

    // 1. Degraded GPS fix
    fixture.positioningService.yieldLocation(.degraded(makeFix(coordinate: coord, accuracyMeters: 80)))
    try await waitFor { fixture.sut.vesselVisualState?.isDegraded == true }
    XCTAssertFalse(fixture.sut.isDataStale)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, false)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isDegraded, true)

    // 2. Stale fix (old timestamp flagged `.stale` by damping service)
    let oldTimestamp = Date().addingTimeInterval(-60)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: coord, timestamp: oldTimestamp)))
    try await waitFor { fixture.sut.isDataStale }
    XCTAssertTrue(fixture.sut.isDataStale)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, true)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isDegraded, false)

    // 3. Recovery to .active lifts stale flag, then .lost marks cached coordinate stale again
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: coord)))
    try await waitFor { !fixture.sut.isDataStale }
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, false)

    enum SimulatedError: Error { case lost }
    fixture.positioningService.yieldLocation(.lost(SimulatedError.lost))
    try await waitFor { fixture.sut.isDataStale }
    XCTAssertTrue(fixture.sut.isDataStale)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, true)
  }

  // MARK: - Heading Vector & Preferences Observation

  func testHeadingVectorReactsToAllCOGVectorPreferences() async throws {
    let fixture = try makeFixture()
    fixture.preferencesService.isCOGVectorEnabled = false
    fixture.preferencesService.cogVectorTimeHorizon = .oneHour
    fixture.preferencesService.isCOGVectorTicksEnabled = false
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord,
      accuracyMeters: 12,
      cogDegrees: 90,
      sogKnots: 6
    )))

    try await waitFor { fixture.sut.vesselVisualState != nil }
    XCTAssertNil(fixture.sut.headingVectorData, "Heading vector must stay nil when disabled in preferences")

    // 1. Enable COG vector
    fixture.preferencesService.isCOGVectorEnabled = true
    try await waitFor { fixture.sut.headingVectorData != nil }
    let initialVector = try XCTUnwrap(fixture.sut.headingVectorData)
    XCTAssertTrue(initialVector.majorTickCoordinates.isEmpty)
    XCTAssertTrue(initialVector.minorTickCoordinates.isEmpty)

    // 2. Change time horizon -> endpoint moves further
    fixture.preferencesService.cogVectorTimeHorizon = .sixHours
    try await waitFor { fixture.sut.headingVectorData != initialVector }
    let longerVector = try XCTUnwrap(fixture.sut.headingVectorData)
    XCTAssertNotEqual(longerVector.lineCoordinates.last, initialVector.lineCoordinates.last)

    // 3. Enable ticks -> tick marks appear
    fixture.preferencesService.isCOGVectorTicksEnabled = true
    try await waitFor { !(fixture.sut.headingVectorData?.majorTickCoordinates.isEmpty ?? true) }
    let vectorWithTicks = try XCTUnwrap(fixture.sut.headingVectorData)
    XCTAssertFalse(vectorWithTicks.majorTickCoordinates.isEmpty)
  }

  // MARK: - Waypoints, Visibility & Route Target Precedence

  func testWaypointVisibilityFilteringAndEditPreviewOverride() async throws {
    let fixture = try makeFixture()

    let visibleWP = Waypoint(
      id: "wp-visible",
      name: "Visible",
      colorHex: "#00FF00",
      isVisible: true,
      coordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10)
    )
    let hiddenWP = Waypoint(
      id: "wp-hidden",
      name: "Hidden",
      colorHex: "#FF0000",
      isVisible: false,
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20)
    )
    try await fixture.waypointService.saveWaypoint(visibleWP)
    try await fixture.waypointService.saveWaypoint(hiddenWP)

    try await waitFor { fixture.sut.visibleWaypointVisualStates.map(\.id) == ["wp-visible"] }

    // Preview temporarily reveals the hidden waypoint with edited metadata
    fixture.waypointService.setEditPreview(WaypointEditPreview(
      waypointID: hiddenWP.id,
      name: "Temporarily Shown",
      coordinate: CLLocationCoordinate2D(latitude: 46.25, longitude: -1.25),
      colorHex: "#0000FF",
      isVisible: true
    ))
    try await waitFor { fixture.sut.visibleWaypointVisualStates.count == 2 }
    let previewed = try XCTUnwrap(fixture.sut.visibleWaypointVisualStates.first { $0.id == hiddenWP.id })
    XCTAssertEqual(previewed.name, "Temporarily Shown")
    XCTAssertEqual(previewed.colorHex, "#0000FF")

    // Preview hiding the visible waypoint removes it from chart annotations
    fixture.waypointService.setEditPreview(WaypointEditPreview(
      waypointID: visibleWP.id,
      name: visibleWP.name,
      coordinate: visibleWP.coordinate,
      colorHex: visibleWP.colorHex,
      isVisible: false
    ))
    try await waitFor { fixture.sut.visibleWaypointVisualStates.isEmpty }
  }

  func testActiveGoToTargetPinsCoordinateAgainstUnsavedEditPreview() async throws {
    let fixture = try makeFixture()
    let originalCoord = CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20)
    let shiftedCoord = CLLocationCoordinate2D(latitude: 46.45, longitude: -1.55)
    let waypoint = Waypoint(
      id: "wp-goto-preview",
      name: "Boyard",
      colorHex: "#112233",
      isVisible: true,
      coordinate: originalCoord
    )
    try await fixture.waypointService.saveWaypoint(waypoint)
    try await waitFor { fixture.sut.visibleWaypointVisualStates.map(\.id) == [waypoint.id] }

    // Unsaved edit shifts coordinates before Go To is activated (e.g. iPad floating panel open).
    fixture.waypointService.setEditPreview(WaypointEditPreview(
      waypointID: waypoint.id,
      name: "Boyard Renamed",
      coordinate: shiftedCoord,
      colorHex: "#FF9500",
      isVisible: true
    ))
    try await waitFor { fixture.sut.visibleWaypointVisualStates.first?.coordinate == shiftedCoord }

    // Activating Go To must pin both activeTargetVisualState and visibleWaypointVisualStates back to the persisted
    // coordinate while still reflecting live metadata previews (name/color).
    try await fixture.activeNavigationService.setDestination(waypointID: waypoint.id)
    try await waitFor {
      fixture.sut.activeTargetVisualState?.visualState.id == waypoint.id
        && fixture.sut.visibleWaypointVisualStates.first?.coordinate == originalCoord
    }

    let activeVisual = try XCTUnwrap(fixture.sut.activeTargetVisualState?.visualState)
    XCTAssertEqual(activeVisual.coordinate, originalCoord)
    XCTAssertEqual(activeVisual.name, "Boyard Renamed")
    XCTAssertEqual(activeVisual.colorHex, "#FF9500")
    XCTAssertEqual(fixture.sut.visibleWaypointVisualStates.first?.coordinate, originalCoord)
  }

  func testBearingLineRequiresLiveCoordinateAndActiveGoToTarget() async throws {
    let fixture = try makeFixture()
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let waypoint = Waypoint(
      id: "wp-nav",
      name: "Harbor",
      colorHex: "#112233",
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20)
    )
    try await fixture.waypointService.saveWaypoint(waypoint)
    try await fixture.activeNavigationService.setDestination(waypointID: waypoint.id)

    try await waitFor { fixture.sut.activeTargetVisualState?.visualState.id == waypoint.id }
    guard case .goToWaypoint(let goToState) = fixture.sut.activeTargetVisualState else {
      XCTFail("Expected .goToWaypoint active target")
      return
    }
    XCTAssertEqual(goToState.id, waypoint.id)
    XCTAssertNil(fixture.sut.activeRouteID)
    XCTAssertNil(fixture.sut.bearingLineVisualState, "No bearing line without a live vessel fix")

    let boatCoord = CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: boatCoord)))

    try await waitFor { fixture.sut.bearingLineVisualState != nil }
    XCTAssertEqual(fixture.sut.bearingLineVisualState?.coordinates.count, 2)
    XCTAssertEqual(fixture.sut.bearingLineVisualState?.colorHex, "#112233")

    // Signal loss must hide the bearing line even while the damping service retains a cached coordinate
    enum SimulatedError: Error { case lost }
    fixture.positioningService.yieldLocation(.lost(SimulatedError.lost))
    try await waitFor { fixture.sut.isDataStale && fixture.sut.bearingLineVisualState == nil }
    XCTAssertNil(fixture.sut.bearingLineVisualState)
  }

  func testActiveRouteTargetTakesPrecedenceAndProjectsRouteColorOntoBearingLine() async throws {
    let fixture = try makeFixture()
    await fixture.routeService.start()
    await fixture.activeNavigationService.start()
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.activeNavigationService.stop()
      fixture.routeService.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let boatCoord = CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: boatCoord)))
    try await waitFor { fixture.sut.vesselVisualState != nil }

    let point1 = RoutePoint(
      id: "rp-1",
      name: "Buoy A",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    )
    let point2 = RoutePoint(
      id: "rp-2",
      name: "Buoy B",
      coordinate: CLLocationCoordinate2D(latitude: 46.25, longitude: -1.25)
    )
    let route = try await fixture.routeService.createRoute(
      name: "Approach",
      points: [point1, point2]
    )
    try await waitFor { fixture.routeService.currentRoutes.contains(where: { $0.id == route.id }) }

    try await fixture.activeNavigationService.startRoute(routeID: route.id, direction: .forward, startIndex: 0)
    try await waitFor { fixture.sut.activeTargetVisualState?.visualState.id == point1.id }

    guard case .routePoint(let target1) = fixture.sut.activeTargetVisualState else {
      XCTFail("Expected .routePoint active target")
      return
    }
    XCTAssertEqual(target1.name, "Buoy A")
    XCTAssertEqual(target1.colorHex, route.validDisplayColorHex)
    XCTAssertEqual(fixture.sut.activeRouteID, route.id)
    XCTAssertEqual(fixture.sut.bearingLineVisualState?.colorHex, route.validDisplayColorHex)
    XCTAssertEqual(fixture.sut.bearingLineVisualState?.coordinates.last, point1.coordinate)

    // Advancing to the next waypoint updates the projected route target and bearing line
    XCTAssertTrue(fixture.activeNavigationService.nextWaypoint())
    try await waitFor { fixture.sut.activeTargetVisualState?.visualState.id == point2.id }
    guard case .routePoint(let target2) = fixture.sut.activeTargetVisualState else {
      XCTFail("Expected .routePoint active target after advancing")
      return
    }
    XCTAssertEqual(target2.name, "Buoy B")
    XCTAssertEqual(fixture.sut.activeRouteID, route.id)
    XCTAssertEqual(fixture.sut.bearingLineVisualState?.coordinates.last, point2.coordinate)

    // Stopping the active route clears both `activeTargetVisualState` and `activeRouteID`
    try await fixture.activeNavigationService.stopRoute()
    try await waitFor { fixture.sut.activeTargetVisualState == nil }
    XCTAssertNil(fixture.sut.activeRouteID)
  }

  // MARK: - Anchor Projection & Cached Swing Trail

  func testAnchorVisualStateProjectsDroppedArmedDraggingAndSkipsRedundantNotificationsWhenSwingUnchanged() async throws {
    let fixture = try makeFixture()
    fixture.instrumentDampingService.start()
    defer {
      fixture.anchorService.clear()
      fixture.instrumentDampingService.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let anchorCoord = CLLocationCoordinate2D(latitude: 46.150000, longitude: -1.150000)
    let radius = Measurement<UnitLength>(value: 30, unit: .meters)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: anchorCoord)))
    try await waitFor { fixture.sut.vesselVisualState != nil }

    // 1. Dropped status
    fixture.anchorService.drop(coordinate: anchorCoord, radius: radius)
    try await waitFor { fixture.sut.anchorVisualState?.status == .dropped }
    XCTAssertEqual(fixture.sut.anchorVisualState?.radius, radius)
    XCTAssertEqual(fixture.sut.anchorVisualState?.pointCoordinate.latitude ?? 0, anchorCoord.latitude, accuracy: 1e-6)

    // 2. Armed status + seed initial swing point so sub-2 m vessel motion does not append to swingHistory
    fixture.anchorService.arm(coordinate: anchorCoord, radius: radius)
    try await waitFor { fixture.sut.anchorVisualState?.status == .armed }
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: anchorCoord)))
    do {
      try await waitFor { fixture.sut.anchorVisualState?.swingCoordinates.count == 1 }
    } catch {
      XCTFail("Step 2 failed: \(error), anchorState=\(String(describing: fixture.sut.anchorVisualState))")
      return
    }

    // 3. Sub-2 m movement (~1.67 m north: >= 1 m damping threshold so vesselVisualState updates,
    //    < 2 m swingHistory threshold): swingCoordinates buffer stays cached AND @Observable does not re-notify.
    @MainActor final class ObservationCounter { var count = 0 }
    let counter = ObservationCounter()
    withObservationTracking {
      _ = fixture.sut.anchorVisualState
    } onChange: {
      Task { @MainActor in
        counter.count += 1
      }
    }

    // Clear InstrumentDampingService's 1.0 s UI throttle window before sending the next active fix.
    try await Task.sleep(for: .milliseconds(1_050))
    let tinyMove = CLLocationCoordinate2D(latitude: 46.150015, longitude: -1.150000)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: tinyMove)))
    try await waitFor {
      abs((fixture.sut.vesselVisualState?.coordinate.latitude ?? 0) - tinyMove.latitude) < 1e-7
    }
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(fixture.sut.anchorVisualState?.swingCoordinates.count, 1)
    XCTAssertEqual(counter.count, 0, "Vessel movement without swing or status change must not re-notify anchorVisualState")

    // 4. Larger movement (> 2 m, still inside 30 m radius): ~11 m north appends a new swing point and notifies
    try await Task.sleep(for: .milliseconds(1_050))
    let insideRadiusMove = CLLocationCoordinate2D(latitude: 46.150100, longitude: -1.150000)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: insideRadiusMove)))
    try await waitFor {
      fixture.sut.anchorVisualState?.swingCoordinates.count == 2 && counter.count == 1
    }
    XCTAssertEqual(fixture.sut.anchorVisualState?.status, .armed)
    XCTAssertEqual(counter.count, 1)

    // 5. Dragging outside 30 m radius (~111 m north): transitions visual status to .dragging
    let draggingMove = CLLocationCoordinate2D(latitude: 46.151000, longitude: -1.150000)
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: draggingMove)))
    try await waitFor { fixture.sut.anchorVisualState?.status == .dragging }
    XCTAssertEqual(fixture.sut.anchorVisualState?.status, .dragging)
  }

  // MARK: - Cached Route Visual States

  func testRouteVisualStatesProjectVisibleActiveAndDraftRoutesAndPreserveBufferIdentityAcrossUnrelatedFixes() async throws {
    let fixture = try makeFixture()
    await fixture.routeService.start()
    await fixture.activeNavigationService.start()
    fixture.instrumentDampingService.start()
    defer {
      fixture.instrumentDampingService.stop()
      fixture.activeNavigationService.stop()
      fixture.routeService.stop()
    }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let p1 = RoutePoint(id: "rp-1", coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15))
    let p2 = RoutePoint(id: "rp-2", coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20))
    let p3 = RoutePoint(id: "rp-3", coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16))
    let p4 = RoutePoint(id: "rp-4", coordinate: CLLocationCoordinate2D(latitude: 46.21, longitude: -1.21))

    let visibleRoute = try await fixture.routeService.createRoute(name: "Visible", points: [p1, p2])
    let hiddenRoute = try await fixture.routeService.createRoute(name: "Hidden", points: [p3, p4])
    try await fixture.routeService.setRouteVisibility(id: hiddenRoute.id, isVisible: false)

    try await waitFor { fixture.sut.routeVisualStates.map(\.id) == [visibleRoute.id] }

    // Unrelated GPS fix must NOT replace the cached `routeVisualStates` backing buffer
    let initialAddress = fixture.sut.routeVisualStates.withUnsafeBufferPointer { $0.baseAddress }
    fixture.positioningService.yieldLocation(.active(makeFix(coordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10))))
    try await waitFor { fixture.sut.vesselVisualState != nil }
    let postFixAddress = fixture.sut.routeVisualStates.withUnsafeBufferPointer { $0.baseAddress }
    XCTAssertEqual(initialAddress, postFixAddress)

    // Activating the hidden route projects it onto the chart automatically
    try await fixture.activeNavigationService.startRoute(routeID: hiddenRoute.id, direction: .forward, startIndex: 0)
    try await waitFor { Set(fixture.sut.routeVisualStates.map(\.id)) == Set([visibleRoute.id, hiddenRoute.id]) }

    // Starting the route builder and adding draft points projects the draft route
    fixture.routeBuilderViewModel.start(routeService: fixture.routeService, onCancel: {}, onSaved: { _ in })
    fixture.routeBuilderViewModel.addPoint(at: CLLocationCoordinate2D(latitude: 46.25, longitude: -1.25))
    try await waitFor { fixture.sut.routeVisualStates.contains(where: { $0.id == RouteVisualState.draftID }) }
    XCTAssertEqual(fixture.sut.routeVisualStates.first(where: { $0.isDraft })?.coordinates.count, 1)

    // Cancelling the route builder removes the draft
    fixture.routeBuilderViewModel.cancel()
    try await waitFor { !fixture.sut.routeVisualStates.contains(where: { $0.id == RouteVisualState.draftID }) }

    // Stopping active route hides the hidden route again
    try await fixture.activeNavigationService.stopRoute()
    try await waitFor { fixture.sut.routeVisualStates.map(\.id) == [visibleRoute.id] }
  }

  func testVesselCourseAndHeadingVectorClearWhenStoppedOrGPSLost() async throws {
    let fixture = try makeFixture()
    fixture.preferencesService.isCOGVectorEnabled = true
    fixture.instrumentDampingService.start()
    defer { fixture.instrumentDampingService.stop() }
    try await waitFor { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)

    // 1. Moving vessel: directional cursor course and COG vector are both populated.
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord,
      accuracyMeters: 5,
      cogDegrees: 245,
      sogKnots: 6
    )))
    try await waitFor {
      fixture.sut.vesselVisualState?.course != nil && fixture.sut.headingVectorData != nil
    }
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, false)

    // 2. Vessel slows below 0.5 kt (active -> stopped): cursor drops course (switches to stationary bullseye)
    //    and COG vector disappears even though smoothedSOG is still 0.3 kt.
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord,
      accuracyMeters: 5,
      cogDegrees: 245,
      sogKnots: 0.3
    )))
    try await waitFor { fixture.sut.vesselVisualState?.course == nil }
    XCTAssertNil(fixture.sut.vesselVisualState?.course)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, false)
    XCTAssertNil(fixture.sut.headingVectorData)

    // 3. Resume moving then lose GPS: cursor drops course, flags stale, and COG vector disappears.
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord,
      accuracyMeters: 5,
      cogDegrees: 245,
      sogKnots: 6
    )))
    try await waitFor {
      fixture.sut.vesselVisualState?.course != nil && fixture.sut.headingVectorData != nil
    }

    enum SimulatedError: Error { case lost }
    fixture.positioningService.yieldLocation(.lost(SimulatedError.lost))
    try await waitFor { fixture.sut.isDataStale }
    XCTAssertNil(fixture.sut.vesselVisualState?.course)
    XCTAssertEqual(fixture.sut.vesselVisualState?.isStale, true)
    XCTAssertNil(fixture.sut.headingVectorData)
  }
}

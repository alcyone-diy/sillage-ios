//
//  ChartViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Testing
import UIKit
@testable import Sillage

@MainActor
@Suite("ChartViewModel Camera & Tracking Tests")
struct ChartViewModelTests {

  // MARK: - Centering, Framing & Region Throttling

  @Test("centerOnUserLocation centers on the latest vessel fix while preserving current zoom")
  func centerOnUserLocationPreservesZoom() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture(startDamping: true)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    let expectedCoord = CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522)
    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: expectedCoord))
    )
    try await waitUntil { fixture.instrumentDampingService.state?.coordinate != nil }

    let eventTask = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.centerOnUserLocation()

    let receivedEvent = await eventTask.value
    guard case .center(let coordinate, let zoom, _, _) = receivedEvent else {
      Issue.record("Expected CameraMoveEvent.center event but got \(String(describing: receivedEvent))")
      return
    }
    #expect(abs(coordinate.latitude - expectedCoord.latitude) < 0.0001)
    #expect(abs(coordinate.longitude - expectedCoord.longitude) < 0.0001)
    #expect(zoom == nil)
  }

  @Test("throttledUpdateCenterCoordinate applies trailing-edge throttling and sub-meter threshold")
  func throttledUpdateCenterCoordinateAppliesTrailingEdgeThrottlingAndThreshold() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    let initialCenter = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.updateCenterCoordinateImmediately(initialCenter)
    #expect(viewModel.centerCoordinate.latitude == 47.0)

    // 1. Movement smaller than 1.0 m threshold via throttled update
    let tinyShift = CLLocationCoordinate2D(latitude: 47.000001, longitude: -3.0) // ~0.1 m
    viewModel.throttledUpdateCenterCoordinate(tinyShift)

    try await Task.sleep(for: AppConstants.Map.regionThrottleInterval + .milliseconds(150))
    #expect(viewModel.centerCoordinate.latitude == 47.0)

    // 2. Trailing-edge throttle: multiple rapid updates during throttle sleep window
    let firstShift = CLLocationCoordinate2D(latitude: 47.01, longitude: -3.0) // ~1.1 km
    let latestShift = CLLocationCoordinate2D(latitude: 47.05, longitude: -3.0) // ~5.5 km

    viewModel.throttledUpdateCenterCoordinate(firstShift)
    viewModel.throttledUpdateCenterCoordinate(latestShift)

    // Right after calling throttled updates, centerCoordinate is not yet updated
    #expect(viewModel.centerCoordinate.latitude == 47.0)

    try await waitUntil { viewModel.centerCoordinate.latitude == 47.05 }
    #expect(viewModel.centerCoordinate.latitude == 47.05)

    // 3. Immediate update forces exact coordinate regardless of threshold and clears pending state
    let exactShift = CLLocationCoordinate2D(latitude: 47.08, longitude: -3.0)
    viewModel.updateCenterCoordinateImmediately(exactShift)
    #expect(viewModel.centerCoordinate.latitude == 47.08)
  }

  @Test("throttledUpdateMapScaleAndZoom applies trailing-edge throttling")
  func throttledUpdateMapScaleAndZoomAppliesTrailingEdgeThrottling() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    viewModel.updateMapScaleAndZoomImmediately(metersPerPoint: 10.0, zoomLevel: 12.0)
    #expect(viewModel.mapScale?.converted(to: .meters).value == 10.0)
    #expect(viewModel.zoomLevel == 12.0)

    viewModel.throttledUpdateMapScaleAndZoom(metersPerPoint: 20.0, zoomLevel: 14.0)
    viewModel.throttledUpdateMapScaleAndZoom(metersPerPoint: 35.0, zoomLevel: 16.0)

    // Throttled update must not apply immediately
    #expect(viewModel.mapScale?.converted(to: .meters).value == 10.0)
    #expect(viewModel.zoomLevel == 12.0)

    try await waitUntil { viewModel.zoomLevel == 16.0 }
    #expect(viewModel.mapScale?.converted(to: .meters).value == 35.0)
    #expect(viewModel.zoomLevel == 16.0)
  }

  @Test("centerOnMeasurePinIfNeeded centers only when the selected pin is off-screen, preserving zoom")
  func centerOnMeasurePinIfNeededWhenOffScreenCentersWithPreservedZoom() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    let pinACoord = CLLocationCoordinate2D(latitude: 48.0, longitude: -4.0)
    let pinBCoord = CLLocationCoordinate2D(latitude: 49.0, longitude: -3.0)
    viewModel.measureToolViewModel.start(at: pinACoord, initialEnd: pinBCoord)

    // Visible bounds contain Pin A, but not Pin B
    viewModel.currentVisibleBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.5, longitude: -4.5),
      northEast: CLLocationCoordinate2D(latitude: 48.5, longitude: -3.5)
    )

    // 1. Pin A is already visible: camera must not move
    let pinAEventTask = ChartViewModelTestSupport.nextCameraMoveEventTask(
      from: viewModel.cameraMoveStream,
      timeout: .milliseconds(100)
    )
    await Task.yield()
    viewModel.centerOnMeasurePinIfNeeded(.start)
    let pinAEvent = await pinAEventTask.value
    #expect(pinAEvent == nil)

    // 2. Pin B is off-screen: camera must center with zoom preserved (nil)
    let pinBEventTask = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()
    viewModel.centerOnMeasurePinIfNeeded(.end)
    let pinBEvent = await pinBEventTask.value

    guard case .center(let coordinate, let zoom, _, _) = pinBEvent else {
      Issue.record("Expected CameraMoveEvent.center for off-screen Pin B, got \(String(describing: pinBEvent))")
      return
    }
    #expect(abs(coordinate.latitude - pinBCoord.latitude) < 0.0001)
    #expect(abs(coordinate.longitude - pinBCoord.longitude) < 0.0001)
    #expect(zoom == nil)
  }

  @Test("frame(.bounds) releases tracking mode and emits an animated fitBounds move")
  func frameEmitsFitBoundsForBoundsTarget() async {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    viewModel.trackingMode = .northUp

    let eventTask = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.5),
      northEast: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0)
    )
    viewModel.frame(.bounds(bounds), edgePadding: 32)
    let receivedEvent = await eventTask.value

    #expect(viewModel.trackingMode == .free)
    guard case .fitBounds(let emittedBounds, let padding, let animated) = receivedEvent else {
      Issue.record("Expected .fitBounds camera move event, got \(String(describing: receivedEvent))")
      return
    }
    #expect(emittedBounds == bounds)
    #expect(padding == UIEdgeInsets(top: 32, left: 32, bottom: 32, right: 32))
    #expect(animated)
  }

  @Test("frame(.center) releases tracking mode and emits a default-zoom north-up center move")
  func frameEmitsCenterForCenterTarget() async {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    viewModel.trackingMode = .courseUp

    let eventTask = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    let fallback = CLLocationCoordinate2D(latitude: -17.5, longitude: 179.9)
    viewModel.frame(.center(fallback))
    let receivedEvent = await eventTask.value

    #expect(viewModel.trackingMode == .free)
    guard case .center(let coordinate, let zoom, let heading, _) = receivedEvent else {
      Issue.record("Expected .center camera move event, got \(String(describing: receivedEvent))")
      return
    }
    #expect(abs(coordinate.latitude - fallback.latitude) < 1e-6)
    #expect(abs(coordinate.longitude - fallback.longitude) < 1e-6)
    #expect(zoom == 10.0)
    #expect(heading == nil)
  }

  // MARK: - Tracking Mode, Tolerance & Persistence

  @Test("Tracking break threshold constants match standard and Glove Mode ergonomics")
  func trackingBreakThresholdConstants() {
    #expect(AppConstants.Map.trackingBreakThreshold == 40.0)
    #expect(AppConstants.Map.trackingBreakGloveThreshold == 60.0)
  }

  @Test("chartInteractedByUser switches to free mode and preserves the previous tracking preference")
  func chartInteractedByUserSwitchesToFreeModeAndSavesPreviousMode() throws {
    let (preferencesService, cleanup) = try ChartViewModelTestSupport.makeIsolatedPreferences(
      testName: "chartInteractedByUser"
    )
    defer { cleanup() }

    let fixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    viewModel.trackingMode = .courseUp
    viewModel.chartInteractedByUser()

    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)
    #expect(preferencesService.lastMapTrackingMode == .free)
  }

  @Test("Tracking mode defaults to free on first launch and restores saved preferences on init")
  func trackingModeRestoredFromPreferencesOnInit() throws {
    let (preferencesService, cleanup) = try ChartViewModelTestSupport.makeIsolatedPreferences(
      testName: "trackingModeRestoredOnInit"
    )
    defer { cleanup() }

    // Default on first launch without saved preferences
    let defaultFixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { defaultFixture.stop() }
    #expect(defaultFixture.viewModel.trackingMode == .free)

    // Course-Up restoration
    preferencesService.lastMapTrackingMode = .courseUp
    let courseUpFixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { courseUpFixture.stop() }
    #expect(courseUpFixture.viewModel.trackingMode == .courseUp)

    // North-Up restoration
    preferencesService.lastMapTrackingMode = .northUp
    let northUpFixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { northUpFixture.stop() }
    #expect(northUpFixture.viewModel.trackingMode == .northUp)

    // Free restoration
    preferencesService.lastMapTrackingMode = .free
    let freeFixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { freeFixture.stop() }
    #expect(freeFixture.viewModel.trackingMode == .free)
  }

  @Test("toggleTrackingMode cycles North-Up, Course-Up, and restores saved mode after free panning")
  func toggleTrackingModeCyclesCorrectlyAndPersistsPreferences() throws {
    let (preferencesService, cleanup) = try ChartViewModelTestSupport.makeIsolatedPreferences(
      testName: "toggleTrackingMode"
    )
    defer { cleanup() }

    preferencesService.savedTrackingMode = .northUp
    preferencesService.lastMapTrackingMode = .northUp

    let fixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    #expect(viewModel.trackingMode == .northUp)

    // North-Up -> Course-Up
    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .courseUp)
    #expect(preferencesService.savedTrackingMode == .courseUp)
    #expect(preferencesService.lastMapTrackingMode == .courseUp)

    // User pans chart -> switches to .free while retaining saved .courseUp
    viewModel.chartInteractedByUser()
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)
    #expect(preferencesService.lastMapTrackingMode == .free)

    // Free -> restores saved mode (.courseUp)
    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .courseUp)
    #expect(preferencesService.savedTrackingMode == .courseUp)
    #expect(preferencesService.lastMapTrackingMode == .courseUp)

    // Course-Up -> North-Up
    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .northUp)
    #expect(preferencesService.savedTrackingMode == .northUp)
    #expect(preferencesService.lastMapTrackingMode == .northUp)
  }

  // MARK: - Locate & Auto-Follow Safety in Aiming / Selection Modes

  @Test("Locate during route building stays free and recenters once on the vessel without rotating")
  func toggleTrackingModeDuringRouteBuildingStaysFreeAndRecentersOnce() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .free

    let fixture = ChartViewModelTestSupport.makeClockedFixture(
      preferencesService: preferencesService,
      startDamping: true
    )
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let routeService = RouteService(databaseManager: try DatabaseManager.inMemory())

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)
    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: vesselCoord, cogDegrees: 135.0, sogKnots: 6.0))
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate != nil &&
      fixture.instrumentDampingService.state?.smoothedCOG != nil
    }

    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })
    #expect(viewModel.interactionState == .buildingRoute)

    let collector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()

    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)
    #expect(preferencesService.lastMapTrackingMode == .free)

    let event = await collector.value
    guard case .center(let coordinate, let zoom, let heading, let isAutoFollow) = event else {
      Issue.record("Expected one-shot .center event on vessel, got \(String(describing: event))")
      return
    }
    #expect(abs(coordinate.latitude - vesselCoord.latitude) < 0.0001)
    #expect(abs(coordinate.longitude - vesselCoord.longitude) < 0.0001)
    #expect(zoom == nil)
    #expect(heading == nil)
    #expect(!isAutoFollow)
  }

  @Test("Locate during position picking and anchor adjustment stays free and suppresses COG rotation")
  func toggleTrackingModeDuringPositionPickingAndAnchorAdjustmentStaysFree() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .free

    let fixture = ChartViewModelTestSupport.makeClockedFixture(
      preferencesService: preferencesService,
      startDamping: true
    )
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let anchorViewModel = AnchorViewModel(anchorService: fixture.anchorService)

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.4, longitude: -2.6)
    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: vesselCoord, cogDegrees: 135.0, sogKnots: 6.0))
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate != nil &&
      fixture.instrumentDampingService.state?.smoothedCOG != nil
    }

    // 1. Waypoint position picking
    viewModel.startWaypointPositionAdjustment(
      initialCoordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8),
      onCancel: {},
      onConfirm: { _ in }
    )
    #expect(viewModel.interactionState == .pickingPosition(snapsToWaypoints: false))

    let pickingCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)

    let pickingEvent = await pickingCollector.value
    guard case .center(let pickingCoord, let pickingZoom, let pickingHeading, let pickingAutoFollow) = pickingEvent else {
      Issue.record("Expected one-shot .center event in position picking, got \(String(describing: pickingEvent))")
      return
    }
    #expect(abs(pickingCoord.latitude - vesselCoord.latitude) < 0.0001)
    #expect(abs(pickingCoord.longitude - vesselCoord.longitude) < 0.0001)
    #expect(pickingZoom == nil)
    #expect(pickingHeading == nil)
    #expect(!pickingAutoFollow)

    viewModel.cancelWaypointPositionAdjustment()

    // 2. Anchor adjustment: settle anchorObservationTask on `.adjusting` first, then force `.courseUp`
    // to verify `toggleTrackingMode()` itself resets `trackingMode` to `.free` and suppresses COG rotation.
    viewModel.trackingMode = .courseUp
    anchorViewModel.isAdjustingAnchor = true
    try await waitUntil { viewModel.trackingMode == .free }
    #expect(viewModel.interactionState == .adjustingAnchor)

    let anchorCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.trackingMode = .courseUp
    #expect(viewModel.trackingMode == .courseUp)

    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)

    let anchorEvent = await anchorCollector.value
    guard case .center(let anchorCoord, let anchorZoom, let anchorHeading, let anchorAutoFollow) = anchorEvent else {
      Issue.record("Expected one-shot .center event in anchor adjustment, got \(String(describing: anchorEvent))")
      return
    }
    #expect(abs(anchorCoord.latitude - vesselCoord.latitude) < 0.0001)
    #expect(abs(anchorCoord.longitude - vesselCoord.longitude) < 0.0001)
    #expect(anchorZoom == nil)
    #expect(anchorHeading == nil)
    #expect(!anchorAutoFollow)
  }

  @Test("Offline region selection forces free North-Up mode and suppresses auto-follow until exited")
  func toggleTrackingModeDuringOfflineSelectionStaysFreeAndRecentersWithoutHeading() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .courseUp

    let fixture = ChartViewModelTestSupport.makeClockedFixture(
      preferencesService: preferencesService,
      startDamping: true
    )
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    #expect(viewModel.trackingMode == .courseUp)

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.3, longitude: -2.7)
    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: vesselCoord, cogDegrees: 135.0, sogKnots: 6.0))
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate != nil &&
      fixture.instrumentDampingService.state?.smoothedCOG != nil
    }

    // Entering offline selection forces .free without altering the saved preference
    viewModel.setOfflineSelectionActive(true)
    #expect(viewModel.interactionState == .selectingOfflineRegion)
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)

    // Tapping Locate during offline selection stays .free and recenters once north-up
    let collector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)

    let event = await collector.value
    guard case .center(let coordinate, let zoom, let heading, let isAutoFollow) = event else {
      Issue.record("Expected one-shot .center event during offline selection, got \(String(describing: event))")
      return
    }
    #expect(abs(coordinate.latitude - vesselCoord.latitude) < 0.0001)
    #expect(abs(coordinate.longitude - vesselCoord.longitude) < 0.0001)
    #expect(zoom == nil)
    #expect(heading == nil)
    #expect(!isAutoFollow)

    // Even if trackingMode is defensively set back to .courseUp while offline selection is active,
    // both direct centerOnUserLocation() and incoming GPS auto-follow suppress rotation and pull.
    viewModel.trackingMode = .courseUp

    let directCenterCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()
    viewModel.centerOnUserLocation()
    let directEvent = await directCenterCollector.value
    guard case .center(_, _, let directHeading, let directAutoFollow) = directEvent else {
      Issue.record("Expected .center from direct centerOnUserLocation(), got \(String(describing: directEvent))")
      return
    }
    #expect(directHeading == nil)
    #expect(!directAutoFollow)

    let autoFollowCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(
      from: viewModel.cameraMoveStream,
      timeout: .milliseconds(200)
    )
    await Task.yield()
    // Advance past InstrumentDampingService's 1 s UI throttle so the second fix emits immediately.
    await fixture.clock.advance(by: .seconds(2))
    let nextFixCoord = CLLocationCoordinate2D(latitude: 47.35, longitude: -2.65)
    fixture.positioningService.locationContinuation?.yield(
      .active(
        ChartViewModelTestSupport.makeFix(
          coordinate: nextFixCoord,
          cogDegrees: 140.0,
          sogKnots: 6.0,
          timestamp: Date().addingTimeInterval(1)
        )
      )
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate?.latitude == nextFixCoord.latitude
    }
    let autoFollowEvent = await autoFollowCollector.value
    #expect(autoFollowEvent == nil)

    // Exiting offline selection restores normal Locate tracking toggle behavior
    viewModel.trackingMode = .free
    viewModel.setOfflineSelectionActive(false)
    #expect(viewModel.interactionState == .browsing)
    viewModel.toggleTrackingMode()
    #expect(viewModel.trackingMode == .courseUp)
  }

  @Test("Auto-centering on incoming GPS is suspended while the user is moving the map and resumes afterward")
  func autoCenteringOnGPSSuspendedWhileMapIsMoving() async throws {
    let fixture = ChartViewModelTestSupport.makeClockedFixture(startDamping: true)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    viewModel.trackingMode = .northUp
    viewModel.isMapMoving = true

    let suspendedCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0)
    let suspendedCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(
      from: viewModel.cameraMoveStream,
      timeout: .milliseconds(200)
    )
    await Task.yield()

    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: suspendedCoord, cogDegrees: 90.0, sogKnots: 6.0))
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate?.latitude == suspendedCoord.latitude
    }

    let suspendedEvent = await suspendedCollector.value
    #expect(suspendedEvent == nil)

    // Once the user gesture ends, subsequent GPS fixes resume auto-centering.
    viewModel.isMapMoving = false
    let resumedCoord = CLLocationCoordinate2D(latitude: 47.02, longitude: -2.02)
    let resumedCollector = ChartViewModelTestSupport.nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()
    await fixture.clock.advance(by: .seconds(2))

    fixture.positioningService.locationContinuation?.yield(
      .active(
        ChartViewModelTestSupport.makeFix(
          coordinate: resumedCoord,
          cogDegrees: 90.0,
          sogKnots: 6.0,
          timestamp: Date().addingTimeInterval(1)
        )
      )
    )

    let resumedEvent = await resumedCollector.value
    guard case .center(let coordinate, let zoom, let heading, let isAutoFollow) = resumedEvent else {
      Issue.record("Expected auto-follow .center once isMapMoving became false, got \(String(describing: resumedEvent))")
      return
    }
    #expect(abs(coordinate.latitude - resumedCoord.latitude) < 0.0001)
    #expect(abs(coordinate.longitude - resumedCoord.longitude) < 0.0001)
    #expect(zoom == nil)
    #expect(heading == nil)
    #expect(isAutoFollow)
  }

  @Test("Auto-centering on incoming GPS is suspended while anchor position adjustment is active")
  func autoCenteringOnGPSSuspendedWhileAnchorAdjustmentIsActive() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture(startDamping: true)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let anchorViewModel = AnchorViewModel(anchorService: fixture.anchorService)

    // Start from .northUp and wait for anchorObservationTask to reset it to .free, proving the
    // `.adjusting` transition has settled before defensively forcing .northUp back on.
    viewModel.trackingMode = .northUp
    anchorViewModel.isAdjustingAnchor = true
    try await waitUntil { viewModel.trackingMode == .free }
    #expect(viewModel.interactionState == .adjustingAnchor)

    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0)
    let collector = ChartViewModelTestSupport.nextCameraMoveEventTask(
      from: viewModel.cameraMoveStream,
      timeout: .milliseconds(200)
    )
    await Task.yield()

    viewModel.trackingMode = .northUp
    viewModel.isMapMoving = false
    #expect(viewModel.trackingMode == .northUp)

    fixture.positioningService.locationContinuation?.yield(
      .active(ChartViewModelTestSupport.makeFix(coordinate: coord, cogDegrees: 90.0, sogKnots: 6.0))
    )
    try await waitUntil {
      fixture.instrumentDampingService.state?.coordinate?.latitude == coord.latitude
    }

    let receivedEvent = await collector.value
    #expect(receivedEvent == nil)
    // Confirms nothing silently reset trackingMode to .free — auto-centering was blocked by `suspendsCameraAutoFollow`.
    #expect(viewModel.trackingMode == .northUp)
  }
}

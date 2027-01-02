//
//  ChartViewModelInteractionTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
@testable import Sillage

@MainActor
@Suite("ChartViewModel Interaction & Preemption Tests")
struct ChartViewModelInteractionTests {

  // MARK: - Route Point Magnetic Placement & Waypoint Adjustment

  @Test("Route point placement forwards the snapped waypoint on confirm and clears the session")
  func routePointPlacementReceivesAttachedWaypoint() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0))
    var received: (CLLocationCoordinate2D, Waypoint?)?

    viewModel.startRoutePointPlacement(
      initialCoordinate: nil,
      title: "Place",
      onCancel: {},
      onConfirm: { received = ($0, $1) }
    )
    #expect(viewModel.waypointAdjustmentSession?.snapsToWaypoints == true)

    viewModel.confirmWaypointPositionAdjustment(to: waypoint.coordinate, snappedTo: waypoint)

    #expect(received?.1?.id == "wpt-1")
    #expect(received?.0.latitude == 46.0)
    #expect(viewModel.waypointAdjustmentSession == nil)
  }

  @Test("Route point placement without a snapped waypoint delivers nil attachment")
  func routePointPlacementWithoutAttachmentGivesNoWaypoint() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    var received: (CLLocationCoordinate2D, Waypoint?)?

    viewModel.startRoutePointPlacement(
      initialCoordinate: nil,
      title: "Place",
      onCancel: {},
      onConfirm: { received = ($0, $1) }
    )
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 45.5, longitude: -1.5))

    #expect(received != nil)
    #expect(received?.1 == nil)
  }

  @Test("Magnetic waypoint placement is active only while placing a route point")
  func magneticPlacementOnlyActiveWhilePlacingRoutePoint() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    #expect(!viewModel.interactionState.isMagneticPlacementActive)

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    #expect(viewModel.interactionState.isMagneticPlacementActive)
    viewModel.cancelWaypointPositionAdjustment()
    #expect(!viewModel.interactionState.isMagneticPlacementActive)

    // Moving a waypoint or the anchor must never be pulled onto another waypoint.
    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { _ in })
    #expect(!viewModel.interactionState.isMagneticPlacementActive)
  }

  @Test("No attached waypoint is exposed outside a route-point placement session")
  func noAttachedWaypointExposedOutsidePlacementSession() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    // A leftover identifier from a previous placement must never leak into browsing or position adjustment.
    viewModel.magneticAimWaypointID = "leftover"
    #expect(!viewModel.interactionState.isMagneticPlacementActive)
    #expect(viewModel.magneticAimWaypoint == nil)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { _ in })
    #expect(viewModel.magneticAimWaypoint == nil)
  }

  @Test("Placement sessions start and end with no magnetic aim waypoint attached")
  func placementSessionsStartAndEndWithNothingAttached() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    viewModel.magneticAimWaypointID = "stale"
    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    #expect(viewModel.magneticAimWaypointID == nil)

    viewModel.magneticAimWaypointID = "wpt"
    viewModel.cancelWaypointPositionAdjustment()
    #expect(viewModel.magneticAimWaypointID == nil)

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    viewModel.magneticAimWaypointID = "wpt"
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 46, longitude: -1))
    #expect(viewModel.magneticAimWaypointID == nil)
  }

  @Test("Magnetic aim resolves only saved waypoints")
  func magneticAimOnlyResolvesSavedWaypoints() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let savedWaypoint = Waypoint(
      id: "saved-wpt",
      name: "Phare",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    )
    try await waypointService.saveWaypoint(savedWaypoint)
    try await waitUntil { waypointService.currentWaypoints.contains { $0.id == savedWaypoint.id } }

    let fixture = ChartViewModelTestSupport.makeFixture(
      databaseManager: db,
      waypointService: waypointService
    )
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    #expect(viewModel.interactionState.isMagneticPlacementActive)

    viewModel.magneticAimWaypointID = savedWaypoint.id
    #expect(viewModel.magneticAimWaypoint?.id == savedWaypoint.id)

    // The target of a route being sailed is a snap candidate too, but it is not a saved waypoint.
    viewModel.magneticAimWaypointID = "route-point-id"
    #expect(viewModel.magneticAimWaypoint == nil)
    viewModel.magneticAimWaypointID = nil
    #expect(viewModel.magneticAimWaypoint == nil)
  }

  @Test("Plain waypoint position adjustment ignores any snapped waypoint")
  func plainPositionAdjustmentNeverSnapsToWaypoints() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    var confirmed: CLLocationCoordinate2D?

    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { confirmed = $0 })
    #expect(viewModel.waypointAdjustmentSession?.snapsToWaypoints == false)

    let other = Waypoint(id: "other", name: "Other", coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0))
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 45.0, longitude: -2.0), snappedTo: other)

    #expect(confirmed?.latitude == 45.0)
  }

  // MARK: - Interaction State & Confirmation Card

  @Test("Action confirmation card state tracks anchor adjustment, drop preparation, and offline selection")
  func actionConfirmationCardStateToggle() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let anchorViewModel = AnchorViewModel(anchorService: fixture.anchorService)

    #expect(viewModel.interactionState == .browsing)
    #expect(!viewModel.interactionState.isActionConfirmationCardActive)

    // 1. Activated via manual anchor position adjustment
    anchorViewModel.startAdjustingAnchor()
    #expect(viewModel.interactionState == .adjustingAnchor)
    #expect(viewModel.interactionState.isActionConfirmationCardActive)
    anchorViewModel.cancelAdjustAnchor()
    #expect(viewModel.interactionState == .browsing)
    #expect(!viewModel.interactionState.isActionConfirmationCardActive)

    // 2. Activated via drop anchor preparation mode
    anchorViewModel.startPreparingDropAnchor()
    #expect(viewModel.interactionState == .preparingDropAnchor)
    #expect(viewModel.interactionState.isActionConfirmationCardActive)
    anchorViewModel.cancelPreparingDropAnchor()
    #expect(viewModel.interactionState == .browsing)
    #expect(!viewModel.interactionState.isActionConfirmationCardActive)

    // 3. Derived directly from offline selection mode without view lifecycle side-effects
    let offlineState = viewModel.interactionState(isOfflineSelectionActive: true)
    #expect(offlineState == .selectingOfflineRegion)
    #expect(offlineState.isActionConfirmationCardActive)
    #expect(offlineState.activeCrosshair == nil)
    #expect(offlineState.suspendsCameraAutoFollow)
  }

  // MARK: - Measure Tool & Callout Coordination

  @Test("startMeasuring activates the measure tool with an offset end pin at a fixed screen distance")
  func startMeasuringActivatesMeasureToolAtFixedScreenDistance() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel

    let startCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.mapScale = Measurement(value: 10.0, unit: .meters)

    viewModel.startMeasuring(from: startCoord)

    #expect(viewModel.measureToolViewModel.isActive)
    #expect(viewModel.measureToolViewModel.startCoordinate?.latitude == startCoord.latitude)
    #expect(viewModel.measureToolViewModel.startCoordinate?.longitude == startCoord.longitude)
    #expect(viewModel.measureToolViewModel.endCoordinate != nil)
    #expect(viewModel.measureToolViewModel.startCoordinate != viewModel.measureToolViewModel.endCoordinate)
  }

  @Test("Measuring from a callout preserves the callout for Back and dismisses both on Close")
  func startMeasuringFromCalloutPreservesCalloutForBackAndDismissesBothOnClose() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let targetCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var restoreCalloutCount = 0
    viewModel.onRestoreCalloutRequested = {
      restoreCalloutCount += 1
    }

    // Start from an open callout (even while centering is still in flight).
    viewModel.calloutViewModel.beginAiming(at: targetCoord, waypointID: "wp-callout", needsCentering: true)
    #expect(viewModel.interactionState == .callout)

    viewModel.startMeasuring(from: targetCoord)

    #expect(viewModel.measureToolViewModel.isActive)
    #expect(viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.calloutViewModel.targetWaypointID == "wp-callout")
    #expect(viewModel.calloutViewModel.aimingCoordinate == nil)
    #expect(!viewModel.calloutViewModel.isCentering)
    #expect(viewModel.interactionState == .measuring)

    // Tapping Back pops back to the callout and requests reticle/camera restoration.
    viewModel.stopMeasuring()

    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.calloutViewModel.targetWaypointID == "wp-callout")
    #expect(viewModel.interactionState == .callout)
    #expect(restoreCalloutCount == 1)

    // Re-entering measure and tapping Close (`dismissTransientTools`) closes both tools.
    viewModel.startMeasuring(from: targetCoord)
    #expect(viewModel.interactionState == .measuring)

    viewModel.dismissTransientTools()

    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .browsing)
    #expect(restoreCalloutCount == 1)
  }

  @Test("Stopping measure when started without a callout returns to browsing without restoring a callout")
  func stopMeasuringWithoutCalloutReturnsToBrowsingWithoutRestore() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let startCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var restoreCalloutCount = 0
    viewModel.onRestoreCalloutRequested = {
      restoreCalloutCount += 1
    }

    viewModel.startMeasuring(from: startCoord)
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .measuring)

    viewModel.stopMeasuring()

    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .browsing)
    #expect(restoreCalloutCount == 0)
  }

  @Test("Restoring a callout from measure releases active tracking mode before restoring the camera")
  func stopMeasuringRestoringCalloutReleasesActiveTrackingMode() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let targetCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var trackingModeAtRestore: ChartTrackingMode?
    viewModel.onRestoreCalloutRequested = {
      trackingModeAtRestore = viewModel.trackingMode
    }

    viewModel.calloutViewModel.beginAiming(at: targetCoord, needsCentering: false)
    viewModel.startMeasuring(from: targetCoord)
    // Simulate the user tapping Locate while measuring (re-enabling course-up tracking).
    viewModel.trackingMode = .courseUp

    viewModel.stopMeasuring()

    #expect(viewModel.trackingMode == .free)
    #expect(trackingModeAtRestore == .free)
    #expect(viewModel.interactionState == .callout)
  }

  // MARK: - Transient Tool Preemption

  @Test("Starting waypoint position adjustment preempts open callout and measure tool")
  func startWaypointPositionAdjustmentPreemptsCalloutAndMeasureTool() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    #expect(viewModel.calloutViewModel.isCalloutVisible)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: coord, onCancel: {}, onConfirm: { _ in })
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .pickingPosition(snapsToWaypoints: false))

    viewModel.cancelWaypointPositionAdjustment()
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .browsing)

    viewModel.startMeasuring(from: coord)
    #expect(viewModel.measureToolViewModel.isActive)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: coord, onCancel: {}, onConfirm: { _ in })
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .pickingPosition(snapsToWaypoints: false))

    viewModel.cancelWaypointPositionAdjustment()
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .browsing)
  }

  @Test("Starting route point placement preempts open callout and measure tool")
  func startRoutePointPlacementPreemptsCalloutAndMeasureTool() {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.startRoutePointPlacement(initialCoordinate: coord, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .pickingPosition(snapsToWaypoints: true))

    viewModel.cancelWaypointPositionAdjustment()
    #expect(viewModel.interactionState == .browsing)

    viewModel.startMeasuring(from: coord)
    viewModel.startRoutePointPlacement(initialCoordinate: coord, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .pickingPosition(snapsToWaypoints: true))

    viewModel.cancelWaypointPositionAdjustment()
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .browsing)
  }

  @Test("Starting route building preempts open callout and measure tool")
  func startRouteBuildingPreemptsCalloutAndMeasureTool() throws {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let routeService = RouteService(databaseManager: try DatabaseManager.inMemory())
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .buildingRoute)

    viewModel.routeBuilderViewModel.cancel()
    #expect(!viewModel.calloutViewModel.isCalloutVisible)
    #expect(viewModel.interactionState == .browsing)

    viewModel.startMeasuring(from: coord)
    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .buildingRoute)

    viewModel.routeBuilderViewModel.cancel()
    #expect(!viewModel.measureToolViewModel.isActive)
    #expect(viewModel.interactionState == .browsing)
  }

  @Test("Anchor modes preempt open callout and measure tool, including back-to-back re-entry")
  func anchorModesPreemptCalloutAndMeasureTool() async throws {
    let fixture = ChartViewModelTestSupport.makeFixture()
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let anchorService = fixture.anchorService

    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)
    let radius = Measurement(value: 30.0, unit: UnitLength.meters)

    // 1. Entering anchor adjustment preempts an open callout and it stays dismissed after exit.
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    #expect(viewModel.interactionState == .callout)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    try await waitUntil { !viewModel.calloutViewModel.isCalloutVisible }
    #expect(viewModel.interactionState == .adjustingAnchor)

    anchorService.setSetupPreview(nil)
    try await waitUntil { viewModel.interactionState == .browsing }
    #expect(!viewModel.calloutViewModel.isCalloutVisible)

    // 2. Entering drop-anchor preparation preempts an active measure tool and it stays stopped after exit.
    viewModel.startMeasuring(from: coord)
    #expect(viewModel.interactionState == .measuring)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: false, isPreparingDropAnchor: true)
    )
    try await waitUntil { !viewModel.measureToolViewModel.isActive }
    #expect(viewModel.interactionState == .preparingDropAnchor)

    anchorService.setSetupPreview(nil)
    try await waitUntil { viewModel.interactionState == .browsing }
    #expect(!viewModel.measureToolViewModel.isActive)

    // 3. Re-entering the SAME anchor phase back-to-back (`.adjusting -> nil -> .adjusting`) without yielding
    // between `nil` and the second `.adjusting` must still observe the buffered `nil` and preempt a newly opened tool.
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    try await waitUntil { !viewModel.calloutViewModel.isCalloutVisible }

    anchorService.setSetupPreview(nil)
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    #expect(viewModel.calloutViewModel.isCalloutVisible)
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )

    try await waitUntil { !viewModel.calloutViewModel.isCalloutVisible }
    #expect(viewModel.interactionState == .adjustingAnchor)
  }

  @Test("Anchor adjustment forces free tracking while drop preparation preserves Course-Up")
  func anchorAdjustmentPhaseForcesFreeTrackingWhileDropPreparationPreservesCourseUp() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .courseUp

    let fixture = ChartViewModelTestSupport.makeFixture(preferencesService: preferencesService)
    defer { fixture.stop() }
    let viewModel = fixture.viewModel
    let anchorService = fixture.anchorService

    let radius = Measurement(value: 30.0, unit: UnitLength.meters)
    #expect(viewModel.trackingMode == .courseUp)

    // Drop-anchor preparation keeps vessel tracking active (no crosshair).
    // Open a transient callout and wait for dismissal to confirm `anchorObservationTask` processed `.preparingDrop`.
    viewModel.calloutViewModel.beginAiming(at: CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8), needsCentering: false)
    #expect(viewModel.calloutViewModel.isCalloutVisible)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: false, isPreparingDropAnchor: true)
    )
    try await waitUntil { !viewModel.calloutViewModel.isCalloutVisible }
    #expect(viewModel.interactionState == .preparingDropAnchor)
    #expect(viewModel.trackingMode == .courseUp)

    // Entering anchor adjustment must force `.free` defensively without overwriting the saved preference.
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    try await waitUntil { viewModel.interactionState == .adjustingAnchor && viewModel.trackingMode == .free }
    #expect(viewModel.trackingMode == .free)
    #expect(preferencesService.savedTrackingMode == .courseUp)
  }
}

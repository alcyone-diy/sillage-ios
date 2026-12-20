//
//  ChartInteractionStateTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

@Suite("ChartInteractionState Tests")
struct ChartInteractionStateTests {

  @Test("Default state with no active modes resolves to browsing with no restrictions")
  func browsingDefaults() {
    let state = ChartInteractionState.resolve()
    #expect(state == .browsing)
    #expect(state.isActionConfirmationCardActive == false)
    #expect(state.activeCrosshair == nil)
    #expect(state.suspendsCameraAutoFollow == false)
    #expect(state.suspendsTrackingSnapBack == false)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Callout mode anchors zoom at 40% reticle and prevents tracking snap-back without showing a confirmation card")
  func calloutRules() {
    let state = ChartInteractionState.resolve(isCalloutVisible: true)
    #expect(state == .callout)
    #expect(state.isActionConfirmationCardActive == false)
    #expect(state.activeCrosshair == .calloutAiming)
    #expect(state.activeCrosshair?.yFraction == AppConstants.Map.aimingCrosshairYFraction)
    #expect(state.suspendsCameraAutoFollow == false)
    #expect(state.suspendsTrackingSnapBack == true)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Measure tool takes precedence over callout and disables callout crosshair anchoring")
  func measuringPrecedenceOverCallout() {
    let state = ChartInteractionState.resolve(isMeasuring: true, isCalloutVisible: true)
    #expect(state == .measuring)
    #expect(state.isActionConfirmationCardActive == false)
    #expect(state.activeCrosshair == nil)
    #expect(state.suspendsCameraAutoFollow == false)
    #expect(state.suspendsTrackingSnapBack == false)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Offline region selection activates confirmation card focus mode and suspends auto-follow without crosshair")
  func offlineSelectionRules() {
    let state = ChartInteractionState.resolve(
      isOfflineSelectionActive: true,
      isCalloutVisible: true
    )
    #expect(state == .selectingOfflineRegion)
    #expect(state.isActionConfirmationCardActive == true)
    #expect(state.activeCrosshair == nil)
    #expect(state.suspendsCameraAutoFollow == true)
    #expect(state.suspendsTrackingSnapBack == true)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Anchor adjustment activates confirmation card, 50% crosshair, and camera auto-follow suspension without magnetic snap")
  func adjustingAnchorRules() {
    let state = ChartInteractionState.resolve(isAdjustingAnchor: true)
    #expect(state == .adjustingAnchor)
    #expect(state.isActionConfirmationCardActive == true)
    #expect(state.activeCrosshair == .positionPicker)
    #expect(state.activeCrosshair?.yFraction == AppConstants.Map.positionPickerCrosshairYFraction)
    #expect(state.suspendsCameraAutoFollow == true)
    #expect(state.suspendsTrackingSnapBack == true)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Drop anchor preparation activates confirmation card and 50% zoom anchor while keeping vessel auto-follow live")
  func preparingDropAnchorRules() {
    let state = ChartInteractionState.resolve(isPreparingDropAnchor: true)
    #expect(state == .preparingDropAnchor)
    #expect(state.isActionConfirmationCardActive == true)
    #expect(state.activeCrosshair == .positionPicker)
    #expect(state.activeCrosshair?.yFraction == AppConstants.Map.positionPickerCrosshairYFraction)
    #expect(state.suspendsCameraAutoFollow == false)
    #expect(state.suspendsTrackingSnapBack == false)
    #expect(state.isMagneticPlacementActive == false)
  }

  @Test("Position picking distinguishes plain waypoint moves from magnetic route point placement")
  func pickingPositionRules() {
    let plain = ChartInteractionState.resolve(
      isPickingPosition: true,
      positionPickerSnapsToWaypoints: false
    )
    #expect(plain == .pickingPosition(snapsToWaypoints: false))
    #expect(plain.isActionConfirmationCardActive == true)
    #expect(plain.activeCrosshair == .positionPicker)
    #expect(plain.suspendsCameraAutoFollow == true)
    #expect(plain.suspendsTrackingSnapBack == true)
    #expect(plain.isMagneticPlacementActive == false)

    let routePoint = ChartInteractionState.resolve(
      isPickingPosition: true,
      positionPickerSnapsToWaypoints: true
    )
    #expect(routePoint == .pickingPosition(snapsToWaypoints: true))
    #expect(routePoint.isActionConfirmationCardActive == true)
    #expect(routePoint.activeCrosshair == .positionPicker)
    #expect(routePoint.suspendsCameraAutoFollow == true)
    #expect(routePoint.suspendsTrackingSnapBack == true)
    #expect(routePoint.isMagneticPlacementActive == true)
  }

  @Test("Route builder activates confirmation card, 50% crosshair, auto-follow suspension, and magnetic placement")
  func buildingRouteRules() {
    let state = ChartInteractionState.resolve(isBuildingRoute: true)
    #expect(state == .buildingRoute)
    #expect(state.isActionConfirmationCardActive == true)
    #expect(state.activeCrosshair == .positionPicker)
    #expect(state.activeCrosshair?.yFraction == AppConstants.Map.positionPickerCrosshairYFraction)
    #expect(state.suspendsCameraAutoFollow == true)
    #expect(state.suspendsTrackingSnapBack == true)
    #expect(state.isMagneticPlacementActive == true)
  }

  @Test("Priority order resolves deterministically when multiple flags are simultaneously active")
  func deterministicPriorityOrder() {
    #expect(
      ChartInteractionState.resolve(
        isAdjustingAnchor: true,
        isPreparingDropAnchor: true,
        isPickingPosition: true,
        isBuildingRoute: true,
        isOfflineSelectionActive: true,
        isMeasuring: true,
        isCalloutVisible: true
      ) == .adjustingAnchor
    )
    #expect(
      ChartInteractionState.resolve(
        isPreparingDropAnchor: true,
        isPickingPosition: true,
        isBuildingRoute: true,
        isOfflineSelectionActive: true,
        isMeasuring: true,
        isCalloutVisible: true
      ) == .preparingDropAnchor
    )
    #expect(
      ChartInteractionState.resolve(
        isPickingPosition: true,
        positionPickerSnapsToWaypoints: true,
        isBuildingRoute: true,
        isOfflineSelectionActive: true,
        isMeasuring: true,
        isCalloutVisible: true
      ) == .pickingPosition(snapsToWaypoints: true)
    )
    #expect(
      ChartInteractionState.resolve(
        isBuildingRoute: true,
        isOfflineSelectionActive: true,
        isMeasuring: true,
        isCalloutVisible: true
      ) == .buildingRoute
    )
    #expect(
      ChartInteractionState.resolve(
        isOfflineSelectionActive: true,
        isMeasuring: true,
        isCalloutVisible: true
      ) == .selectingOfflineRegion
    )
  }
}

//
//  PositionAdjustmentSessionTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
struct PositionAdjustmentSessionTests {

  // MARK: - MainPresentationPolicy Draft Sheet Presentation Guards

  @Test
  func canPresentDraftSheetAllowsBrowsingWithoutActiveAlert() {
    #expect(
      MainPresentationPolicy.canPresentDraftSheet(
        activePanel: .none,
        anchorStatus: .armed,
        isAnchorAlertSilenced: false
      )
    )
    #expect(
      MainPresentationPolicy.canPresentDraftSheet(
        activePanel: .none,
        anchorStatus: .inactive,
        isAnchorAlertSilenced: false
      )
    )
  }

  @Test
  func canPresentDraftSheetBlocksWhenPanelIsOpenOrDraggingAlertIsUnsilenced() {
    #expect(
      !MainPresentationPolicy.canPresentDraftSheet(
        activePanel: .command,
        anchorStatus: .inactive,
        isAnchorAlertSilenced: false
      )
    )
    #expect(
      !MainPresentationPolicy.canPresentDraftSheet(
        activePanel: .none,
        anchorStatus: .alarm(reason: .gpsSignalLost),
        isAnchorAlertSilenced: false
      )
    )
  }

  @Test
  func canPresentDraftSheetAllowsSilencedDraggingAnchorWhileUsingChart() {
    #expect(
      MainPresentationPolicy.canPresentDraftSheet(
        activePanel: .none,
        anchorStatus: .alarm(reason: .gpsSignalLost),
        isAnchorAlertSilenced: true
      )
    )
  }

  @Test
  func clearOrphanedDraftSheetClearsDraftAndMatchingActiveViewModel() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let item = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Waypoint 1"
    )
    let draftVM = appVM.prepareWaypointDraftViewModel(for: item, waypointService: waypointService)
    #expect(waypointService.draftWaypoint != nil)

    MainPresentationPolicy.clearOrphanedDraftSheet(draftViewModel: draftVM, appVM: appVM)

    #expect(waypointService.draftWaypoint == nil)
    #expect(appVM.activeWaypointDetailViewModel == nil)
  }

  @Test
  func clearOrphanedDraftSheetPreservesNewerActiveViewModel() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let oldItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Waypoint 1"
    )
    let newItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -3.1),
      defaultName: "Waypoint 2"
    )
    let oldVM = appVM.prepareWaypointDraftViewModel(for: oldItem, waypointService: waypointService)
    let newVM = appVM.prepareWaypointDraftViewModel(for: newItem, waypointService: waypointService)

    MainPresentationPolicy.clearOrphanedDraftSheet(draftViewModel: oldVM, appVM: appVM)

    #expect(appVM.activeWaypointDetailViewModel === newVM)
  }

  // MARK: - CommandPanelView Waypoint Draft Guards

  @Test
  func isSuspendedOnWaypointDraftMatchesExactDraftIDOnlyWhenSuspended() {
    let panelManager = PanelManagerViewModel()
    let targetItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Waypoint 1"
    )
    let otherItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -3.1),
      defaultName: "Waypoint 2"
    )

    panelManager.openPanel(.command)
    panelManager.commandPath = [.waypoints, .waypointDraft(targetItem)]
    #expect(!CommandPanelView.isSuspendedOnWaypointDraft(panelManager, draftItemID: targetItem.id))

    panelManager.suspendPanel()
    #expect(CommandPanelView.isSuspendedOnWaypointDraft(panelManager, draftItemID: targetItem.id))
    #expect(!CommandPanelView.isSuspendedOnWaypointDraft(panelManager, draftItemID: otherItem.id))

    panelManager.openAnchorAlarmPanel()
    #expect(!CommandPanelView.isSuspendedOnWaypointDraft(panelManager, draftItemID: targetItem.id))
  }

  @Test
  func clearOrphanedDraftSessionRemovesOnlyMatchingDraftDestinationAndClearsState() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let panelManager = PanelManagerViewModel()

    let orphanedItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Waypoint 1"
    )
    let otherItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -3.1),
      defaultName: "Waypoint 2"
    )
    let draftVM = appVM.prepareWaypointDraftViewModel(for: orphanedItem, waypointService: waypointService)
    panelManager.commandPath = [.waypoints, .waypointDraft(orphanedItem), .waypointDraft(otherItem), .anchorAlarm]

    CommandPanelView.clearOrphanedDraftSession(
      draftViewModel: draftVM,
      appViewModel: appVM,
      panelViewModel: panelManager,
      draftItemID: orphanedItem.id
    )

    #expect(waypointService.draftWaypoint == nil)
    #expect(appVM.activeWaypointDetailViewModel == nil)
    #expect(panelManager.commandPath == [.waypoints, .waypointDraft(otherItem), .anchorAlarm])
  }

  // MARK: - WaypointDetailContainer Existing Waypoint Guards

  @Test
  func isSuspendedOnWaypointDetailMatchesExactWaypointIDOnlyWhenSuspended() {
    let panelManager = PanelManagerViewModel()
    panelManager.openPanel(.command)
    panelManager.commandPath = [.waypoints, .waypointDetail("wp-1")]
    #expect(!WaypointDetailContainer.isSuspendedOnWaypointDetail(panelManager, waypointID: "wp-1"))

    panelManager.suspendPanel()
    #expect(WaypointDetailContainer.isSuspendedOnWaypointDetail(panelManager, waypointID: "wp-1"))
    #expect(!WaypointDetailContainer.isSuspendedOnWaypointDetail(panelManager, waypointID: "wp-2"))

    panelManager.closePanel()
    #expect(!WaypointDetailContainer.isSuspendedOnWaypointDetail(panelManager, waypointID: "wp-1"))
  }

  @Test
  func clearOrphanedEditSessionEndsPreviewAndClearsMatchingActiveViewModel() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let waypoint = Waypoint(
      id: "wp-1",
      name: "Buoy",
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0)
    )
    let activeNavigationService = ActiveNavigationService(
      databaseManager: dbManager,
      routeService: RouteService(databaseManager: dbManager),
      instrumentDampingService: InstrumentDampingService(positioningService: MockPositioningService())
    )
    let detailVM = WaypointDetailViewModel(
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      editingWaypoint: waypoint,
      startEditable: true
    )
    appVM.activeWaypointDetailViewModel = detailVM
    #expect(waypointService.editPreview != nil)

    WaypointDetailContainer.clearOrphanedEditSession(viewModel: detailVM, appViewModel: appVM)

    #expect(waypointService.editPreview == nil)
    #expect(appVM.activeWaypointDetailViewModel == nil)
  }
}

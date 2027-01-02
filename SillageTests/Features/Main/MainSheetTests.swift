//
//  MainSheetTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("MainSheet Presentation Resolution")
struct MainSheetTests {

  @Test
  func resolveActiveSheetReturnsNilWhenNoModalIsActive() {
    let sheet = MainPresentationPolicy.resolveActiveSheet(
      permissionGate: nil,
      waypointDraft: nil,
      isChecklistsPresented: false
    )
    #expect(sheet == nil)
  }

  @Test
  func resolveActiveSheetYieldsNilImmediatelyWhenAnchorAlertIsPresented() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: draft,
        isChecklistsPresented: true,
        isAnchorAlertPresented: true
      ) == nil
    )
  }

  @Test
  func resolveActiveSheetMapsEachIndividualModal() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: nil,
        isChecklistsPresented: false
      ) == .permissionGate(gate)
    )
    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: draft,
        isChecklistsPresented: false
      ) == .waypointDraft(draft)
    )
    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: nil,
        isChecklistsPresented: true
      ) == .activeChecklists
    )
  }

  @Test
  func resolveActiveSheetEnforcesDeterministicPriority() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: draft,
        isChecklistsPresented: true
      ) == .permissionGate(gate)
    )
    #expect(
      MainPresentationPolicy.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: draft,
        isChecklistsPresented: true
      ) == .waypointDraft(draft)
    )
  }

  @Test
  func dismissSheetClearsOnlyMatchingState() throws {
    var gate: PermissionGateType? = .location(trigger: .mapTracking)
    var draft: CoordinateWrapper? = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )
    var dismissedChecklistsCount = 0

    MainPresentationPolicy.dismissSheet(
      .permissionGate(.location(trigger: .mapTracking)),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(gate == nil)
    #expect(draft != nil)
    #expect(dismissedChecklistsCount == 0)

    let activeDraft = try #require(draft)
    MainPresentationPolicy.dismissSheet(
      .waypointDraft(activeDraft),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(draft == nil)
    #expect(dismissedChecklistsCount == 0)

    MainPresentationPolicy.dismissSheet(
      .activeChecklists,
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(dismissedChecklistsCount == 1)
  }

  @Test
  func dismissSheetIgnoresStalePermissionGateOrWaypointDraftIdentity() {
    let newerGate: PermissionGateType = .motion
    let olderGate: PermissionGateType = .location(trigger: .mapTracking)
    let newerDraft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20),
      defaultName: "Newer"
    )
    let olderDraft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Older"
    )

    var gate: PermissionGateType? = newerGate
    var draft: CoordinateWrapper? = newerDraft
    var dismissedChecklistsCount = 0

    MainPresentationPolicy.dismissSheet(
      .permissionGate(olderGate),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(gate == newerGate)

    MainPresentationPolicy.dismissSheet(
      .waypointDraft(olderDraft),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(draft == newerDraft)
    #expect(dismissedChecklistsCount == 0)
  }

  @Test
  func mainSheetIdentifiersAreDistinctAcrossCasesAndDrafts() {
    let gateA = MainSheet.permissionGate(.location(trigger: .mapTracking))
    let gateB = MainSheet.permissionGate(.motion)
    let draftA = MainSheet.waypointDraft(
      CoordinateWrapper(coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15), defaultName: "A")
    )
    let draftB = MainSheet.waypointDraft(
      CoordinateWrapper(coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15), defaultName: "B")
    )
    let checklists = MainSheet.activeChecklists

    let ids = Set([gateA.id, gateB.id, draftA.id, draftB.id, checklists.id])
    #expect(ids.count == 5)
  }

  @Test
  func commandSheetYieldsImmediatelyWhenAnchorAlertEscalatesFromSilencedDragging() {
    let gpsAlarmStatus = AnchorStatus.alarm(reason: .gpsSignalLost)
    let dragAlarmStatus = AnchorStatus.alarm(
      reason: .distanceExceeded(
        distance: Measurement(value: 60, unit: .meters),
        radius: Measurement(value: 40, unit: .meters)
      )
    )
    // 1. GPS alarm silenced (`status.isAlarm`, `isAlertSilenced == true`): alert cover hidden, Command Panel sheet allowed.
    let silencedAlertActive = MainPresentationPolicy.isAnchorAlertPresented(status: gpsAlarmStatus, isAlertSilenced: true)
    #expect(silencedAlertActive == false)
    #expect(
      MainPresentationPolicy.isCommandSheetPresented(
        isLocalSheetPresented: true,
        isAnchorAlertPresented: silencedAlertActive
      ) == true
    )

    // 2. Escalation to `.distanceExceeded` flips `isAlertSilenced` back to `false`:
    //    alert cover activates AND Command Panel sheet yields on the same render pass so UIKit never blocks the alert.
    let escalatedAlertActive = MainPresentationPolicy.isAnchorAlertPresented(status: dragAlarmStatus, isAlertSilenced: false)
    #expect(escalatedAlertActive == true)
    #expect(
      MainPresentationPolicy.isCommandSheetPresented(
        isLocalSheetPresented: true,
        isAnchorAlertPresented: escalatedAlertActive
      ) == false
    )
  }

  @Test
  func floatingCardImportAlertAndNotificationIntentsYieldWhenAnchorAlertIsActive() {
    // 1. iPad / foldable floating card unmounts immediately while `AnchorAlertView` is active.
    #expect(
      MainPresentationPolicy.isFloatingCardPresented(
        presentation: .floatingCard,
        activePanel: .command,
        isAnchorAlertPresented: false
      ) == true
    )
    #expect(
      MainPresentationPolicy.isFloatingCardPresented(
        presentation: .floatingCard,
        activePanel: .command,
        isAnchorAlertPresented: true
      ) == false
    )
    #expect(
      MainPresentationPolicy.isFloatingCardPresented(
        presentation: .nativeSheet,
        activePanel: .command,
        isAnchorAlertPresented: false
      ) == false
    )

    // 2. Root chart import alert yields immediately while `AnchorAlertView` is active.
    #expect(MainPresentationPolicy.isImportErrorAlertPresented(showImportError: true, isAnchorAlertPresented: false) == true)
    #expect(MainPresentationPolicy.isImportErrorAlertPresented(showImportError: true, isAnchorAlertPresented: true) == false)

    // 3. Notification / Live Activity deep-links (including `.barometerDrop`) never arm a panel beneath `AnchorAlertView`.
    for intent in [NotificationIntent.anchorDragging, .anchorWatch, .anchorGPSDegraded, .barometerDrop] {
      #expect(MainPresentationPolicy.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: true) == false)
      #expect(MainPresentationPolicy.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: false) == true)
    }
  }

  @Test
  func rootHUDConfirmationAndAlertsYieldImmediatelyWhenAnchorAlertIsActive() {
    let alarmStatus = AnchorStatus.alarm(
      reason: .distanceExceeded(
        distance: Measurement(value: 60, unit: .meters),
        radius: Measurement(value: 40, unit: .meters)
      )
    )
    let silencedAlertActive = MainPresentationPolicy.isAnchorAlertPresented(status: alarmStatus, isAlertSilenced: true)
    let activeAlert = MainPresentationPolicy.isAnchorAlertPresented(status: alarmStatus, isAlertSilenced: false)

    // 1. VitalTelemetryHUD reset confirmation dialog yields on the same render pass as `AnchorAlertView`.
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: false,
        isSuppressed: false
      ) == false
    )

    // 2. RouteBuilderHUD discard and save-error alerts yield on the same render pass as `AnchorAlertView`.
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: false,
        isSuppressed: false
      ) == false
    )

    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: false,
        isSuppressed: false
      ) == false
    )

    // 3. Silenced anchor alarm status capsule is visible only when an active alarm has been silenced.
    #expect(MainPresentationPolicy.isSilencedAnchorAlarmBannerVisible(status: alarmStatus, isAlertSilenced: true) == true)
    #expect(MainPresentationPolicy.isSilencedAnchorAlarmBannerVisible(status: alarmStatus, isAlertSilenced: false) == false)
    #expect(MainPresentationPolicy.isSilencedAnchorAlarmBannerVisible(status: .armed, isAlertSilenced: true) == false)
    #expect(MainPresentationPolicy.isSilencedAnchorAlarmBannerVisible(status: .inactive, isAlertSilenced: false) == false)
  }

  @Test
  func dismissRootSheetsClearsRootModalsAndOrphanedRootDraft() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let panelManager = PanelManagerViewModel()
    let checklistsVM = ChecklistOverlayViewModel()
    let item = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Draft"
    )

    var gate: PermissionGateType? = .location(trigger: .mapTracking)
    appVM.showImportError = true
    appVM.importError = .notAFile
    appVM.waypointDraft = item
    _ = appVM.prepareWaypointDraftViewModel(for: item, waypointService: waypointService)
    checklistsVM.isSheetPresented = true

    MainPresentationPolicy.dismissRootSheets(
      permissionGate: &gate,
      appViewModel: appVM,
      panelManagerViewModel: panelManager,
      checklistOverlayViewModel: checklistsVM
    )

    #expect(gate == nil)
    #expect(appVM.showImportError == false)
    #expect(appVM.importError == nil)
    #expect(appVM.waypointDraft == nil)
    #expect(appVM.activeWaypointDetailViewModel == nil)
    #expect(waypointService.draftWaypoint == nil)
    #expect(checklistsVM.isSheetPresented == false)
  }

  @Test
  func dismissRootSheetsPreservesCommandPanelOwnedDraftWhenRootDraftIsNil() throws {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let appVM = AppViewModel(preferencesService: MockPreferencesService())
    let panelManager = PanelManagerViewModel()
    let checklistsVM = ChecklistOverlayViewModel()
    let item = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Panel Draft"
    )
    let panelDraftVM = appVM.prepareWaypointDraftViewModel(for: item, waypointService: waypointService)

    var gate: PermissionGateType? = nil
    MainPresentationPolicy.dismissRootSheets(
      permissionGate: &gate,
      appViewModel: appVM,
      panelManagerViewModel: panelManager,
      checklistOverlayViewModel: checklistsVM
    )

    #expect(appVM.activeWaypointDetailViewModel === panelDraftVM)
    #expect(waypointService.draftWaypoint != nil)
  }

  @Test
  func preemptForAnchorAlertTearsDownOpenPanelRootSheetsModalsAndInteractiveHUDs() async throws {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "MainSheetTests.preempt")
    defer { isolatedDefaults.tearDown() }

    let overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    let env = AppEnvironment(overrides: overrides)
    await env.bootstrap()
    guard case .ready(let container) = env.state else {
      Issue.record("Expected AppEnvironment to reach .ready state")
      return
    }

    let panelManager = PanelManagerViewModel()
    let checklistsVM = ChecklistOverlayViewModel()
    let draftItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Anchorage"
    )

    // Arm open panel + pending permission actions + every root modal and interactive HUD.
    panelManager.openPanel(.command)
    var pendingPanelActionFired = false
    var permissionGate = panelManager.executeOrRequestPermission(
      type: .location(trigger: .mapTracking),
      in: container.permissionService,
      action: { pendingPanelActionFired = true }
    )
    #expect(permissionGate != nil)

    container.appViewModel.showImportError = true
    container.appViewModel.importError = .notAFile
    container.appViewModel.waypointDraft = draftItem
    _ = container.appViewModel.prepareWaypointDraftViewModel(for: draftItem, waypointService: container.waypointService)
    checklistsVM.isSheetPresented = true

    container.chartViewModel.startMeasuring(from: draftItem.coordinate)
    container.activeTrackViewModel.requestRecordingState(true)
    container.activeTrackViewModel.showStopConfirmation = true
    container.activeTrackViewModel.recordingError = ChartImportError.notAFile
    container.anchorViewModel.permissionGateType = .location(trigger: .anchorAlarm)
    container.anchorViewModel.startAdjustingAnchor()
    container.anchorViewModel.startPreparingDropAnchor()
    container.offlineSelectionViewModel.startNewSelection()
    var routeBuilderCancelled = false
    container.chartViewModel.routeBuilderViewModel.start(
      routeService: container.routeService,
      onCancel: { routeBuilderCancelled = true },
      onSaved: { _ in }
    )

    MainPresentationPolicy.preemptForAnchorAlert(
      permissionGate: &permissionGate,
      appViewModel: container.appViewModel,
      panelManagerViewModel: panelManager,
      chartViewModel: container.chartViewModel,
      anchorViewModel: container.anchorViewModel,
      activeTrackViewModel: container.activeTrackViewModel,
      offlineSelectionViewModel: container.offlineSelectionViewModel,
      checklistOverlayViewModel: checklistsVM
    )

    #expect(panelManager.activePanel == .none)
    #expect(panelManager.isSuspended == false)
    #expect(permissionGate == nil)
    #expect(container.appViewModel.showImportError == false)
    #expect(container.appViewModel.importError == nil)
    #expect(container.appViewModel.waypointDraft == nil)
    #expect(container.appViewModel.activeWaypointDetailViewModel == nil)
    #expect(container.waypointService.draftWaypoint == nil)
    #expect(checklistsVM.isSheetPresented == false)
    #expect(container.chartViewModel.measureToolViewModel.isActive == false)
    #expect(container.activeTrackViewModel.pendingPermissionGate == nil)
    #expect(container.activeTrackViewModel.showStopConfirmation == false)
    #expect(container.activeTrackViewModel.recordingError == nil)
    #expect(container.anchorViewModel.permissionGateType == nil)
    #expect(container.anchorViewModel.isAdjustingAnchor == false)
    #expect(container.anchorViewModel.isPreparingDropAnchor == false)
    #expect(container.offlineSelectionViewModel.isSelectionModeActive == false)
    #expect(container.chartViewModel.routeBuilderViewModel.isActive == false)
    #expect(routeBuilderCancelled == true)

    // Cancelled pending permission actions must never fire retroactively if permissions are later granted.
    panelManager.finalizePendingLocationAction()
    container.activeTrackViewModel.finalizePendingLocationAction()
    #expect(pendingPanelActionFired == false)
    #expect(container.activeTrackViewModel.state == .idle)
  }

  @Test
  func preemptForAnchorAlertClosesSuspendedPanelBeforeCancellingWaypointPositionAdjustment() async throws {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "MainSheetTests.preemptOrdering")
    defer { isolatedDefaults.tearDown() }

    let overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    let env = AppEnvironment(overrides: overrides)
    await env.bootstrap()
    guard case .ready(let container) = env.state else {
      Issue.record("Expected AppEnvironment to reach .ready state")
      return
    }

    let panelManager = PanelManagerViewModel()
    let checklistsVM = ChecklistOverlayViewModel()
    let draftItem = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: -3.0),
      defaultName: "Suspended Draft"
    )
    let draftVM = container.appViewModel.prepareWaypointDraftViewModel(
      for: draftItem,
      waypointService: container.waypointService
    )
    panelManager.openPanel(.command)
    panelManager.commandPath = [.waypoints, .waypointDraft(draftItem)]
    panelManager.suspendPanel()

    // Wire the exact production `CommandPanelView` cancellation guard: if `closePanel()` did not run
    // before `cancelWaypointPositionAdjustment()`, `onCancel` would see `isSuspended == true` and re-open the panel.
    container.chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: draftItem.coordinate,
      onCancel: { [weak draftVM, weak appVM = container.appViewModel, weak panelManager] in
        guard let draftVM, let panelManager,
              appVM?.activeWaypointDetailViewModel === draftVM,
              CommandPanelView.isSuspendedOnWaypointDraft(panelManager, draftItemID: draftItem.id) else {
          CommandPanelView.clearOrphanedDraftSession(
            draftViewModel: draftVM,
            appViewModel: appVM,
            panelViewModel: panelManager,
            draftItemID: draftItem.id
          )
          return
        }
        panelManager.resumePanel()
      },
      onConfirm: { _ in }
    )

    var permissionGate: PermissionGateType? = nil
    MainPresentationPolicy.preemptForAnchorAlert(
      permissionGate: &permissionGate,
      appViewModel: container.appViewModel,
      panelManagerViewModel: panelManager,
      chartViewModel: container.chartViewModel,
      anchorViewModel: container.anchorViewModel,
      activeTrackViewModel: container.activeTrackViewModel,
      offlineSelectionViewModel: container.offlineSelectionViewModel,
      checklistOverlayViewModel: checklistsVM
    )

    #expect(panelManager.activePanel == .none)
    #expect(panelManager.isSuspended == false)
    #expect(container.chartViewModel.waypointAdjustmentSession == nil)
    #expect(container.appViewModel.activeWaypointDetailViewModel == nil)
    #expect(container.waypointService.draftWaypoint == nil)
    #expect(!panelManager.commandPath.contains(.waypointDraft(draftItem)))
  }
}

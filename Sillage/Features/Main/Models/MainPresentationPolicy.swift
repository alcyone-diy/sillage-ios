//
//  MainPresentationPolicy.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Root-level overlay modal sheets presented by `ContentView` (excluding the iPhone portrait
/// Command Panel sheet, which lives on the inner `ZStack` with background interaction).
/// Unified behind a single `.sheet(item:)` so these mutually exclusive modals never stack or conflict.
enum MainSheet: Identifiable, Equatable {
  case permissionGate(PermissionGateType)
  case waypointDraft(CoordinateWrapper)
  case activeChecklists

  var id: String {
    switch self {
    case .permissionGate(let type):
      "permissionGate-\(type.id)"
    case .waypointDraft(let item):
      "waypointDraft-\(item.id.uuidString)"
    case .activeChecklists:
      "activeChecklists"
    }
  }
}

/// Modal arbitration and safety preemption rules for the main chart workspace.
///
/// Enforces `SAFETY_INVARIANTS.md` §1 ("Critical alert screen always wins") and §6 ("No silent draft loss across
/// panels") as pure, testable policies shared across root sheets, panels, and draft workflows.
enum MainPresentationPolicy {
  static func isAnchorAlertPresented(status: AnchorStatus, isAlertSilenced: Bool) -> Bool {
    status.isAlarm && !isAlertSilenced
  }

  static func isSilencedAnchorAlarmBannerVisible(status: AnchorStatus, isAlertSilenced: Bool) -> Bool {
    status.isAlarm && isAlertSilenced
  }

  static func isCommandSheetPresented(
    isLocalSheetPresented: Bool,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    // Yield immediately on the same render pass as the critical dragging-anchor fullScreenCover
    // so an open Command Panel sheet never blocks UIKit presentation on initial trigger or escalation.
    !isAnchorAlertPresented && isLocalSheetPresented
  }

  static func isFloatingCardPresented(
    presentation: PanelPresentation,
    activePanel: PanelManagerViewModel.ActivePanel,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    // Unmount immediately on the same render pass as `AnchorAlertView` so child sheets/alerts inside
    // `FloatingPanelCard` (which share the root `UIHostingController` on iPad) yield synchronously.
    presentation == .floatingCard && activePanel != .none && !isAnchorAlertPresented
  }

  static func isImportErrorAlertPresented(
    showImportError: Bool,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    !isAnchorAlertPresented && showImportError
  }

  static func shouldDispatchNotificationIntent(
    _ intent: NotificationIntent,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    !isAnchorAlertPresented
  }

  static func resolveActiveSheet(
    permissionGate: PermissionGateType?,
    waypointDraft: CoordinateWrapper?,
    isChecklistsPresented: Bool,
    isAnchorAlertPresented: Bool = false
  ) -> MainSheet? {
    // Yield immediately on the same render pass as the critical dragging-anchor fullScreenCover.
    guard !isAnchorAlertPresented else { return nil }
    if let gate = permissionGate {
      return .permissionGate(gate)
    }
    if let draft = waypointDraft {
      return .waypointDraft(draft)
    }
    if isChecklistsPresented {
      return .activeChecklists
    }
    return nil
  }

  static func dismissSheet(
    _ sheet: MainSheet,
    permissionGate: inout PermissionGateType?,
    waypointDraft: inout CoordinateWrapper?,
    onDismissChecklists: () -> Void
  ) {
    switch sheet {
    case .permissionGate(let gate):
      if permissionGate == gate {
        permissionGate = nil
      }
    case .waypointDraft(let item):
      if waypointDraft?.id == item.id {
        waypointDraft = nil
      }
    case .activeChecklists:
      onDismissChecklists()
    }
  }

  static func canPresentDraftSheet(
    activePanel: PanelManagerViewModel.ActivePanel,
    anchorStatus: AnchorStatus,
    isAnchorAlertSilenced: Bool
  ) -> Bool {
    activePanel == .none && !isAnchorAlertPresented(status: anchorStatus, isAlertSilenced: isAnchorAlertSilenced)
  }

  @MainActor
  static func clearOrphanedDraftSheet(
    draftViewModel: WaypointDetailViewModel,
    appVM: AppViewModel
  ) {
    draftViewModel.cancelDraft()
    if appVM.activeWaypointDetailViewModel === draftViewModel {
      appVM.activeWaypointDetailViewModel = nil
    }
  }

  /// Dismisses all root-level modal sheets and import alerts without disturbing an active Command Panel draft.
  @MainActor
  static func dismissRootSheets(
    permissionGate: inout PermissionGateType?,
    appViewModel: AppViewModel,
    panelManagerViewModel: PanelManagerViewModel,
    checklistOverlayViewModel: ChecklistOverlayViewModel
  ) {
    if permissionGate != nil {
      permissionGate = nil
      panelManagerViewModel.cancelPendingAction()
    }
    if appViewModel.showImportError {
      appViewModel.showImportError = false
      appViewModel.importError = nil
    }
    if appViewModel.waypointDraft != nil {
      appViewModel.waypointDraft = nil
      // Only clear `activeWaypointDetailViewModel` when a root draft sheet was actually active;
      // the Command Panel shares `activeWaypointDetailViewModel` for its own pushed `.waypointDraft`.
      if let draftVM = appViewModel.activeWaypointDetailViewModel, draftVM.editingWaypointID == nil {
        clearOrphanedDraftSheet(draftViewModel: draftVM, appVM: appViewModel)
      }
    }
    if checklistOverlayViewModel.isSheetPresented {
      checklistOverlayViewModel.isSheetPresented = false
    }
  }

  /// Tears down panels, root sheets, pending permission actions, and interactive chart HUDs when a critical
  /// anchor alarm activates or escalates so nothing can block `AnchorAlertView` or linger underneath once silenced.
  @MainActor
  static func preemptForAnchorAlert(
    permissionGate: inout PermissionGateType?,
    appViewModel: AppViewModel,
    panelManagerViewModel: PanelManagerViewModel,
    chartViewModel: ChartViewModel,
    anchorViewModel: AnchorViewModel,
    activeTrackViewModel: ActiveTrackViewModel,
    offlineSelectionViewModel: OfflineSelectionViewModel,
    checklistOverlayViewModel: ChecklistOverlayViewModel
  ) {
    if panelManagerViewModel.activePanel != .none || panelManagerViewModel.isSuspended {
      panelManagerViewModel.closePanel()
    }
    // Dismiss any active root sheet, callout/measure sheet, or child panel modal so none of them can block
    // the critical dragging-anchor fullScreenCover or reappear once the sailor silences the alert.
    dismissRootSheets(
      permissionGate: &permissionGate,
      appViewModel: appViewModel,
      panelManagerViewModel: panelManagerViewModel,
      checklistOverlayViewModel: checklistOverlayViewModel
    )
    chartViewModel.dismissTransientTools()
    panelManagerViewModel.cancelPendingAction()
    anchorViewModel.cancelPendingAction()
    activeTrackViewModel.cancelPendingLocationAction()
    if activeTrackViewModel.pendingPermissionGate != nil {
      activeTrackViewModel.pendingPermissionGate = nil
    }
    if activeTrackViewModel.showStopConfirmation {
      activeTrackViewModel.showStopConfirmation = false
    }
    if activeTrackViewModel.recordingError != nil {
      activeTrackViewModel.recordingError = nil
    }
    // Clear any active position picker or anchor adjustment HUD after closing the panel so it does not
    // remain as a zombie HUD once the sailor silences the dragging alert to inspect the chart.
    if chartViewModel.waypointAdjustmentSession != nil {
      chartViewModel.cancelWaypointPositionAdjustment()
    }
    if anchorViewModel.isAdjustingAnchor {
      anchorViewModel.cancelAdjustAnchor()
    }
    if anchorViewModel.isPreparingDropAnchor {
      anchorViewModel.cancelPreparingDropAnchor()
    }
    if offlineSelectionViewModel.isSelectionModeActive {
      offlineSelectionViewModel.resetSelection()
    }
    if chartViewModel.routeBuilderViewModel.isActive {
      chartViewModel.routeBuilderViewModel.cancel()
    }
  }
}

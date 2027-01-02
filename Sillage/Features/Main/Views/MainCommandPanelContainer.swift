//
//  MainCommandPanelContainer.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Hosts `CommandPanelView` inside either the iPhone native `.sheet` or the iPad/foldable `FloatingPanelCard`,
/// attaching track-recording modals at the panel presentation level.
@MainActor
struct MainCommandPanelContainer: View {
  let trackService: TrackService
  let checklistCatalogService: ChecklistCatalogService
  let checklistSessionService: ChecklistSessionService
  let isAnchorAlertActive: Bool

  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel
  @Environment(ActiveTrackViewModel.self) private var activeTrackViewModel

  var body: some View {
    Group {
      switch panelManagerViewModel.activePanel {
      case .command:
        CommandPanelView(
          trackService: trackService,
          checklistCatalogService: checklistCatalogService,
          checklistSessionService: checklistSessionService
        )
      case .none:
        EmptyView()
      }
    }
    // MARK: - Architectural Constraint
    // These specific modals MUST remain attached to this container instead of the root `ContentView`.
    // Why? In SwiftUI on iOS, if a root View presents a native `.sheet` (the Command Panel in Portrait),
    // the root UIViewController is actively presenting a modal.
    // If we then trigger a `.alert` or `.sheet` from the ROOT view, iOS (UIKit) enforces a strict rule:
    // A UIViewController can only present one modal at a time. It will forcibly dismiss the active `.sheet`
    // to present the new `.alert`.
    // By attaching these modals directly to the content of the `.sheet`, the alert is presented
    // BY the sheet's UIViewController, safely layering over it without dismissing the panel.
    .permissionGateSheet(
      item: Binding(
        get: { isAnchorAlertActive ? nil : activeTrackViewModel.pendingPermissionGate },
        set: { activeTrackViewModel.pendingPermissionGate = $0 }
      )
    ) {
      activeTrackViewModel.cancelPendingLocationAction()
    }
    .alert(
      "Stop Track Recording",
      isPresented: Binding(
        get: { !isAnchorAlertActive && activeTrackViewModel.showStopConfirmation },
        set: { activeTrackViewModel.showStopConfirmation = $0 }
      )
    ) {
      Button("Stop", role: .destructive) {
        activeTrackViewModel.confirmStopRecording()
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("Are you sure you want to stop recording this track?")
    }
  }
}

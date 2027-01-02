//
//  WaypointDraftSheetView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import OSLog
import SwiftUI

/// Root modal sheet for creating a waypoint directly from the chart, coordinating temporary dismissal
/// and safe re-presentation around crosshair position adjustment.
@MainActor
struct WaypointDraftSheetView: View {
  let item: CoordinateWrapper

  @Environment(AppViewModel.self) private var appViewModel
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel
  @Environment(AnchorViewModel.self) private var anchorViewModel

  var body: some View {
    NavigationStack {
      if let draftViewModel = appViewModel.activeWaypointDetailViewModel {
        WaypointDetailView(
          viewModel: draftViewModel,
          onModifyPositionRequested: {
            startDraftPositionAdjustment(for: draftViewModel)
          }
        )
      } else {
        Color.clear.onAppear {
          Logger.navigation.error("Waypoint draft sheet appeared without an active draft ViewModel.")
        }
      }
    }
  }

  private func startDraftPositionAdjustment(for draftViewModel: WaypointDetailViewModel) {
    // A wet-finger double tap before the sheet finishes dismissing must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let appVM = appViewModel
    let panelManager = panelManagerViewModel
    let anchorVM = anchorViewModel
    let initialCoordinate = item.coordinate
    chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: draftViewModel.currentCoordinate,
      onCancel: { [weak draftViewModel, weak appVM, weak panelManager, weak anchorVM] in
        guard let draftViewModel, let appVM else { return }
        // Do not re-present the draft sheet on top of a panel or an active dragging-anchor alert.
        guard let panelManager, let anchorVM,
              MainPresentationPolicy.canPresentDraftSheet(
                activePanel: panelManager.activePanel,
                anchorStatus: anchorVM.status,
                isAnchorAlertSilenced: anchorVM.isAlertSilenced
              ) else {
          MainPresentationPolicy.clearOrphanedDraftSheet(draftViewModel: draftViewModel, appVM: appVM)
          return
        }
        let restoreCoord = draftViewModel.currentCoordinate ?? initialCoordinate
        appVM.waypointDraft = CoordinateWrapper(
          coordinate: restoreCoord,
          defaultName: draftViewModel.name
        )
      },
      onConfirm: { [weak draftViewModel, weak appVM, weak panelManager, weak anchorVM] newCoord in
        guard let draftViewModel, let appVM else { return }
        guard let panelManager, let anchorVM,
              MainPresentationPolicy.canPresentDraftSheet(
                activePanel: panelManager.activePanel,
                anchorStatus: anchorVM.status,
                isAnchorAlertSilenced: anchorVM.isAlertSilenced
              ) else {
          MainPresentationPolicy.clearOrphanedDraftSheet(draftViewModel: draftViewModel, appVM: appVM)
          return
        }
        draftViewModel.updateCoordinate(newCoord)
        appVM.waypointDraft = CoordinateWrapper(
          coordinate: newCoord,
          defaultName: draftViewModel.name
        )
      }
    )
    appVM.waypointDraft = nil
  }
}

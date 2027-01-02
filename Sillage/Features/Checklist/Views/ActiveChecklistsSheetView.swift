//
//  ActiveChecklistsSheetView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Root modal sheet presenting ongoing checklist sessions and allowing in-place template editing
/// from the chart overlay shortcut.
@MainActor
struct ActiveChecklistsSheetView: View {
  let viewModel: ChecklistOverlayViewModel
  let catalogService: ChecklistCatalogService
  let sessionService: ChecklistSessionService

  @Environment(AppEnvironment.self) private var appEnvironment

  var body: some View {
    @Bindable var bindableViewModel = viewModel

    NavigationStack(path: $bindableViewModel.navigationPath) {
      ActiveChecklistListView(
        viewModel: viewModel,
        sessionService: sessionService
      )
      .navigationDestination(for: ChecklistOverlayDestination.self) { destination in
        switch destination {
        case .session(let payload):
          let environment = self.appEnvironment
          let overlayViewModel = self.viewModel
          ChecklistSessionView(
            payload: payload,
            catalogService: catalogService,
            sessionService: sessionService,
            locationProvider: { [weak environment] in
              environment?.lastKnownLocation
            },
            onEditTemplate: { [weak overlayViewModel] templateId in
              let editor = ChecklistOverlayDestination.templateDetail(templateId: templateId, startEditable: true)
              // A double tap (wet fingers, rough sea) must not stack two editors.
              guard overlayViewModel?.navigationPath.last != editor else { return }
              overlayViewModel?.navigationPath.append(editor)
            }
          )
        case .templateDetail(let templateId, let startEditable):
          let overlayViewModel = self.viewModel
          ChecklistTemplateDetailView(
            templateId: templateId,
            catalogService: catalogService,
            sessionService: sessionService,
            startEditable: startEditable,
            onOpenSession: { [weak overlayViewModel] session in
              guard let overlayViewModel else { return }
              let destination = ChecklistOverlayDestination.session(session)
              // Session -> Edit -> Continue goes back to the session already in the stack instead of piling up screens.
              if let index = overlayViewModel.navigationPath.lastIndex(of: destination) {
                overlayViewModel.navigationPath.removeSubrange((index + 1)...)
              } else {
                overlayViewModel.navigationPath.append(destination)
              }
            }
          )
        }
      }
    }
  }
}

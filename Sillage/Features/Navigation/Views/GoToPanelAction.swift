//
//  GoToPanelAction.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Shared Command Panel Go To workflow: confirmation when replacing an active navigation,
/// serialized `setDestination`, panel dismissal on Go To success (kept open on Stop), and error forwarding.
@MainActor
struct GoToPanelAction {
  let activeNavigationService: ActiveNavigationService
  let panelManager: PanelManagerViewModel?
  let pendingWaypointID: Binding<String?>
  let onError: @MainActor (any Error) -> Void

  @discardableResult
  func start(waypointID: String) -> Task<Void, Never>? {
    if activeNavigationService.willReplaceNavigation(forGoTo: waypointID) {
      pendingWaypointID.wrappedValue = waypointID
      return nil
    }
    return launchDestinationStart(
      waypointID: waypointID,
      replacingActiveNavigation: false
    )
  }

  @discardableResult
  func confirmReplace(waypointID: String) -> Task<Void, Never> {
    launchDestinationStart(
      waypointID: waypointID,
      replacingActiveNavigation: true
    )
  }

  @discardableResult
  func stop() -> Task<Void, Never> {
    let activeNavigationService = self.activeNavigationService
    let onError = self.onError
    return Task { @MainActor [weak activeNavigationService] in
      guard let activeNavigationService else { return }
      do {
        try await activeNavigationService.stopGoTo()
      } catch {
        onError(error)
      }
    }
  }

  private func launchDestinationStart(
    waypointID: String,
    replacingActiveNavigation: Bool
  ) -> Task<Void, Never> {
    let activeNavigationService = self.activeNavigationService
    let panelManager = self.panelManager
    let onError = self.onError
    return Task { @MainActor [weak activeNavigationService, weak panelManager] in
      guard let activeNavigationService else { return }
      do {
        // Close the panel only after setDestination succeeds; otherwise the error alert is dismissed with the panel.
        try await activeNavigationService.setDestination(
          waypointID: waypointID,
          replacingActiveNavigation: replacingActiveNavigation
        )
        panelManager?.closePanel()
      } catch {
        onError(error)
      }
    }
  }
}

extension View {
  /// Attaches the navigation replacement confirmation alert wired to `action`.
  @MainActor
  func goToPanelConfirmation(using action: GoToPanelAction) -> some View {
    replaceNavigationConfirmation(
      item: action.pendingWaypointID,
      for: .goTo
    ) { waypointID in
      action.confirmReplace(waypointID: waypointID)
    }
  }
}

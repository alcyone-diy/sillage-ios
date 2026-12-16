//
//  RouteListView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

@MainActor
struct RouteListView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(RouteService.self) private var routeService
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(ActiveNavigationService.self) private var activeNavigationService

  @State private var routeToDelete: Route?
  @State private var activeError: (any Error)?
  @State private var showStopConfirmation = false
  @State private var showSailedDeleteAlert = false

  private var screenActions: [MarineScreenAction] {
    [
      MarineScreenAction(role: .primary, title: "New Route", icon: .add) {
        startRouteBuilding()
      }
    ]
  }

  var body: some View {
    List {
      Section {
        if routeService.currentRoutes.isEmpty {
          Text("No saved routes yet")
            .foregroundStyle(.secondary)
            .marineFont(.body)
            .listRowBackground(Color.clear)
            .marineListCell()
        } else {
          ForEach(routeService.currentRoutes) { route in
            let isSailed = route.id == activeNavigationService.activeRouteID

            NavigationLink(value: PanelManagerViewModel.CommandDestination.routeDetail(route.id)) {
              RouteRowView(route: route, isSailed: isSailed)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
              if isSailed {
                // Stopping a route in progress is confirmed first, so a full swipe cannot drop the navigation.
                Button {
                  showStopConfirmation = true
                } label: {
                  Label("Stop Route", systemImage: MarineIcon.stop.rawValue)
                }
                .tint(marineTheme.colors.destructive)
              } else {
                // Opens the start screen (direction, first point, confirmation) rather than starting right away.
                Button {
                  panelManager.commandPath.append(.routeStart(route.id))
                } label: {
                  Label("Start Route…", systemImage: MarineIcon.start.rawValue)
                }
                .tint(marineTheme.colors.primary)
              }

              // Declared after Start/Stop on purpose: the first button is the one a full swipe triggers, and hiding
              // a route is secondary (reversible, no confirmation needed).
              let isShown = isSailed || route.isVisible
              Button {
                setVisibility(!route.isVisible, for: route)
              } label: {
                Label(
                  isShown ? "Hide" : "Show",
                  systemImage: (isShown ? MarineIcon.visibilityOff : MarineIcon.visibilityOn).rawValue
                )
              }
              // Hiding the route being sailed would blank the line the boat is steering along.
              .tint(isSailed ? marineTheme.colors.unavailable(marineTheme.colors.inactive) : marineTheme.colors.inactive)
              .disabled(isSailed)
            }
            // No full swipe on the sailed route: it only explains why deletion is unavailable.
            .swipeActions(edge: .trailing, allowsFullSwipe: !isSailed) {
              // Always present so the sailor finds it where expected. On the sailed route it is dimmed and, instead of
              // being disabled (which still makes the row slide away on tap), it explains why it cannot be used.
              // No destructive role in that case: it is what makes the row slide away.
              Button(role: isSailed ? nil : .destructive) {
                if isSailed {
                  showSailedDeleteAlert = true
                } else {
                  routeToDelete = route
                }
              } label: {
                Label("Delete", systemImage: MarineIcon.delete.rawValue)
              }
              .tint(isSailed ? marineTheme.colors.unavailable(marineTheme.colors.destructive) : marineTheme.colors.destructive)
            }
            .marineListCell()
          }
        }
      } header: {
        Text("Saved Routes").marineSectionHeader()
      }
    }
    .listStyle(.insetGrouped)
    .marineListBackground()
    .marineInlineTitle("Routes", icon: .route)
    .marineScreenActions(screenActions)
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .alert(
      "Delete Route?",
      isPresented: Binding(
        get: { routeToDelete != nil },
        set: { if !$0 { routeToDelete = nil } }
      ),
      presenting: routeToDelete
    ) { route in
      Button("Delete", role: .destructive) {
        delete(route)
      }
      Button("Cancel", role: .cancel) {
        routeToDelete = nil
      }
    } message: { _ in
      Text("Are you sure you want to delete this route? This action cannot be undone.")
    }
    .alert("Cannot Delete Active Route", isPresented: $showSailedDeleteAlert) {
      Button("OK", role: .cancel) { }
    } message: {
      Text("Stop the route before deleting it.")
    }
    .alert("Stop Route?", isPresented: $showStopConfirmation) {
      Button("Stop Route", role: .destructive) {
        stopActiveRoute()
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("The navigation in progress will end.")
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { activeError != nil },
        set: { if !$0 { activeError = nil } }
      ),
      presenting: activeError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
  }

  // MARK: - Actions

  /// Hands the screen over to the chart: the panel is suspended (path preserved) while the user places points,
  /// then resumed on the new route's detail, or on this list if the creation is cancelled.
  private func startRouteBuilding() {
    // A wet-finger double tap before the panel finishes suspending must not force camera mode or re-suspend.
    guard !chartViewModel.routeBuilderViewModel.isActive else { return }
    let panelManager = self.panelManager
    chartViewModel.startRouteBuilding(
      routeService: routeService,
      onCancel: { [weak panelManager] in
        panelManager?.resumePanel()
      },
      onSaved: { [weak panelManager] route in
        // Keep the saved route in DB, but only reopen and push onto the panel if it is still suspended on this list.
        guard let panelManager, panelManager.isSuspended, panelManager.commandPath.last == .routes else { return }
        panelManager.commandPath.append(.routeDetail(route.id))
        panelManager.resumePanel()
      }
    )
    panelManager.suspendPanel()
  }

  private func setVisibility(_ isVisible: Bool, for route: Route) {
    let routeService = self.routeService
    let routeID = route.id
    Task { [weak routeService] in
      do {
        try await routeService?.setRouteVisibility(id: routeID, isVisible: isVisible)
      } catch {
        activeError = error
      }
    }
  }

  private func delete(_ route: Route) {
    let routeService = self.routeService
    Task { [weak routeService] in
      do {
        try await routeService?.deleteRoute(id: route.id)
      } catch {
        activeError = error
      }
    }
  }

  private func stopActiveRoute() {
    let activeNavigationService = self.activeNavigationService
    Task { @MainActor [weak activeNavigationService] in
      do {
        try await activeNavigationService?.stopRoute()
      } catch {
        activeError = error
      }
    }
  }
}

// MARK: - Row

private struct RouteRowView: View {
  let route: Route
  let isSailed: Bool
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale

  var body: some View {
    HStack(spacing: MarineTheme.Spacing.medium) {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
        Text(route.name)
          .foregroundStyle(.primary)
          .marineFont(.body)

        Text(subtitle)
          .foregroundStyle(.secondary)
          .marineFont(.caption)
      }

      Spacer()

      // Only positive states get an icon (in progress, shown on the chart): a hidden route is the default look,
      // so it carries no marker. The sailed route is always drawn on the chart (even if flagged hidden), so the eye
      // would add nothing there.
      if isSailed {
        Image(marineIcon: .start)
          .foregroundStyle(marineTheme.colors.primary)
          .marineFont(.body)
          .accessibilityHidden(true)
      } else if route.isVisible {
        Image(marineIcon: .visibilityOn)
          .foregroundStyle(marineTheme.colors.primary)
          .marineFont(.body)
          .accessibilityHidden(true)
      }
    }
    // Combine (not a hand-built label) so any element added to the row is read by VoiceOver without further wiring.
    // The icons are hidden: their meaning is spoken as the element's value instead.
    .accessibilityElement(children: .combine)
    .accessibilityValue(accessibilityState ?? Text(verbatim: ""))
  }

  private var accessibilityState: Text? {
    if isSailed {
      Text("Route in progress")
    } else if route.isVisible {
      Text("Visible on chart")
    } else {
      nil
    }
  }

  private var subtitle: String {
    let count = route.points.count
    let pointsText = String(localized: "\(count) points")
    guard let total = route.totalDistance else { return pointsText }
    return "\(pointsText) · \(total.marineNauticalMilesFormatted(locale: locale))"
  }
}

//
//  RouteStartView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Confirmation screen before sailing a route: direction, first point to head for, and the warning when it replaces
/// another navigation. The first leg always goes directly from the boat to the chosen point.
@MainActor
struct RouteStartView: View {
  let routeID: String

  @Environment(\.marineTheme) private var marineTheme
  @Environment(RouteService.self) private var routeService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(PanelManagerViewModel.self) private var panelManager

  @State private var direction: RouteDirection = .forward
  @State private var startIndex = 0
  @State private var showReplaceConfirmation = false
  @State private var isStarting = false
  @State private var startError: (any Error)?

  /// Starting here replaces whatever is being navigated (another route, or a Go To).
  private var replacesCurrentNavigation: Bool {
    activeNavigationService.isActive
  }

  var body: some View {
    Group {
      if let route = routeService.route(id: routeID) {
        content(for: route)
          .navigationTitle(Text("Start Route"))
      } else {
        ContentUnavailableView("Route Not Found", systemImage: MarineIcon.route.rawValue)
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .replaceNavigationConfirmation(
      isPresented: $showReplaceConfirmation,
      for: .route
    ) {
      start(replacingActiveNavigation: true)
    }
    .alert(
      "Error",
      isPresented: Binding(get: { startError != nil }, set: { if !$0 { startError = nil } }),
      presenting: startError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
  }

  @ViewBuilder
  private func content(for route: Route) -> some View {
    let travelPoints = route.travelPoints(direction: direction)

    List {
      Section {
        Picker("Direction", selection: $direction) {
          Text("First to Last").tag(RouteDirection.forward)
          Text("Last to First").tag(RouteDirection.backward)
        }
        .pickerStyle(.segmented)
        .marineListCell()
        // The same index would designate another point once the order flips: restart from the first point.
        .onChange(of: direction) { _, _ in startIndex = 0 }
      } header: {
        Text("Direction").marineSectionHeader()
      }

      Section {
        ForEach(Array(travelPoints.enumerated()), id: \.element.id) { index, point in
          Button {
            startIndex = index
          } label: {
            HStack(spacing: MarineTheme.Spacing.medium) {
              Text("\(index + 1)")
                .marineFont(.title3)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(.secondary)
              Text(point.displayName(ordinal: index + 1))
                .marineFont(.body)
                .foregroundStyle(.primary)
              Spacer()
              if index == startIndex {
                Image(marineIcon: .select)
                  .foregroundStyle(marineTheme.colors.primary)
              }
            }
          }
          // Plain style: the default list button style would tint the whole row blue.
          .buttonStyle(.plain)
          .marineListCell()
        }
      } header: {
        Text("Head for").marineSectionHeader()
      } footer: {
        Text("The first leg goes directly from your position to the chosen point.")
          .marineFont(.caption)
      }

      Section {
        Button {
          guard !isStarting else { return }
          if replacesCurrentNavigation {
            showReplaceConfirmation = true
          } else {
            start(replacingActiveNavigation: false)
          }
        } label: {
          Label("Start Route", systemImage: MarineIcon.start.rawValue)
            .marineFont(.body)
        }
        .disabled(isStarting)
        .marineListCell()
      }
    }
    .listStyle(.insetGrouped)
    .marineListBackground()
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
  }

  private func start(replacingActiveNavigation: Bool) {
    // A wet-finger double tap before the first SQLite write completes must not queue a second start
    // that would trip the service's `navigationInProgress` guard after the route is already active.
    guard !isStarting else { return }
    isStarting = true
    let activeNavigationService = self.activeNavigationService
    let panelManager = self.panelManager
    let routeID = self.routeID
    let direction = self.direction
    let startIndex = self.startIndex
    Task { @MainActor [weak activeNavigationService, weak panelManager] in
      guard let activeNavigationService else { return }
      do {
        try await activeNavigationService.startRoute(
          routeID: routeID,
          direction: direction,
          startIndex: startIndex,
          replacingActiveNavigation: replacingActiveNavigation
        )
        panelManager?.closePanel()
      } catch {
        self.isStarting = false
        self.startError = error
      }
    }
  }
}

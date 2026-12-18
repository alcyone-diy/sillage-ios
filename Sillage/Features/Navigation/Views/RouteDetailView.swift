//
//  RouteDetailView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Pushable detail screen of a saved route: name, summary, chart visibility, ordered points and legs.
@MainActor
struct RouteDetailContainer: View {
  @State private var viewModel: RouteDetailViewModel

  init(routeID: String, routeService: RouteService) {
    _viewModel = State(wrappedValue: RouteDetailViewModel(routeID: routeID, routeService: routeService))
  }

  var body: some View {
    RouteDetailView(viewModel: viewModel)
  }
}

@MainActor
struct RouteDetailView: View {
  @Bindable var viewModel: RouteDetailViewModel

  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale
  @Environment(\.dismiss) private var dismiss
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(RouteService.self) private var routeService

  @State private var showDeleteConfirmation = false
  /// Owned here (not by an `EditButton`) so "Done" can also commit the name.
  @State private var editMode: EditMode = .inactive

  private var screenActions: [MarineScreenAction] {
    // Edit unlocks the points (reorder handles, delete controls) and the name. Their changes are applied
    // immediately, so there is deliberately no Cancel: "Done" only closes the edit mode.
    [
      MarineScreenAction(
        role: .primary,
        title: editMode.isEditing ? "Done" : "Edit",
        icon: editMode.isEditing ? .save : .edit,
        showsTitleInToolbar: true
      ) {
        if editMode.isEditing {
          viewModel.commitName()
        }
        withAnimation {
          editMode = editMode.isEditing ? .inactive : .active
        }
      }
    ]
  }

  var body: some View {
    Group {
      if let route = viewModel.route {
        content(for: route)
          .navigationTitle(route.name)
      } else {
        ContentUnavailableView("Route Not Found", systemImage: MarineIcon.route.rawValue)
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .onDisappear {
      viewModel.commitName()
    }
    .alert("Delete Route?", isPresented: $showDeleteConfirmation) {
      Button("Delete", role: .destructive) {
        Task {
          if await viewModel.deleteRoute() {
            dismiss()
          }
        }
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("Are you sure you want to delete this route? This action cannot be undone.")
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { viewModel.displayedError != nil },
        set: { if !$0 { viewModel.dismissError() } }
      ),
      presenting: viewModel.displayedError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
  }

  // MARK: - Content

  @ViewBuilder
  private func content(for route: Route) -> some View {
    let legs = route.legs
    let totalDistance = Route.totalDistance(for: legs)
    List {
      MarineIdentitySection(
        isEditing: editMode.isEditing,
        name: $viewModel.nameDraft,
        onNameSubmit: { viewModel.commitName() }
      )
      RouteNavigationSection(route: route)
      summarySection(for: route, totalDistance: totalDistance)
      MarineChartSection(
        isVisible: Binding(
          get: { viewModel.isShownOnChart },
          set: { viewModel.setVisibility($0) }
        ),
        isVisibilityDisabled: viewModel.isVisibilityLocked,
        // Same rule as waypoint and track: centering closes the panel, so it is only offered while reading.
        onCenter: editMode.isEditing ? nil : route.boundingBox.map { bounds in
          { centerOnChart(route, bounds: bounds) }
        }
      )
      pointsSection(for: route)
      legsSection(for: route, legs: legs)
      actionsSection(for: route)
      // Same rule as waypoint and track: deleting is only offered while editing, never one tap away while reading.
      if editMode.isEditing && !isLocked(route) {
        MarineDestructiveSection(title: "Delete Route") {
          showDeleteConfirmation = true
        }
      }
    }
    .marineDetailList()
    .environment(\.editMode, $editMode)
    .marineScreenActions(screenActions, isBarPresented: !editMode.isEditing) {
      let viewModel = self.viewModel
      RouteNavigationPrimaryAction(route: route) { [weak viewModel] error in
        viewModel?.activeError = error
      }
    }
  }

  /// The route being sailed: its geometry is frozen (the boat steers by it) until the navigation is stopped.
  private func isLocked(_ route: Route) -> Bool {
    routeService.lockedRouteID == route.id
  }

  /// Points and distance side by side: one row instead of two keeps the point list high on screen in Glove Mode.
  private func summarySection(for route: Route, totalDistance: Measurement<UnitLength>?) -> some View {
    Section {
      HStack(alignment: .top, spacing: MarineTheme.Spacing.medium) {
        MarineDetailRow(label: "Points", value: "\(route.points.count)")
          .frame(maxWidth: .infinity, alignment: .leading)
        MarineDetailRow(
          label: "Distance",
          value: totalDistance?.marineNauticalMilesFormatted(locale: locale) ?? "---"
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .marineListCell()
    } header: {
      Text("Summary").marineSectionHeader()
    }
  }

  /// Frames the whole route on the chart and gets the panel out of the way.
  private func centerOnChart(_ route: Route, bounds: GeographicBoundingBox) {
    // A hidden route would be framed but invisible: make it visible first.
    if !viewModel.isShownOnChart {
      viewModel.setVisibility(true)
    }
    // Same insets as the Go To framing: keeps the route clear of the top HUD and the bottom floating buttons.
    chartViewModel.fitBounds(bounds, padding: MarineTheme.navigationTargetFramingPadding(hudBottomEdge: chartViewModel.hudBottomEdge))
    panelManager.closePanel()
  }

  private func pointsSection(for route: Route) -> some View {
    Section {
      ForEach(Array(route.points.enumerated()), id: \.element.id) { index, point in
        HStack(spacing: MarineTheme.Spacing.medium) {
          Text("\(index + 1)")
            .marineFont(.title3)
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(.secondary)

          VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
            Text(point.displayName(ordinal: index + 1))
              .marineFont(.body)
            Text(point.coordinate, format: CoordinateFormatStyle())
              .foregroundStyle(.secondary)
              .marineFont(.caption)
          }

          Spacer()

          if point.waypointID != nil {
            Image(marineIcon: .waypoint)
              .foregroundStyle(.secondary)
              .marineFont(.body)
          }
        }
        .marineListCell()
        // A route keeps at least 2 points: the last two cannot be removed.
        // Deleting is immediate and has no undo: it is not reachable by an accidental swipe outside the edit mode.
        .deleteDisabled(isLocked(route) || !viewModel.canRemovePoints || !editMode.isEditing)
        .moveDisabled(isLocked(route) || !editMode.isEditing)
      }
      .onMove { offsets, destination in
        viewModel.movePoints(fromOffsets: offsets, toOffset: destination)
      }
      .onDelete { offsets in
        viewModel.removePoints(atOffsets: offsets)
      }

      if !isLocked(route) {
        Button {
          startInsertion(at: route.points.count, in: route)
        } label: {
          Label("Add Point at End", systemImage: MarineIcon.add.rawValue)
            .marineFont(.body)
        }
        .marineListCell()
      }
    } header: {
      Text("Points").marineSectionHeader()
    } footer: {
      if isLocked(route) {
        Text("This route is being sailed. Stop the navigation to change it.")
          .marineFont(.caption)
      }
    }
  }

  private func legsSection(for route: Route, legs: [RouteLeg]) -> some View {
    Section {
      ForEach(legs) { leg in
        HStack {
          Text("\(leg.fromIndex + 1) → \(leg.toIndex + 1)")
            .marineFont(.body)

          Spacer()

          Text(leg.bearing?.marineBearingFormatted ?? "---")
            .marineFont(.title3)
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(.secondary)

          Text(leg.distance?.marineNauticalMilesFormatted(locale: locale) ?? "---")
            .marineFont(.title3)
            .fontWeight(.semibold)
            .monospacedDigit()
        }
        .marineListCell()
        .swipeActions(edge: .leading) {
          if !isLocked(route) {
            Button {
              startInsertion(at: leg.toIndex, in: route)
            } label: {
              Label("Insert Point", systemImage: MarineIcon.add.rawValue)
            }
            .tint(marineTheme.colors.primary)
          }
        }
      }
    } header: {
      Text("Legs").marineSectionHeader()
    } footer: {
      if !isLocked(route) {
        Text("Swipe a leg to insert a point on it.")
          .marineFont(.caption)
      }
    }
  }

  private func actionsSection(for route: Route) -> some View {
    Section {
      // Reordering the points is a geometry edit; while sailing, "Reverse Direction" turns the boat around instead.
      if !isLocked(route) {
        Button {
          viewModel.reverse()
        } label: {
          Label("Reverse Route", systemImage: MarineIcon.reverse.rawValue)
            .marineFont(.body)
        }
        .marineListCell()
      }

      Button {
        duplicateRoute()
      } label: {
        Label("Duplicate Route", systemImage: MarineIcon.copy.rawValue)
          .marineFont(.body)
      }
      .disabled(viewModel.isDuplicating)
      .marineListCell()
    }
  }

  // MARK: - Actions

  /// Hands the screen over to the chart so the user aims the crosshair where the new point goes. The panel is
  /// suspended (path preserved) and resumed on this same screen, confirmed or not.
  ///
  /// The confirmation closure only captures the (app-lifetime) service and the route id, never this view or its
  /// ViewModel: on iPhone the panel is a sheet, which is torn down while the user aims, so the ViewModel is gone
  /// by the time the point is confirmed.
  private func startInsertion(at index: Int, in route: Route) {
    // A wet-finger double tap before the panel finishes suspending must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let panelManager = self.panelManager
    let routeService = self.routeService
    let routeID = route.id
    // The user places the point relative to the route: a hidden route would leave them aiming blind.
    if !route.isVisible {
      viewModel.setVisibility(true)
    }
    chartViewModel.startRoutePointPlacement(
      initialCoordinate: viewModel.insertionStartCoordinate(at: index),
      title: "Drag map to place the new route point",
      onCancel: { [weak panelManager] in
        panelManager?.resumePanel()
      },
      onConfirm: { [weak routeService, weak panelManager] coordinate, waypoint in
        guard let routeService, let panelManager,
              panelManager.isSuspended,
              panelManager.commandPath.last == .routeDetail(routeID) else { return }
        // A point placed on a waypoint is linked to it (it then follows the waypoint), like in route creation.
        let point = waypoint.map { RoutePoint(linkedTo: $0) } ?? RoutePoint(coordinate: coordinate)
        Task { [weak routeService] in
          guard let routeService else { return }
          do {
            try await routeService.insertPoint(point, index: index, inRoute: routeID)
          } catch {
            // Not shown through the ViewModel (gone on iPhone): the service keeps it until the screen is back.
            routeService.publishEditError(error)
          }
        }
        panelManager.resumePanel()
      }
    )
    panelManager.suspendPanel()
  }

  private func duplicateRoute() {
    let viewModel = self.viewModel
    let panelManager = self.panelManager
    let originalScreen = PanelManagerViewModel.CommandDestination.routeDetail(viewModel.routeID)
    Task { [weak viewModel, weak panelManager] in
      guard let copy = await viewModel?.duplicate() else { return }
      // The user wants to work on the copy: the original must not be what "back" returns to. Skipped if they
      // already left this screen while the copy was being saved.
      panelManager?.replaceTop(replacing: originalScreen, with: .routeDetail(copy.id))
    }
  }

}

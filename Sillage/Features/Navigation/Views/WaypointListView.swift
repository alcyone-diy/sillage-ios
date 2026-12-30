//
//  WaypointListView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-06-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import CoreLocation


@MainActor
struct WaypointListView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(WaypointService.self) private var waypointService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(RouteService.self) private var routeService
  @State private var waypointToDelete: Waypoint?
  @State private var showActiveGoToDeleteAlert = false
  @State private var pendingGoToWaypointID: String?
  @State private var activeError: (any Error)?

  private var goToAction: GoToPanelAction {
    let activeError = $activeError
    return GoToPanelAction(
      activeNavigationService: activeNavigationService,
      panelManager: panelManager,
      pendingWaypointID: $pendingGoToWaypointID,
      onError: { activeError.wrappedValue = $0 }
    )
  }
  
  private var screenActions: [MarineScreenAction] {
    [
      MarineScreenAction(role: .primary, title: "New Waypoint", icon: .add) {
        startWaypointPlacement()
      }
    ]
  }

  var body: some View {
    List {
      Section {
        if waypointService.currentWaypoints.isEmpty {
          Text("No saved waypoints yet")
            .foregroundStyle(.secondary)
            .marineFont(.body)
            .listRowBackground(Color.clear)
            .marineListCell()
        } else {
          ForEach(waypointService.currentWaypoints) { waypoint in
            let isGoTo = activeNavigationService.goToWaypointID == waypoint.id

            NavigationLink(value: PanelManagerViewModel.CommandDestination.waypointDetail(waypoint.id, waypoint: waypoint)) {
              WaypointRowView(
                waypoint: waypoint,
                isGoTo: isGoTo
              )
            }
            // No full swipe on the active Go To row: stopping Go To has no confirmation dialog, so a long swipe
            // aiming for the secondary button must not drop active navigation by accident.
            .swipeActions(edge: .leading, allowsFullSwipe: !isGoTo) {
              if isGoTo {
                Button {
                  goToAction.stop()
                } label: {
                  Label("Stop", systemImage: MarineIcon.stop.rawValue)
                }
                .tint(marineTheme.colors.cancelAction)
              } else {
                Button {
                  goToAction.start(waypointID: waypoint.id)
                } label: {
                  Label("Go To", systemImage: MarineIcon.waypoint.rawValue)
                }
                .tint(marineTheme.colors.primary)
              }

              // Declared after Go To/Stop on purpose: the first button is the one a full swipe triggers, and hiding
              // a waypoint is secondary (reversible, no confirmation needed).
              let isShown = isGoTo || waypoint.isVisible
              Button {
                setVisibility(!waypoint.isVisible, for: waypoint)
              } label: {
                Label(
                  isShown ? "Hide" : "Show",
                  systemImage: (isShown ? MarineIcon.visibilityOff : MarineIcon.visibilityOn).rawValue
                )
              }
              // The active Go To target is always drawn on the chart, so hiding it would have no immediate effect.
              .tint(isGoTo ? marineTheme.colors.unavailable(marineTheme.colors.inactive) : marineTheme.colors.inactive)
              .disabled(isGoTo)
            }
            // No full swipe on the active Go To waypoint: it only explains why deletion is unavailable.
            .swipeActions(edge: .trailing, allowsFullSwipe: !isGoTo) {
              // Always present so the sailor finds it where expected. On the active Go To waypoint it is dimmed and,
              // instead of being disabled (which still makes the row slide away on tap), it explains why it cannot be
              // used. No destructive role in that case: it is what makes the row slide away.
              Button(role: isGoTo ? nil : .destructive) {
                if isGoTo {
                  showActiveGoToDeleteAlert = true
                } else {
                  waypointToDelete = waypoint
                }
              } label: {
                Label("Delete", systemImage: MarineIcon.delete.rawValue)
              }
              .tint(isGoTo ? marineTheme.colors.unavailable(marineTheme.colors.destructive) : marineTheme.colors.destructive)
            }
            .marineListCell()
          }
        }
      } header: {
        Text("Saved Waypoints").marineSectionHeader()
      }
    }
    .listStyle(.insetGrouped)
    .marineListBackground()
    .marineInlineTitle("Waypoints", icon: .waypoint)
    .marineScreenActions(screenActions)
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .alert(
      "Delete Waypoint?",
      isPresented: Binding(
        get: { waypointToDelete != nil },
        set: { if !$0 { waypointToDelete = nil } }
      ),
      presenting: waypointToDelete
    ) { waypoint in
      Button("Delete", role: .destructive) {
        delete(waypoint)
      }
      Button("Cancel", role: .cancel) {
        waypointToDelete = nil
      }
    } message: { waypoint in
      Text(routeService.waypointDeletionMessage(forWaypointID: waypoint.id))
    }
    .alert("Cannot Delete Active Go To", isPresented: $showActiveGoToDeleteAlert) {
      Button("OK", role: .cancel) { }
    } message: {
      Text("Stop Go To before deleting this waypoint.")
    }
    .goToPanelConfirmation(using: goToAction)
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

  private func setVisibility(_ isVisible: Bool, for waypoint: Waypoint) {
    let waypointService = self.waypointService
    let waypointID = waypoint.id
    let activeError = $activeError
    Task { @MainActor [weak waypointService] in
      do {
        try await waypointService?.setWaypointVisibility(id: waypointID, isVisible: isVisible)
      } catch {
        activeError.wrappedValue = error
      }
    }
  }

  private func delete(_ waypoint: Waypoint) {
    let waypointService = self.waypointService
    let waypointID = waypoint.id
    let activeError = $activeError
    Task { @MainActor [weak waypointService] in
      do {
        try await waypointService?.deleteWaypoint(id: waypointID)
      } catch {
        activeError.wrappedValue = error
      }
    }
  }

  /// Hands the screen over to the chart so the user aims the crosshair where the new waypoint goes.
  /// The panel is suspended (path preserved) and resumed on the new draft once confirmed, or on this list if cancelled.
  ///
  /// The closures only capture app-lifetime objects, never this view: on iPhone the panel is a sheet that is torn down
  /// while the user aims on the chart.
  private func startWaypointPlacement() {
    // A wet-finger double tap before the panel finishes suspending must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let waypointService = self.waypointService
    let appViewModel = self.appViewModel
    let panelManager = self.panelManager
    chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: nil,
      title: "Drag map to place the new waypoint",
      onCancel: { [weak panelManager] in
        panelManager?.resumePanel()
      },
      onConfirm: { [weak waypointService, weak appViewModel, weak panelManager] coordinate in
        guard let waypointService, let appViewModel, let panelManager else { return }
        // Only push the draft and reopen if the panel is still suspended on the waypoint list.
        guard panelManager.isSuspended, panelManager.commandPath.last == .waypoints else { return }
        let defaultName = waypointService.nextDefaultName()
        let item = CoordinateWrapper(coordinate: coordinate, defaultName: defaultName)
        appViewModel.prepareWaypointDraftViewModel(for: item, waypointService: waypointService)
        panelManager.commandPath.append(.waypointDraft(item))
        panelManager.resumePanel()
      }
    )
    panelManager.suspendPanel()
  }
}

@MainActor
struct WaypointRowView: View {
  let waypoint: Waypoint
  let isGoTo: Bool
  @Environment(\.marineTheme) private var marineTheme

  var body: some View {
    HStack(spacing: MarineTheme.Spacing.medium) {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
        Text(waypoint.name)
          .foregroundStyle(.primary)
          .marineFont(.body)

        Text(waypoint.coordinate.formatted())
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .marineFont(.caption)
      }

      Spacer()

      // Only positive states get an icon (active Go To target, shown on the chart): a hidden waypoint is the
      // default look, so it carries no marker. The Go To waypoint is always drawn on the chart (even if flagged
      // hidden), so the eye would add nothing there.
      if isGoTo {
        Image(marineIcon: .waypoint)
          .foregroundStyle(marineTheme.colors.primary)
          .marineFont(.body)
      } else if waypoint.isVisible {
        Image(marineIcon: .visibilityOn)
          .foregroundStyle(marineTheme.colors.primary)
          .marineFont(.body)
      }
    }
  }
}

@MainActor
struct WaypointDetailContainer: View {
  enum LoadState {
    case loading
    case loaded(WaypointDetailViewModel)
    case error(Error)
  }

  let waypointID: String
  let initialWaypoint: Waypoint?
  let magneticDeclinationService: MagneticDeclinationService
  @Environment(WaypointService.self) private var waypointService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @State private var state: LoadState = .loading
  @State private var reloadTrigger = 0

  private struct LoadTaskTrigger: Equatable {
    let waypointID: String
    let reloadTrigger: Int
  }

  init(
    waypointID: String,
    waypoint: Waypoint? = nil,
    magneticDeclinationService: MagneticDeclinationService
  ) {
    self.waypointID = waypointID
    self.initialWaypoint = waypoint
    self.magneticDeclinationService = magneticDeclinationService
  }

  var body: some View {
    Group {
      switch state {
      case .loading:
        if initialWaypoint != nil {
          Color.clear
        } else {
          ProgressView("Loading Waypoint...")
            .marineFont(.body)
        }
      case .loaded(let viewModel):
        WaypointDetailView(
          viewModel: viewModel,
          onModifyPositionRequested: {
            startPositionAdjustment(for: viewModel)
          }
        )
      case .error(let error):
        VStack(spacing: 16) {
          Image(marineIcon: .warning)
            .font(.largeTitle)
            .foregroundColor(.red)
          
          Text("Failed to load waypoint")
            .marineFont(.title3)
            
          Text(error.localizedDescription)
            .marineFont(.caption)
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
          
          Button("Retry") {
            state = .loading
            reloadTrigger &+= 1
          }
          .buttonStyle(MarineButtonStyle(.primary))
        }
        .padding()
      }
    }
    .task(id: LoadTaskTrigger(waypointID: waypointID, reloadTrigger: reloadTrigger)) {
      await loadData()
    }
  }

  private func loadData() async {
    if let cachedVM = appViewModel.activeWaypointDetailViewModel, cachedVM.editingWaypointID == waypointID {
      self.state = .loaded(cachedVM)
      return
    }

    if case .loaded(let currentVM) = state, currentVM.editingWaypointID == waypointID {
      return
    }

    do {
      let waypointToUse: Waypoint
      if let initialWaypoint, initialWaypoint.id == waypointID {
        waypointToUse = initialWaypoint
      } else if let fetched = try await waypointService.fetchWaypoint(id: waypointID) {
        waypointToUse = fetched
      } else {
        state = .error(WaypointError.notFound)
        return
      }
      let vm = WaypointDetailViewModel(
        waypointService: waypointService,
        activeNavigationService: activeNavigationService,
        editingWaypoint: waypointToUse,
        startEditable: false,
        magneticDeclinationService: magneticDeclinationService
      )
      appViewModel.activeWaypointDetailViewModel = vm
      state = .loaded(vm)
    } catch {
      state = .error(error)
    }
  }

  private func startPositionAdjustment(for viewModel: WaypointDetailViewModel) {
    // A wet-finger double tap before the panel finishes suspending must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let panelManager = self.panelManager
    let appViewModel = self.appViewModel
    let waypointID = self.waypointID
    chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: viewModel.currentCoordinate,
      onCancel: { [weak viewModel, weak appViewModel, weak panelManager] in
        guard Self.isSuspendedOnWaypointDetail(panelManager, waypointID: waypointID) else {
          Self.clearOrphanedEditSession(viewModel: viewModel, appViewModel: appViewModel)
          return
        }
        panelManager?.resumePanel()
      },
      onConfirm: { [weak viewModel, weak appViewModel, weak panelManager] newCoord in
        guard let viewModel, Self.isSuspendedOnWaypointDetail(panelManager, waypointID: waypointID) else {
          Self.clearOrphanedEditSession(viewModel: viewModel, appViewModel: appViewModel)
          return
        }
        viewModel.updateCoordinate(newCoord)
        panelManager?.resumePanel()
      }
    )
    panelManager.suspendPanel()
  }

  static func isSuspendedOnWaypointDetail(
    _ panelManager: PanelManagerViewModel?,
    waypointID: String
  ) -> Bool {
    guard let panelManager, panelManager.isSuspended,
          case .waypointDetail(let topID, _) = panelManager.commandPath.last else {
      return false
    }
    return topID == waypointID
  }

  static func clearOrphanedEditSession(
    viewModel: WaypointDetailViewModel?,
    appViewModel: AppViewModel?
  ) {
    // `WaypointDetailView.onDisappear` skipped cleanup while the adjustment session was active.
    // If the suspension was interrupted externally, tear down the preview and cached editor here.
    viewModel?.endEditPreview()
    if let viewModel, appViewModel?.activeWaypointDetailViewModel === viewModel {
      appViewModel?.activeWaypointDetailViewModel = nil
    }
  }
}

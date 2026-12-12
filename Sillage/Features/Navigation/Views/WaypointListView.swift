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
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(RouteService.self) private var routeService
  @Environment(ActiveRouteService.self) private var activeRouteService
  @Bindable var viewModel: WaypointListViewModel
  @State private var waypointToDelete: Waypoint?
  @State private var pendingGoToWaypointID: String?
  @State private var isCreatingDraft = false
  @State private var creationTask: Task<Void, Never>?

  private var replacesCurrentNavigation: Bool {
    activeRouteService.activeRoute != nil || viewModel.goToWaypointID != nil
  }
  
  private var screenActions: [MarineScreenAction] {
    [
      MarineScreenAction(role: .primary, title: "New Waypoint", icon: .add, isDisabled: isCreatingDraft) {
        createDraft()
      }
    ]
  }

  var body: some View {
    List {
      Section {
        if viewModel.waypoints.isEmpty {
          Text("No saved waypoints yet")
            .foregroundStyle(.secondary)
            .marineFont(.body)
            .listRowBackground(Color.clear)
            .marineListCell()
        } else {
          ForEach(viewModel.waypoints) { waypoint in
            NavigationLink(value: PanelManagerViewModel.CommandDestination.waypointDetail(waypoint.id, waypoint: waypoint)) {
              WaypointRowView(
                waypoint: waypoint,
                isGoTo: viewModel.goToWaypointID == waypoint.id
              )
            }
              .swipeActions(edge: .leading) {
                if viewModel.goToWaypointID == waypoint.id {
                  Button {
                    requestDestination(waypointID: nil, closePanelOnSuccess: false)
                  } label: {
                    Label("Stop", systemImage: MarineIcon.stop.rawValue)
                  }
                  .tint(marineTheme.colors.cancelAction)
                } else {
                  Button {
                    if replacesCurrentNavigation {
                      pendingGoToWaypointID = waypoint.id
                    } else {
                      requestDestination(waypointID: waypoint.id, closePanelOnSuccess: true)
                    }
                  } label: {
                    Label("Go To", systemImage: MarineIcon.waypoint.rawValue)
                  }
                  .tint(.blue)
                }
              }
              .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                  waypointToDelete = waypoint
                } label: {
                  Label("Delete", systemImage: MarineIcon.delete.rawValue)
                }
                .tint(marineTheme.colors.destructive)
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
    .onDisappear {
      creationTask?.cancel()
    }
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
        viewModel.deleteWaypoint(waypoint)
      }
      Button("Cancel", role: .cancel) {
        waypointToDelete = nil
      }
    } message: { waypoint in
      Text(routeService.waypointDeletionMessage(forWaypointID: waypoint.id))
    }
    .alert(
      "Replace Current Navigation?",
      isPresented: Binding(
        get: { pendingGoToWaypointID != nil },
        set: { if !$0 { pendingGoToWaypointID = nil } }
      ),
      presenting: pendingGoToWaypointID
    ) { waypointID in
      Button("Replace", role: .destructive) {
        activeRouteService.stopRoute()
        requestDestination(waypointID: waypointID, closePanelOnSuccess: true)
      }
      Button("Cancel", role: .cancel) {
        pendingGoToWaypointID = nil
      }
    } message: { _ in
      Text("Starting Go To stops the navigation in progress.")
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { viewModel.activeError != nil },
        set: { if !$0 { viewModel.activeError = nil } }
      ),
      presenting: viewModel.activeError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
  }

  private func requestDestination(waypointID: String?, closePanelOnSuccess: Bool) {
    let viewModel = self.viewModel
    let panelManager = self.panelManager
    Task { @MainActor [weak viewModel, weak panelManager] in
      guard let viewModel else { return }
      // Close the panel only after setDestination succeeds; otherwise the error alert is dismissed with the panel.
      let succeeded = await viewModel.setDestination(waypointID: waypointID)
      if succeeded && closePanelOnSuccess {
        panelManager?.closePanel()
      }
    }
  }

  private func createDraft() {
    guard !isCreatingDraft else { return }
    isCreatingDraft = true
    let waypointService = self.waypointService
    let chartViewModel = self.chartViewModel
    let appViewModel = self.appViewModel
    let panelManager = self.panelManager
    creationTask = Task { [weak waypointService, weak chartViewModel, weak appViewModel, weak panelManager] in
      defer { isCreatingDraft = false }
      guard let waypointService else { return }
      let defaultName = await waypointService.generateDefaultName()
      guard !Task.isCancelled, let chartViewModel, let appViewModel, let panelManager else { return }
      let item = CoordinateWrapper(coordinate: chartViewModel.centerCoordinate, defaultName: defaultName)
      appViewModel.prepareWaypointDraftViewModel(for: item, waypointService: waypointService)
      panelManager.commandPath.append(.waypointDraft(item))
    }
  }
}

@MainActor
struct WaypointRowView: View {
  let waypoint: Waypoint
  let isGoTo: Bool
  
  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(waypoint.name)
          .marineFont(.body)
        
        Text(waypoint.coordinate.formatted())
          .foregroundStyle(.secondary)
          .marineFont(.caption)
      }
      
      Spacer()
      
      if isGoTo {
        Image(marineIcon: .waypoint)
          .foregroundColor(.blue)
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
  @Environment(WaypointService.self) private var waypointService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(ActiveRouteService.self) private var activeRouteService
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(PanelManagerViewModel.self) private var panelManager
  @State private var state: LoadState = .loading
  @State private var reloadTrigger = 0
  @State private var pendingGoToWaypointID: String?

  private var replacesCurrentNavigation: Bool {
    activeRouteService.activeRoute != nil || activeNavigationService.activeLeg != nil
  }

  private struct LoadTaskTrigger: Equatable {
    let waypointID: String
    let reloadTrigger: Int
  }

  init(waypointID: String, waypoint: Waypoint? = nil) {
    self.waypointID = waypointID
    self.initialWaypoint = waypoint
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
          onGoToRequested: { waypointID in
            if replacesCurrentNavigation {
              pendingGoToWaypointID = waypointID
            } else {
              requestGoTo(waypointID: waypointID, viewModel: viewModel)
            }
          },
          onCancelNavigationRequested: {
            requestCancelNavigation(viewModel: viewModel)
          },
          onModifyPositionRequested: {
            chartViewModel.startWaypointPositionAdjustment(
              initialCoordinate: viewModel.currentCoordinate,
              onCancel: {
                panelManager.resumePanel()
              },
              onConfirm: { newCoord in
                viewModel.updateCoordinate(newCoord)
                panelManager.resumePanel()
              }
            )
            panelManager.suspendPanel()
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
    .alert(
      "Replace Current Navigation?",
      isPresented: Binding(
        get: { pendingGoToWaypointID != nil },
        set: { if !$0 { pendingGoToWaypointID = nil } }
      ),
      presenting: pendingGoToWaypointID
    ) { pendingWaypointID in
      Button("Replace", role: .destructive) {
        if case .loaded(let viewModel) = state {
          activeRouteService.stopRoute()
          requestGoTo(waypointID: pendingWaypointID, viewModel: viewModel)
        }
      }
      Button("Cancel", role: .cancel) {
        pendingGoToWaypointID = nil
      }
    } message: { _ in
      Text("Starting Go To stops the navigation in progress.")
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
        startEditable: false
      )
      appViewModel.activeWaypointDetailViewModel = vm
      state = .loaded(vm)
    } catch {
      state = .error(error)
    }
  }

  private func requestGoTo(waypointID: String, viewModel: WaypointDetailViewModel) {
    let activeNavigationService = self.activeNavigationService
    let panelManager = self.panelManager
    Task { @MainActor [weak activeNavigationService, weak panelManager, weak viewModel] in
      guard let activeNavigationService else { return }
      do {
        try await activeNavigationService.setDestination(waypointID: waypointID)
        panelManager?.closePanel()
      } catch {
        viewModel?.activeError = error
      }
    }
  }

  private func requestCancelNavigation(viewModel: WaypointDetailViewModel) {
    let activeNavigationService = self.activeNavigationService
    Task { @MainActor [weak activeNavigationService, weak viewModel] in
      guard let activeNavigationService else { return }
      do {
        try await activeNavigationService.setDestination(waypointID: nil)
      } catch {
        viewModel?.activeError = error
      }
    }
  }
}

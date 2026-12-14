//
//  CommandPanelView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import OSLog
import CoreLocation
@MainActor
struct CommandPanelView: View {
  @Environment(PanelManagerViewModel.self) private var viewModel
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(SavedTrackDisplayViewModel.self) private var savedTrackDisplayViewModel
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(AppEnvironment.self) private var appEnvironment
  @Environment(\.marineTheme) private var marineTheme
  @Environment(WaypointService.self) private var waypointService
  @Environment(RouteService.self) private var routeService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(TrackRecordingService.self) private var trackRecordingService
  @Environment(BarometerViewModel.self) private var barometerViewModel
  @Environment(PermissionService.self) private var permissionService

  @Environment(ActiveTrackViewModel.self) private var activeTrackViewModel
  @Environment(OfflineSelectionViewModel.self) private var offlineSelectionViewModel

  @State private var permissionGateType: PermissionGateType? = nil

  private var screenActions: [MarineScreenAction] {
    // Only the root closes the panel: pushed screens have the system back button.
    guard viewModel.commandPath.isEmpty else { return [] }
    let panelViewModel = viewModel
    return [
      MarineScreenAction(role: .close, title: "Close", icon: .close) {
        panelViewModel.closePanel()
      }
    ]
  }

  var body: some View {
    @Bindable var bindableViewModel = viewModel

    NavigationStack(path: $bindableViewModel.commandPath) {
      VStack(spacing: 0) {
        MessageCarouselView()
          .background(marineTheme.colors.panelBackground)

        List {
          quickActionsSection
          navigationSection
          safetySection
          systemSection
        }
        .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
        .listStyle(.insetGrouped)
        .marineListBackground()
      }
      .navigationTitle("Command Panel")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: PanelManagerViewModel.CommandDestination.self) { destination in
        destinationView(for: destination)
      }
      .handleTrackRecordingErrors()
      .alert(
        "Track Recording",
        isPresented: Binding(
          get: { activeTrackViewModel.recordingError != nil },
          set: { if !$0 { activeTrackViewModel.recordingError = nil } }
        ),
        presenting: activeTrackViewModel.recordingError
      ) { _ in
        Button("OK", role: .cancel) { }
      } message: { error in
        Text(error.errorDescription ?? "")
      }
      .marineScreenActions(screenActions)
      .sheet(item: $permissionGateType) { gateType in
        PermissionGateView(type: gateType)
          .presentationDetents([.medium, .large])
      }
      .onChange(of: permissionService.locationStatus) { _, status in
        if status == .authorized {
          viewModel.finalizePendingLocationAction()
          permissionGateType = nil
        }
      }
      .onChange(of: permissionService.motionStatus) { _, status in
        if status == .authorized {
          viewModel.finalizePendingMotionAction()
          permissionGateType = nil
        }
      }
      .onChange(of: permissionService.notificationStatus) { _, status in
        if status == .authorized {
          viewModel.finalizePendingNotificationAction()
          permissionGateType = nil
        }
      }
    }
  }

  // MARK: - Sections

  @ViewBuilder
  private var quickActionsSection: some View {
    @Bindable var bindableAppViewModel = appViewModel

    Section {
      HStack(spacing: MarineTheme.Spacing.medium) {
        Toggle("Glove Mode", isOn: $bindableAppViewModel.isGloveModeEnabled)
          .toggleStyle(.marine(icon: .gloveMode))

        Button {
          activeTrackViewModel.requestRecordingState(!activeTrackViewModel.isRecording)
        } label: {
          VStack(spacing: MarineTheme.Spacing.small) {
            Image(marineIcon: .record)
              .font(.title2)
            Text("Track")
              .marineFont(.caption)
          }
          .frame(maxWidth: .infinity, minHeight: marineTheme.metrics.touchTarget)
          .foregroundColor(activeTrackViewModel.isRecording ? marineTheme.colors.textOnActive : marineTheme.colors.textSecondary)
          .background {
            if activeTrackViewModel.isRecording {
              marineTheme.colors.activeToggle
            } else {
              MarineCellBackgroundView()
            }
          }
        }
        .buttonStyle(MarineButtonStyle(.custom))
        .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius))
        .disabled(activeTrackViewModel.isSaving)
      }
      .listRowBackground(Color.clear)
      .listRowInsets(EdgeInsets())
    } header: {
      Text("Quick Actions").marineSectionHeader()
    }
  }

  @ViewBuilder
  private var navigationSection: some View {
    Section {
      NavigationLink(value: PanelManagerViewModel.CommandDestination.tracks) {
        Label {
          Text("Tracks").foregroundStyle(.primary)
        } icon: {
          Image(marineIcon: .track).foregroundStyle(marineTheme.colors.accent)
        }
        .marineFont(.body)
      }
      .marineListCell()

      NavigationLink(value: PanelManagerViewModel.CommandDestination.waypoints) {
        Label {
          Text("Waypoints").foregroundStyle(.primary)
        } icon: {
          Image(marineIcon: .waypoint).foregroundStyle(marineTheme.colors.accent)
        }
        .marineFont(.body)
      }
      .marineListCell()

      NavigationLink(value: PanelManagerViewModel.CommandDestination.routes) {
        Label {
          Text("Routes").foregroundStyle(.primary)
        } icon: {
          Image(marineIcon: .route).foregroundStyle(marineTheme.colors.accent)
        }
        .marineFont(.body)
      }
      .marineListCell()

      NavigationLink(value: PanelManagerViewModel.CommandDestination.offlineCharts) {
        HStack(spacing: MarineTheme.Spacing.medium) {
          Image(marineIcon: .offlineChart)
            .foregroundStyle(marineTheme.colors.accent)
            .marineFont(.body)

          VStack(alignment: .leading, spacing: 6) {
            Text("Offline Charts")
              .foregroundStyle(.primary)
              .marineFont(.body)

            if let progress = appEnvironment.offlineChartsDownloadProgress {
              ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(marineTheme.colors.accent)
            }
          }

          Spacer()
        }
      }
      .animation(.default, value: appEnvironment.offlineChartsDownloadProgress != nil)
      .marineListCell()
    } header: {
      Text("Navigation").marineSectionHeader()
    }
  }

  @ViewBuilder
  private var safetySection: some View {
    Section {
      AnchorCommandRowView(permissionGateType: $permissionGateType)
      BarometerCommandRowView(permissionGateType: $permissionGateType)
      NavigationLink(value: PanelManagerViewModel.CommandDestination.checklists) {
        Label {
          Text("Checklists").foregroundStyle(.primary)
        } icon: {
          Image(marineIcon: .checklist).foregroundStyle(marineTheme.colors.accent)
        }
        .marineFont(.body)
      }
      .marineListCell()
    } header: {
      Text("Safety").marineSectionHeader()
    }
  }

  @ViewBuilder
  private var systemSection: some View {
    Section {
      NavigationLink(value: PanelManagerViewModel.CommandDestination.settings) {
        Label("Settings", systemImage: MarineIcon.settings.rawValue)
          .marineFont(.body)
      }
      .marineListCell()
    } header: {
      Text("System").marineSectionHeader()
    }
  }

  // MARK: - Navigation Destination Router

  @ViewBuilder
  private func destinationView(for destination: PanelManagerViewModel.CommandDestination) -> some View {
    switch destination {
    case .settings:
      SettingsView()
    case .tracks:
      TracksManagerView()
    case .waypoints:
      WaypointListContainer(
        waypointService: waypointService,
        activeNavigationService: activeNavigationService
      )
    case .routes:
      RouteListView()
    case .routeDetail(let id):
      // Keyed by route: when the path swaps one route for another (duplicate), SwiftUI must not reuse the previous
      // screen and its ViewModel, or the new route would keep showing the old one.
      RouteDetailContainer(routeID: id, routeService: routeService)
        .id(id)
    case .routeStart(let id):
      RouteStartView(routeID: id)
    case .trackSessionDetail(let sessionID, let session):
      TrackDetailView(
        sessionID: sessionID,
        session: session,
        trackService: appEnvironment.trackService,
        trackRecordingService: trackRecordingService,
        onViewRequested: { id in
          guard let framing = try await savedTrackDisplayViewModel.loadAndDisplaySavedTrack(sessionID: id) else { return }
          chartViewModel.frame(framing)
          viewModel.closePanel()
        }
      )
    case .waypointDetail(let id, let waypoint):
      WaypointDetailContainer(
        waypointID: id,
        waypoint: waypoint
      )
    case .waypointDraft(let item):
      if let draftViewModel = appViewModel.activeWaypointDetailViewModel {
        WaypointDetailView(
          viewModel: draftViewModel,
          onModifyPositionRequested: {
            startDraftPositionAdjustment(for: draftViewModel, itemID: item.id)
          }
        )
      } else {
        Color.clear.onAppear {
          Logger.navigation.error("Waypoint draft destination appeared without an active draft ViewModel.")
        }
      }
    case .baroAlarm:
      BarometerAlarmView(viewModel: barometerViewModel)
    case .anchorAlarm:
      AnchorAlarmView()
    case .geoGarageLogin(let context):
      GeoGarageLoginView(
        offlineMapManager: appEnvironment.offlineMapManager,
        partnerSecretService: appEnvironment.geoGaragePartnerSecretService,
        keychainManager: appEnvironment.keychainManager,
        downloadRepository: appEnvironment.geoGarageDownloadRepository,
        context: context
      )
    case .offlineCharts:
      OfflineRegionsManagerView()
    case .offlineChartDetail(let id):
      OfflineChartDetailView(
        chartID: id,
        downloadRepository: offlineSelectionViewModel.downloadRepository,
        downloadService: offlineSelectionViewModel.downloadService
      )
    case .chartPreferences:
      ChartPreferencesView()
    case .cogPreferences:
      COGPreferencesView()
    case .legalList:
      LegalListView()
    case .legalDetail(let documentID):
      LegalDetailView(documentID: documentID)
    case .versionInfo:
      VersionInfoView()
    case .modelsInfo:
      ModelsInfoView()
#if DEBUG
    case .debugMenu:
      DebugView(keychainManager: appEnvironment.keychainManager)
#endif
    case .checklists:
      ChecklistTemplateListView(
        catalogService: appEnvironment.checklistCatalogService,
        sessionService: appEnvironment.checklistSessionService
      )
    case .checklistCategories:
      ChecklistCategoryListView(catalogService: appEnvironment.checklistCatalogService)
    case .checklistCategoryDetail(let payload):
      ChecklistCategoryDetailView(
        payload: payload,
        catalogService: appEnvironment.checklistCatalogService
      )
    case .checklistTemplateDetail(let payload):
      let panelViewModel = viewModel
      ChecklistTemplateDetailView(
        payload: payload,
        catalogService: appEnvironment.checklistCatalogService,
        sessionService: appEnvironment.checklistSessionService,
        onOpenSession: { [weak panelViewModel] session in
          guard let panelViewModel else { return }
          let destination = PanelManagerViewModel.CommandDestination.checklistSession(session)
          // Session -> Edit -> Continue goes back to the session already in the stack instead of piling up screens.
          if let index = panelViewModel.commandPath.lastIndex(of: destination) {
            panelViewModel.commandPath.removeSubrange((index + 1)...)
          } else {
            panelViewModel.commandPath.append(destination)
          }
        }
      )
    case .checklistSession(let payload):
      let environment = appEnvironment
      let panelViewModel = viewModel
      ChecklistSessionView(
        payload: payload,
        catalogService: appEnvironment.checklistCatalogService,
        sessionService: appEnvironment.checklistSessionService,
        locationProvider: { [weak environment] in
          environment?.lastKnownLocation
        },
        onEditTemplate: { [weak panelViewModel] templateId in
          let editor = PanelManagerViewModel.CommandDestination.checklistTemplateDetail(
            ChecklistTemplateDetailPayload(templateId: templateId, startEditable: true)
          )
          // A double tap (wet fingers, rough sea) must not stack two editors.
          guard panelViewModel?.commandPath.last != editor else { return }
          panelViewModel?.commandPath.append(editor)
        }
      )
    }
  }

  private func startDraftPositionAdjustment(
    for draftViewModel: WaypointDetailViewModel,
    itemID: UUID
  ) {
    // A wet-finger double tap before the panel finishes suspending must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let panelViewModel = viewModel
    let appViewModel = self.appViewModel
    chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: draftViewModel.currentCoordinate,
      onCancel: { [weak draftViewModel, weak appViewModel, weak panelViewModel] in
        guard let draftViewModel, let panelViewModel,
              appViewModel?.activeWaypointDetailViewModel === draftViewModel,
              Self.isSuspendedOnWaypointDraft(panelViewModel, draftItemID: itemID) else {
          Self.clearOrphanedDraftSession(
            draftViewModel: draftViewModel,
            appViewModel: appViewModel,
            panelViewModel: panelViewModel,
            draftItemID: itemID
          )
          return
        }
        panelViewModel.resumePanel()
      },
      onConfirm: { [weak draftViewModel, weak appViewModel, weak panelViewModel] newCoord in
        guard let draftViewModel, let panelViewModel,
              appViewModel?.activeWaypointDetailViewModel === draftViewModel,
              Self.isSuspendedOnWaypointDraft(panelViewModel, draftItemID: itemID) else {
          Self.clearOrphanedDraftSession(
            draftViewModel: draftViewModel,
            appViewModel: appViewModel,
            panelViewModel: panelViewModel,
            draftItemID: itemID
          )
          return
        }
        draftViewModel.updateCoordinate(newCoord)
        panelViewModel.updateActiveWaypointDraftCoordinate(newCoord)
        panelViewModel.resumePanel()
      }
    )
    panelViewModel.suspendPanel()
  }

  static func isSuspendedOnWaypointDraft(
    _ panelViewModel: PanelManagerViewModel?,
    draftItemID: UUID
  ) -> Bool {
    guard let panelViewModel, panelViewModel.isSuspended,
          case .waypointDraft(let item) = panelViewModel.commandPath.last else {
      return false
    }
    return item.id == draftItemID
  }

  static func clearOrphanedDraftSession(
    draftViewModel: WaypointDetailViewModel?,
    appViewModel: AppViewModel?,
    panelViewModel: PanelManagerViewModel?,
    draftItemID: UUID
  ) {
    // `WaypointDetailView.onDisappear` skipped cleanup while the adjustment session was active.
    // Drop only this `.waypointDraft` entry too so pressing Back never lands on a draftless screen.
    draftViewModel?.cancelDraft()
    if let draftViewModel, appViewModel?.activeWaypointDetailViewModel === draftViewModel {
      appViewModel?.activeWaypointDetailViewModel = nil
    }
    panelViewModel?.commandPath.removeAll { destination in
      if case .waypointDraft(let item) = destination { return item.id == draftItemID }
      return false
    }
  }
}

@MainActor
private struct WaypointListContainer: View {
  @State private var viewModel: WaypointListViewModel

  init(
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService
  ) {
    _viewModel = State(
      wrappedValue: WaypointListViewModel(
        waypointService: waypointService,
        activeNavigationService: activeNavigationService
      )
    )
  }

  var body: some View {
    WaypointListView(viewModel: viewModel)
  }
}

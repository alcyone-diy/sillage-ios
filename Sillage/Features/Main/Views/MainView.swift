//
//  MainView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-03-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct ContentView: View {
  let trackService: TrackService
  let checklistCatalogService: ChecklistCatalogService
  let checklistSessionService: ChecklistSessionService

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(ChartCatalogService.self) private var chartCatalogService
  @Environment(AnchorViewModel.self) private var anchorViewModel
  @Environment(PermissionService.self) private var permissionService
  @Environment(ActiveTrackViewModel.self) private var activeTrackViewModel
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(OfflineSelectionViewModel.self) private var offlineSelectionViewModel
  @Environment(\.marineTheme) private var marineTheme
  @Environment(AppEnvironment.self) private var appEnvironment

  @State private var checklistOverlayViewModel = ChecklistOverlayViewModel()
  @State private var panelManagerViewModel = PanelManagerViewModel()
  @State private var localSheetPresented: Bool = false
  @State private var permissionGateType: PermissionGateType? = nil
  @State private var screenRegions: ScreenRegions? = nil
  /// Bottom edge (global coordinates) of the top overlays: HUD and the banners stacked under it.
  @State private var topOverlaysBottomEdge: CGFloat?
  @State private var spotlightMetric: TelemetryMetric? = nil
  /// Floating card detent chosen during opening `floatingCardDetentGeneration`; any newer opening reads as medium.
  /// Why not reset it on close: the closing card would shrink during its exit, and `suspendPanel()` (waypoint
  /// position picking) also closes, yet `resumePanel()` must bring the card back at the height it had.
  @State private var floatingCardChosenDetent: FloatingCardDetent = .medium
  @State private var floatingCardDetentGeneration = 0

  // Same diameter as the FAB buttons (shared with `MarineFABStyle`), needed to line the native compass up with them.
  @MarineFABDiameter private var fabSide: CGFloat

  private var floatingCardDetent: FloatingCardDetent {
    floatingCardDetentGeneration == panelManagerViewModel.openGeneration ? floatingCardChosenDetent : .medium
  }

  private var floatingCardDetentBinding: Binding<FloatingCardDetent> {
    Binding(
      get: { floatingCardDetent },
      set: { newDetent in
        floatingCardChosenDetent = newDetent
        floatingCardDetentGeneration = panelManagerViewModel.openGeneration
      }
    )
  }

  private var interactionState: ChartInteractionState {
    chartViewModel.interactionState
  }

  private var isAnchorAlertActive: Bool {
    MainPresentationPolicy.isAnchorAlertPresented(
      status: anchorViewModel.status,
      isAlertSilenced: anchorViewModel.isAlertSilenced
    )
  }

  var body: some View {
    GeometryReader { geo in
      let isActionCardActive = interactionState.isActionConfirmationCardActive
      let layout = MainScreenLayout(
        windowSize: geo.size,
        globalMaxY: geo.frame(in: .global).maxY,
        safeArea: geo.safeAreaInsets,
        windowControlsTopInset: MainScreenLayout.windowControlsTopInset(geo),
        isCompactSizeClass: horizontalSizeClass == .compact || verticalSizeClass == .compact,
        screenRegions: screenRegions,
        fabSide: fabSide,
        activePanel: panelManagerViewModel.activePanel,
        isAnchorAlertActive: isAnchorAlertActive,
        floatingCardDetent: floatingCardDetent,
        topOverlaysBottomEdge: topOverlaysBottomEdge,
        hudBottomEdge: screenRegions == nil ? nil : chartViewModel.hudBottomEdge,
        isActionConfirmationCardActive: isActionCardActive,
        actionConfirmationCardHeight: isActionCardActive ? panelManagerViewModel.actionConfirmationCardHeight : 0,
        actionConfirmationCardBottomPadding: isActionCardActive ? panelManagerViewModel.actionConfirmationCardBottomPadding : 0,
        hasActiveRoute: !isActionCardActive && activeNavigationService.resolvedRoute != nil,
        hasActiveChecklists: !isActionCardActive && checklistOverlayViewModel.hasActiveChecklists
      )

      // ZStack so the map occupies the entire space (ignoring safe areas)
      ZStack {
        // Conditional display of the map (if the current map source was successfully found)
        if chartCatalogService.currentChartSource != nil {
          MapLibreView(
            compassMargins: layout.compassMargins,
            compassScale: layout.compassScale,
            onAnchorTapped: {
              panelManagerViewModel.openAnchorAlarmPanel()
            }
          )
          .ignoresSafeArea() // Essential for full-screen immersion
        } else {
          // Fallback view if MBTiles data cannot be loaded
          VStack {
            ProgressView()
              .padding()
            Text("Loading marine charts…")
              .foregroundColor(.secondary)
          }
        }

        MapCalloutView(
          calloutViewModel: chartViewModel.calloutViewModel,
          chartViewModel: chartViewModel,
          isSuppressed: isAnchorAlertActive
        )
        .ignoresSafeArea()
        .onChange(of: panelManagerViewModel.activePanel) { _, newPanel in
          if newPanel != .none {
            chartViewModel.dismissTransientTools()
            // Cancel any active position picker when an external flow reopens the panel so it never stays stuck
            // underneath or blocks re-entry. Normal `resumePanel()` is unaffected because confirm/cancel clear the
            // session before invoking their callbacks.
            if chartViewModel.waypointAdjustmentSession != nil {
              chartViewModel.cancelWaypointPositionAdjustment()
            }
            spotlightMetric = nil
          }
        }
        .onChange(of: interactionState.isActionConfirmationCardActive) { _, isActive in
          if isActive {
            spotlightMetric = nil
          }
        }

        interactionHUD

        // UI Overlay (Focus Mode during Action Confirmation Cards: Top Dashboard & Command Panel Button hidden;
        // Location Button remains visible elevated above the card)
        VStack {
          if !interactionState.isActionConfirmationCardActive {
            MainTopOverlaysView(
              windowControlsInset: layout.windowControlsTopInset,
              hudTrailingInset: layout.hudTrailingInset,
              isAnchorAlertActive: isAnchorAlertActive,
              onMetricTapped: { metric in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                  spotlightMetric = metric
                }
              },
              onEditModeOpened: {
                spotlightMetric = nil
              },
              onBottomEdgeChanged: { bottomEdge in
                if topOverlaysBottomEdge != bottomEdge {
                  topOverlaysBottomEdge = bottomEdge
                }
              }
            )
          }

          Spacer()

          MainBottomControlsView(
            layout: layout,
            fabSide: fabSide,
            isActionConfirmationCardActive: interactionState.isActionConfirmationCardActive,
            checklistOverlayViewModel: checklistOverlayViewModel,
            onRequestLocationPermission: presentPermissionGate,
            onOpenActiveChecklists: presentActiveChecklists
          )
        }

        // Temporary enlarged telemetry readout; rendered outside top overlays so it never shifts `hudBottomEdge`.
        TelemetrySpotlightOverlay(selectedMetric: $spotlightMetric)

        if let controlsLayout = layout.controlsLayout {
          MainSideControlsView(
            layout: controlsLayout,
            checklistOverlayViewModel: checklistOverlayViewModel,
            onRequestLocationPermission: presentPermissionGate,
            onOpenActiveChecklists: presentActiveChecklists
          )
        }

        // Maps-style floating card (`PanelPresentation.floatingCard`: iPad, iPhone Duo inner screen)
        // Wrap the conditional outside `if layout.isFloatingCardOpen` so SwiftUI still evaluates `.transaction`
        // on the removal pass (`true -> false`) even if preempted during an animated parent transaction.
        Group {
          if layout.isFloatingCardOpen {
            FloatingPanelCard(
              detent: floatingCardDetentBinding,
              availableHeight: layout.floatingCardAvailableHeight,
              onClose: { panelManagerViewModel.closePanel() }
            ) {
              commandPanelContainer
            }
            // A new identity per opening, set in the same update as `activePanel`: reopening while the previous card is
            // still leaving never inherits its frozen closing drag.
            .id(panelManagerViewModel.openGeneration)
            .frame(width: layout.floatingCardWidth)
            .padding(MarineTheme.Spacing.floatingCardMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .transition(.move(edge: .bottom).combined(with: .opacity))
          }
        }
        .transaction { transaction in
          if isAnchorAlertActive {
            transaction.disablesAnimations = true
          }
        }
        .zIndex(1)
      }
      .environment(\.physicalSafeArea, geo.safeAreaInsets)
      .environment(\.windowControlsTopInset, layout.windowControlsTopInset)
      .background {
        ScreenRegionsReader { screenRegions = $0 }
      }
      .onChange(of: panelManagerViewModel.activePanel, initial: true) { _, newPanel in
        if layout.useNativeSheet && !isAnchorAlertActive {
          localSheetPresented = (newPanel != .none)
        }
      }
      .onChange(of: layout.useNativeSheet) { _, isNowSheet in
        var transaction = Transaction()
        transaction.disablesAnimations = true

        withTransaction(transaction) {
          if isNowSheet && !isAnchorAlertActive {
            // Regular -> compact width: the floating card vanishes instantly, the native sheet appears instantly.
            localSheetPresented = (panelManagerViewModel.activePanel != .none)
          } else {
            // Compact -> regular width: the native sheet vanishes instantly, the floating card appears instantly.
            localSheetPresented = false
          }
        }
      }
      .onChange(of: localSheetPresented) { _, isPresented in
        if isPresented {
          // Dismiss any root overlay sheet before presenting the iPhone portrait Command Panel sheet
          // so the two UIKit modal presentations do not collide on the same hosting controller.
          dismissAllRootSheets()
        } else if layout.useNativeSheet && panelManagerViewModel.activePanel != .none {
          // Only bubble up the dismissal to global state if we are STILL in Native Sheet mode.
          // This confirms it was an explicit user swipe down, not a switch to the floating card after a size class
          // change.
          panelManagerViewModel.closePanel()
        }
      }
      // Native sheet (`PanelPresentation.nativeSheet`: iPhone, iPhone Duo outer screen, compact iPad windows)
      .sheet(
        isPresented: commandSheetBinding,
        onDismiss: {
          panelManagerViewModel.handleSheetDismissed()
        }
      ) {
        if layout.useNativeSheet {
          commandPanelContainer
            .appEnvironmentServices(appEnvironment)
            .environment(panelManagerViewModel)
            .presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationDragIndicator(.visible)
        } else {
          // Immediately render nothing during UIKit's teardown phase to prevent center-screen flashing
          Color.clear
            .presentationBackground(.clear)
        }
      }
    }
    .fullScreenCover(
      isPresented: Binding(
        get: { isAnchorAlertActive },
        set: { _ in }
      )
    ) {
      AnchorAlertView()
        .environment(anchorViewModel)
        .environment(\.marineTheme, appViewModel.marineTheme)
    }
    .onChange(of: permissionService.locationStatus) { _, status in
      if status == .authorized {
        panelManagerViewModel.finalizePendingLocationAction()
        activeTrackViewModel.finalizePendingLocationAction()
        permissionGateType = nil
        activeTrackViewModel.pendingPermissionGate = nil
      }
    }
    // Observe `isAnchorAlertActive` (not `anchorViewModel.status` alone) so escalating a silenced GPS alarm
    // (`status` already `.dragging`, `isAlertSilenced` flipping `true -> false`) dismisses open panels, sheets,
    // spotlights, and adjustment HUDs instead of leaving UIKit unable to present `AnchorAlertView`.
    .onChange(of: isAnchorAlertActive, initial: true) { _, isActive in
      guard isActive else { return }
      spotlightMetric = nil
      if localSheetPresented {
        localSheetPresented = false
      }
      MainPresentationPolicy.preemptForAnchorAlert(
        permissionGate: &permissionGateType,
        appViewModel: appViewModel,
        panelManagerViewModel: panelManagerViewModel,
        chartViewModel: chartViewModel,
        anchorViewModel: anchorViewModel,
        activeTrackViewModel: activeTrackViewModel,
        offlineSelectionViewModel: offlineSelectionViewModel,
        checklistOverlayViewModel: checklistOverlayViewModel
      )
    }
    .alert(
      isPresented: importErrorAlertBinding,
      error: appViewModel.importError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
    .onChange(of: appViewModel.waypointDraft) { _, draft in
      guard draft != nil else { return }
      if localSheetPresented {
        localSheetPresented = false
        panelManagerViewModel.closePanel()
      }
      if permissionGateType != nil {
        permissionGateType = nil
      }
      if checklistOverlayViewModel.isSheetPresented {
        checklistOverlayViewModel.isSheetPresented = false
      }
    }
    // Single root sheet for mutually exclusive overlay modals, with explicit environment re-injection so
    // `PresentationHostingController.bridgedPresentation` always resolves `@Observable` dependencies.
    .sheet(
      item: activeSheetBinding,
      onDismiss: {
        // Clear checklist navigation stack only after the dismiss animation completes (no pop flash),
        // and only when checklists are not currently presented (switching directly from another sheet
        // into `presentActiveChecklists()` pre-populates `navigationPath` while `isSheetPresented` is true).
        if !checklistOverlayViewModel.isSheetPresented && !checklistOverlayViewModel.navigationPath.isEmpty {
          checklistOverlayViewModel.navigationPath.removeAll()
        }
      }
    ) { sheet in
      switch sheet {
      case .permissionGate(let gateType):
        PermissionGateView(type: gateType)
          .modalSheetPresentation(
            permissionService: permissionService,
            marineTheme: marineTheme
          )
      case .waypointDraft(let item):
        WaypointDraftSheetView(item: item)
          .appEnvironmentServices(appEnvironment)
          .environment(panelManagerViewModel)
          .presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
      case .activeChecklists:
        ActiveChecklistsSheetView(
          viewModel: checklistOverlayViewModel,
          catalogService: checklistCatalogService,
          sessionService: checklistSessionService
        )
        .appEnvironmentServices(appEnvironment)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
      }
    }
    .environment(panelManagerViewModel)
    .onChange(of: appViewModel.pendingNotificationIntent, initial: true) { _, intent in
      guard let intent else { return }
      // Why: consume without opening a panel (even for `.barometerDrop`) while `AnchorAlertView` is active;
      // arming `activePanel = .command` underneath collides with `fullScreenCover` dismissal and covers the
      // live chart upon "SILENCE ALERT", whereas weather alerts stay visible via `MessageService`'s badge.
      if MainPresentationPolicy.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: isAnchorAlertActive) {
        panelManagerViewModel.dispatchNotificationIntent(intent)
      }
      appViewModel.pendingNotificationIntent = nil
    }
    .task {
      await checklistOverlayViewModel.observe(service: checklistSessionService)
    }
    #if DEBUG
    .task {
      guard case .ready(let container) = appEnvironment.state,
            let shotRequest = container.screenshotScenario?.shotRequest else {
        return
      }
      await ScreenshotShotDriver.apply(
        request: shotRequest,
        chartViewModel: chartViewModel,
        chartCatalogService: chartCatalogService,
        panelManagerViewModel: panelManagerViewModel,
        routeService: container.routeService,
        offlineSelectionViewModel: offlineSelectionViewModel,
        savedTrackDisplayViewModel: container.savedTrackDisplayViewModel,
        barometerViewModel: container.barometerViewModel
      )
    }
    #endif
  }

  // MARK: - Subviews

  @ViewBuilder
  private var interactionHUD: some View {
    switch interactionState {
    case .selectingOfflineRegion:
      OfflineSelectionHUD()
    case .adjustingAnchor:
      AnchorAdjustHUD()
        .transition(.opacity)
    case .preparingDropAnchor:
      AnchorDropHUD()
        .transition(.opacity)
    case .pickingPosition:
      WaypointAdjustHUD()
        .transition(.opacity)
    case .buildingRoute:
      RouteBuilderHUD(isSuppressed: isAnchorAlertActive)
        .transition(.opacity)
    case .browsing, .callout, .measuring:
      EmptyView()
    }
  }

  private var commandPanelContainer: some View {
    MainCommandPanelContainer(
      trackService: trackService,
      checklistCatalogService: checklistCatalogService,
      checklistSessionService: checklistSessionService,
      isAnchorAlertActive: isAnchorAlertActive
    )
  }

  // MARK: - Modal Bindings & Coordination

  private var commandSheetBinding: Binding<Bool> {
    let isShown = MainPresentationPolicy.isCommandSheetPresented(
      isLocalSheetPresented: localSheetPresented,
      isAnchorAlertPresented: isAnchorAlertActive
    )
    return Binding(
      get: { isShown },
      set: { newValue in
        if !newValue && localSheetPresented {
          localSheetPresented = false
        } else if newValue && !isAnchorAlertActive {
          localSheetPresented = true
        }
      }
    )
  }

  private var importErrorAlertBinding: Binding<Bool> {
    let isShown = MainPresentationPolicy.isImportErrorAlertPresented(
      showImportError: appViewModel.showImportError,
      isAnchorAlertPresented: isAnchorAlertActive
    )
    return Binding(
      get: { isShown },
      set: { newValue in
        if !newValue && appViewModel.showImportError {
          appViewModel.showImportError = false
        } else if newValue && !isAnchorAlertActive {
          appViewModel.showImportError = true
        }
      }
    )
  }

  private var activeSheetBinding: Binding<MainSheet?> {
    let currentSheet = MainPresentationPolicy.resolveActiveSheet(
      permissionGate: permissionGateType,
      waypointDraft: appViewModel.waypointDraft,
      isChecklistsPresented: checklistOverlayViewModel.isSheetPresented,
      isAnchorAlertPresented: isAnchorAlertActive
    )
    return Binding(
      get: { currentSheet },
      set: { newSheet in
        guard newSheet == nil, let currentSheet else { return }
        MainPresentationPolicy.dismissSheet(
          currentSheet,
          permissionGate: &permissionGateType,
          waypointDraft: &appViewModel.waypointDraft,
          onDismissChecklists: { checklistOverlayViewModel.isSheetPresented = false }
        )
      }
    )
  }

  private func dismissAllRootSheets() {
    MainPresentationPolicy.dismissRootSheets(
      permissionGate: &permissionGateType,
      appViewModel: appViewModel,
      panelManagerViewModel: panelManagerViewModel,
      checklistOverlayViewModel: checklistOverlayViewModel
    )
  }

  private func presentPermissionGate(_ gate: PermissionGateType) {
    if localSheetPresented {
      localSheetPresented = false
      panelManagerViewModel.closePanel()
    }
    if checklistOverlayViewModel.isSheetPresented {
      checklistOverlayViewModel.isSheetPresented = false
    }
    if appViewModel.waypointDraft != nil {
      appViewModel.waypointDraft = nil
    }
    permissionGateType = gate
  }

  private func presentActiveChecklists() {
    if localSheetPresented {
      localSheetPresented = false
      panelManagerViewModel.closePanel()
    }
    if permissionGateType != nil {
      permissionGateType = nil
    }
    if appViewModel.waypointDraft != nil {
      appViewModel.waypointDraft = nil
    }
    checklistOverlayViewModel.openActiveChecklists()
  }
}

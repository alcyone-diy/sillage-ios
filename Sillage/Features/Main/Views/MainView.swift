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
import CoreLocation
import OSLog

struct ContentView: View {
  let trackService: TrackService
  let checklistCatalogService: ChecklistCatalogService
  let checklistSessionService: ChecklistSessionService

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(ChartViewModel.self) var chartViewModel
  @Environment(ChartCatalogService.self) private var chartCatalogService
  @Environment(TrackRecordingService.self) private var trackRecordingService
  @Environment(WaypointService.self) private var waypointService
  @Environment(AnchorViewModel.self) private var anchorViewModel
  @Environment(PermissionService.self) private var permissionService
  @Environment(ActiveTrackViewModel.self) private var activeTrackViewModel
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(ActiveRouteAlertViewModel.self) private var activeRouteAlerts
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

  /// Root-level overlay modal sheets presented by `ContentView` (excluding the iPhone portrait
  /// Command Panel sheet, which lives on the inner `ZStack` with background interaction).
  /// Unified behind a single `.sheet(item:)` so these mutually exclusive modals never stack or conflict.
  enum MainSheet: Identifiable, Equatable {
    case permissionGate(PermissionGateType)
    case waypointDraft(CoordinateWrapper)
    case activeChecklists

    var id: String {
      switch self {
      case .permissionGate(let type):
        "permissionGate-\(type.id)"
      case .waypointDraft(let item):
        "waypointDraft-\(item.id.uuidString)"
      case .activeChecklists:
        "activeChecklists"
      }
    }
  }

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
    Self.isAnchorAlertPresented(
      status: anchorViewModel.status,
      isAlertSilenced: anchorViewModel.isAlertSilenced
    )
  }

  var body: some View {
    GeometryReader { geo in
      let presentation = PanelPresentation.resolve(
        isCompactSizeClass: horizontalSizeClass == .compact || verticalSizeClass == .compact
      )
      let useNativeSheet = presentation == .nativeSheet
      // `nil` on every screen without a side column or a fold: the two bottom corners are used, as before.
      let controlsLayout = mapControlsLayout(safeArea: geo.safeAreaInsets)
      let windowControlsInset = Self.windowControlsTopInset(geo)
      let isFloatingCardOpen = Self.isFloatingCardPresented(
        presentation: presentation,
        activePanel: panelManagerViewModel.activePanel,
        isAnchorAlertPresented: isAnchorAlertActive
      )
      let floatingCardWidth = PanelPresentation.floatingCardWidth(windowWidth: geo.size.width)
      // Room taken on the trailing side by a floating card beside the chart, `0` when it is closed or spans the
      // window: a full-width card covers the bottom of the chart like the iPhone sheet, so nothing moves aside.
      let floatingCardInset: CGFloat =
        isFloatingCardOpen && PanelPresentation.isFloatingCardBesideChart(windowWidth: geo.size.width)
        ? floatingCardWidth + MarineTheme.Spacing.floatingCardMargin : 0
      // The HUD column moves aside when the card reaches the top overlays: at the large detent, and at medium on
      // short windows (iPhone Duo, Stage Manager) where half the height comes up to a 2-row HUD and its banners.
      // Compared in global coordinates, those of `topOverlaysBottomEdge`.
      let floatingCardMediumTop = geo.frame(in: .global).maxY - MarineTheme.Spacing.floatingCardMargin
        - FloatingCardLayout(availableHeight: geo.size.height - 2 * MarineTheme.Spacing.floatingCardMargin).mediumHeight
      let hudTrailingInset: CGFloat =
        floatingCardInset > 0 && PanelPresentation.floatingCardReachesTopOverlays(
          detent: floatingCardDetent,
          mediumTop: floatingCardMediumTop,
          topOverlaysBottom: topOverlaysBottomEdge
        )
        ? floatingCardInset + MarineTheme.Spacing.floatingCardMargin : 0
      // Why: on wide windows the action card is capped and centered, so it no longer reaches the locate button; raising
      // the button above it would leave it floating mid-screen for nothing.
      let actionCardClearsLeadingControls = ActionOverlayLayout.cardClearsLeadingControls(
        windowWidth: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
        leadingControlsWidth: ActionOverlayLayout.leadingControlsWidth(
          fabSide: fabSide,
          leadingInset: geo.safeAreaInsets.leading
        )
      )
      // With `controlsLayout` (iPhone Duo side column) only the scale stays in the leading corner; it keeps rising
      // above any card, as before (not verified on the Duo inner screen).
      let locationButtonBottomPadding = resolvedLocationButtonBottomPadding(
        clearsActionCard: controlsLayout == nil && actionCardClearsLeadingControls
      )

      // ZStack so the map occupies the entire space (ignoring safe areas)
      ZStack {

        // Conditional display of the map (if the current map source was successfully found)
        if chartCatalogService.currentChartSource != nil {
          MapLibreView(
            compassMargins: compassMargins(
              for: controlsLayout,
              safeArea: geo.safeAreaInsets,
              locationButtonBottomPadding: locationButtonBottomPadding
            ),
            compassScale: fabSide / MarineTheme.Spacing.compassSize,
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

        // UI Overlay (Focus Mode during Action Confirmation Cards: Top Dashboard & Command Panel Button hidden; Location Button remains visible elevated above the card)
        VStack {
          if !interactionState.isActionConfirmationCardActive {
            VStack {
            // Top Marine Dashboard
            marineDashboard(windowControlsInset: windowControlsInset)

            // Stacked under the HUD (not at a fixed offset) so it never overlaps a 2-row HUD.
            if let highlight = chartCatalogService.highlightedOfflineRegion {
              OfflineHighlightHUD(
                region: highlight,
                onRecenter: {
                  chartViewModel.fitBounds(highlight.bounds)
                },
                onDismiss: {
                  withAnimation {
                    chartCatalogService.clearOfflineRegionHighlight()
                  }
                }
              )
              .padding(.horizontal)
              .transition(.move(edge: .top).combined(with: .opacity))
            }

            if activeRouteAlerts.banner != nil {
              ActiveRouteStatusView()
                .padding(.horizontal)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if Self.isSilencedAnchorAlarmBannerVisible(
              status: anchorViewModel.status,
              isAlertSilenced: anchorViewModel.isAlertSilenced
            ) {
              AnchoringStatusCapsuleView(anchorViewModel: anchorViewModel) {
                panelManagerViewModel.openAnchorAlarmPanel()
              }
              .padding(.horizontal)
              .transition(.move(edge: .top).combined(with: .opacity))
            }
            }
            // Never wider than the room left beside the card: an overflowing overlay would widen the ZStack, shifting
            // the chart and pushing the floating card off the trailing edge.
            .frame(minWidth: 0, maxWidth: .infinity)
            // Why: the floating card is drawn above the overlay; once it reaches the top overlays (large detent, or
            // medium on a short window) it would hide the end of the HUD and the banners, so a vital instrument such
            // as RNG would be cut off while the panel is open.
            .padding(.trailing, hudTrailingInset)
            .animation(.easeInOut(duration: 0.25), value: hudTrailingInset)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottomEdge in
              if topOverlaysBottomEdge != bottomEdge { topOverlaysBottomEdge = bottomEdge }
            }
          }

          Spacer()

          // Bottom Floating Action Buttons
          if controlsLayout == nil {
            HStack(alignment: .bottom) {
              VStack(alignment: .leading, spacing: 16) {
                mapScale

                // Reserves the second button row, taken by the native MapLibre compass floating above the locate button
                Color.clear
                  .frame(width: MarineTheme.Spacing.compassSize, height: fabSide)
                  .accessibilityHidden(true)

                // Location / Recenter Button (ALWAYS DISPLAYED)
                locationButton
                  .padding()
                  .padding(.bottom, locationButtonBottomPadding)
                  // Animated on the padding itself: it also changes with an open card (rotation, window resize).
                  .animation(.easeInOut(duration: 0.25), value: locationButtonBottomPadding)
              }

              Spacer()

              if !interactionState.isActionConfirmationCardActive {
                let resolvedRoute = activeNavigationService.resolvedRoute
                VStack(spacing: MarineTheme.Spacing.extraLarge) {
                  if checklistOverlayViewModel.hasActiveChecklists {
                    checklistButton
                      .transition(.scale.combined(with: .opacity))
                  }

                  if resolvedRoute != nil {
                    routeButton
                      .transition(.scale.combined(with: .opacity))
                  }

                  // Command Panel Button (NEVER DISPLAYED when an action confirmation card is active)
                  // Hidden while the floating card is open: the card closes with a swipe anywhere on it, and the
                  // button would sit far from it. The iPhone Duo keeps it: its controls live in `sideControls`.
                  if !isFloatingCardOpen {
                    CommandButtonView()
                      .transition(.scale.combined(with: .opacity))
                  }
                }
                .animation(.easeInOut(duration: 0.25), value: checklistOverlayViewModel.hasActiveChecklists)
                .animation(.easeInOut(duration: 0.25), value: resolvedRoute != nil)
                .padding()
                .padding(.bottom, MarineTheme.Spacing.fabBottomDefault)
                // The floating card rests in the bottom-trailing corner: the buttons move beside it, never under it.
                .padding(.trailing, floatingCardInset)
                .animation(.easeInOut(duration: 0.25), value: floatingCardInset)
              }
            }
          } else {
            // The buttons live in `sideControls`; only the scale stays in its corner.
            HStack {
              mapScale
                .padding(.vertical)
                .padding(.bottom, locationButtonBottomPadding)
              Spacer()
            }
          }
        }
        .animation(.easeInOut(duration: 0.25), value: activeRouteAlerts.banner)

        // Temporary enlarged telemetry readout; rendered outside `marineDashboard` so it never shifts `hudBottomEdge`.
        TelemetrySpotlightOverlay(selectedMetric: $spotlightMetric)

        if let controlsLayout {
          sideControls(controlsLayout)
        }

        // 2. Maps-style floating card (`PanelPresentation.floatingCard`: iPad, iPhone Duo inner screen)
        // Wrap the conditional outside `if isFloatingCardOpen` so SwiftUI still evaluates `.transaction`
        // on the removal pass (`true -> false`) even if preempted during an animated parent transaction.
        Group {
          if isFloatingCardOpen {
            FloatingPanelCard(
              detent: floatingCardDetentBinding,
              availableHeight: geo.size.height - 2 * MarineTheme.Spacing.floatingCardMargin,
              onClose: { panelManagerViewModel.closePanel() }
            ) {
              panelView
            }
            // A new identity per opening, set in the same update as `activePanel`: reopening while the previous card is
            // still leaving never inherits its frozen closing drag.
            .id(panelManagerViewModel.openGeneration)
            .frame(width: floatingCardWidth)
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
      .environment(\.windowControlsTopInset, windowControlsInset)
      .background {
        ScreenRegionsReader { screenRegions = $0 }
      }
      .onChange(of: panelManagerViewModel.activePanel, initial: true) { _, newPanel in
        if useNativeSheet && !isAnchorAlertActive {
          localSheetPresented = (newPanel != .none)
        }
      }
      .onChange(of: useNativeSheet) { _, isNowSheet in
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
        } else if useNativeSheet && panelManagerViewModel.activePanel != .none {
          // Only bubble up the dismissal to global state if we are STILL in Native Sheet mode.
          // This confirms it was an explicit user swipe down, not a switch to the floating card after a size class
          // change.
          panelManagerViewModel.closePanel()
        }
      }
      // 3. The native sheet (`PanelPresentation.nativeSheet`: iPhone, iPhone Duo outer screen, compact iPad windows)
      .sheet(
        isPresented: commandSheetBinding,
        onDismiss: {
          panelManagerViewModel.handleSheetDismissed()
        }
      ) {
        if useNativeSheet {
          panelView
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
      } // End of Main ZStack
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
      if panelManagerViewModel.activePanel != .none || panelManagerViewModel.isSuspended {
        panelManagerViewModel.closePanel()
      }
      // Dismiss any active root sheet, callout/measure sheet, or child panel modal so none of them can block
      // the critical dragging-anchor fullScreenCover or reappear once the sailor silences the alert.
      dismissAllRootSheets()
      chartViewModel.dismissTransientTools()
      panelManagerViewModel.cancelPendingAction()
      anchorViewModel.cancelPendingAction()
      activeTrackViewModel.cancelPendingLocationAction()
      if activeTrackViewModel.pendingPermissionGate != nil {
        activeTrackViewModel.pendingPermissionGate = nil
      }
      if activeTrackViewModel.showStopConfirmation {
        activeTrackViewModel.showStopConfirmation = false
      }
      if activeTrackViewModel.recordingError != nil {
        activeTrackViewModel.recordingError = nil
      }
      // Clear any active position picker or anchor adjustment HUD after closing the panel so it does not
      // remain as a zombie HUD once the sailor silences the dragging alert to inspect the chart.
      if chartViewModel.waypointAdjustmentSession != nil {
        chartViewModel.cancelWaypointPositionAdjustment()
      }
      if anchorViewModel.isAdjustingAnchor {
        anchorViewModel.cancelAdjustAnchor()
      }
      if anchorViewModel.isPreparingDropAnchor {
        anchorViewModel.cancelPreparingDropAnchor()
      }
      if offlineSelectionViewModel.isSelectionModeActive {
        offlineSelectionViewModel.resetSelection()
      }
      if chartViewModel.routeBuilderViewModel.isActive {
        chartViewModel.routeBuilderViewModel.cancel()
      }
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
        waypointDraftSheet(for: item)
          .appEnvironmentServices(appEnvironment)
          .environment(panelManagerViewModel)
          .presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
      case .activeChecklists:
        activeChecklistsSheet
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
      if Self.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: isAnchorAlertActive) {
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

  private var commandSheetBinding: Binding<Bool> {
    let isShown = Self.isCommandSheetPresented(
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

  static func isCommandSheetPresented(
    isLocalSheetPresented: Bool,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    // Yield immediately on the same render pass as the critical dragging-anchor fullScreenCover
    // so an open Command Panel sheet never blocks UIKit presentation on initial trigger or escalation.
    !isAnchorAlertPresented && isLocalSheetPresented
  }

  static func isFloatingCardPresented(
    presentation: PanelPresentation,
    activePanel: PanelManagerViewModel.ActivePanel,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    // Unmount immediately on the same render pass as `AnchorAlertView` so child sheets/alerts inside
    // `FloatingPanelCard` (which share the root `UIHostingController` on iPad) yield synchronously.
    presentation == .floatingCard && activePanel != .none && !isAnchorAlertPresented
  }

  private var importErrorAlertBinding: Binding<Bool> {
    let isShown = Self.isImportErrorAlertPresented(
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

  static func isImportErrorAlertPresented(
    showImportError: Bool,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    !isAnchorAlertPresented && showImportError
  }

  static func shouldDispatchNotificationIntent(
    _ intent: NotificationIntent,
    isAnchorAlertPresented: Bool
  ) -> Bool {
    !isAnchorAlertPresented
  }

  private var activeSheetBinding: Binding<MainSheet?> {
    let currentSheet = Self.resolveActiveSheet(
      permissionGate: permissionGateType,
      waypointDraft: appViewModel.waypointDraft,
      isChecklistsPresented: checklistOverlayViewModel.isSheetPresented,
      isAnchorAlertPresented: isAnchorAlertActive
    )
    return Binding(
      get: { currentSheet },
      set: { newSheet in
        guard newSheet == nil, let currentSheet else { return }
        Self.dismissSheet(
          currentSheet,
          permissionGate: &permissionGateType,
          waypointDraft: &appViewModel.waypointDraft,
          onDismissChecklists: { checklistOverlayViewModel.isSheetPresented = false }
        )
      }
    )
  }

  static func resolveActiveSheet(
    permissionGate: PermissionGateType?,
    waypointDraft: CoordinateWrapper?,
    isChecklistsPresented: Bool,
    isAnchorAlertPresented: Bool = false
  ) -> MainSheet? {
    // Yield immediately on the same render pass as the critical dragging-anchor fullScreenCover.
    guard !isAnchorAlertPresented else { return nil }
    if let gate = permissionGate {
      return .permissionGate(gate)
    }
    if let draft = waypointDraft {
      return .waypointDraft(draft)
    }
    if isChecklistsPresented {
      return .activeChecklists
    }
    return nil
  }

  static func dismissSheet(
    _ sheet: MainSheet,
    permissionGate: inout PermissionGateType?,
    waypointDraft: inout CoordinateWrapper?,
    onDismissChecklists: () -> Void
  ) {
    switch sheet {
    case .permissionGate(let gate):
      if permissionGate == gate {
        permissionGate = nil
      }
    case .waypointDraft(let item):
      if waypointDraft?.id == item.id {
        waypointDraft = nil
      }
    case .activeChecklists:
      onDismissChecklists()
    }
  }

  private func dismissAllRootSheets() {
    if permissionGateType != nil {
      permissionGateType = nil
      panelManagerViewModel.cancelPendingAction()
    }
    if appViewModel.showImportError {
      appViewModel.showImportError = false
      appViewModel.importError = nil
    }
    if appViewModel.waypointDraft != nil {
      appViewModel.waypointDraft = nil
      // Only clear `activeWaypointDetailViewModel` when a root draft sheet was actually active;
      // the Command Panel shares `activeWaypointDetailViewModel` for its own pushed `.waypointDraft`.
      if let draftVM = appViewModel.activeWaypointDetailViewModel, draftVM.editingWaypointID == nil {
        Self.clearOrphanedDraftSheet(draftViewModel: draftVM, appVM: appViewModel)
      }
    }
    if checklistOverlayViewModel.isSheetPresented {
      checklistOverlayViewModel.isSheetPresented = false
    }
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

  @ViewBuilder
  private var activeChecklistsSheet: some View {
    NavigationStack(path: $checklistOverlayViewModel.navigationPath) {
      ActiveChecklistListView(
        viewModel: checklistOverlayViewModel,
        sessionService: checklistSessionService
      )
      .navigationDestination(for: ChecklistOverlayDestination.self) { destination in
        switch destination {
        case .session(let route):
          let environment = self.appEnvironment
          let overlayViewModel = self.checklistOverlayViewModel
          ChecklistSessionView(
            payload: route,
            catalogService: checklistCatalogService,
            sessionService: checklistSessionService,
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
          let overlayViewModel = self.checklistOverlayViewModel
          ChecklistTemplateDetailView(
            templateId: templateId,
            catalogService: checklistCatalogService,
            sessionService: checklistSessionService,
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

  @ViewBuilder
  private func waypointDraftSheet(for item: CoordinateWrapper) -> some View {
    NavigationStack {
      if let draftViewModel = appViewModel.activeWaypointDetailViewModel {
        WaypointDetailView(
          viewModel: draftViewModel,
          onModifyPositionRequested: {
            startDraftPositionAdjustment(for: draftViewModel, item: item)
          }
        )
      } else {
        Color.clear.onAppear {
          Logger.navigation.error("Waypoint draft sheet appeared without an active draft ViewModel.")
        }
      }
    }
  }

  private func startDraftPositionAdjustment(
    for draftViewModel: WaypointDetailViewModel,
    item: CoordinateWrapper
  ) {
    // A wet-finger double tap before the sheet finishes dismissing must not start a second session.
    guard chartViewModel.waypointAdjustmentSession == nil else { return }
    let appVM = appViewModel
    let panelManager = panelManagerViewModel
    let anchorVM = anchorViewModel
    chartViewModel.startWaypointPositionAdjustment(
      initialCoordinate: draftViewModel.currentCoordinate,
      onCancel: { [weak draftViewModel, weak appVM, weak panelManager, weak anchorVM] in
        guard let draftViewModel, let appVM else { return }
        // Do not re-present the draft sheet on top of a panel or an active dragging-anchor alert.
        guard let panelManager, let anchorVM,
              Self.canPresentDraftSheet(
                activePanel: panelManager.activePanel,
                anchorStatus: anchorVM.status,
                isAnchorAlertSilenced: anchorVM.isAlertSilenced
              ) else {
          Self.clearOrphanedDraftSheet(draftViewModel: draftViewModel, appVM: appVM)
          return
        }
        let restoreCoord = draftViewModel.currentCoordinate ?? item.coordinate
        appVM.waypointDraft = CoordinateWrapper(
          coordinate: restoreCoord,
          defaultName: draftViewModel.name
        )
      },
      onConfirm: { [weak draftViewModel, weak appVM, weak panelManager, weak anchorVM] newCoord in
        guard let draftViewModel, let appVM else { return }
        guard let panelManager, let anchorVM,
              Self.canPresentDraftSheet(
                activePanel: panelManager.activePanel,
                anchorStatus: anchorVM.status,
                isAnchorAlertSilenced: anchorVM.isAlertSilenced
              ) else {
          Self.clearOrphanedDraftSheet(draftViewModel: draftViewModel, appVM: appVM)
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

  static func isAnchorAlertPresented(status: AnchorStatus, isAlertSilenced: Bool) -> Bool {
    status.isAlarm && !isAlertSilenced
  }

  static func isSilencedAnchorAlarmBannerVisible(status: AnchorStatus, isAlertSilenced: Bool) -> Bool {
    status.isAlarm && isAlertSilenced
  }

  static func canPresentDraftSheet(
    activePanel: PanelManagerViewModel.ActivePanel,
    anchorStatus: AnchorStatus,
    isAnchorAlertSilenced: Bool
  ) -> Bool {
    activePanel == .none && !isAnchorAlertPresented(status: anchorStatus, isAlertSilenced: isAnchorAlertSilenced)
  }

  static func clearOrphanedDraftSheet(
    draftViewModel: WaypointDetailViewModel,
    appVM: AppViewModel
  ) {
    draftViewModel.cancelDraft()
    if appVM.activeWaypointDetailViewModel === draftViewModel {
      appVM.activeWaypointDetailViewModel = nil
    }
  }

  @ViewBuilder
  private var panelView: some View {
    Group {
      switch panelManagerViewModel.activePanel {
      case .command:
        CommandPanelView(
          trackService: trackService,
          checklistCatalogService: checklistCatalogService,
          checklistSessionService: checklistSessionService
        )
      case .none:
        EmptyView()
      }
    }
    // MARK: - Architectural Constraint
    // These specific modals MUST remain attached to `panelView` instead of the root MainView.
    // Why? In SwiftUI on iOS, if a root View presents a native `.sheet` (the Command Panel in Portrait),
    // the root UIViewController is actively presenting a modal.
    // If we then trigger a `.alert` or `.sheet` from the ROOT view, iOS (UIKit) enforces a strict rule:
    // A UIViewController can only present one modal at a time. It will forcibly dismiss the active `.sheet`
    // to present the new `.alert`.
    // By attaching these modals directly to the content of the `.sheet` (`panelView`), the alert is presented
    // BY the sheet's UIViewController, safely layering over it without dismissing the panel.
    .permissionGateSheet(
      item: Binding(
        get: { isAnchorAlertActive ? nil : activeTrackViewModel.pendingPermissionGate },
        set: { activeTrackViewModel.pendingPermissionGate = $0 }
      )
    ) {
      activeTrackViewModel.cancelPendingLocationAction()
    }
    .alert(
      "Stop Track Recording",
      isPresented: Binding(
        get: { !isAnchorAlertActive && activeTrackViewModel.showStopConfirmation },
        set: { activeTrackViewModel.showStopConfirmation = $0 }
      )
    ) {
      Button("Stop", role: .destructive) {
        activeTrackViewModel.confirmStopRecording()
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("Are you sure you want to stop recording this track?")
    }
  }

  private func trackingIconName(for mode: ChartTrackingMode) -> MarineIcon {
    switch mode {
    case .free: return .trackingFree
    case .northUp: return .trackingNorthUp
    case .courseUp: return .trackingCourseUp
    }
  }

  /// Margins placing the native compass on the second button row, above the locate button.
  /// Horizontally it shares the locate button's center axis; vertically its center lines up with the center
  /// of the checklist button stacked above the command panel button (same size, same `extraLarge` spacing).
  /// Why: the compass is 40 pt while FABs are 44 pt (66 pt in Glove Mode), so both centers are derived from the FAB side.
  private func compassMargins(
    for layout: MapControlsLayout?,
    safeArea: EdgeInsets,
    locationButtonBottomPadding: CGFloat
  ) -> CGPoint {
    // MapLibre counts from the bottom-left corner of the safe area; a negative or oversized margin reaches into the side column.
    if let center = layout?.centers[.compass], let screenSize = screenRegions?.size {
      let half = MarineTheme.Spacing.compassSize / 2
      return CGPoint(
        x: center.x - safeArea.leading - half,
        y: screenSize.height - safeArea.bottom - center.y - half
      )
    }

    let buttonPadding = MarineTheme.Spacing.medium
    let sideInset = (fabSide - MarineTheme.Spacing.compassSize) / 2
    return CGPoint(
      x: buttonPadding + sideInset,
      y: buttonPadding + locationButtonBottomPadding + fabSide + MarineTheme.Spacing.compassButtonGap + sideInset
    )
  }

  /// Dynamically computes the bottom padding for the Location FAB to maintain exact theme spacing above active confirmation cards.
  private func resolvedLocationButtonBottomPadding(clearsActionCard: Bool) -> CGFloat {
    if !clearsActionCard
      && interactionState.isActionConfirmationCardActive
      && panelManagerViewModel.actionConfirmationCardHeight > 0 {
      return panelManagerViewModel.actionConfirmationCardHeight + panelManagerViewModel.actionConfirmationCardBottomPadding
    } else {
      return MarineTheme.Spacing.fabBottomDefault
    }
  }

  private func trackingBackgroundColor(for mode: ChartTrackingMode) -> Color {
    switch mode {
    case .free: return marineTheme.colors.inactive
    case .northUp, .courseUp: return marineTheme.colors.primary
    }
  }

  // MARK: - Floating controls

  private var mapScale: some View {
    MapScaleView()
      .padding(.leading, MapScaleView.leadingOffset)
  }

  private var locationButton: some View {
    Button(action: {
      if let gate = panelManagerViewModel.executeOrRequestPermission(
          type: .location(trigger: .mapTracking),
          in: permissionService,
          action: { [weak chartViewModel = chartViewModel] in
              chartViewModel?.toggleTrackingMode()
          }
      ) {
          presentPermissionGate(gate)
      }
    }) {
      Image(marineIcon: trackingIconName(for: chartViewModel.trackingMode))
        .marineFont(.title3)
        .foregroundColor(.white)
    }
    .buttonStyle(MarineFABStyle(backgroundColor: trackingBackgroundColor(for: chartViewModel.trackingMode)))
  }

  private var checklistButton: some View {
    ActiveChecklistButtonView(progress: checklistOverlayViewModel.progressRatio) {
      presentActiveChecklists()
    }
  }

  @ViewBuilder
  private var routeButton: some View {
    if let resolvedRoute = activeNavigationService.resolvedRoute {
      ActiveRouteButtonView(
        progress: resolvedRoute.progressRatio,
        targetPosition: resolvedRoute.targetPosition,
        pointCount: resolvedRoute.pointCount
      ) {
        panelManagerViewModel.openRouteDetailPanel(routeID: resolvedRoute.route.id)
      }
    }
  }

  /// Controls currently on screen. An action card leaves only the ones that drive the map (focus mode).
  private var visibleControls: Set<MapControl> {
    var controls: Set<MapControl> = [.location, .compass]
    guard !interactionState.isActionConfirmationCardActive else { return controls }
    controls.insert(.command)
    if activeNavigationService.resolvedRoute != nil { controls.insert(.route) }
    if checklistOverlayViewModel.hasActiveChecklists { controls.insert(.checklist) }
    return controls
  }

  private func mapControlsLayout(safeArea: EdgeInsets) -> MapControlsLayout? {
    guard let screenRegions else { return nil }
    let cardHeight = panelManagerViewModel.actionConfirmationCardHeight
    let isCardShown = interactionState.isActionConfirmationCardActive && cardHeight > 0
    return MapControlsLayout(
      screen: MapControlsLayout.Screen(
        size: screenRegions.size,
        leadingInset: safeArea.leading,
        trailingInset: safeArea.trailing,
        bottomInset: safeArea.bottom,
        occlusions: screenRegions.occlusions,
        folds: screenRegions.folds,
        isFoldable: screenRegions.isFoldable
      ),
      controls: visibleControls,
      diameter: fabSide,
      spacing: MarineTheme.Spacing.medium,
      topLimit: chartViewModel.hudBottomEdge ?? safeArea.top,
      bottomClearance: isCardShown ? cardHeight + panelManagerViewModel.actionConfirmationCardBottomPadding : 0
    )
  }

  /// Buttons placed one by one in full-screen coordinates. The compass slot is filled by the native MapLibre view.
  private func sideControls(_ layout: MapControlsLayout) -> some View {
    ZStack {
      if let center = layout.centers[.command] {
        CommandButtonView()
          .position(center)
      }
      if let center = layout.centers[.location] {
        locationButton
          .position(center)
      }
      if let center = layout.centers[.route] {
        routeButton
          .position(center)
      }
      if let center = layout.centers[.checklist] {
        checklistButton
          .position(center)
      }
    }
    .ignoresSafeArea()
    .animation(.easeInOut(duration: 0.25), value: layout)
  }

  /// Room the window controls (close, minimize, tile) take below the top safe area in the top-leading corner, `0` when
  /// they fit inside it (full screen, iPhone, iPadOS before 26).
  /// Why: in a windowed iPadOS app these controls reach below the safe area, and only the system bars avoid them on
  /// their own; they covered the SOG label of the first HUD cell. The HUD moves down rather than narrowing so its cells
  /// keep their size and positions.
  private static func windowControlsTopInset(_ geo: GeometryProxy) -> CGFloat {
    guard #available(iOS 26.0, *) else { return 0 }
    // The corner insets are measured from the window edge (53 pt windowed on an iPad mini, with a 10 pt safe area),
    // whereas the HUD is laid out below the safe area.
    return max(0, geo.containerCornerInsets.topLeading.height - geo.safeAreaInsets.top)
  }

  // Marine Dashboard View
  private func marineDashboard(windowControlsInset: CGFloat) -> some View {
    // No horizontal padding here: the HUD computes its own adaptive margins.
    VitalTelemetryHUD(
      isSuppressed: isAnchorAlertActive,
      onMetricTapped: { metric in
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
          spotlightMetric = metric
        }
      },
      onEditModeOpened: {
        spotlightMetric = nil
      }
    )
      .padding(.top, MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: windowControlsInset))
      .animation(.easeInOut(duration: 0.25), value: windowControlsInset)
      // Measured so camera framings keep content clear of the HUD whatever its height.
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottomEdge in
        chartViewModel.hudBottomEdge = bottomEdge
      }
  }
}

// MARK: - iOS 18 Dynamic Island Style Anchor Status Capsule
private struct AnchoringStatusCapsuleView: View {
  let anchorViewModel: AnchorViewModel
  let onManageTap: () -> Void
  @State private var isPulsing = false

  var body: some View {
    Button(action: onManageTap) {
      HStack(spacing: 12) {
        // Pulsing Red Status Indicator Dot
        ZStack {
          Circle()
            .fill(Color.red.opacity(0.35))
            .frame(width: 22, height: 22)
            .scaleEffect(isPulsing ? 1.4 : 1.0)
            .opacity(isPulsing ? 0.0 : 0.8)
          
          Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
        }

        VStack(alignment: .leading, spacing: 1) {
          Text(anchorViewModel.silencedCapsuleTitle)
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundColor(.primary)

          if anchorViewModel.isDistanceExceeded, let dist = anchorViewModel.currentDistance {
            let distMeters = Int(dist.converted(to: .meters).value)
            Text("\(distMeters)m out of zone")
              .font(.system(size: 11, weight: .semibold, design: .monospaced))
              .foregroundColor(.secondary)
          } else if let reasonDesc = anchorViewModel.alarmReasonDescription {
            Text(reasonDesc)
              .font(.system(size: 11, weight: .semibold))
              .foregroundColor(.secondary)
              .lineLimit(1)
          }
        }

        Spacer()

        // Compact Glass Action Pill
        HStack(spacing: 5) {
          Image(systemName: "slider.horizontal.3")
            .font(.system(size: 12, weight: .bold))
          Text("Manage")
            .font(.system(size: 13, weight: .bold, design: .rounded))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.08))
        .clipShape(Capsule())
        .foregroundColor(.primary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(.ultraThinMaterial)
      .clipShape(Capsule())
      .overlay(
        Capsule()
          .stroke(
            LinearGradient(
              colors: [Color.red.opacity(0.9), Color.orange.opacity(0.4)],
              startPoint: .leading,
              endPoint: .trailing
            ),
            lineWidth: 1.5
          )
      )
      .shadow(color: Color.black.opacity(0.2), radius: 8, x: 0, y: 4)
    }
    .onAppear {
      withAnimation(Animation.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
        isPulsing = true
      }
    }
  }
}

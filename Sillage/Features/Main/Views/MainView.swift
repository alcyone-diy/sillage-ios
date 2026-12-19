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
  @State private var spotlightMetric: TelemetryMetric? = nil
  /// iPad portrait drawer detent. Reset whenever the panel closes so it always reopens at the medium height.
  @State private var isPortraitDrawerLarge = false
  /// Landscape drawer detent (1/3 or 1/2 of the width). Reset whenever the panel closes.
  @State private var isLandscapeDrawerWide = false
  /// Live finger travel on the drawer handles, so the drawers follow the finger instead of jumping at the end.
  /// `GestureState` resets itself on end or cancel, which also covers an interrupted gesture. The reset is animated:
  /// a release that lands on the same detent changes no observed value, so without it the drawer would jump back.
  @GestureState(resetTransaction: Transaction(animation: MarineTheme.Metrics.drawerSettleAnimation))
  private var portraitDrawerDrag: CGFloat = 0
  @GestureState(resetTransaction: Transaction(animation: MarineTheme.Metrics.drawerSettleAnimation))
  private var landscapeDrawerDrag: CGFloat = 0
  /// Geometry frozen at the release that closes a drawer. Why: the drag state resets to 0 as the panel leaves, which
  /// would pull the drawer back to its detent before the exit transition; frozen, it slides out from where it was
  /// dropped. Cleared when the panel opens again.
  @State private var closingPortraitDrawer: DrawerGeometry?
  @State private var closingLandscapeDrawer: DrawerGeometry?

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

  /// Size along the drawer's axis (height / width) and how far the whole drawer is pushed towards closing.
  private struct DrawerGeometry {
    var length: CGFloat
    var offset: CGFloat
  }
  // Same diameter as the FAB buttons (shared with `MarineFABStyle`), needed to line the native compass up with them.
  @MarineFABDiameter private var fabSide: CGFloat

  /// Portrait drawer geometry for a given finger travel: the height follows the finger between the medium and large
  /// detents; dragging down past medium slides the whole drawer down (towards closing) instead of squeezing its content.
  private func portraitDrawerLayout(screenHeight: CGFloat, drag: CGFloat) -> DrawerGeometry {
    let medium = screenHeight * MarineTheme.Metrics.portraitDrawerMediumFraction
    let large = screenHeight * MarineTheme.Metrics.portraitDrawerLargeFraction
    let target = (isPortraitDrawerLarge ? large : medium) - drag
    return DrawerGeometry(length: min(max(target, medium), large), offset: max(medium - target, 0))
  }

  /// Grab handle of the iPad portrait drawer: drag it (the drawer follows the finger) or tap to switch detent; a drag
  /// down from medium closes the panel.
  /// Why: a fixed 40 % drawer hid most of the Command Panel and deeper screens, and unlike the iPhone sheet could not grow.
  private func portraitDrawerHandle(screenHeight: CGFloat) -> some View {
    let hitHeight = max(marineTheme.minTouchTarget, MarineTheme.Spacing.drawerHandleMinHitHeight)
    // The grab zone is the drawer's whole top edge. It lies mostly over the map, so it never covers the close button
    // or the title inside the drawer.
    return Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: hitHeight)
      .overlay(alignment: .bottom) {
        Capsule()
          .fill(Color.secondary.opacity(MarineTheme.Metrics.drawerHandleOpacity))
          .frame(width: MarineTheme.Spacing.drawerHandleWidth, height: MarineTheme.Spacing.drawerHandleHeight)
      }
      .contentShape(Rectangle())
      .offset(y: -(hitHeight - MarineTheme.Spacing.drawerHandleOverlap))
      .onTapGesture {
        isPortraitDrawerLarge.toggle()
      }
      // Global space: the handle moves with the drawer, a local translation would feed back on itself.
      .gesture(
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
          .updating($portraitDrawerDrag) { value, state, _ in
            state = value.translation.height
          }
          .onEnded { value in
            let medium = screenHeight * MarineTheme.Metrics.portraitDrawerMediumFraction
            let large = screenHeight * MarineTheme.Metrics.portraitDrawerLargeFraction
            // The predicted end lets a quick flick count even when the finger travelled little.
            let projected = (isPortraitDrawerLarge ? large : medium) - value.predictedEndTranslation.height
            if projected < medium * MarineTheme.Metrics.drawerCloseThreshold {
              closingPortraitDrawer = portraitDrawerLayout(screenHeight: screenHeight, drag: value.translation.height)
              panelManagerViewModel.closePanel()
            } else {
              isPortraitDrawerLarge = projected > (medium + large) / 2
            }
          }
      )
      .accessibilityElement()
      .accessibilityLabel("Resize panel")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { isPortraitDrawerLarge.toggle() }
  }

  /// Landscape drawer geometry for a given finger travel: the width follows the finger between the narrow and wide
  /// detents; dragging right past narrow slides the whole drawer out (towards closing) instead of squeezing its content.
  private func landscapeDrawerLayout(screenWidth: CGFloat, drag: CGFloat) -> DrawerGeometry {
    let (narrow, wide) = PanelPresentation.trailingDrawerDetents(windowWidth: screenWidth)
    let target = (isLandscapeDrawerWide ? wide : narrow) - drag
    return DrawerGeometry(length: min(max(target, narrow), wide), offset: max(narrow - target, 0))
  }

  /// Grab handle on the leading edge of the landscape drawer: drag it (the drawer follows the finger) or tap to switch
  /// width; a drag right from the narrow width closes the panel.
  /// Why: the drawer was fixed at 1/3 of the screen, too narrow for deep screens.
  private func landscapeDrawerHandle(screenWidth: CGFloat) -> some View {
    let hitWidth = max(marineTheme.minTouchTarget, MarineTheme.Spacing.drawerSideHandleMinHitWidth)
    // The grab zone is the drawer's whole leading edge, top to bottom. It lies mostly over the map, so it never
    // steals taps from the list icons inside the drawer.
    return Color.clear
      .frame(width: hitWidth)
      .overlay(alignment: .trailing) {
        Capsule()
          .fill(Color.secondary.opacity(MarineTheme.Metrics.drawerSideHandleOpacity))
          .frame(width: MarineTheme.Spacing.drawerSideHandleThickness, height: MarineTheme.Spacing.drawerSideHandleLength)
      }
      .contentShape(Rectangle())
      .offset(x: -(hitWidth - MarineTheme.Spacing.drawerSideHandleOverlap))
      .onTapGesture {
        isLandscapeDrawerWide.toggle()
      }
      // Global space: the handle moves with the drawer, a local translation would feed back on itself.
      .gesture(
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
          .updating($landscapeDrawerDrag) { value, state, _ in
            // Dragging left widens the drawer: the width gains the opposite of the horizontal travel.
            state = value.translation.width
          }
          .onEnded { value in
            let (narrow, wide) = PanelPresentation.trailingDrawerDetents(windowWidth: screenWidth)
            let projected = (isLandscapeDrawerWide ? wide : narrow) - value.predictedEndTranslation.width
            if projected < narrow * MarineTheme.Metrics.drawerCloseThreshold {
              closingLandscapeDrawer = landscapeDrawerLayout(screenWidth: screenWidth, drag: value.translation.width)
              panelManagerViewModel.closePanel()
            } else {
              isLandscapeDrawerWide = projected > (narrow + wide) / 2
            }
          }
      )
      .accessibilityElement()
      .accessibilityLabel("Resize panel")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { isLandscapeDrawerWide.toggle() }
  }

  private var interactionState: ChartInteractionState {
    chartViewModel.interactionState(
      isOfflineSelectionActive: offlineSelectionViewModel.isSelectionModeActive
    )
  }

  var body: some View {
    GeometryReader { geo in
      let presentation = PanelPresentation.resolve(
        size: geo.size,
        isCompactSizeClass: horizontalSizeClass == .compact || verticalSizeClass == .compact
      )
      let useNativeSheet = presentation == .nativeSheet
      // `nil` on every screen without a side column or a fold: the two bottom corners are used, as before.
      let controlsLayout = mapControlsLayout(safeArea: geo.safeAreaInsets)
      // Width taken by the custom trailing drawer (landscape iPad, iPhone Duo inner screen), `0` when it is closed or not used.
      let landscapeDrawer = closingLandscapeDrawer
        ?? landscapeDrawerLayout(screenWidth: geo.size.width, drag: landscapeDrawerDrag)
      let trailingDrawerInset: CGFloat =
        (presentation == .trailingDrawer && panelManagerViewModel.activePanel != .none)
        ? landscapeDrawer.length - landscapeDrawer.offset : 0

      // ZStack so the map occupies the entire space (ignoring safe areas)
      ZStack {

        // Conditional display of the map (if the current map source was successfully found)
        if chartCatalogService.currentChartSource != nil {
          MapLibreView(
            compassMargins: compassMargins(for: controlsLayout, safeArea: geo.safeAreaInsets),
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
          chartViewModel: chartViewModel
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
        .onChange(of: anchorViewModel.status) { _, status in
          if status == .dragging {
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
          RouteBuilderHUD()
            .transition(.opacity)
        case .browsing, .callout, .measuring:
          EmptyView()
        }

        // UI Overlay (Focus Mode during Action Confirmation Cards: Top Dashboard & Command Panel Button hidden; Location Button remains visible elevated above the card)
        VStack {
          if !interactionState.isActionConfirmationCardActive {
            VStack {
            // Top Marine Dashboard
            marineDashboard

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

            if anchorViewModel.status == .dragging && anchorViewModel.isAlertSilenced {
              AnchoringStatusCapsuleView(anchorViewModel: anchorViewModel) {
                panelManagerViewModel.openAnchorAlarmPanel()
              }
              .padding(.horizontal)
              .transition(.move(edge: .top).combined(with: .opacity))
            }
            }
            // Why: the trailing drawer is drawn above the overlay; without this inset it hides the end of the HUD
            // (and the banners), so a vital instrument such as RNG would be cut off while the panel is open.
            .padding(.trailing, trailingDrawerInset)
            // Not animated while the finger drives the drawer, otherwise the HUD would lag behind it.
            .animation(landscapeDrawerDrag == 0 ? .easeInOut(duration: 0.25) : nil, value: trailingDrawerInset)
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
                  .animation(.easeInOut(duration: 0.25), value: interactionState.isActionConfirmationCardActive)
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
                  CommandButtonView()
                }
                .animation(.easeInOut(duration: 0.25), value: checklistOverlayViewModel.hasActiveChecklists)
                .animation(.easeInOut(duration: 0.25), value: resolvedRoute != nil)
                .padding()
                .padding(.bottom, MarineTheme.Spacing.fabBottomDefault)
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

        // 2. Custom Drawers (For iPad and the iPhone Duo inner screen)
        if !useNativeSheet && panelManagerViewModel.activePanel != .none {
          if presentation == .bottomDrawer {
            // iPad portrait or narrow window: Custom Bottom Drawer (medium / large detents, like the iPhone sheet)
            VStack(spacing: 0) {
              Spacer()
              let portraitDrawer = closingPortraitDrawer
                ?? portraitDrawerLayout(screenHeight: geo.size.height, drag: portraitDrawerDrag)
              panelView
                  .background(Material.thickMaterial)
                  .frame(height: portraitDrawer.length)
                  .clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
                  // After the clip (the grab zone extends above the drawer, over the map) but before the safe-area
                  // shift, so the handle stays aligned with the drawer's visible top edge.
                  .overlay(alignment: .top) { portraitDrawerHandle(screenHeight: geo.size.height) }
                  .ignoresSafeArea(.all, edges: .bottom)
                  .offset(y: portraitDrawer.offset)
                  .animation(MarineTheme.Metrics.drawerSettleAnimation, value: isPortraitDrawerLarge)
            }
            .transition(.move(edge: .bottom))
            .zIndex(1)
          } else {
            // Landscape, wide enough for a side column: Custom Trailing Drawer
            HStack(spacing: 0) {
                Spacer()
                panelView
                    // Why: the grab handle sits on the drawer's leading edge; without this inset it touches the content.
                    .padding(.leading, MarineTheme.Spacing.drawerSideHandleContentInset)
                    .background(Material.thickMaterial)
                    // 1/3 of the screen width by default, 1/2 once widened with the handle (see `PanelPresentation.trailingDrawerDetents`
                    // for the minimum width and the chart room kept by the wide detent)
                    .frame(width: landscapeDrawer.length)
                    // Why a mask and not `clipShape`: on the iPhone Duo inner screen the drawer's NavigationStack
                    // draws its back and toolbar buttons in the trailing safe area (under the clock). `clipShape`
                    // stops at the frame and hides them; this shape reaches the screen edge.
                    .mask {
                      UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20)
                        .ignoresSafeArea(.all, edges: [.top, .bottom, .trailing])
                    }
                    .ignoresSafeArea(.all, edges: [.top, .bottom, .trailing])
                    .overlay(alignment: .leading) { landscapeDrawerHandle(screenWidth: geo.size.width) }
                    .offset(x: landscapeDrawer.offset)
                    .animation(MarineTheme.Metrics.drawerSettleAnimation, value: isLandscapeDrawerWide)
            }
            .transition(.move(edge: .trailing))
            .zIndex(1)
          }
        }
      }
      .environment(\.physicalSafeArea, geo.safeAreaInsets)
      .background {
        ScreenRegionsReader { screenRegions = $0 }
      }
      .onChange(of: panelManagerViewModel.activePanel, initial: true) { _, newPanel in
        if useNativeSheet { localSheetPresented = (newPanel != .none) }
        if newPanel != .none {
          closingPortraitDrawer = nil
          closingLandscapeDrawer = nil
        }
        if newPanel == .none {
          isPortraitDrawerLarge = false
          isLandscapeDrawerWide = false
        }
      }
      .onChange(of: useNativeSheet) { _, isNowSheet in
        var transaction = Transaction()
        transaction.disablesAnimations = true

        withTransaction(transaction) {
          if isNowSheet {
            // Landscape -> Portrait: ZStack vanishes instantly, Native Sheet appears instantly.
            localSheetPresented = (panelManagerViewModel.activePanel != .none)
          } else {
            // Portrait -> Landscape: Native Sheet vanishes instantly, ZStack appears instantly.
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
          // This confirms it was an explicit user swipe down, not a device rotation layout shift.
          panelManagerViewModel.closePanel()
        }
      }
      // 3. The Native Bottom Drawer (`PanelPresentation.nativeSheet`: iPhone portrait, compact windows too narrow for a side column)
      .sheet(
        isPresented: $localSheetPresented,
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
        get: {
          Self.isAnchorAlertPresented(
            status: anchorViewModel.status,
            isAlertSilenced: anchorViewModel.isAlertSilenced
          )
        },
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
    .onChange(of: anchorViewModel.status) { _, status in
      if status == .dragging {
        panelManagerViewModel.closePanel()
        // Dismiss any active root sheet so it cannot block the critical dragging-anchor fullScreenCover
        // or unexpectedly reappear once the sailor silences the alert to inspect the chart.
        dismissAllRootSheets()
        // Clear any active position picker after closing the panel so it does not remain as a zombie HUD
        // once the sailor silences the dragging alert to inspect the chart.
        if chartViewModel.waypointAdjustmentSession != nil {
          chartViewModel.cancelWaypointPositionAdjustment()
        }
      }
    }


    .alert(
      isPresented: Bindable(appViewModel).showImportError,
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
      panelManagerViewModel.dispatchNotificationIntent(intent)
      appViewModel.pendingNotificationIntent = nil
    }
    .task {
      await checklistOverlayViewModel.observe(service: appEnvironment.checklistSessionService)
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

  private var activeSheetBinding: Binding<MainSheet?> {
    let isAnchorAlertActive = Self.isAnchorAlertPresented(
      status: anchorViewModel.status,
      isAlertSilenced: anchorViewModel.isAlertSilenced
    )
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
        sessionService: appEnvironment.checklistSessionService
      )
      .navigationDestination(for: ChecklistOverlayDestination.self) { destination in
        switch destination {
        case .session(let route):
          let environment = self.appEnvironment
          let overlayViewModel = self.checklistOverlayViewModel
          ChecklistSessionView(
            payload: route,
            catalogService: appEnvironment.checklistCatalogService,
            sessionService: appEnvironment.checklistSessionService,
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
            catalogService: appEnvironment.checklistCatalogService,
            sessionService: appEnvironment.checklistSessionService,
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
    status == .dragging && !isAlertSilenced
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
        CommandPanelView()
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
    .permissionGateSheet(item: Bindable(activeTrackViewModel).pendingPermissionGate) {
      activeTrackViewModel.cancelPendingLocationAction()
    }
    .alert(
      "Stop Track Recording",
      isPresented: Bindable(activeTrackViewModel).showStopConfirmation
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
  private func compassMargins(for layout: MapControlsLayout?, safeArea: EdgeInsets) -> CGPoint {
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
  private var locationButtonBottomPadding: CGFloat {
    if interactionState.isActionConfirmationCardActive && panelManagerViewModel.actionConfirmationCardHeight > 0 {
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
      .padding(.leading, 8)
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

  // Marine Dashboard View
  private var marineDashboard: some View {
    // No horizontal padding here: the HUD computes its own adaptive margins.
    VitalTelemetryHUD(
      onMetricTapped: { metric in
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
          spotlightMetric = metric
        }
      },
      onEditModeOpened: {
        spotlightMetric = nil
      }
    )
      .padding(.top, MarineTheme.Spacing.hudCardTopPadding)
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
          Text("Anchor Dragging")
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundColor(.primary)

          if let dist = anchorViewModel.currentDistance {
            let distMeters = Int(dist.converted(to: .meters).value)
            Text("\(distMeters)m out of zone")
              .font(.system(size: 11, weight: .semibold, design: .monospaced))
              .foregroundColor(.secondary)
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

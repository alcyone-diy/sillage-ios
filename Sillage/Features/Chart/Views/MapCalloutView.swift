//
//  MapCalloutView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import OSLog

/// A native contextual bottom dialog sheet overlay view rendered for map targets.
/// Displays an interactive inverted teardrop map pin at the screen coordinate when targeting empty map space,
/// and presents a self-sizing native bottom sheet (.presentationDetents([.height(...)]) with
/// .presentationDragIndicator(.visible) and .presentationBackgroundInteraction(.enabled))
/// displaying live bearing & distance telemetry and contextual marine action buttons.
struct MapCalloutView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(WaypointService.self) private var waypointService
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(AppViewModel.self) private var appViewModel
  // Hold the reference only (never read `.state` here) so 1 Hz fixes stay isolated in `CalloutLiveTelemetryBar`,
  // while the sheet closure can re-inject it across the modal presentation boundary.
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService

  @Bindable var calloutViewModel: MapCalloutViewModel
  var chartViewModel: ChartViewModel
  /// Immediately hides the root-hosted callout/measure sheet while a critical full-screen alert is active.
  var isSuppressed: Bool = false

  // Kept below the shortest callout or standalone measure sheet height so the sheet grows to fit
  // rather than opening oversized (which causes UIKit to report an inflated initial `safeAreaInsets.top`).
  private static let defaultSheetHeight: CGFloat = 180

  private enum CalloutSheetDestination: Hashable {
    case pointInfo
    case measure
  }

  private struct TopInsetSettleKey: Equatable {
    let latestTopInset: CGFloat
    let sheetTopInset: CGFloat
    let isPointInfoPresented: Bool
  }

  @State private var calloutContentHeight: CGFloat = 0
  @State private var measureContentHeight: CGFloat = 0
  @State private var sheetTopInset: CGFloat = 0
  @State private var latestTopInset: CGFloat = 0
  @State private var measuredHeight: CGFloat = defaultSheetHeight
  @State private var hasMeasuredInitialHeight: Bool = false
  @State private var selectedDetent: PresentationDetent = .height(defaultSheetHeight)

  private var activeDetents: Set<PresentationDetent> {
    if calloutViewModel.isPointInfoPresented {
      return [.height(measuredHeight), .medium, .large]
    } else {
      return [.height(measuredHeight)]
    }
  }

  private var backgroundInteractionDetent: PresentationDetent {
    calloutViewModel.isPointInfoPresented ? .medium : .height(measuredHeight)
  }

  private var isSheetPresented: Binding<Bool> {
    Binding(
      get: {
        !isSuppressed && (calloutViewModel.isCalloutVisible || chartViewModel.measureToolViewModel.isActive)
      },
      set: { isPresented in
        if !isPresented {
          chartViewModel.dismissTransientTools()
        }
      }
    )
  }

  private var activeSheetDestination: Binding<CalloutSheetDestination?> {
    Binding(
      get: {
        if chartViewModel.measureToolViewModel.isActive {
          return .measure
        }
        if calloutViewModel.isPointInfoPresented {
          return .pointInfo
        }
        return nil
      },
      set: { destination in
        guard destination == nil else { return }
        if chartViewModel.measureToolViewModel.isActive {
          chartViewModel.stopMeasuring()
        }
        if calloutViewModel.isPointInfoPresented {
          calloutViewModel.dismissPointInfo()
        }
      }
    )
  }

  private func notifySheetHeightChanged(_ height: CGFloat) {
    chartViewModel.measureToolViewModel.ensureVisible(sheetHeight: height)
  }

  private func updateCalloutGeometry(_ geometry: CalloutSheetGeometry) {
    guard isSheetPresented.wrappedValue, geometry.topInset > 0 else { return }
    calloutContentHeight = geometry.contentHeight
    // Only the active screen owns the shared navigation-bar inset; ignore callbacks emitted by
    // the underlying callout screen while Measure Tool is pushed on top of it.
    guard !chartViewModel.measureToolViewModel.isActive else { return }
    updateTopInset(geometry.topInset)
    applyActiveContentHeight()
  }

  private func updateMeasureGeometry(_ geometry: CalloutSheetGeometry) {
    guard isSheetPresented.wrappedValue, geometry.topInset > 0 else { return }
    measureContentHeight = geometry.contentHeight
    // Ignore trailing callbacks emitted by MeasureToolSheetView during its pop animation after
    // `isActive` has already returned to `false`, so it cannot overwrite the callout's top inset.
    guard chartViewModel.measureToolViewModel.isActive else { return }
    updateTopInset(geometry.topInset)
    applyActiveContentHeight()
  }

  private func updateTopInset(_ inset: CGFloat) {
    // The navigation bar inset swings up and down during push/pop. Following dips live retargets
    // the detent animation on every step and the sheet visibly shakes, so keep the largest value
    // immediately and let the settlement task lower `sheetTopInset` if a smaller inset persists
    // after presentation or transition overshoots settle.
    // Point information expands the sheet to other detents, whose insets must not be retained.
    guard !calloutViewModel.isPointInfoPresented else { return }
    latestTopInset = inset
    sheetTopInset = max(sheetTopInset, inset)
  }

  private func resetSheetGeometry() {
    hasMeasuredInitialHeight = false
    calloutContentHeight = 0
    measureContentHeight = 0
    sheetTopInset = 0
    latestTopInset = 0
    measuredHeight = Self.defaultSheetHeight
    selectedDetent = .height(Self.defaultSheetHeight)
  }

  @discardableResult
  private func applyActiveContentHeight() -> Bool {
    let contentHeight = chartViewModel.measureToolViewModel.isActive ? measureContentHeight : calloutContentHeight
    guard contentHeight > 0 else { return false }
    return updateMeasuredHeight(contentHeight + sheetTopInset)
  }

  @discardableResult
  private func updateMeasuredHeight(_ newHeight: CGFloat) -> Bool {
    guard newHeight > 0 else { return false }
    let shouldAnimate = hasMeasuredInitialHeight
    hasMeasuredInitialHeight = true
    guard abs(measuredHeight - newHeight) > 1.0 else { return false }
    if shouldAnimate {
      withAnimation(.snappy(duration: 0.25)) {
        measuredHeight = newHeight
        if !calloutViewModel.isPointInfoPresented {
          selectedDetent = .height(newHeight)
        }
      }
    } else {
      measuredHeight = newHeight
      if !calloutViewModel.isPointInfoPresented {
        selectedDetent = .height(newHeight)
      }
    }
    notifySheetHeightChanged(newHeight)
    return true
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Color.clear
          .allowsHitTesting(false)
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        // Isolated subview so 120Hz magnetic reticle offset updates never re-evaluate MapCalloutView.body.
        CalloutReticleOverlayView(
          calloutViewModel: calloutViewModel,
          measureToolViewModel: chartViewModel.measureToolViewModel,
          containerSize: proxy.size
        )
      }
    }
    .sheet(isPresented: isSheetPresented, onDismiss: resetSheetGeometry) {
      calloutSheetContent
        .environment(instrumentDampingService)
        .environment(\.marineTheme, marineTheme)
        .presentationSizing(CalloutSheetPresentationSizing())
        .presentationDetents(activeDetents, selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationBackground(marineTheme.colors.panelBackground)
        .presentationBackgroundInteraction(.enabled(upThrough: backgroundInteractionDetent))
        .interactiveDismissDisabled(true)
        .onChange(of: calloutViewModel.isPointInfoPresented) { _, isPresented in
          if !isPresented {
            calloutViewModel.dismissPointInfo()
            withAnimation(.snappy(duration: 0.25)) {
              selectedDetent = .height(measuredHeight)
              notifySheetHeightChanged(measuredHeight)
            }
          } else {
            #if DEBUG
            if let preferredDetent = calloutViewModel.debugPreferredPointInfoDetent {
              selectedDetent = preferredDetent
            }
            #endif
          }
        }
        #if DEBUG
        .onAppear {
          if calloutViewModel.isPointInfoPresented,
             let preferredDetent = calloutViewModel.debugPreferredPointInfoDetent {
            selectedDetent = preferredDetent
          }
        }
        #endif
        .onChange(of: chartViewModel.measureToolViewModel.isActive) { _, isActive in
          if isActive {
            if !applyActiveContentHeight() {
              notifySheetHeightChanged(measuredHeight)
            }
          } else if calloutViewModel.isCalloutVisible {
            // Restore callout height explicitly: the root CalloutMeasuredSheetContainer stays mounted
            // beneath the pushed measure screen and may report no geometry change on pop.
            applyActiveContentHeight()
          }
        }
    }
  }

  // MARK: - Callout Sheet Content

  @ViewBuilder
  private var calloutSheetContent: some View {
    NavigationStack {
      if !calloutViewModel.isCalloutVisible && chartViewModel.measureToolViewModel.isActive {
        MeasureToolSheetView(
          measureViewModel: chartViewModel.measureToolViewModel,
          isPushed: false,
          onCenterOnPin: { pin in
            chartViewModel.centerOnMeasurePinIfNeeded(pin)
          },
          onClose: {
            chartViewModel.dismissTransientTools()
          },
          settledTopInset: sheetTopInset,
          onGeometryChange: updateMeasureGeometry
        )
      } else {
        CalloutMeasuredSheetContainer(settledTopInset: sheetTopInset, onGeometryChange: updateCalloutGeometry) {
          standardCalloutSheetContent
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            MarineCloseButton {
              calloutViewModel.dismiss()
            }
          }

          CalloutTrailingBalanceToolbarItem()

          // Always mount the principal ToolbarItem so UIKit never tears down/recreates titleView
          // when switching between a snapped waypoint and open-water coordinates, keeping the title centered.
          ToolbarItem(placement: .principal) {
            if let waypointID = calloutViewModel.targetWaypointID,
               let waypoint = waypointService.currentWaypoints.first(where: { $0.id == waypointID }) {
              CalloutNavigationPrincipalView(
                title: Text(waypoint.name),
                subtitle: Text(waypoint.coordinate.formatted(.marineCoordinate))
              )
            } else {
              CalloutNavigationPrincipalView(
                title: Text(verbatim: calloutViewModel.formattedCoordinate ?? "---")
              )
            }
          }
        }
        .navigationDestination(item: activeSheetDestination) { destination in
          switch destination {
          case .pointInfo:
            PointInformationDestinationView(calloutViewModel: calloutViewModel)
          case .measure:
            MeasureToolSheetView(
              measureViewModel: chartViewModel.measureToolViewModel,
              isPushed: true,
              onCenterOnPin: { pin in
                chartViewModel.centerOnMeasurePinIfNeeded(pin)
              },
              onClose: {
                chartViewModel.dismissTransientTools()
              },
              settledTopInset: sheetTopInset,
              onGeometryChange: updateMeasureGeometry
            )
          }
        }
      }
    }
    .containerBackground(marineTheme.colors.panelBackground, for: .navigation)
    .replaceNavigationConfirmation(
      item: $calloutViewModel.pendingGoToWaypointID,
      for: .goTo
    ) { waypointID in
      confirmReplaceDestination(waypointID: waypointID)
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { calloutViewModel.activeError != nil },
        set: { if !$0 { calloutViewModel.activeError = nil } }
      ),
      presenting: calloutViewModel.activeError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
    .task(
      id: TopInsetSettleKey(
        latestTopInset: latestTopInset,
        sheetTopInset: sheetTopInset,
        isPointInfoPresented: calloutViewModel.isPointInfoPresented
      )
    ) {
      guard !calloutViewModel.isPointInfoPresented,
            latestTopInset > 0,
            latestTopInset < sheetTopInset - 0.5 else { return }
      // Wait for push/pop bar transitions to settle before adopting a lower top inset so transient
      // dips during pop do not shake the sheet, while presentation overshoots never stick.
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled,
            isSheetPresented.wrappedValue,
            !calloutViewModel.isPointInfoPresented,
            latestTopInset > 0,
            latestTopInset < sheetTopInset - 0.5 else { return }
      withAnimation(.snappy(duration: 0.25)) {
        sheetTopInset = latestTopInset
      }
      applyActiveContentHeight()
    }
    .onAppear {
      notifySheetHeightChanged(measuredHeight)
    }
  }

  // MARK: - Standard Callout Content

  @ViewBuilder
  private var standardCalloutSheetContent: some View {
    // 1. Telemetry Section (BTW & RNG)
    CalloutLiveTelemetryBar(calloutViewModel: calloutViewModel)

    // 2. Contextual Action Buttons
    actionsView
  }

  // MARK: - Action Views

  @ViewBuilder
  private var actionsView: some View {
    if let waypointID = calloutViewModel.targetWaypointID {
      waypointActionsView(waypointID: waypointID)
    } else {
      emptyTargetActionsView
    }
  }

  @ViewBuilder
  private func waypointActionsView(waypointID: String) -> some View {
    let isGoToTarget = activeNavigationService.goToWaypointID == waypointID

    VStack(spacing: MarineTheme.Spacing.small) {
      // 1. Primary Action Button (Prominent)
      Button {
        toggleDestination(waypointID: waypointID, isCurrentTarget: isGoToTarget)
      } label: {
        // Same wording and icons as the waypoint list and detail: the button starts a real navigation,
        // which "Select" did not say.
        Label(
          isGoToTarget ? "Stop Go To" : "Go To",
          marineIcon: isGoToTarget ? .stop : .waypoint
        )
        .padding(.horizontal, MarineTheme.Spacing.small)
        .lineLimit(1)
      }
      .buttonStyle(MarineButtonStyle(isGoToTarget ? .cancel : .primary))

      // 2. Secondary Actions Row (Horizontal side-by-side)
      HStack(spacing: MarineTheme.Spacing.small) {
        Button {
          openWaypointDetail(waypointID: waypointID)
        } label: {
          Label("Show Details", marineIcon: .details)
            .padding(.horizontal, MarineTheme.Spacing.small)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.actionTextScaleFactor)
        }
        .buttonStyle(MarineButtonStyle(.secondary))

        Button {
          guard let targetCoord = calloutViewModel.targetCoordinate else { return }
          Logger.navigation.info("Activating measure tool from waypoint callout")
          chartViewModel.startMeasuring(from: targetCoord)
        } label: {
          Label("Measure Distance…", marineIcon: .ruler)
            .padding(.horizontal, MarineTheme.Spacing.small)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.actionTextScaleFactor)
        }
        .buttonStyle(MarineButtonStyle(.secondary))
      }
    }
  }

  @ViewBuilder
  private var emptyTargetActionsView: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      // 1. Primary Action Button (Prominent)
      Button {
        createWaypointDraft()
      } label: {
        Label("Create Waypoint…", marineIcon: .waypoint)
          .padding(.horizontal, MarineTheme.Spacing.small)
          .lineLimit(1)
      }
      .buttonStyle(MarineButtonStyle(.primary))

      // 2. Secondary Actions Row
      let hasActiveTarget = activeNavigationService.goToWaypointID != nil
      HStack(spacing: MarineTheme.Spacing.small) {
        Button {
          Logger.navigation.info("Opening point info sheet from map target callout")
          calloutViewModel.presentPointInfo()
        } label: {
          Label("Information", marineIcon: .details)
            .padding(.horizontal, MarineTheme.Spacing.small)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.actionTextScaleFactor)
        }
        .buttonStyle(MarineButtonStyle(.secondary))

        Button {
          guard let targetCoord = calloutViewModel.targetCoordinate else { return }
          Logger.navigation.info("Activating measure tool from map target callout")
          chartViewModel.startMeasuring(from: targetCoord)
        } label: {
          Label("Measure Distance…", marineIcon: .ruler)
            .padding(.horizontal, MarineTheme.Spacing.small)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.actionTextScaleFactor)
        }
        .buttonStyle(MarineButtonStyle(.secondary))
      }

      if hasActiveTarget {
        Button {
          clearActiveDestination()
        } label: {
          Label("Stop Go To", marineIcon: .stop)
            .padding(.horizontal, MarineTheme.Spacing.small)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.actionTextScaleFactor)
        }
        .buttonStyle(MarineButtonStyle(.cancel))
      }
    }
  }

  private func toggleDestination(waypointID: String, isCurrentTarget: Bool) {
    let calloutViewModel = self.calloutViewModel
    let activeNavigationService = self.activeNavigationService
    Task { @MainActor [weak calloutViewModel, weak activeNavigationService] in
      guard let calloutViewModel, let activeNavigationService else { return }
      await calloutViewModel.requestDestinationToggle(
        waypointID: waypointID,
        isCurrentTarget: isCurrentTarget,
        activeNavigationService: activeNavigationService
      )
    }
  }

  private func confirmReplaceDestination(waypointID: String) {
    let calloutViewModel = self.calloutViewModel
    let activeNavigationService = self.activeNavigationService
    Task { @MainActor [weak calloutViewModel, weak activeNavigationService] in
      guard let calloutViewModel, let activeNavigationService else { return }
      await calloutViewModel.confirmReplaceDestination(
        waypointID: waypointID,
        activeNavigationService: activeNavigationService
      )
    }
  }

  private func clearActiveDestination() {
    let calloutViewModel = self.calloutViewModel
    let activeNavigationService = self.activeNavigationService
    Task { @MainActor [weak calloutViewModel, weak activeNavigationService] in
      guard let calloutViewModel, let activeNavigationService else { return }
      await calloutViewModel.clearActiveDestination(activeNavigationService: activeNavigationService)
    }
  }

  private func openWaypointDetail(waypointID: String) {
    Logger.navigation.info("Opening waypoint detail for ID: \(waypointID, privacy: .public)")
    panelManager.commandPath = [.waypoints, .waypointDetail(waypointID)]
    panelManager.openPanel(.command)
    calloutViewModel.dismiss()
  }

  private func createWaypointDraft() {
    let waypointService = self.waypointService
    let appViewModel = self.appViewModel
    let calloutViewModel = self.calloutViewModel
    let measureToolViewModel = self.chartViewModel.measureToolViewModel
    Task { @MainActor [weak waypointService, weak appViewModel, weak calloutViewModel, weak measureToolViewModel] in
      guard let waypointService, let appViewModel, let calloutViewModel, let measureToolViewModel,
            let draftCoord = await calloutViewModel.makeWaypointDraft(using: waypointService),
            calloutViewModel.isCalloutVisible,
            !measureToolViewModel.isActive else { return }
      appViewModel.prepareWaypointDraftViewModel(for: draftCoord, waypointService: waypointService)
      calloutViewModel.dismiss()
      appViewModel.waypointDraft = draftCoord
    }
  }
}

// MARK: - Sheet Presentation Sizing

/// Sizes the callout sheet to `.form` width and `.page` height in regular-width windows (iPad).
///
/// Why: SwiftUI's default `.form` sizing centers a single-detent sheet (`.height(measuredHeight)`) inside a short
/// vertically centered container, leaving the callout and measure sheets floating ~250 pt above the bottom edge on
/// iPad while multi-detent Point Information docks near the bottom. Combining `.form` width with `.page` height
/// anchors single-detent sheets near the bottom margin while keeping the compact `.form` width (~580 pt, matching
/// Point Information and avoiding the wide `.page` footprint over corner controls on full-screen iPads).
private struct CalloutSheetPresentationSizing: PresentationSizing {
  func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
    let formSize = FormPresentationSizing.form.proposedSize(for: root, context: context)
    let pageSize = PagePresentationSizing.page.proposedSize(for: root, context: context)
    return ProposedViewSize(width: formSize.width, height: pageSize.height)
  }
}

// MARK: - Isolated Reticle Overlay

/// Lightweight overlay that exclusively observes `reticleVisualOffset` so 120Hz magnetic pull
/// updates during chart panning do not invalidate `MapCalloutView.body` or its sheet hierarchy.
private struct CalloutReticleOverlayView: View {
  @Environment(\.marineTheme) private var marineTheme

  let calloutViewModel: MapCalloutViewModel
  let measureToolViewModel: MeasureToolViewModel
  let containerSize: CGSize

  var body: some View {
    // Kept permanently mounted in the view hierarchy so its CALayer and shadow buffer are pre-warmed,
    // guaranteeing a 0-frame opacity toggle in the exact same CATransaction as MapLibre layer hiding.
    let isSwiftUICrosshairVisible =
      calloutViewModel.isCalloutVisible &&
      !calloutViewModel.isCentering &&
      calloutViewModel.aimingCoordinate == nil &&
      !measureToolViewModel.isActive

    MarineCrosshairView.targetAiming(theme: marineTheme)
      .position(
        x: containerSize.width / 2.0 + calloutViewModel.reticleVisualOffset.width,
        y: containerSize.height * AppConstants.Map.aimingCrosshairYFraction + calloutViewModel.reticleVisualOffset.height
      )
      .opacity(isSwiftUICrosshairVisible ? 1.0 : 0.0)
      .transaction { $0.disablesAnimations = true }
      .allowsHitTesting(false)
  }
}

// MARK: - Isolated Live Telemetry Bar

/// Isolated subview that exclusively observes `InstrumentDampingService` for live BTW & RNG updates
/// so 1 Hz GPS fixes do not invalidate `MapCalloutView` or its sheet navigation hierarchy.
private struct CalloutLiveTelemetryBar: View {
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService
  @Environment(\.locale) private var locale

  let calloutViewModel: MapCalloutViewModel

  var body: some View {
    let vesselCoord = instrumentDampingService.state?.coordinate
    let bearing = calloutViewModel.bearing(from: vesselCoord)
    let distance = calloutViewModel.distance(from: vesselCoord)

    HStack(spacing: MarineTheme.Spacing.small) {
      CalloutTelemetryCard(label: "BTW", value: bearing?.marineBearingFormatted)
      CalloutTelemetryCard(label: "RNG", value: distance?.marineContextualDistanceFormatted(locale: locale))
    }
  }
}

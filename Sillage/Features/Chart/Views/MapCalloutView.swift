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
  @Environment(ActiveRouteService.self) private var activeRouteService
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService
  @Environment(PanelManagerViewModel.self) private var panelManager
  @Environment(AppViewModel.self) private var appViewModel
  @Environment(\.locale) private var locale

  @Bindable var calloutViewModel: MapCalloutViewModel
  var chartViewModel: ChartViewModel

  @State private var measuredHeight: CGFloat = 220
  @State private var hasMeasuredInitialHeight: Bool = false
  @State private var selectedDetent: PresentationDetent = .height(220)
  @State private var pendingGoToWaypointID: String?

  private var replacesCurrentNavigation: Bool {
    activeRouteService.activeRoute != nil || activeNavigationService.activeLeg != nil
  }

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
      get: { calloutViewModel.isCalloutVisible || chartViewModel.measureToolViewModel.isActive },
      set: { isPresented in
        if !isPresented {
          calloutViewModel.dismiss()
          chartViewModel.measureToolViewModel.stop()
        }
      }
    )
  }

  private func notifySheetHeightChanged(_ height: CGFloat) {
    chartViewModel.measureToolViewModel.ensureVisible(sheetHeight: height)
  }

  private func updateMeasuredHeight(_ newHeight: CGFloat) {
    guard newHeight > 0 else { return }
    let shouldAnimate = hasMeasuredInitialHeight
    hasMeasuredInitialHeight = true
    guard abs(measuredHeight - newHeight) > 1.0 else { return }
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
    .sheet(isPresented: isSheetPresented) {
      calloutSheetContent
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
          }
        }
    }
  }

  // MARK: - Callout Sheet Content

  @ViewBuilder
  private var calloutSheetContent: some View {
    NavigationStack {
      if chartViewModel.measureToolViewModel.isActive {
        MeasureToolSheetView(
          measureViewModel: chartViewModel.measureToolViewModel,
          onCenterOnPin: { pin in
            chartViewModel.centerOnMeasurePinIfNeeded(pin)
          },
          onHeightChange: updateMeasuredHeight
        )
      } else {
        CalloutMeasuredSheetContainer(onHeightChange: updateMeasuredHeight) {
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
        .navigationDestination(isPresented: $calloutViewModel.isPointInfoPresented) {
          PointInformationDestinationView(calloutViewModel: calloutViewModel)
        }
      }
    }
    .containerBackground(marineTheme.colors.panelBackground, for: .navigation)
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
        performDestinationToggle(waypointID: waypointID, isCurrentTarget: false)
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
        get: { calloutViewModel.activeError != nil },
        set: { if !$0 { calloutViewModel.activeError = nil } }
      ),
      presenting: calloutViewModel.activeError
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { error in
      Text(error.localizedDescription)
    }
    .onAppear {
      notifySheetHeightChanged(measuredHeight)
    }
    .onDisappear {
      hasMeasuredInitialHeight = false
      selectedDetent = .height(measuredHeight)
    }
  }

  // MARK: - Standard Callout Content

  @ViewBuilder
  private var standardCalloutSheetContent: some View {
    // 1. Telemetry Section (BTW & RNG)
    let vesselCoord = instrumentDampingService.state?.coordinate
    let bearing = calloutViewModel.bearing(from: vesselCoord)
    let distance = calloutViewModel.distance(from: vesselCoord)

    standardTelemetryBar(bearing: bearing, distance: distance)

    // 2. Contextual Action Buttons
    actionsView
  }

  private func standardTelemetryBar(bearing: Measurement<UnitAngle>?, distance: Measurement<UnitLength>?) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      CalloutTelemetryCard(label: "BTW", value: bearing?.marineBearingFormatted)
      CalloutTelemetryCard(label: "RNG", value: distance?.marineContextualDistanceFormatted(locale: locale))
    }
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
          Task { @MainActor [weak panelManager = panelManager, weak calloutViewModel = calloutViewModel] in
            guard let panelManager, let calloutViewModel else { return }
            Logger.navigation.info("Opening waypoint detail for ID: \(waypointID, privacy: .public)")
            panelManager.commandPath = [.waypoints, .waypointDetail(waypointID)]
            panelManager.openPanel(.command)
            calloutViewModel.dismiss()
          }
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
          calloutViewModel.dismiss()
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
        guard let targetCoord = calloutViewModel.targetCoordinate else { return }
        let waypointService = self.waypointService
        let appViewModel = self.appViewModel
        let calloutViewModel = self.calloutViewModel
        Task { @MainActor [weak waypointService, weak appViewModel, weak calloutViewModel] in
          guard let waypointService, let appViewModel, let calloutViewModel else { return }
          let defaultName = await waypointService.generateDefaultName()
          Logger.navigation.info("Initiating waypoint creation draft from map target")
          let draftCoord = CoordinateWrapper(coordinate: targetCoord, defaultName: defaultName)
          appViewModel.prepareWaypointDraftViewModel(for: draftCoord, waypointService: waypointService)
          calloutViewModel.dismiss()
          appViewModel.waypointDraft = draftCoord
        }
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
          calloutViewModel.dismiss()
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
    if !isCurrentTarget && replacesCurrentNavigation {
      pendingGoToWaypointID = waypointID
      return
    }
    performDestinationToggle(waypointID: waypointID, isCurrentTarget: isCurrentTarget)
  }

  private func performDestinationToggle(waypointID: String, isCurrentTarget: Bool) {
    let activeNavigationService = self.activeNavigationService
    let calloutViewModel = self.calloutViewModel
    Task { @MainActor [weak activeNavigationService, weak calloutViewModel] in
      guard let activeNavigationService, let calloutViewModel else { return }
      do {
        if isCurrentTarget {
          Logger.navigation.info("Stopping Go To waypoint ID: \(waypointID, privacy: .public)")
          try await activeNavigationService.setDestination(waypointID: nil)
        } else {
          Logger.navigation.info("Setting destination waypoint ID: \(waypointID, privacy: .public)")
          try await activeNavigationService.setDestination(waypointID: waypointID)
        }
        calloutViewModel.dismiss()
      } catch {
        Logger.navigation.error("Failed to update GoTo destination for waypoint \(waypointID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        calloutViewModel.activeError = error
      }
    }
  }

  private func clearActiveDestination() {
    let activeNavigationService = self.activeNavigationService
    let calloutViewModel = self.calloutViewModel
    Task { @MainActor [weak activeNavigationService, weak calloutViewModel] in
      guard let activeNavigationService, let calloutViewModel else { return }
      do {
        Logger.navigation.info("Stopping Go To from map callout")
        try await activeNavigationService.setDestination(waypointID: nil)
        calloutViewModel.dismiss()
      } catch {
        Logger.navigation.error("Failed to clear active GoTo destination: \(error.localizedDescription, privacy: .public)")
        calloutViewModel.activeError = error
      }
    }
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

//
//  MainTopOverlaysView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Top overlay column hosting the telemetry HUD and contextual banners (offline highlight,
/// active route status, and silenced anchor alarm capsule).
///
/// Extracted into its own view so banner state changes only invalidate this subtree rather than
/// re-evaluating `ContentView` and the map hierarchy.
@MainActor
struct MainTopOverlaysView: View {
  let windowControlsInset: CGFloat
  let hudTrailingInset: CGFloat
  let isAnchorAlertActive: Bool
  let onMetricTapped: (TelemetryMetric) -> Void
  let onEditModeOpened: () -> Void
  let onBottomEdgeChanged: (CGFloat) -> Void

  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(ChartCatalogService.self) private var chartCatalogService
  @Environment(ActiveRouteAlertViewModel.self) private var activeRouteAlerts
  @Environment(AnchorViewModel.self) private var anchorViewModel
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel

  var body: some View {
    VStack {
      // No horizontal padding here: the HUD computes its own adaptive margins.
      VitalTelemetryHUD(
        isSuppressed: isAnchorAlertActive,
        onMetricTapped: onMetricTapped,
        onEditModeOpened: onEditModeOpened
      )
      .padding(.top, MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: windowControlsInset))
      .animation(.easeInOut(duration: 0.25), value: windowControlsInset)
      // Measured so camera framings keep content clear of the HUD whatever its height.
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottomEdge in
        chartViewModel.hudBottomEdge = bottomEdge
      }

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

      if MainPresentationPolicy.isSilencedAnchorAlarmBannerVisible(
        status: anchorViewModel.status,
        isAlertSilenced: anchorViewModel.isAlertSilenced
      ) {
        AnchoringStatusCapsuleView {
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
    .animation(.easeInOut(duration: 0.25), value: activeRouteAlerts.banner)
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottomEdge in
      onBottomEdgeChanged(bottomEdge)
    }
  }
}

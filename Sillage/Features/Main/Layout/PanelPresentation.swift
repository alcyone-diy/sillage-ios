//
//  PanelPresentation.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics

/// How the Command Panel (and the screens pushed from it) is shown over the chart.
///
/// Landscape is not supported on standard iPhones: the app is portrait-only there
/// (`INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone`), so they always get the system sheet. Landscape-shaped
/// screens only come from the iPad (rotation, resizable windows) and the iPhone Duo inner screen.
enum PanelPresentation: Equatable {
  /// System sheet with medium / large detents (iPhone, iPhone Duo outer screen, compact iPad windows).
  case nativeSheet
  /// Maps-style floating card (iPad, iPhone Duo inner screen). Why not a system presentation: in regular width
  /// `.sheet` turns into a centered modal form over the chart and `.inspector` has no dismiss gesture.
  case floatingCard

  /// The floating card in regular size classes, the system sheet as soon as either size class is compact (the
  /// caller passes `horizontalSizeClass == .compact || verticalSizeClass == .compact`).
  static func resolve(isCompactSizeClass: Bool) -> PanelPresentation {
    isCompactSizeClass ? .nativeSheet : .floatingCard
  }

  /// Narrowest window that fits the card beside the chart: its minimum width, its margins, and a chart as wide as the
  /// HUD. Narrower windows get a full-width card.
  static var floatingCardBesideChartMinimumWindowWidth: CGFloat {
    MarineTheme.Metrics.floatingCardMinWidth + 2 * MarineTheme.Spacing.floatingCardMargin
      + MarineTheme.Metrics.panelMinimumChartWidth
  }

  /// Whether the card sits beside the chart (trailing side) rather than across the whole window width.
  /// Depends on the window width only, never on the card's own size, so it cannot feed back on itself.
  static func isFloatingCardBesideChart(windowWidth: CGFloat) -> Bool {
    windowWidth >= floatingCardBesideChartMinimumWindowWidth
  }

  /// Whether a floating card beside the chart reaches the top overlays (HUD and banners), so they must move aside:
  /// always at the large detent; at medium when its top edge comes within a margin of their bottom edge. Both edges
  /// in the same coordinate space. Without a measurement yet, only the large detent counts.
  static func floatingCardReachesTopOverlays(
    detent: FloatingCardDetent,
    mediumTop: CGFloat,
    topOverlaysBottom: CGFloat?
  ) -> Bool {
    if detent == .large { return true }
    guard let topOverlaysBottom else { return false }
    return mediumTop < topOverlaysBottom + MarineTheme.Spacing.floatingCardMargin
  }

  /// Card width: beside the chart, a third of the window within `floatingCardMinWidth`...`floatingCardMaxWidth`;
  /// on narrower windows, the window width minus the margins, like the iPhone sheet.
  /// Why the full width there: beside the chart, a narrow window (e.g. 546 pt in Split View) would leave the chart
  /// narrower than the HUD, or squeeze the card until row labels break letter by letter.
  static func floatingCardWidth(windowWidth: CGFloat) -> CGFloat {
    guard isFloatingCardBesideChart(windowWidth: windowWidth) else {
      return max(windowWidth - 2 * MarineTheme.Spacing.floatingCardMargin, 0)
    }
    let share = windowWidth * MarineTheme.Metrics.floatingCardWidthFraction
    return min(max(share, MarineTheme.Metrics.floatingCardMinWidth), MarineTheme.Metrics.floatingCardMaxWidth)
  }
}

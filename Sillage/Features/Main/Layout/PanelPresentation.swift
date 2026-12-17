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

/// How the side panel (Command Panel and the screens pushed from it) is shown over the chart.
///
/// Landscape is not supported on standard iPhones: the app is portrait-only there
/// (`INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone`), so they always get the system sheet. Landscape-shaped
/// screens only come from the iPad (rotation, resizable windows) and the iPhone Duo inner screen.
enum PanelPresentation: Equatable {
  /// System sheet with medium / large detents (iPhone portrait, iPhone Duo outer screen, and compact windows too
  /// narrow for the trailing drawer, such as narrow iPad windows).
  case nativeSheet
  /// Custom drawer rising from the bottom edge (iPad portrait, iPad windows too narrow for a side column).
  case bottomDrawer
  /// Custom drawer on the trailing edge (landscape iPad screens and windows, iPhone Duo inner screen).
  case trailingDrawer

  /// Picks the presentation from the space actually available, not from the window's shape alone.
  /// Why: a landscape-shaped but narrow iPad window (e.g. 546 × 508 pt) used to get a trailing drawer of a third of
  /// its width (~180 pt), where row labels broke letter by letter. The side column is now only used when both it and
  /// the chart keep a usable width.
  /// Depends on the window size only, never on the panel's own size, so switching mode cannot feed back on the decision.
  static func resolve(size: CGSize, isCompactSizeClass: Bool) -> PanelPresentation {
    let isPortrait = size.height > size.width
    if isCompactSizeClass && isPortrait { return .nativeSheet }
    if !isPortrait && size.width >= trailingDrawerMinimumWindowWidth { return .trailingDrawer }
    return isCompactSizeClass ? .nativeSheet : .bottomDrawer
  }

  /// Narrowest window that still fits the trailing drawer at its minimum width next to a usable chart.
  static var trailingDrawerMinimumWindowWidth: CGFloat {
    MarineTheme.Metrics.landscapeDrawerMinWidth + MarineTheme.Metrics.panelMinimumChartWidth
  }

  /// Widths of the trailing drawer: a share of the window, never below `landscapeDrawerMinWidth`.
  /// The wide detent also stops where the chart would drop under `panelMinimumChartWidth`: on windows where half the
  /// width would leave less than that, the HUD overflowed the chart column.
  static func trailingDrawerDetents(windowWidth: CGFloat) -> (narrow: CGFloat, wide: CGFloat) {
    let narrow = max(windowWidth * MarineTheme.Metrics.landscapeDrawerNarrowFraction, MarineTheme.Metrics.landscapeDrawerMinWidth)
    let widest = windowWidth - MarineTheme.Metrics.panelMinimumChartWidth
    let wide = max(min(windowWidth * MarineTheme.Metrics.landscapeDrawerWideFraction, widest), narrow)
    return (narrow, wide)
  }
}

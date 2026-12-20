//
//  ActionOverlayLayout.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics

/// Geometry of the bottom action confirmation card (position pickers, route builder, anchor drop, offline download).
/// Every HUD centers it horizontally with `Spacing.medium` side margins and caps it at `actionOverlayMaxWidth`.
enum ActionOverlayLayout {
  static func cardWidth(windowWidth: CGFloat) -> CGFloat {
    max(min(windowWidth - 2 * MarineTheme.Spacing.medium, MarineTheme.Metrics.actionOverlayMaxWidth), 0)
  }

  /// Width of the bottom-leading controls column (map scale, compass, locate button) from the window's leading edge.
  /// Computed, never measured: the scale's width changes at 10 Hz while zooming, and a measurement would invalidate
  /// the root view on every frame and make the locate button jump. Uses the scale's widest footprint so the card
  /// never slides under it either.
  static func leadingControlsWidth(fabSide: CGFloat, leadingInset: CGFloat) -> CGFloat {
    let locateButtonColumn = fabSide + 2 * MarineTheme.Spacing.medium
    return leadingInset + max(locateButtonColumn, MapScaleView.maxFootprintWidth)
  }

  /// Whether the centered card leaves the leading controls column free, so the locate button can stay in its corner
  /// instead of rising above the card. Symmetric, so it holds for right-to-left layouts too.
  static func cardClearsLeadingControls(windowWidth: CGFloat, leadingControlsWidth: CGFloat) -> Bool {
    let cardMinX = (windowWidth - cardWidth(windowWidth: windowWidth)) / 2
    return cardMinX >= leadingControlsWidth
  }
}

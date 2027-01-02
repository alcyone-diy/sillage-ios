//
//  MainScreenLayout.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import SwiftUI

/// Responsive geometry resolved for `ContentView` from the current window metrics, safe area, panel state,
/// and active chart overlays.
///
/// Pure value type so layout interactions across iPhone, iPad, Stage Manager, and foldable screens stay
/// decoupled from SwiftUI view composition and directly unit-testable.
struct MainScreenLayout: Equatable {
  let presentation: PanelPresentation
  let useNativeSheet: Bool
  let windowControlsTopInset: CGFloat
  let isFloatingCardOpen: Bool
  let floatingCardWidth: CGFloat
  let floatingCardAvailableHeight: CGFloat
  let floatingCardInset: CGFloat
  let hudTrailingInset: CGFloat
  let visibleControls: Set<MapControl>
  let controlsLayout: MapControlsLayout?
  let locationButtonBottomPadding: CGFloat
  let compassMargins: CGPoint
  let compassScale: CGFloat

  init(
    windowSize: CGSize,
    globalMaxY: CGFloat,
    safeArea: EdgeInsets,
    windowControlsTopInset: CGFloat,
    isCompactSizeClass: Bool,
    screenRegions: ScreenRegions?,
    fabSide: CGFloat,
    activePanel: PanelManagerViewModel.ActivePanel,
    isAnchorAlertActive: Bool,
    floatingCardDetent: FloatingCardDetent,
    topOverlaysBottomEdge: CGFloat?,
    hudBottomEdge: CGFloat?,
    isActionConfirmationCardActive: Bool,
    actionConfirmationCardHeight: CGFloat,
    actionConfirmationCardBottomPadding: CGFloat,
    hasActiveRoute: Bool,
    hasActiveChecklists: Bool
  ) {
    let presentation = PanelPresentation.resolve(isCompactSizeClass: isCompactSizeClass)
    let useNativeSheet = presentation == .nativeSheet

    var visibleControls: Set<MapControl> = [.location, .compass]
    if !isActionConfirmationCardActive {
      visibleControls.insert(.command)
      if hasActiveRoute { visibleControls.insert(.route) }
      if hasActiveChecklists { visibleControls.insert(.checklist) }
    }

    // `nil` on every screen without a side column or a fold: the two bottom corners are used.
    let controlsLayout: MapControlsLayout?
    if let screenRegions {
      let isCardShown = isActionConfirmationCardActive && actionConfirmationCardHeight > 0
      controlsLayout = MapControlsLayout(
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
        topLimit: hudBottomEdge ?? safeArea.top,
        bottomClearance: isCardShown ? actionConfirmationCardHeight + actionConfirmationCardBottomPadding : 0
      )
    } else {
      controlsLayout = nil
    }

    let isFloatingCardOpen = MainPresentationPolicy.isFloatingCardPresented(
      presentation: presentation,
      activePanel: activePanel,
      isAnchorAlertPresented: isAnchorAlertActive
    )
    let floatingCardWidth = PanelPresentation.floatingCardWidth(windowWidth: windowSize.width)
    let floatingCardAvailableHeight = windowSize.height - 2 * MarineTheme.Spacing.floatingCardMargin

    // Room taken on the trailing side by a floating card beside the chart, `0` when it is closed or spans the
    // window: a full-width card covers the bottom of the chart like the iPhone sheet, so nothing moves aside.
    let floatingCardInset: CGFloat =
      isFloatingCardOpen && PanelPresentation.isFloatingCardBesideChart(windowWidth: windowSize.width)
      ? floatingCardWidth + MarineTheme.Spacing.floatingCardMargin : 0

    // The HUD column moves aside when the card reaches the top overlays: at the large detent, and at medium on
    // short windows (iPhone Duo, Stage Manager) where half the height comes up to a 2-row HUD and its banners.
    // Compared in global coordinates, those of `topOverlaysBottomEdge`.
    let floatingCardMediumTop = globalMaxY - MarineTheme.Spacing.floatingCardMargin
      - FloatingCardLayout(availableHeight: floatingCardAvailableHeight).mediumHeight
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
      windowWidth: windowSize.width + safeArea.leading + safeArea.trailing,
      leadingControlsWidth: ActionOverlayLayout.leadingControlsWidth(
        fabSide: fabSide,
        leadingInset: safeArea.leading
      )
    )
    // With `controlsLayout` (iPhone Duo side column) only the scale stays in the leading corner; it keeps rising
    // above any card (not verified on the Duo inner screen).
    let clearsActionCard = controlsLayout == nil && actionCardClearsLeadingControls
    let locationButtonBottomPadding: CGFloat
    if !clearsActionCard && isActionConfirmationCardActive && actionConfirmationCardHeight > 0 {
      locationButtonBottomPadding = actionConfirmationCardHeight + actionConfirmationCardBottomPadding
    } else {
      locationButtonBottomPadding = MarineTheme.Spacing.fabBottomDefault
    }

    // Margins placing the native compass on the second button row, above the locate button.
    // Horizontally it shares the locate button's center axis; vertically its center lines up with the center
    // of the checklist button stacked above the command panel button (same size, same `extraLarge` spacing).
    // Why: the compass is 40 pt while FABs are 44 pt (66 pt in Glove Mode), so both centers are derived from the FAB side.
    let compassMargins: CGPoint
    if let center = controlsLayout?.centers[.compass], let screenSize = screenRegions?.size {
      // MapLibre counts from the bottom-left corner of the safe area; a negative or oversized margin reaches into the side column.
      let half = MarineTheme.Spacing.compassSize / 2
      compassMargins = CGPoint(
        x: center.x - safeArea.leading - half,
        y: screenSize.height - safeArea.bottom - center.y - half
      )
    } else {
      let buttonPadding = MarineTheme.Spacing.medium
      let sideInset = (fabSide - MarineTheme.Spacing.compassSize) / 2
      compassMargins = CGPoint(
        x: buttonPadding + sideInset,
        y: buttonPadding + locationButtonBottomPadding + fabSide + MarineTheme.Spacing.compassButtonGap + sideInset
      )
    }

    self.presentation = presentation
    self.useNativeSheet = useNativeSheet
    self.windowControlsTopInset = windowControlsTopInset
    self.isFloatingCardOpen = isFloatingCardOpen
    self.floatingCardWidth = floatingCardWidth
    self.floatingCardAvailableHeight = floatingCardAvailableHeight
    self.floatingCardInset = floatingCardInset
    self.hudTrailingInset = hudTrailingInset
    self.visibleControls = visibleControls
    self.controlsLayout = controlsLayout
    self.locationButtonBottomPadding = locationButtonBottomPadding
    self.compassMargins = compassMargins
    self.compassScale = fabSide / MarineTheme.Spacing.compassSize
  }

  /// Room the window controls (close, minimize, tile) take below the top safe area in the top-leading corner, `0` when
  /// they fit inside it (full screen, iPhone, iPadOS before 26).
  /// Why: in a windowed iPadOS app these controls reach below the safe area, and only the system bars avoid them on
  /// their own; they covered the SOG label of the first HUD cell. The HUD moves down rather than narrowing so its cells
  /// keep their size and positions.
  static func windowControlsTopInset(_ geo: GeometryProxy) -> CGFloat {
    guard #available(iOS 26.0, *) else { return 0 }
    // The corner insets are measured from the window edge (53 pt windowed on an iPad mini, with a 10 pt safe area),
    // whereas the HUD is laid out below the safe area.
    return max(0, geo.containerCornerInsets.topLeading.height - geo.safeAreaInsets.top)
  }
}

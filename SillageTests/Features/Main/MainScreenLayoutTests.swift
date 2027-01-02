//
//  MainScreenLayoutTests.swift
//  SillageTests
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import SwiftUI
import Testing
@testable import Sillage

@MainActor
@Suite("MainScreenLayout")
struct MainScreenLayoutTests {

  private func makeLayout(
    windowSize: CGSize = CGSize(width: 402, height: 874),
    globalMaxY: CGFloat? = nil,
    safeArea: EdgeInsets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
    windowControlsTopInset: CGFloat = 0,
    isCompactSizeClass: Bool = true,
    screenRegions: ScreenRegions? = nil,
    fabSide: CGFloat = 44,
    activePanel: PanelManagerViewModel.ActivePanel = .none,
    isAnchorAlertActive: Bool = false,
    floatingCardDetent: FloatingCardDetent = .medium,
    topOverlaysBottomEdge: CGFloat? = 150,
    hudBottomEdge: CGFloat? = 140,
    isActionConfirmationCardActive: Bool = false,
    actionConfirmationCardHeight: CGFloat = 0,
    actionConfirmationCardBottomPadding: CGFloat = 0,
    hasActiveRoute: Bool = false,
    hasActiveChecklists: Bool = false
  ) -> MainScreenLayout {
    MainScreenLayout(
      windowSize: windowSize,
      globalMaxY: globalMaxY ?? windowSize.height,
      safeArea: safeArea,
      windowControlsTopInset: windowControlsTopInset,
      isCompactSizeClass: isCompactSizeClass,
      screenRegions: screenRegions,
      fabSide: fabSide,
      activePanel: activePanel,
      isAnchorAlertActive: isAnchorAlertActive,
      floatingCardDetent: floatingCardDetent,
      topOverlaysBottomEdge: topOverlaysBottomEdge,
      hudBottomEdge: hudBottomEdge,
      isActionConfirmationCardActive: isActionConfirmationCardActive,
      actionConfirmationCardHeight: actionConfirmationCardHeight,
      actionConfirmationCardBottomPadding: actionConfirmationCardBottomPadding,
      hasActiveRoute: hasActiveRoute,
      hasActiveChecklists: hasActiveChecklists
    )
  }

  @Test
  func compactPhoneUsesNativeSheetAndDefaultTwoCornerControls() {
    let layout = makeLayout(
      isCompactSizeClass: true,
      activePanel: .command,
      hasActiveRoute: true,
      hasActiveChecklists: true
    )

    #expect(layout.presentation == .nativeSheet)
    #expect(layout.useNativeSheet == true)
    #expect(layout.isFloatingCardOpen == false)
    #expect(layout.floatingCardInset == 0)
    #expect(layout.hudTrailingInset == 0)
    #expect(layout.controlsLayout == nil)
    #expect(layout.visibleControls == [.location, .compass, .command, .route, .checklist])
    #expect(layout.locationButtonBottomPadding == MarineTheme.Spacing.fabBottomDefault)
  }

  @Test
  func regularIPadFloatingCardShiftsControlsAndTopOverlaysByDetent() {
    let mediumLayout = makeLayout(
      windowSize: CGSize(width: 1180, height: 820),
      safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
      isCompactSizeClass: false,
      activePanel: .command,
      floatingCardDetent: .medium,
      topOverlaysBottomEdge: 150
    )

    #expect(mediumLayout.presentation == .floatingCard)
    #expect(mediumLayout.useNativeSheet == false)
    #expect(mediumLayout.isFloatingCardOpen == true)
    #expect(mediumLayout.floatingCardInset == mediumLayout.floatingCardWidth + MarineTheme.Spacing.floatingCardMargin)
    #expect(mediumLayout.hudTrailingInset == 0)

    let largeLayout = makeLayout(
      windowSize: CGSize(width: 1180, height: 820),
      safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
      isCompactSizeClass: false,
      activePanel: .command,
      floatingCardDetent: .large,
      topOverlaysBottomEdge: 150
    )

    #expect(largeLayout.hudTrailingInset == largeLayout.floatingCardInset + MarineTheme.Spacing.floatingCardMargin)
  }

  @Test
  func activeAnchorAlertClosesFloatingCardAndClearsInsetsImmediately() {
    let layout = makeLayout(
      windowSize: CGSize(width: 1180, height: 820),
      isCompactSizeClass: false,
      activePanel: .command,
      isAnchorAlertActive: true,
      floatingCardDetent: .large
    )

    #expect(layout.isFloatingCardOpen == false)
    #expect(layout.floatingCardInset == 0)
    #expect(layout.hudTrailingInset == 0)
  }

  @Test
  func actionConfirmationCardElevatesLocateButtonOnPhoneButNotWideIPad() {
    let phoneLayout = makeLayout(
      windowSize: CGSize(width: 402, height: 874),
      isCompactSizeClass: true,
      isActionConfirmationCardActive: true,
      actionConfirmationCardHeight: 140,
      actionConfirmationCardBottomPadding: 16,
      hasActiveRoute: true,
      hasActiveChecklists: true
    )

    #expect(phoneLayout.locationButtonBottomPadding == 156)
    #expect(phoneLayout.visibleControls == [.location, .compass])

    let wideIPadLayout = makeLayout(
      windowSize: CGSize(width: 1180, height: 820),
      safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
      isCompactSizeClass: false,
      isActionConfirmationCardActive: true,
      actionConfirmationCardHeight: 140,
      actionConfirmationCardBottomPadding: 16
    )

    #expect(wideIPadLayout.locationButtonBottomPadding == MarineTheme.Spacing.fabBottomDefault)
  }

  @Test
  func sideColumnScreenRegionsPlaceControlsAndAlignCompassMargins() throws {
    let regions = ScreenRegions(
      size: CGSize(width: 867, height: 678),
      occlusions: [],
      folds: [],
      isFoldable: true
    )
    let safeArea = EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 68)
    let layout = makeLayout(
      windowSize: CGSize(width: 799, height: 638),
      safeArea: safeArea,
      isCompactSizeClass: false,
      screenRegions: regions,
      fabSide: 44,
      isActionConfirmationCardActive: true,
      actionConfirmationCardHeight: 120,
      actionConfirmationCardBottomPadding: 16
    )

    let controlsLayout = try #require(layout.controlsLayout)
    let compassCenter = try #require(controlsLayout.centers[.compass])
    let halfCompass = MarineTheme.Spacing.compassSize / 2

    #expect(layout.compassMargins.x == compassCenter.x - safeArea.leading - halfCompass)
    #expect(layout.compassMargins.y == regions.size.height - safeArea.bottom - compassCenter.y - halfCompass)
    // With a side column, the scale stays in the leading corner and still rises above the action card.
    #expect(layout.locationButtonBottomPadding == 136)
  }

  @Test
  func defaultCompassMarginsAlignWithLocateButtonAcrossStandardAndGloveMode() {
    let standard = makeLayout(fabSide: 44)
    let standardSideInset = (44 - MarineTheme.Spacing.compassSize) / 2
    #expect(standard.compassScale == 44 / MarineTheme.Spacing.compassSize)
    #expect(standard.compassMargins.x == MarineTheme.Spacing.medium + standardSideInset)
    #expect(
      standard.compassMargins.y
        == MarineTheme.Spacing.medium
        + MarineTheme.Spacing.fabBottomDefault
        + 44
        + MarineTheme.Spacing.compassButtonGap
        + standardSideInset
    )

    let gloveElevated = makeLayout(
      fabSide: 66,
      isActionConfirmationCardActive: true,
      actionConfirmationCardHeight: 140,
      actionConfirmationCardBottomPadding: 16
    )
    let gloveSideInset = (66 - MarineTheme.Spacing.compassSize) / 2
    #expect(gloveElevated.compassScale == 66 / MarineTheme.Spacing.compassSize)
    #expect(gloveElevated.compassMargins.x == MarineTheme.Spacing.medium + gloveSideInset)
    #expect(
      gloveElevated.compassMargins.y
        == MarineTheme.Spacing.medium
        + 156
        + 66
        + MarineTheme.Spacing.compassButtonGap
        + gloveSideInset
    )
  }

  @Test
  func shortAndNarrowRegularWindowsResolveFloatingCardInsetsCorrectly() {
    // Short regular window (Stage Manager / iPhone Duo): medium detent reaches top overlays in global space.
    let shortRegular = makeLayout(
      windowSize: CGSize(width: 900, height: 500),
      globalMaxY: 500,
      safeArea: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 0),
      isCompactSizeClass: false,
      activePanel: .command,
      floatingCardDetent: .medium,
      topOverlaysBottomEdge: 260
    )
    #expect(shortRegular.isFloatingCardOpen == true)
    #expect(shortRegular.floatingCardInset == shortRegular.floatingCardWidth + MarineTheme.Spacing.floatingCardMargin)
    #expect(shortRegular.hudTrailingInset == shortRegular.floatingCardInset + MarineTheme.Spacing.floatingCardMargin)

    // Narrow regular window (Split View): card spans full width like a sheet, so nothing shifts aside.
    let narrowWidth = PanelPresentation.floatingCardBesideChartMinimumWindowWidth - 20
    let narrowRegular = makeLayout(
      windowSize: CGSize(width: narrowWidth, height: 820),
      globalMaxY: 820,
      safeArea: EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 0),
      isCompactSizeClass: false,
      activePanel: .command,
      floatingCardDetent: .large,
      topOverlaysBottomEdge: 150
    )
    #expect(narrowRegular.isFloatingCardOpen == true)
    #expect(narrowRegular.floatingCardWidth == narrowWidth - 2 * MarineTheme.Spacing.floatingCardMargin)
    #expect(narrowRegular.floatingCardInset == 0)
    #expect(narrowRegular.hudTrailingInset == 0)
  }
}

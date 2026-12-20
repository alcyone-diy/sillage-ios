//
//  PanelPresentationTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

struct PanelPresentationTests {
  /// The iPhone keeps the system sheet: every iPhone is compact in portrait, the only orientation it supports.
  @Test func compactWidthUsesTheNativeSheet() {
    #expect(PanelPresentation.resolve(isCompactSizeClass: true) == .nativeSheet)
  }

  /// iPad (any orientation, regular windows) and the iPhone Duo inner screen.
  @Test func regularWidthUsesTheFloatingCard() {
    #expect(PanelPresentation.resolve(isCompactSizeClass: false) == .floatingCard)
  }

  @Test func fullScreenIPadAndIPhoneDuoInnerScreenPutTheCardBesideTheChart() {
    for width: CGFloat in [1032, 1376, 744, 867] {
      #expect(PanelPresentation.isFloatingCardBesideChart(windowWidth: width))
    }
  }

  /// Regression: a narrow regular window (546 pt) got a ~180 pt side column where Command Panel labels broke letter
  /// by letter. It now gets a full-width card instead.
  @Test func narrowRegularWindowGetsAFullWidthCard() {
    #expect(!PanelPresentation.isFloatingCardBesideChart(windowWidth: 546))
    #expect(PanelPresentation.floatingCardWidth(windowWidth: 546) == 546 - 2 * MarineTheme.Spacing.floatingCardMargin)
  }

  @Test func besideChartThresholdLeavesRoomForTheCardItsMarginsAndTheHUD() {
    let threshold = PanelPresentation.floatingCardBesideChartMinimumWindowWidth
    #expect(PanelPresentation.isFloatingCardBesideChart(windowWidth: threshold))
    #expect(!PanelPresentation.isFloatingCardBesideChart(windowWidth: threshold - 1))
  }

  /// The chart beside the card must stay as wide as the HUD on every window that puts the card beside it.
  @Test(arguments: Array(stride(from: PanelPresentation.floatingCardBesideChartMinimumWindowWidth, through: 1376, by: 4)))
  func cardBesideTheChartKeepsRoomForTheHUD(windowWidth: CGFloat) {
    let card = PanelPresentation.floatingCardWidth(windowWidth: windowWidth)
    #expect(card >= MarineTheme.Metrics.floatingCardMinWidth)
    #expect(card <= MarineTheme.Metrics.floatingCardMaxWidth)
    #expect(windowWidth - card - 2 * MarineTheme.Spacing.floatingCardMargin >= MarineTheme.Metrics.panelMinimumChartWidth)
  }

  @Test func fullWidthCardNeverGetsANegativeWidth() {
    #expect(PanelPresentation.floatingCardWidth(windowWidth: 10) == 0)
  }

  // MARK: - Top overlays beside the card

  @Test func largeCardAlwaysReachesTheTopOverlays() {
    #expect(PanelPresentation.floatingCardReachesTopOverlays(detent: .large, mediumTop: 900, topOverlaysBottom: 150))
    #expect(PanelPresentation.floatingCardReachesTopOverlays(detent: .large, mediumTop: 900, topOverlaysBottom: nil))
  }

  /// iPad full screen: half the height leaves the HUD clear.
  @Test func mediumCardOnATallWindowLeavesTheTopOverlaysInPlace() {
    #expect(!PanelPresentation.floatingCardReachesTopOverlays(detent: .medium, mediumTop: 650, topOverlaysBottom: 150))
  }

  /// Short window (iPhone Duo inner screen, Stage Manager): a 2-row HUD plus a banner comes down to the medium card.
  @Test func mediumCardOnAShortWindowMovesTheTopOverlaysAside() {
    #expect(PanelPresentation.floatingCardReachesTopOverlays(detent: .medium, mediumTop: 260, topOverlaysBottom: 255))
  }

  /// Within a margin counts as reaching: the HUD must never touch the card's edge.
  @Test func mediumCardWithinAMarginReachesTheTopOverlays() {
    let bottom: CGFloat = 250
    let margin = MarineTheme.Spacing.floatingCardMargin
    #expect(PanelPresentation.floatingCardReachesTopOverlays(detent: .medium, mediumTop: bottom + margin - 1, topOverlaysBottom: bottom))
    #expect(!PanelPresentation.floatingCardReachesTopOverlays(detent: .medium, mediumTop: bottom + margin, topOverlaysBottom: bottom))
  }

  @Test func mediumCardWithoutMeasurementLeavesTheTopOverlaysInPlace() {
    #expect(!PanelPresentation.floatingCardReachesTopOverlays(detent: .medium, mediumTop: 100, topOverlaysBottom: nil))
  }
}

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
  @Test func iPhonePortraitUsesTheNativeSheet() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 402, height: 874), isCompactSizeClass: true) == .nativeSheet)
  }

  @Test func fullScreenIPadKeepsItsDrawers() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 1032, height: 1376), isCompactSizeClass: false) == .bottomDrawer)
    #expect(PanelPresentation.resolve(size: CGSize(width: 1376, height: 1032), isCompactSizeClass: false) == .trailingDrawer)
  }

  /// Regression: this window got a ~180 pt side column where Command Panel labels broke letter by letter.
  @Test func narrowLandscapeIPadWindowShowsThePanelFromTheBottom() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 546, height: 508), isCompactSizeClass: false) == .bottomDrawer)
  }

  @Test func narrowLandscapeCompactWindowUsesTheNativeSheet() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 394, height: 300), isCompactSizeClass: true) == .nativeSheet)
  }

  @Test func sideColumnNeedsRoomForItselfAndTheChart() {
    let threshold = PanelPresentation.trailingDrawerMinimumWindowWidth
    #expect(PanelPresentation.resolve(size: CGSize(width: threshold, height: threshold - 100), isCompactSizeClass: false) == .trailingDrawer)
    #expect(PanelPresentation.resolve(size: CGSize(width: threshold - 1, height: threshold - 100), isCompactSizeClass: false) == .bottomDrawer)
  }

  /// The app is portrait-only on iPhone, so the smallest iPhone keeps the system sheet like every other one.
  @Test func iPhoneSEPortraitUsesTheNativeSheet() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 375, height: 667), isCompactSizeClass: true) == .nativeSheet)
  }

  /// Sizes measured on the iPhone Duo simulator. The inner screen is landscape-shaped without any rotation, and wide
  /// enough (867 pt) for the trailing drawer.
  @Test func iPhoneDuoKeepsTheSheetOutsideAndTheSideColumnInside() {
    #expect(PanelPresentation.resolve(size: CGSize(width: 382, height: 644), isCompactSizeClass: true) == .nativeSheet)
    #expect(PanelPresentation.resolve(size: CGSize(width: 867, height: 635), isCompactSizeClass: false) == .trailingDrawer)
  }

  /// Regression: between 696 and 752 pt, the wide detent (half the window) left the chart narrower than the HUD.
  @Test(arguments: Array(stride(from: PanelPresentation.trailingDrawerMinimumWindowWidth, through: 1376, by: 4)))
  func bothDetentsKeepRoomForTheHUD(windowWidth: CGFloat) {
    let detents = PanelPresentation.trailingDrawerDetents(windowWidth: windowWidth)
    let minimumChart = MarineTheme.Metrics.panelMinimumChartWidth
    #expect(windowWidth - detents.narrow >= minimumChart)
    #expect(windowWidth - detents.wide >= minimumChart)
    #expect(detents.wide >= detents.narrow)
  }

  @Test func trailingDrawerNeverGetsNarrowerThanItsMinimum() {
    let minimum = MarineTheme.Metrics.landscapeDrawerMinWidth
    let tight = PanelPresentation.trailingDrawerDetents(windowWidth: PanelPresentation.trailingDrawerMinimumWindowWidth)
    #expect(tight.narrow == minimum)
    #expect(tight.wide >= tight.narrow)

    // Wide screens keep the 1/3 and 1/2 shares.
    let wide = PanelPresentation.trailingDrawerDetents(windowWidth: 1376)
    #expect(wide.narrow == 1376 * MarineTheme.Metrics.landscapeDrawerNarrowFraction)
    #expect(wide.wide == 1376 * MarineTheme.Metrics.landscapeDrawerWideFraction)
  }
}

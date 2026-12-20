//
//  ActionOverlayLayoutTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

struct ActionOverlayLayoutTests {
  /// iPhones (portrait only) keep a full-width card: the widest one is narrower than the cap.
  @Test func iPhonesKeepAFullWidthCard() {
    for width: CGFloat in [375, 402, 440] {
      #expect(ActionOverlayLayout.cardWidth(windowWidth: width) == width - 2 * MarineTheme.Spacing.medium)
    }
  }

  /// Regression: on iPad the card spanned the whole window.
  @Test func iPadCardIsCapped() {
    #expect(ActionOverlayLayout.cardWidth(windowWidth: 1180) == MarineTheme.Metrics.actionOverlayMaxWidth)
  }

  @Test func narrowerWindowThanTheMarginsGetsNoCard() {
    #expect(ActionOverlayLayout.cardWidth(windowWidth: 2 * MarineTheme.Spacing.medium) == 0)
    #expect(ActionOverlayLayout.cardWidth(windowWidth: 10) == 0)
  }

  /// The scale's widest footprint sets the column, not the (narrower) locate button.
  @Test func leadingControlsKeepRoomForTheWidestScale() {
    let width = ActionOverlayLayout.leadingControlsWidth(fabSide: 44, leadingInset: 0)
    #expect(width == MapScaleView.maxFootprintWidth)
    #expect(ActionOverlayLayout.leadingControlsWidth(fabSide: 44, leadingInset: 20) == width + 20)
  }

  @Test func locateButtonColumnWinsWhenWiderThanTheScale() {
    let fabSide = MapScaleView.maxFootprintWidth
    #expect(
      ActionOverlayLayout.leadingControlsWidth(fabSide: fabSide, leadingInset: 0)
        == fabSide + 2 * MarineTheme.Spacing.medium
    )
  }

  /// iPad landscape (11" and 13"): the locate button stays in its corner, Glove Mode included.
  @Test func locateButtonStaysInItsCornerOnIPadLandscape() {
    for windowWidth: CGFloat in [1180, 1376] {
      for fabSide: CGFloat in [44, 66] {
        let column = ActionOverlayLayout.leadingControlsWidth(fabSide: fabSide, leadingInset: 0)
        #expect(ActionOverlayLayout.cardClearsLeadingControls(windowWidth: windowWidth, leadingControlsWidth: column))
      }
    }
  }

  /// The "card reaches the column" path: iPhones and the 11" iPad in portrait raise the button above the card. On the
  /// iPad the card clears the button itself; the widest scale footprint (above the button) is what it would reach.
  @Test func locateButtonRisesWhenTheCardReachesTheColumn() {
    for windowWidth: CGFloat in [402, 440, 820] {
      let column = ActionOverlayLayout.leadingControlsWidth(fabSide: 44, leadingInset: 0)
      #expect(!ActionOverlayLayout.cardClearsLeadingControls(windowWidth: windowWidth, leadingControlsWidth: column))
    }
  }

  /// Exact boundary: a card edge on the column edge clears it, one point inside does not.
  @Test func boundaryBetweenClearAndCovered() {
    let windowWidth: CGFloat = 1000
    let cardMinX = (windowWidth - MarineTheme.Metrics.actionOverlayMaxWidth) / 2
    #expect(ActionOverlayLayout.cardClearsLeadingControls(windowWidth: windowWidth, leadingControlsWidth: cardMinX))
    #expect(!ActionOverlayLayout.cardClearsLeadingControls(windowWidth: windowWidth, leadingControlsWidth: cardMinX + 1))
  }
}

//
//  HUDCardTopPaddingTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

struct HUDCardTopPaddingTests {
  /// Full screen, iPhone, iPadOS before 26: no window controls, the standard padding.
  @Test func withoutWindowControlsKeepsTheStandardPadding() {
    #expect(MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: 0) == MarineTheme.Spacing.hudCardTopPadding)
  }

  /// Windowed iPad mini: 53 pt corner minus a 10 pt safe area. The inset already ends with a gap below the
  /// controls, so the standard padding is not added on top of it.
  @Test func windowControlsInsetReplacesThePaddingInsteadOfAddingToIt() {
    #expect(MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: 43) == 43)
  }

  @Test func insetSmallerThanThePaddingKeepsThePadding() {
    #expect(MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: 4) == MarineTheme.Spacing.hudCardTopPadding)
  }
}

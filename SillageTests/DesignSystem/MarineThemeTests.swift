//
//  MarineThemeTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-22.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SwiftUI
@testable import Sillage

@MainActor
final class MarineThemeTests: XCTestCase {

  func testFontSettings_AllStylesResolveConsistently() {
    for style in MarineTextStyle.allCases {
      let settings = MarineTheme.fontSettings(for: style)

      switch style {
      case .instrumentData:
        XCTAssertEqual(settings, .init(size: .textStyle(.title3), weight: .semibold, usesMonospacedDigits: true, locksDynamicType: true))
      case .instrumentLabel:
        XCTAssertEqual(settings, .init(size: .textStyle(.caption2), weight: .bold, locksDynamicType: true))
      case .hudValue:
        XCTAssertEqual(settings, .init(size: .textStyle(.title), weight: .semibold, usesMonospacedDigits: true, locksDynamicType: true))
      case .hudUnit:
        XCTAssertEqual(settings, .init(size: .textStyle(.subheadline), weight: .semibold, usesMonospacedDigits: true, locksDynamicType: true))
      case .spotlightValue:
        XCTAssertEqual(
          settings,
          .init(size: .fixedPoints(MarineTheme.Metrics.spotlightValueFontSize), weight: .bold, usesMonospacedDigits: true, locksDynamicType: true)
        )
      case .spotlightUnit:
        XCTAssertEqual(settings, .init(size: .textStyle(.title), weight: .semibold, usesMonospacedDigits: true, locksDynamicType: true))
      case .spotlightLabel:
        XCTAssertEqual(settings, .init(size: .textStyle(.title3), weight: .bold, locksDynamicType: true))
      case .largeTitle:
        XCTAssertEqual(settings, .init(size: .textStyle(.largeTitle)))
      case .title:
        XCTAssertEqual(settings, .init(size: .textStyle(.title)))
      case .title2:
        XCTAssertEqual(settings, .init(size: .textStyle(.title2)))
      case .title3:
        XCTAssertEqual(settings, .init(size: .textStyle(.title3)))
      case .headline:
        XCTAssertEqual(settings, .init(size: .textStyle(.headline)))
      case .body:
        XCTAssertEqual(settings, .init(size: .textStyle(.body)))
      case .callout:
        XCTAssertEqual(settings, .init(size: .textStyle(.callout)))
      case .subheadline:
        XCTAssertEqual(settings, .init(size: .textStyle(.subheadline)))
      case .footnote:
        XCTAssertEqual(settings, .init(size: .textStyle(.footnote)))
      case .caption:
        XCTAssertEqual(settings, .init(size: .textStyle(.caption)))
      case .caption2:
        XCTAssertEqual(settings, .init(size: .textStyle(.caption2)))
      }
    }
  }

  func testFontSettings_HeadlineUsesNativeSemanticStyle() {
    let settings = MarineTheme.fontSettings(for: .headline)
    XCTAssertEqual(settings.size, .textStyle(.headline))
    XCTAssertNil(settings.weight)
    XCTAssertFalse(settings.usesMonospacedDigits)
    XCTAssertFalse(settings.locksDynamicType)
  }

  func testFontSettings_InstrumentStylesPreserveExplicitWeights() {
    let dataSettings = MarineTheme.fontSettings(for: .instrumentData)
    XCTAssertEqual(dataSettings.size, .textStyle(.title3))
    XCTAssertEqual(dataSettings.weight, .semibold)
    XCTAssertTrue(dataSettings.usesMonospacedDigits)
    XCTAssertTrue(dataSettings.locksDynamicType)

    let labelSettings = MarineTheme.fontSettings(for: .instrumentLabel)
    XCTAssertEqual(labelSettings.size, .textStyle(.caption2))
    XCTAssertEqual(labelSettings.weight, .bold)
    XCTAssertFalse(labelSettings.usesMonospacedDigits)
    XCTAssertTrue(labelSettings.locksDynamicType)
  }

  func testMarineFont_PreservesChainedFontWeightOnStandardStyles() throws {
    let regularRenderer = ImageRenderer(content: Text(verbatim: "1013 hPa").marineFont(.title3))
    let semiboldRenderer = ImageRenderer(content: Text(verbatim: "1013 hPa").marineFont(.title3).fontWeight(.semibold))

    let regularPNG = try XCTUnwrap(regularRenderer.uiImage?.pngData())
    let semiboldPNG = try XCTUnwrap(semiboldRenderer.uiImage?.pngData())
    XCTAssertNotEqual(regularPNG, semiboldPNG)
  }

  func testGloveMode_IncreasesTouchTargetOnly() {
    XCTAssertFalse(MarineTheme.standard.isGloveMode)
    XCTAssertEqual(MarineTheme.standard.minTouchTarget, 44)
    XCTAssertEqual(MarineTheme.standard.metrics.mapHandleHitRadius, 36.0)
    XCTAssertEqual(MarineTheme.standard.metrics.keypadKeyHeight, 50.0)
    XCTAssertEqual(MarineTheme.standard.metrics.maskDigitTileVisualHeight, 46.0)

    XCTAssertTrue(MarineTheme.gloveMode.isGloveMode)
    XCTAssertEqual(MarineTheme.gloveMode.minTouchTarget, 66)
    XCTAssertEqual(MarineTheme.gloveMode.metrics.mapHandleHitRadius, 48.0)
    XCTAssertEqual(MarineTheme.gloveMode.metrics.keypadKeyHeight, 66.0)
    XCTAssertEqual(MarineTheme.gloveMode.metrics.maskDigitTileVisualHeight, 54.0)
  }

  func testEquatableAndHashable_DifferentiatesGloveModeWithPresetIdentity() {
    XCTAssertEqual(MarineTheme.standard, MarineTheme.standard)
    XCTAssertEqual(MarineTheme.gloveMode, MarineTheme.gloveMode)
    XCTAssertNotEqual(MarineTheme.standard, MarineTheme.gloveMode)

    let set: Set<MarineTheme> = [.standard, .gloveMode, .standard]
    XCTAssertEqual(set.count, 2)
  }

  func testCartographicTokens_AreDefinedForTracksAndSymbolHalos() {
    let colors = MarineTheme.standard.colors
    XCTAssertNotEqual(colors.trackActive, colors.trackSaved)
    XCTAssertEqual(colors.chartSymbolHalo, .white)
  }
}

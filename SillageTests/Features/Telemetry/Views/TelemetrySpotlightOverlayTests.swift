//
//  TelemetrySpotlightOverlayTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SwiftUI
@testable import Sillage

@MainActor
final class TelemetrySpotlightOverlayTests: XCTestCase {
  private var isolatedDefaults: IsolatedUserDefaults?

  override func setUp() async throws {
    try await super.setUp()
    isolatedDefaults = IsolatedUserDefaults(prefix: "TelemetrySpotlightOverlayTests")
  }

  override func tearDown() async throws {
    isolatedDefaults?.tearDown()
    isolatedDefaults = nil
    try await super.tearDown()
  }

  func testSteppedMetric_ForwardAndBackwardWrapAround() {
    let metrics: [TelemetryMetric] = [.sog, .cog, .btw]

    XCTAssertEqual(TelemetrySpotlightOverlay.steppedMetric(from: .sog, in: metrics, offset: 1), .cog)
    XCTAssertEqual(TelemetrySpotlightOverlay.steppedMetric(from: .btw, in: metrics, offset: 1), .sog)
    XCTAssertEqual(TelemetrySpotlightOverlay.steppedMetric(from: .sog, in: metrics, offset: -1), .btw)
    XCTAssertEqual(TelemetrySpotlightOverlay.steppedMetric(from: .cog, in: metrics, offset: -1), .sog)
  }

  func testSteppedMetric_ReturnsNilForSingleOrMissingMetric() {
    XCTAssertNil(TelemetrySpotlightOverlay.steppedMetric(from: .sog, in: [.sog], offset: 1))
    XCTAssertNil(TelemetrySpotlightOverlay.steppedMetric(from: .sog, in: [], offset: 1))
    XCTAssertNil(TelemetrySpotlightOverlay.steppedMetric(from: .xte, in: [.sog, .cog], offset: 1))
  }

  func testSwipeStep_CommitsOnDistanceOrVelocityAndCancelsOnReverseFlick() {
    let width: CGFloat = 340

    // Slow drag past 20% of width commits in drag direction.
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: -75, predictedTranslation: -75, pageWidth: width),
      1
    )
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: 75, predictedTranslation: 75, pageWidth: width),
      -1
    )

    // Short fast flick commits via predicted velocity.
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: -28, predictedTranslation: -160, pageWidth: width),
      1
    )
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: 28, predictedTranslation: 160, pageWidth: width),
      -1
    )

    // Too short and slow returns nil.
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: -25, predictedTranslation: -35, pageWidth: width)
    )
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: 0, predictedTranslation: -150, pageWidth: width)
    )

    // Reversing back past zero cancels the swipe instead of flipping direction.
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: -85, predictedTranslation: 20, pageWidth: width)
    )
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: 85, predictedTranslation: -20, pageWidth: width)
    )
  }

  func testSwipeStep_ClampsDistanceThresholdAcrossCompactAndWideCards() {
    // Zero / very narrow width clamps distance threshold to 40pt minimum.
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: -39, predictedTranslation: -39, pageWidth: 0)
    )
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: -40, predictedTranslation: -40, pageWidth: 0),
      1
    )

    // Wide iPad card (460pt) clamps distance threshold to 80pt maximum (not 92pt).
    XCTAssertNil(
      TelemetrySpotlightOverlay.swipeStep(translation: -79, predictedTranslation: -79, pageWidth: 460)
    )
    XCTAssertEqual(
      TelemetrySpotlightOverlay.swipeStep(translation: -80, predictedTranslation: -80, pageWidth: 460),
      1
    )
  }

  func testShouldDismissVertically_HandlesDistanceVelocityAndCancel() {
    XCTAssertTrue(TelemetrySpotlightOverlay.shouldDismissVertically(translation: 70, predictedTranslation: 70))
    XCTAssertTrue(TelemetrySpotlightOverlay.shouldDismissVertically(translation: 30, predictedTranslation: 160))
    XCTAssertFalse(TelemetrySpotlightOverlay.shouldDismissVertically(translation: 30, predictedTranslation: 45))
    XCTAssertFalse(TelemetrySpotlightOverlay.shouldDismissVertically(translation: -80, predictedTranslation: -80))
    XCTAssertFalse(TelemetrySpotlightOverlay.shouldDismissVertically(translation: 80, predictedTranslation: -10))
  }

  func testTelemetrySpotlightOverlay_RendersInUIHostingController() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let preferences = PreferencesService(defaults: defaults)
    preferences.activeTelemetryMetrics = [.sog, .cog, .xte]

    let overlay = TelemetrySpotlightOverlay(selectedMetric: .constant(.sog))
      .environment(preferences)
    let host = UIHostingController(rootView: overlay)
    host.view.layoutIfNeeded()

    XCTAssertNotNil(host.view)
  }

  func testTelemetryItemFactory_ReturnsThreeDashesForUnavailableMetrics() {
    let factory = TelemetryItemFactory(
      instrumentDampingService: nil,
      activeNavigationService: nil,
      activeRouteService: nil,
      secondaryViewModel: nil,
      locale: Locale(identifier: "en_US")
    )

    for metric in TelemetryMetric.allCases {
      let item = factory.item(for: metric)
      XCTAssertEqual(item.value, "---", "Expected placeholder '---' for \(metric)")
      XCTAssertTrue(item.isPlaceholder, "Expected isPlaceholder == true for \(metric)")
      XCTAssertNil(item.displayValue, "Expected nil displayValue for \(metric)")
    }
  }
}

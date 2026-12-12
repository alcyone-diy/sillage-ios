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

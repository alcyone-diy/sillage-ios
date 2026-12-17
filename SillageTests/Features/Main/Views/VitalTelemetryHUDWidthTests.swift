//
//  VitalTelemetryHUDWidthTests.swift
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

struct VitalTelemetryHUDWidthTests {
  /// Regression: in a narrow iPad window the measured width alternated between these two values on every
  /// layout pass; storing each one re-laid out forever and the watchdog killed the app.
  @Test func ignoresFloatingPointJitterOnFractionalWidth() {
    let previous: CGFloat = 394.66666666666674
    let measured: CGFloat = 394.66666666666669
    // The two widths must stay distinct (one ULP apart), otherwise this test would check nothing.
    #expect(previous != measured)
    #expect(!VitalTelemetryHUD.shouldUpdateContainerWidth(from: previous, to: measured))
    #expect(!VitalTelemetryHUD.shouldUpdateContainerWidth(from: measured, to: previous))
  }

  @Test func ignoresChangesUnderHalfAPoint() {
    #expect(!VitalTelemetryHUD.shouldUpdateContainerWidth(from: 400, to: 400))
    #expect(!VitalTelemetryHUD.shouldUpdateContainerWidth(from: 400, to: 400.49))
    #expect(!VitalTelemetryHUD.shouldUpdateContainerWidth(from: 400, to: 399.51))
  }

  @Test func storesRealResizes() {
    #expect(VitalTelemetryHUD.shouldUpdateContainerWidth(from: 0, to: 375))
    #expect(VitalTelemetryHUD.shouldUpdateContainerWidth(from: 400, to: 400.5))
    #expect(VitalTelemetryHUD.shouldUpdateContainerWidth(from: 765, to: 394.66666666666669))
  }
}

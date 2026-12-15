//
//  TelemetryDisplayValueTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

final class TelemetryDisplayValueTests: XCTestCase {
  private let fr = Locale(identifier: "fr_FR")
  private let us = Locale(identifier: "en_US")

  func testSpeedSplitsFiguresAndUnitPerLocale() {
    let speed = Measurement<UnitSpeed>(value: 6.4, unit: .marineKnots)
    let frValue = speed.marineDisplayValue(locale: fr)
    XCTAssertEqual(frValue.segments, [
      .init(text: "6,4", isUnit: false), .init(text: "kts", isUnit: true)
    ])
    let usValue = speed.marineDisplayValue(locale: us)
    XCTAssertEqual(usValue.segments.first, .init(text: "6.4", isUnit: false))
    XCTAssertEqual(usValue.segments.last, .init(text: "kts", isUnit: true))
  }

  func testShortDistanceReservesNauticalMilesUnit() {
    let value = Measurement<UnitLength>(value: 95, unit: .meters).marineContextualDistanceDisplayValue(locale: fr)
    XCTAssertEqual(value.segments.first, .init(text: "95", isUnit: false))
    XCTAssertEqual(value.segments.last?.isUnit, true)
    XCTAssertEqual(value.reservedUnit, "NM")
  }

  func testLongDistanceUsesNauticalMiles() {
    let value = Measurement<UnitLength>(value: 2, unit: .marineNauticalMiles).marineContextualDistanceDisplayValue(locale: us)
    XCTAssertEqual(value.segments, [.init(text: "2.00", isUnit: false), .init(text: "NM", isUnit: true)])
  }

  func testDistancesFromOneThousandNauticalMilesAreAbbreviated() {
    let far = Measurement<UnitLength>(value: 1234, unit: .marineNauticalMiles).marineContextualDistanceDisplayValue(locale: us)
    XCTAssertEqual(far.segments, [.init(text: "1.2k", isUnit: false), .init(text: "NM", isUnit: true)])
    let farFr = Measurement<UnitLength>(value: 1234, unit: .marineNauticalMiles).marineContextualDistanceDisplayValue(locale: fr)
    XCTAssertEqual(farFr.segments.first, .init(text: "1,2k", isUnit: false))
    // 999.6 rounds to 1000: it must switch to the abbreviated form, never read "1000".
    let edge = Measurement<UnitLength>(value: 999.6, unit: .marineNauticalMiles).marineContextualDistanceDisplayValue(locale: us)
    XCTAssertEqual(edge.segments.first, .init(text: "1.0k", isUnit: false))
    let below = Measurement<UnitLength>(value: 999.4, unit: .marineNauticalMiles).marineContextualDistanceDisplayValue(locale: us)
    XCTAssertEqual(below.segments.first, .init(text: "999", isUnit: false))
  }

  func testCrossTrackDirectionFollowsSteeringConvention() {
    // Positive error = vessel to starboard of the route: steer to port.
    let starboardSide = Measurement<UnitLength>(value: 0.05, unit: .marineNauticalMiles).marineCrossTrackDisplay(locale: us)
    XCTAssertEqual(starboardSide.direction, .port)
    let portSide = Measurement<UnitLength>(value: -0.05, unit: .marineNauticalMiles).marineCrossTrackDisplay(locale: us)
    XCTAssertEqual(portSide.direction, .starboard)
    XCTAssertEqual(portSide.value.segments.first?.text, "0.05")
    let small = Measurement<UnitLength>(value: 0.01, unit: .marineNauticalMiles).marineCrossTrackDisplay(locale: fr)
    XCTAssertEqual(small.value.segments, [.init(text: "0,01", isUnit: false), .init(text: "NM", isUnit: true)])
    let onLine = Measurement<UnitLength>(value: 0.00005, unit: .marineNauticalMiles).marineCrossTrackDisplay(locale: us)
    XCTAssertNil(onLine.direction)
  }

  func testBearingKeepsDegreeSignInFigures() {
    XCTAssertEqual(Measurement<UnitAngle>(value: 45, unit: .degrees).marineBearingDisplayValue?.segments,
                   [.init(text: "045°", isUnit: false)])
    XCTAssertNil(Measurement<UnitAngle>(value: .nan, unit: .degrees).marineBearingDisplayValue)
  }

  func testWaypointProgressSplitsActiveIndexAndTotal() {
    let routeLeg = TelemetryDisplayValue.waypointProgress(target: 2, total: 3)
    XCTAssertEqual(routeLeg?.segments, [
      .init(text: "2", isUnit: false),
      .init(text: "/3", isUnit: true)
    ])
    XCTAssertEqual(routeLeg?.plainText, "2/3")

    let twoDigits = TelemetryDisplayValue.waypointProgress(target: 22, total: 25)
    XCTAssertEqual(twoDigits?.segments, [
      .init(text: "22", isUnit: false),
      .init(text: "/25", isUnit: true)
    ])
    XCTAssertEqual(twoDigits?.plainText, "22/25")

    let goToLeg = TelemetryDisplayValue.waypointProgress(target: 1, total: 1)
    XCTAssertEqual(goToLeg?.plainText, "1/1")

    XCTAssertNil(TelemetryDisplayValue.waypointProgress(target: 0, total: 3))
    XCTAssertNil(TelemetryDisplayValue.waypointProgress(target: 4, total: 3))
    XCTAssertNil(TelemetryDisplayValue.waypointProgress(target: 1, total: 0))
    XCTAssertNil(TelemetryDisplayValue.waypointProgress(target: -1, total: 3))
  }

  func testTimeToGoSegments() {
    XCTAssertEqual(Measurement<UnitDuration>(value: 3_900, unit: .seconds).marineTimeToGoDisplayValue?.segments, [
      .init(text: "1", isUnit: false), .init(text: "h", isUnit: true),
      .init(text: "05", isUnit: false), .init(text: "m", isUnit: true)
    ])
    XCTAssertEqual(Measurement<UnitDuration>(value: 125, unit: .seconds).marineTimeToGoDisplayValue?.plainText, "2m05s")
    XCTAssertEqual(Measurement<UnitDuration>(value: 9.99, unit: .hours).marineTimeToGoDisplayValue?.plainText, "9h59m")
    XCTAssertEqual(Measurement<UnitDuration>(value: 10.5, unit: .hours).marineTimeToGoDisplayValue?.plainText, "11h")
    XCTAssertEqual(Measurement<UnitDuration>(value: 10, unit: .hours).marineTimeToGoDisplayValue?.plainText, "10h")
    XCTAssertEqual(Measurement<UnitDuration>(value: 98.5, unit: .hours).marineTimeToGoDisplayValue?.plainText, "99h")
    // Rounding up reaches 100 h: switch to days rather than show "100h".
    XCTAssertEqual(Measurement<UnitDuration>(value: 99.99, unit: .hours).marineTimeToGoDisplayValue?.plainText, "5d")
    XCTAssertEqual(Measurement<UnitDuration>(value: 200, unit: .hours).marineTimeToGoDisplayValue?.plainText, "9d")
    XCTAssertEqual(Measurement<UnitDuration>(value: 359_999.6, unit: .seconds).marineTimeToGoDisplayValue?.plainText, "5d")
    XCTAssertNil(Measurement<UnitDuration>(value: 24_000, unit: .hours).marineTimeToGoDisplayValue)
    XCTAssertNil(Measurement<UnitDuration>(value: .nan, unit: .seconds).marineTimeToGoDisplayValue)
  }

  func testAdaptiveMargins() {
    let small = MarineTheme.Spacing.hudHorizontalMargins(containerWidth: 375)
    XCTAssertEqual(small.outer, 0)
    XCTAssertEqual(small.inner, 0)
    let mid = MarineTheme.Spacing.hudHorizontalMargins(containerWidth: 408)
    XCTAssertEqual(mid.outer, 8)
    XCTAssertEqual(mid.inner, 8)
    let large = MarineTheme.Spacing.hudHorizontalMargins(containerWidth: 440)
    XCTAssertEqual(large.outer, 16)
    XCTAssertEqual(large.inner, 16)
    // Wider than 440 (never on iPhone portrait) stays capped.
    XCTAssertEqual(MarineTheme.Spacing.hudHorizontalMargins(containerWidth: 600).outer, 16)
  }

  /// The margins are applied on both sides: whatever the iPhone width, 4 cells keep `hudCellWidth`.
  func testAdaptiveMarginsKeepTheTargetCellWidth() {
    for width: CGFloat in [376, 393, 402, 408, 430, 440] {
      let margins = MarineTheme.Spacing.hudHorizontalMargins(containerWidth: width)
      let gaps = MarineTheme.Spacing.hudColumnGaps(containerWidth: width, columns: 4).reduce(0, +)
      let cell = (width - 2 * margins.outer - 2 * margins.inner - gaps) / 4
      XCTAssertEqual(cell, MarineTheme.Spacing.hudCellWidth, accuracy: 0.001, "width \(width)")
    }
  }

  func testMiddleGapEatsTheMissingPointOnNarrowScreens() {
    // 375 pt: gaps 8, 7, 8 and 4 cells of 88 pt fill the width exactly.
    let narrow = MarineTheme.Spacing.hudColumnGaps(containerWidth: 375, columns: 4)
    XCTAssertEqual(narrow, [8, 7, 8])
    XCTAssertEqual(4 * MarineTheme.Spacing.hudCellWidth + narrow.reduce(0, +), 375, accuracy: 0.001)
    XCTAssertEqual(MarineTheme.Spacing.hudColumnGaps(containerWidth: 376, columns: 4), [8, 8, 8])
    XCTAssertEqual(MarineTheme.Spacing.hudColumnGaps(containerWidth: 440, columns: 4), [8, 8, 8])
    XCTAssertEqual(MarineTheme.Spacing.hudColumnGaps(containerWidth: 0, columns: 4), [8, 8, 8])
  }
}

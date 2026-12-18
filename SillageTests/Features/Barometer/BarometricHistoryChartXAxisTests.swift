//
//  BarometricHistoryChartXAxisTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import SwiftUI
import Testing
@testable import Sillage

@MainActor
struct BarometricHistoryChartXAxisTests {

  @Test func standardViewportUsesSixHourSynopticStride() {
    let stride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 280.0,
      dynamicTypeSize: .large,
      sampleLabel: "23:00"
    )

    #expect(stride == 6)
  }

  @Test func smallFontNeverExceedsFourTicksPer24Hours() {
    let stride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 320.0,
      dynamicTypeSize: .xSmall,
      sampleLabel: "23:00"
    )

    #expect(stride == 6)
  }

  @Test func widerLabelsOrAccessibilitySizesStepUpStride() {
    let twelveHourStride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 260.0,
      dynamicTypeSize: .large,
      sampleLabel: "11:00 PM"
    )
    #expect(twelveHourStride >= 8)

    let ax3Stride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 240.0,
      dynamicTypeSize: .accessibility3,
      sampleLabel: "23:00"
    )
    #expect(ax3Stride >= 8)

    let ax5NarrowStride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 180.0,
      dynamicTypeSize: .accessibility5,
      sampleLabel: "23:00"
    )
    #expect(ax5NarrowStride >= 12)
  }

  @Test func hourTicksAnchorToMidnightAcrossDomain() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let domainEnd = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 13, hour: 23, minute: 44
    )))
    let domainStart = domainEnd.addingTimeInterval(-24 * 3600)

    let ticks = BarometricHistoryChartView.xAxisHourTicks(
      in: domainStart...domainEnd,
      hourStride: 6,
      calendar: calendar
    )

    let hours = ticks.map { calendar.component(.hour, from: $0) }
    let minutes = ticks.map { calendar.component(.minute, from: $0) }
    #expect(hours == [0, 6, 12, 18])
    #expect(minutes.allSatisfy { $0 == 0 })
    #expect(ticks.allSatisfy { (domainStart...domainEnd).contains($0) })
  }

  @Test func hourTicksRespectEightHourStrideOverSevenDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let domainStart = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 6, hour: 0, minute: 0
    )))
    let domainEnd = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 13, hour: 0, minute: 0
    )))

    let ticks = BarometricHistoryChartView.xAxisHourTicks(
      in: domainStart...domainEnd,
      hourStride: 8,
      calendar: calendar
    )

    // 7 full days × 3 ticks/day (00:00, 08:00, 16:00) + inclusive endpoint 00:00 = 22 ticks.
    #expect(ticks.count == 22)
    #expect(ticks.allSatisfy { [0, 8, 16].contains(calendar.component(.hour, from: $0)) })
  }

  @Test func extremeAccessibilityNarrowViewportFallsBackTo24HourStride() {
    let stride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 100.0,
      dynamicTypeSize: .accessibility5,
      sampleLabel: "11:00 PM"
    )

    #expect(stride == 24)
  }

  @Test func midnightDSTTransitionDoesNotDriftFollowingDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    // America/Havana springs forward at 00:00 -> 01:00 on the second Sunday of March (2026-03-08).
    calendar.timeZone = try #require(TimeZone(identifier: "America/Havana"))

    let dstDay = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 3, day: 8, hour: 1, minute: 0
    )))
    let twoDaysLater = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 3, day: 10, hour: 23, minute: 0
    )))

    let ticks = BarometricHistoryChartView.xAxisHourTicks(
      in: dstDay...twoDaysLater,
      hourStride: 6,
      calendar: calendar
    )

    let march9Ticks = ticks.filter { calendar.component(.day, from: $0) == 9 }
    let march10Ticks = ticks.filter { calendar.component(.day, from: $0) == 10 }
    #expect(march9Ticks.map { calendar.component(.hour, from: $0) } == [0, 6, 12, 18])
    #expect(march10Ticks.map { calendar.component(.hour, from: $0) } == [0, 6, 12, 18])
  }

  @Test func resolvedXAxisHourStrideHonorsExplicitLocale() throws {
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    // At 260pt width, 24-hour "23:00" (fr_FR) fits 4 ticks (6h stride), whereas 12-hour "11:00 PM" (en_US) steps up.
    let frStride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 260.0,
      dynamicTypeSize: .large,
      locale: Locale(identifier: "fr_FR"),
      calendar: utcCalendar
    )
    let usStride = BarometricHistoryChartView.resolvedXAxisHourStride(
      plotWidth: 260.0,
      dynamicTypeSize: .large,
      locale: Locale(identifier: "en_US"),
      calendar: utcCalendar
    )

    #expect(frStride == 6)
    #expect(usStride >= 8)
  }
}

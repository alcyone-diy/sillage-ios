//
//  BarometricHistoryChartCalloutTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Charts
import Foundation
import SwiftUI
import Testing
@testable import Sillage

@MainActor
struct BarometricHistoryChartCalloutTests {

  @Test func estimatedCalloutWidthScalesWithDynamicType() {
    let largeWidth = BarometricHistoryChartView.estimatedCalloutWidth(
      title: "1013.2 hPa",
      subtitle: "dim. 23:20",
      dynamicTypeSize: .large
    )
    let ax3Width = BarometricHistoryChartView.estimatedCalloutWidth(
      title: "1013.2 hPa",
      subtitle: "dim. 23:20",
      dynamicTypeSize: .accessibility3
    )

    #expect(ax3Width > largeWidth * 1.8)
  }

  @Test func clampedCalloutDatePullsTrailingPointInsidePlotAtAX3() {
    let visibleStart = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let visibleDuration: TimeInterval = 24 * 3600
    let trailingTimestamp = visibleStart.addingTimeInterval(visibleDuration)
    let plotWidth: CGFloat = 240.0
    let badgeWidth: CGFloat = 180.0
    let edgeClearance: CGFloat = 4.0

    let clamped = BarometricHistoryChartView.clampedCalloutDate(
      for: trailingTimestamp,
      visibleStart: visibleStart,
      visibleDuration: visibleDuration,
      badgeWidth: badgeWidth,
      plotWidth: plotWidth,
      edgeClearance: edgeClearance
    )

    let fraction = clamped.timeIntervalSince(visibleStart) / visibleDuration
    let centerX = CGFloat(fraction) * plotWidth
    let rightEdge = centerX + badgeWidth / 2.0

    #expect(rightEdge <= plotWidth - edgeClearance + 0.01)
  }

  @Test func clampedCalloutDateCentersBadgeWhenWiderThanPlot() {
    let visibleStart = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let visibleDuration: TimeInterval = 24 * 3600
    let trailingTimestamp = visibleStart.addingTimeInterval(visibleDuration)

    let clamped = BarometricHistoryChartView.clampedCalloutDate(
      for: trailingTimestamp,
      visibleStart: visibleStart,
      visibleDuration: visibleDuration,
      badgeWidth: 260.0,
      plotWidth: 240.0
    )

    let midpoint = visibleStart.addingTimeInterval(visibleDuration / 2.0)
    #expect(clamped == midpoint)
  }

  @Test func clampedCalloutDateKeepsMidpointSelectionCentered() {
    let visibleStart = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let visibleDuration: TimeInterval = 24 * 3600
    let midpoint = visibleStart.addingTimeInterval(visibleDuration / 2.0)

    let clamped = BarometricHistoryChartView.clampedCalloutDate(
      for: midpoint,
      visibleStart: visibleStart,
      visibleDuration: visibleDuration,
      badgeWidth: 100.0,
      plotWidth: 300.0
    )

    #expect(clamped == midpoint)
  }

  @Test func boundedIdealWidthLayoutCapsAX3CalloutWithoutExpandingSmallBadge() throws {
    let maxWidth: CGFloat = 200.0
    let smallView = BarometricHistoryChartView.BoundedIdealWidthLayout(maxWidth: maxWidth) {
      Text(verbatim: "1013.2 hPa")
        .marineFont(.subheadline)
        .fontWeight(.bold)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 8)
    }
    .environment(\.dynamicTypeSize, .large)

    let ax3View = BarometricHistoryChartView.BoundedIdealWidthLayout(maxWidth: maxWidth) {
      Text(verbatim: "1013.2 hPa")
        .marineFont(.subheadline)
        .fontWeight(.bold)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 8)
    }
    .environment(\.dynamicTypeSize, .accessibility3)

    let smallImage = try #require(ImageRenderer(content: smallView).uiImage)
    let ax3Image = try #require(ImageRenderer(content: ax3View).uiImage)

    #expect(smallImage.size.width < maxWidth)
    #expect(ax3Image.size.width <= maxWidth + 1.0)
    #expect(ax3Image.size.width > smallImage.size.width)
  }

  @Test func visiblePlotWidthExcludesScrollableOverflowAndYAxis() throws {
    let domainEnd = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let visibleDuration: TimeInterval = 24 * 3600
    let maxSpan: TimeInterval = 7 * 24 * 3600
    let totalChartWidth: CGFloat = 340.0
    var capturedPlotWidth: CGFloat?

    let chart = Chart {
      LineMark(x: .value("Time", domainEnd.addingTimeInterval(-3600)), y: .value("hPa", 1010.0))
      LineMark(x: .value("Time", domainEnd), y: .value("hPa", 1015.0))
    }
    .chartScrollableAxes(.horizontal)
    .chartXVisibleDomain(length: visibleDuration)
    .chartXScale(domain: domainEnd.addingTimeInterval(-maxSpan)...domainEnd)
    .chartYAxis { AxisMarks(position: .leading) }
    .chartBackground { proxy in
      GeometryReader { geometry in
        let width = BarometricHistoryChartView.visiblePlotWidth(
          proxy: proxy,
          geometry: geometry,
          domainEnd: domainEnd,
          visibleDuration: visibleDuration
        )
        let _ = { capturedPlotWidth = width }()
        Color.clear
      }
    }
    .frame(width: totalChartWidth, height: 175)

    _ = try #require(ImageRenderer(content: chart).uiImage)
    let resolvedWidth = try #require(capturedPlotWidth)

    // Must be strictly smaller than the full Chart width (Y-axis excluded) and nowhere near the 7-day scrollable width (~2100pt).
    #expect(resolvedWidth > 150.0)
    #expect(resolvedWidth < totalChartWidth)
  }

  @Test func closestReadingBinarySearchHandlesNeighborsTiesViewportAndThreshold() throws {
    let base = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let visibleStart = base
    let visibleDuration: TimeInterval = 24 * 3600
    let points = [
      BarometerViewModel.ChartDataPoint(
        reading: BarometricReading(timestamp: base.addingTimeInterval(-600), pressure: Measurement(value: 1005.0, unit: .hectopascals)),
        segmentId: 0
      ),
      BarometerViewModel.ChartDataPoint(
        reading: BarometricReading(timestamp: base.addingTimeInterval(3600), pressure: Measurement(value: 1010.0, unit: .hectopascals)),
        segmentId: 0
      ),
      BarometerViewModel.ChartDataPoint(
        reading: BarometricReading(timestamp: base.addingTimeInterval(7200), pressure: Measurement(value: 1012.0, unit: .hectopascals)),
        segmentId: 0
      ),
      BarometerViewModel.ChartDataPoint(
        reading: BarometricReading(timestamp: base.addingTimeInterval(18_000), pressure: Measurement(value: 1016.0, unit: .hectopascals)),
        segmentId: 1
      )
    ]

    // Exact match
    let exact = try #require(BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(7200),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    ))
    #expect(exact.pressureHPa == 1012.0)

    // Closer to right neighbor
    let closerRight = try #require(BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(6000),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    ))
    #expect(closerRight.pressureHPa == 1012.0)

    // Exact midpoint tie prefers earlier point (matches linear `min(by: <)`)
    let tie = try #require(BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(5400),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    ))
    #expect(tie.pressureHPa == 1010.0)

    // Beyond 1-hour threshold returns nil
    let tooFar = BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(12_600),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    )
    #expect(tooFar == nil)

    // Target outside visible viewport returns nil
    let outsideViewport = BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(-300),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    )
    #expect(outsideViewport == nil)

    // Nearest point lies outside visible viewport (at -600s while target is at +100s) returns nil
    let nearestOutsideViewport = BarometricHistoryChartView.closestReading(
      in: points,
      to: base.addingTimeInterval(100),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    )
    #expect(nearestOutsideViewport == nil)

    // Empty dataset returns nil
    #expect(BarometricHistoryChartView.closestReading(
      in: [],
      to: base.addingTimeInterval(3600),
      visibleStart: visibleStart,
      visibleDuration: visibleDuration
    ) == nil)
  }

  @Test func xAxisCacheReturnsConsistentTicksAndInvalidatesOnInputChanges() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let domainEnd = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 13, hour: 12, minute: 0
    )))
    let domain = domainEnd.addingTimeInterval(-7 * 24 * 3600)...domainEnd
    let cache = BarometricHistoryChartView.XAxisCache()
    let locale = Locale(identifier: "en_US")

    let first = cache.ticks(in: domain, plotWidth: 320, dynamicTypeSize: .large, locale: locale, calendar: calendar)
    let second = cache.ticks(in: domain, plotWidth: 320, dynamicTypeSize: .large, locale: locale, calendar: calendar)
    #expect(first == second)
    #expect(!first.isEmpty)

    let narrow = cache.ticks(in: domain, plotWidth: 100, dynamicTypeSize: .accessibility5, locale: locale, calendar: calendar)
    #expect(narrow.count < first.count)

    let shiftedDomain = domainEnd.addingTimeInterval(-6 * 24 * 3600)...domainEnd.addingTimeInterval(24 * 3600)
    let shifted = cache.ticks(in: shiftedDomain, plotWidth: 320, dynamicTypeSize: .large, locale: locale, calendar: calendar)
    #expect(shifted != first)
  }

  @Test func formatDayLabelHandlesTodayYesterdayAndOlderDaysInCalendarTimeZone() throws {
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let todayNoon = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
    let todayMidnight = utcCalendar.startOfDay(for: todayNoon)
    let yesterdayMidnight = try #require(utcCalendar.date(byAdding: .day, value: -1, to: todayMidnight))
    let threeDaysAgoMidnight = try #require(utcCalendar.date(byAdding: .day, value: -3, to: todayMidnight))

    #expect(BarometricHistoryChartView.formatDayLabel(todayMidnight, relativeTo: todayNoon, calendar: utcCalendar) == String(localized: "Today"))
    #expect(BarometricHistoryChartView.formatDayLabel(yesterdayMidnight, relativeTo: todayNoon, calendar: utcCalendar) == String(localized: "Yesterday"))

    let expectedUTCWeekday = threeDaysAgoMidnight.formatted(
      Date.FormatStyle(calendar: utcCalendar, timeZone: utcCalendar.timeZone).weekday(.wide)
    )
    let olderLabel = BarometricHistoryChartView.formatDayLabel(threeDaysAgoMidnight, relativeTo: todayNoon, calendar: utcCalendar)
    #expect(olderLabel.contains(expectedUTCWeekday))
    #expect(olderLabel.contains("D-3"))

    // Verify a negative-offset timezone calendar formats the same UTC midnight instant with its own local weekday.
    var pacificCalendar = Calendar(identifier: .gregorian)
    pacificCalendar.timeZone = try #require(TimeZone(secondsFromGMT: -8 * 3600))
    let pacificExpectedWeekday = threeDaysAgoMidnight.formatted(
      Date.FormatStyle(calendar: pacificCalendar, timeZone: pacificCalendar.timeZone).weekday(.wide)
    )
    let pacificLabel = BarometricHistoryChartView.formatDayLabel(threeDaysAgoMidnight, relativeTo: todayNoon, calendar: pacificCalendar)
    #expect(pacificLabel.contains(pacificExpectedWeekday))
    #expect(pacificExpectedWeekday != expectedUTCWeekday)
  }
}

//
//  BarometricHistoryChartDayLabelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-14.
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
struct BarometricHistoryChartDayLabelTests {

  @Test func fullVisibleDayCentersInPlot() {
    let center = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: 0.0,
      dayRightX: 300.0,
      plotWidth: 300.0,
      labelWidth: 80.0,
      boundaryPadding: 4.0
    )

    #expect(center == 150.0)
  }

  @Test func partialDayWithEnoughRoomCentersInVisibleSection() {
    let leftDayCenter = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: -100.0,
      dayRightX: 200.0,
      plotWidth: 300.0,
      labelWidth: 80.0,
      boundaryPadding: 4.0
    )
    #expect(leftDayCenter == 100.0)

    let rightDayCenter = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: 200.0,
      dayRightX: 500.0,
      plotWidth: 300.0,
      labelWidth: 80.0,
      boundaryPadding: 4.0
    )
    #expect(rightDayCenter == 250.0)
  }

  @Test func narrowLeftDayPinsAgainstNextDayMidnightAndNeverCrosses() {
    let midnightX: CGFloat = 40.0
    let labelWidth: CGFloat = 80.0
    let padding: CGFloat = 4.0

    let center = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: midnightX - 300.0,
      dayRightX: midnightX,
      plotWidth: 300.0,
      labelWidth: labelWidth,
      boundaryPadding: padding
    )

    let trailingEdge = center + labelWidth / 2.0
    #expect(abs(trailingEdge - (midnightX - padding)) < 0.001)
    // Center moves smoothly past x = 0 so the label glides out behind the plot edge clip rather than popping.
    #expect(center < 0.0)
  }

  @Test func narrowRightDayAndEarlyMorningTodayPinAgainstPreviousDayMidnight() {
    // Models "Today" at 00:16 AM (only ~3.3pt visible on the right of midnight).
    let midnightX: CGFloat = 296.7
    let labelWidth: CGFloat = 80.0
    let padding: CGFloat = 4.0

    let center = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: midnightX,
      dayRightX: midnightX + 300.0,
      plotWidth: 300.0,
      labelWidth: labelWidth,
      boundaryPadding: padding
    )

    let leadingEdge = center - labelWidth / 2.0
    #expect(abs(leadingEdge - (midnightX + padding)) < 0.001)
    #expect(leadingEdge > midnightX)
  }

  @Test func positioningIsStrictlySymmetricLeftAndRight() {
    let plotWidth: CGFloat = 300.0
    let labelWidth: CGFloat = 76.0
    let padding: CGFloat = 4.0

    for visibleWidth in stride(from: CGFloat(1.0), through: plotWidth, by: 5.0) {
      let leftCenter = BarometricHistoryChartView.dayLabelCenterX(
        dayLeftX: visibleWidth - plotWidth,
        dayRightX: visibleWidth,
        plotWidth: plotWidth,
        labelWidth: labelWidth,
        boundaryPadding: padding
      )
      let rightCenter = BarometricHistoryChartView.dayLabelCenterX(
        dayLeftX: plotWidth - visibleWidth,
        dayRightX: 2.0 * plotWidth - visibleWidth,
        plotWidth: plotWidth,
        labelWidth: labelWidth,
        boundaryPadding: padding
      )

      #expect(abs((leftCenter + rightCenter) - plotWidth) < 0.001)
    }
  }

  @Test func continuousScrollNeverJumpsAndNeverCrossesMidnight() {
    let plotWidth: CGFloat = 300.0
    let labelWidth: CGFloat = 84.0
    let padding: CGFloat = 4.0
    let step: CGFloat = 1.0

    var previousCenter: CGFloat?
    // Sweep a single 24-hour day completely across the viewport from right entry to left exit.
    for dayLeftX in stride(from: plotWidth - step, through: -plotWidth + step, by: -step) {
      let dayRightX = dayLeftX + plotWidth
      let center = BarometricHistoryChartView.dayLabelCenterX(
        dayLeftX: dayLeftX,
        dayRightX: dayRightX,
        plotWidth: plotWidth,
        labelWidth: labelWidth,
        boundaryPadding: padding
      )

      let leading = center - labelWidth / 2.0
      let trailing = center + labelWidth / 2.0

      // Rule 1: Never crosses either midnight boundary.
      #expect(leading >= dayLeftX + padding - 0.001)
      #expect(trailing <= dayRightX - padding + 0.001)

      // Smooth monotonic leftward movement with step <= 1x scroll delta (0.5x when centered, 1.0x when pinned).
      if let previousCenter {
        let delta = previousCenter - center
        #expect(delta >= 0.0 - 0.001)
        #expect(delta <= step + 0.001)
      }
      previousCenter = center
    }
  }

  @Test func visibleDayHeaderSegmentsHandleSpringForward23HourDSTDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Havana"))

    // 2026-03-08 springs forward at 00:00 -> 01:00 (23-hour calendar day).
    let march8 = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 3, day: 8, hour: 1, minute: 0
    )))
    let march9At01 = march8.addingTimeInterval(24 * 3600)
    let domainStart = march8.addingTimeInterval(-6 * 24 * 3600)
    let domain = domainStart...march9At01

    let segments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: march8,
      visibleDuration: 24 * 3600,
      domain: domain,
      calendar: calendar,
      labelProvider: { date in
        "D\(calendar.component(.day, from: date))"
      }
    )

    #expect(segments.map(\.label) == ["D8", "D9"])
    // 23-hour day spans 23/24 of the 24-hour viewport; March 9 occupies the remaining 1/24 on the right.
    #expect(abs(segments[0].leftFraction - 0.0) < 0.0001)
    #expect(abs(segments[0].rightFraction - (23.0 / 24.0)) < 0.0001)
    #expect(abs(segments[1].leftFraction - (23.0 / 24.0)) < 0.0001)
  }

  @Test func visibleDayHeaderSegmentsHandleFallBack25HourDSTDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))

    // 2026-10-25 falls back at 03:00 -> 02:00 (25-hour calendar day).
    let oct25Start = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 10, day: 25, hour: 0, minute: 0
    )))
    let domainStart = oct25Start.addingTimeInterval(-6 * 24 * 3600)
    let domainEnd = oct25Start.addingTimeInterval(26 * 3600)

    let segments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: oct25Start,
      visibleDuration: 24 * 3600,
      domain: domainStart...domainEnd,
      calendar: calendar,
      labelProvider: { date in
        "Oct \(calendar.component(.day, from: date))"
      }
    )

    // A 24-hour viewport starting at 00:00 on a 25-hour day only shows Oct 25, with its midnight end at 25/24.
    #expect(segments.map(\.label) == ["Oct 25"])
    #expect(abs(segments[0].leftFraction - 0.0) < 0.0001)
    #expect(abs(segments[0].rightFraction - (25.0 / 24.0)) < 0.0001)
  }

  @Test func visibleDayHeaderSegmentsGuardAgainstOverscrollBothSidesAndInvalidDuration() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let domainEnd = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 14, hour: 0, minute: 16
    )))
    let domainStart = domainEnd.addingTimeInterval(-7 * 24 * 3600)
    let domain = domainStart...domainEnd

    // Right rubber-band overscroll 2 hours past domainEnd (into Dec 15).
    let rightOverscrolledStart = domainEnd.addingTimeInterval(-22 * 3600)
    let rightSegments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: rightOverscrolledStart,
      visibleDuration: 24 * 3600,
      domain: domain,
      calendar: calendar,
      labelProvider: { date in
        "Dec \(calendar.component(.day, from: date))"
      }
    )
    #expect(rightSegments.map(\.label) == ["Dec 13", "Dec 14"])

    // Left rubber-band overscroll 2 hours before domainStart: viewport [Dec 6 22:16, Dec 7 22:16]
    // excludes Dec 6 (before domainStart) and retains only Dec 7.
    let leftOverscrolledStart = domainStart.addingTimeInterval(-2 * 3600)
    let leftSegments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: leftOverscrolledStart,
      visibleDuration: 24 * 3600,
      domain: domain,
      calendar: calendar,
      labelProvider: { date in
        "Dec \(calendar.component(.day, from: date))"
      }
    )
    #expect(leftSegments.map(\.label) == ["Dec 7"])

    // Infinite visibleDuration returns empty safely.
    let infiniteSegments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: domainStart,
      visibleDuration: .infinity,
      domain: domain,
      calendar: calendar,
      labelProvider: { _ in "X" }
    )
    #expect(infiniteSegments.isEmpty)
  }

  @Test func hasVisibleLabelPixelsFiltersFullyClippedAdjacentDays() {
    let dummyStart = Date(timeIntervalSinceReferenceDate: 0)
    let dummyEnd = dummyStart.addingTimeInterval(24 * 3600)

    // Today at 00:16 AM: 3.3pt visible on a 300pt plot (< 4pt boundaryPadding) -> 0 visible label pixels.
    let earlyToday = BarometricHistoryChartView.DayHeaderSegment(
      dayStart: dummyStart,
      nextDayStart: dummyEnd,
      label: "Today",
      leftFraction: 296.7 / 300.0,
      rightFraction: 596.7 / 300.0
    )
    #expect(!earlyToday.hasVisibleLabelPixels(plotWidth: 300.0, boundaryPadding: 4.0))

    // Today at 02:00 AM: 25pt visible on a 300pt plot (> 4pt boundaryPadding) -> visible label pixels.
    let morningToday = BarometricHistoryChartView.DayHeaderSegment(
      dayStart: dummyStart,
      nextDayStart: dummyEnd,
      label: "Today",
      leftFraction: 275.0 / 300.0,
      rightFraction: 575.0 / 300.0
    )
    #expect(morningToday.hasVisibleLabelPixels(plotWidth: 300.0, boundaryPadding: 4.0))

    // Exiting left day with only 3pt left (< 4pt boundaryPadding) -> 0 visible label pixels.
    let exitingLeft = BarometricHistoryChartView.DayHeaderSegment(
      dayStart: dummyStart,
      nextDayStart: dummyEnd,
      label: "Yesterday",
      leftFraction: -297.0 / 300.0,
      rightFraction: 3.0 / 300.0
    )
    #expect(!exitingLeft.hasVisibleLabelPixels(plotWidth: 300.0, boundaryPadding: 4.0))
  }

  @Test func extremeNarrowDayConstrainsLabelWithinMidnightBounds() throws {
    // Label wider than the entire 40pt day band: fallback centers and constrains placedWidth so no pixel crosses midnight.
    let center = BarometricHistoryChartView.dayLabelCenterX(
      dayLeftX: 100.0,
      dayRightX: 140.0,
      plotWidth: 300.0,
      labelWidth: 90.0,
      boundaryPadding: 4.0
    )
    #expect(center == 120.0)

    let strip = ZStack(alignment: .leading) {
      Text(verbatim: "M")
        .marineFont(.caption2)
        .fontWeight(.bold)
        .hidden()

      BarometricHistoryChartView.DayHeaderStripLayout(
        segmentFractions: [(100.0 / 300.0)...(140.0 / 300.0)],
        boundaryPadding: 4.0
      ) {
        Text(verbatim: "Wednesday (D-4)")
          .marineFont(.caption2)
          .fontWeight(.bold)
          .lineLimit(1)
          .foregroundColor(.black)
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .frame(width: 300.0, alignment: .leading)
    .clipped()

    let inkRange = try renderedHorizontalInkBounds(for: strip)
    #expect(inkRange.lowerBound >= 103.0)
    #expect(inkRange.upperBound <= 137.0)
  }

  private func renderedHorizontalInkBounds<V: View>(for view: V) throws -> ClosedRange<CGFloat> {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1.0
    let cgImage = try #require(renderer.cgImage)
    let width = cgImage.width
    let height = cgImage.height
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: bytesPerRow,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    var minX = width
    var maxX = 0
    for y in 0..<height {
      for x in 0..<width {
        let alpha = pixels[(y * bytesPerRow) + (x * 4) + 3]
        if alpha > 16 {
          minX = min(minX, x)
          maxX = max(maxX, x)
        }
      }
    }
    try #require(minX <= maxX)
    return CGFloat(minX)...CGFloat(maxX)
  }

  @Test func dayHeaderStripLayoutMovesRenderedLabelWhenFractionsChange() throws {
    func horizontalInkCenterX(leftFraction: CGFloat, rightFraction: CGFloat) throws -> CGFloat {
      let strip = ZStack(alignment: .leading) {
        Text(verbatim: "M")
          .marineFont(.caption2)
          .fontWeight(.bold)
          .hidden()

        BarometricHistoryChartView.DayHeaderStripLayout(
          segmentFractions: [leftFraction...rightFraction],
          boundaryPadding: 4.0
        ) {
          Text(verbatim: "Yesterday")
            .marineFont(.caption2)
            .fontWeight(.bold)
            .lineLimit(1)
            .foregroundColor(.black)
        }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .frame(width: 300.0, alignment: .leading)
      .clipped()

      let bounds = try renderedHorizontalInkBounds(for: strip)
      return (bounds.lowerBound + bounds.upperBound) / 2.0
    }

    // Centered full day (0.0...1.0) vs half-scrolled day (-0.5...0.5, visible center at x = 75pt).
    let fullDayCenter = try horizontalInkCenterX(leftFraction: 0.0, rightFraction: 1.0)
    let scrolledCenter = try horizontalInkCenterX(leftFraction: -0.5, rightFraction: 0.5)

    #expect(abs(fullDayCenter - 150.0) < 4.0)
    #expect(abs(scrolledCenter - 75.0) < 4.0)
    #expect(fullDayCenter - scrolledCenter > 65.0)
  }

  @Test func visiblePlotMetricsMatchActualPlotOriginWithRealXAndYAxes() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

    let domainEnd = try #require(calendar.date(from: DateComponents(
      year: 2026, month: 12, day: 14, hour: 0, minute: 16
    )))
    let visibleDuration: TimeInterval = 24 * 3600
    let maxSpan: TimeInterval = 7 * 24 * 3600
    let domainStart = domainEnd.addingTimeInterval(-maxSpan)
    let domain = domainStart...domainEnd
    let xTicks = BarometricHistoryChartView.xAxisHourTicks(in: domain, hourStride: 6, calendar: calendar)
    let totalChartWidth: CGFloat = 340.0

    struct CapturedMeasurement {
      let metrics: BarometricHistoryChartView.VisiblePlotMetrics
      let plotFrameMinX: CGFloat
    }

    func renderMeasurement(scrollStart: Date) throws -> CapturedMeasurement {
      var captured: CapturedMeasurement?
      let chart = Chart {
        LineMark(x: .value("Time", domainEnd.addingTimeInterval(-3600)), y: .value("hPa", 1010.0))
        LineMark(x: .value("Time", domainEnd), y: .value("hPa", 1015.0))
      }
      .chartScrollableAxes(.horizontal)
      .chartXVisibleDomain(length: visibleDuration)
      .chartScrollPosition(x: .constant(scrollStart))
      .chartXScale(domain: domain)
      .chartYAxis {
        AxisMarks(position: .leading, values: [1010.0, 1012.0, 1014.0, 1016.0]) { value in
          AxisGridLine()
          AxisTick()
          AxisValueLabel {
            if let hpa = value.as(Double.self) {
              Text(BarometricHistoryChartView.formatYAxisPressure(hpa))
                .monospacedDigit()
                .lineLimit(1)
            }
          }
        }
      }
      .chartXAxis {
        AxisMarks(position: .top, values: .stride(by: .day)) { _ in
          AxisGridLine()
        }
        AxisMarks(position: .bottom, values: xTicks) { value in
          if let date = value.as(Date.self) {
            AxisGridLine()
            AxisTick(length: 5)
            AxisValueLabel(anchor: .top) {
              Text(date, format: .dateTime.hour().minute())
                .monospacedDigit()
                .lineLimit(1)
            }
          }
        }
      }
      .chartBackground { proxy in
        GeometryReader { geometry in
          let metrics = BarometricHistoryChartView.visiblePlotMetrics(
            proxy: proxy,
            geometry: geometry,
            domainEnd: domainEnd,
            visibleDuration: visibleDuration
          )
          let frameMinX = proxy.plotFrame.map { geometry[$0].minX } ?? 0
          let _ = { captured = CapturedMeasurement(metrics: metrics, plotFrameMinX: frameMinX) }()
          Color.clear
        }
      }
      .frame(width: totalChartWidth, height: 175)

      _ = try #require(ImageRenderer(content: chart).uiImage)
      return try #require(captured)
    }

    let leadingEdge = try renderMeasurement(scrollStart: domainStart)
    let trailingEdge = try renderMeasurement(scrollStart: domainEnd.addingTimeInterval(-visibleDuration))

    #expect(leadingEdge.metrics.leadingX > 10.0)
    #expect(leadingEdge.metrics.leadingX < 100.0)
    #expect(leadingEdge.metrics.width > 150.0)
    #expect(leadingEdge.metrics.leadingX + leadingEdge.metrics.width <= totalChartWidth + 1.0)

    // Verify zero trailing-inset drift against the real unscrolled plotFrame origin at domainStart.
    #expect(abs(leadingEdge.metrics.leadingX - leadingEdge.plotFrameMinX) < 1.0)
    // Verify metrics stay strictly invariant across scroll positions.
    #expect(abs(leadingEdge.metrics.leadingX - trailingEdge.metrics.leadingX) < 0.01)
    #expect(abs(leadingEdge.metrics.width - trailingEdge.metrics.width) < 0.01)
  }
}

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
}

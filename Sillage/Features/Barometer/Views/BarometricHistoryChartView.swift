//
//  BarometricHistoryChartView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import Charts
import UIKit

/// A dedicated presentation view for the horizontally scrollable 7-day barometric history chart.
public struct BarometricHistoryChartView: View {
  let viewModel: BarometerViewModel
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  
  /// Total duration visible on screen at any given time (24 hours in seconds)
  private let visibleDurationSeconds: TimeInterval = 24 * 3600
  
  /// Maximum history span available in SQLite (7 days in seconds)
  private let maxHistorySpanSeconds: TimeInterval = 7 * 24 * 3600
  
  /// Tolerance window (in seconds) to consider the scroll position attached to the rightmost trailing edge
  private let trailingEdgeToleranceSeconds: TimeInterval = 60
  
  /// Current horizontal scroll anchor position (defaults to the start of the latest 24-hour slice)
  @State private var scrollPosition: Date = Date.now.addingTimeInterval(-24 * 3600)
  
  /// Currently tapped / scrubbed date on the chart for point inspection
  @State private var selectedDate: Date?
  
  /// Width of the chart plot area in points (excluding Y-axis labels), dynamically updated via `ChartProxy.plotFrame`
  @State private var plotWidth: CGFloat = 300.0

  /// Live rendered width of the inspection callout badge so clamping matches actual Dynamic Type layout
  @State private var measuredCalloutWidth: CGFloat?
  
  /// UI font matching the Day AxisValueLabel for exact typographical width measurement
  private let labelFont = UIFont.systemFont(ofSize: 11, weight: .bold)
  
  public init(viewModel: BarometerViewModel) {
    self.viewModel = viewModel
  }
  
  public var body: some View {
    let xDomain = viewModel.latestTimestamp.addingTimeInterval(-maxHistorySpanSeconds)...viewModel.latestTimestamp
    let xAxisHourStride = Self.resolvedXAxisHourStride(
      plotWidth: plotWidth,
      dynamicTypeSize: dynamicTypeSize
    )
    let xAxisTicks = Self.xAxisHourTicks(in: xDomain, hourStride: xAxisHourStride)
    let yAxis = yAxisScale
    Chart {
      pressureLineMarks
      inspectionMarks(topY: yAxis.domain.upperBound)
    }
    .chartScrollableAxes(.horizontal)
    .chartXVisibleDomain(length: visibleDurationSeconds)
    .chartScrollPosition(x: $scrollPosition)
    .chartXSelection(value: $selectedDate)
    .chartXScale(domain: xDomain)
    .chartYScale(domain: yAxis.domain)
    .chartYAxis {
      leadingPressureAxisMarks(values: yAxis.ticks)
    }
    .chartXAxis {
      topMidnightGridMarks
      topDayLabelMarks
      bottomHourAxisMarks(values: xAxisTicks)
    }
    .overlay {
      if viewModel.chartData.isEmpty {
        Text("No data recorded for this time period")
          .marineFont(.caption)
          .foregroundColor(marineTheme.colors.textSecondary)
      }
    }
    .chartBackground { proxy in
      // Measure the *visible* 24h plot width, NOT `geometry[plotFrame].width`:
      // on a `.chartScrollableAxes(.horizontal)` chart, `plotFrame.width` is the entire 7-day scrollable
      // content width (~7x the viewport), which would under-clamp the callout by 7x.
      GeometryReader { geometry in
        let resolvedPlotWidth = Self.visiblePlotWidth(
          proxy: proxy,
          geometry: geometry,
          domainEnd: viewModel.latestTimestamp,
          visibleDuration: visibleDurationSeconds
        )
        Color.clear
          .onAppear {
            if resolvedPlotWidth > 0 && resolvedPlotWidth != plotWidth {
              plotWidth = resolvedPlotWidth
            }
          }
          .onChange(of: resolvedPlotWidth) { _, newWidth in
            if newWidth > 0 && newWidth != plotWidth {
              plotWidth = newWidth
            }
          }
      }
    }
    .onChange(of: selectedDate) { _, newDate in
      if newDate == nil {
        measuredCalloutWidth = nil
      }
    }
    .onChange(of: dynamicTypeSize) { _, _ in
      measuredCalloutWidth = nil
    }
    .onAppear {
      Task {
        await viewModel.refreshFullHistory()
      }
    }
    .onChange(of: scrollPosition) { _, newPosition in
      viewModel.updateVisibleWindow(start: newPosition, duration: visibleDurationSeconds)
      // Dismiss selection callout if the selected point scrolls out of the visible viewport
      if let selDate = selectedDate {
        let visibleEnd = newPosition.addingTimeInterval(visibleDurationSeconds)
        if selDate < newPosition || selDate > visibleEnd {
          selectedDate = nil
        }
      }
    }
    .onChange(of: viewModel.latestTimestamp) { oldTimestamp, newTimestamp in
      // When anchored to the rightmost trailing edge (present time), automatically advance the scroll window
      let wasAtTrailingEdge = scrollPosition >= oldTimestamp.addingTimeInterval(-visibleDurationSeconds - trailingEdgeToleranceSeconds)
      if wasAtTrailingEdge {
        scrollPosition = newTimestamp.addingTimeInterval(-visibleDurationSeconds)
      }
    }
    .task {
      // Periodically refresh the time anchor every minute while active so the user can always scroll right to the present
      while !Task.isCancelled {
        viewModel.updateLatestTimestamp()
        await viewModel.refreshFullHistory()
        do {
          try await Task.sleep(for: .seconds(60))
        } catch {
          break
        }
      }
    }
    .task(id: viewModel.service.lastHistoryUpdate) {
      await viewModel.refreshFullHistory()
    }
  }
  
  // MARK: - Chart Content Builders
  
  /// Pressure curve continuous line marks
  @ChartContentBuilder
  private var pressureLineMarks: some ChartContent {
    ForEach(viewModel.chartData) { dataPoint in
      LineMark(
        x: .value("Time", dataPoint.reading.timestamp),
        y: .value("hPa", dataPoint.reading.pressure.converted(to: .hectopascals).value),
        series: .value("Segment", dataPoint.segmentId)
      )
      .foregroundStyle(alarmColor)
    }
  }
  
  /// Selected inspection point callout and vertical cursor line.
  /// Renders in strict Z-order so the floating badge always appears on top of the curve.
  @ChartContentBuilder
  private func inspectionMarks(topY: Double) -> some ChartContent {
    if let selectedDate,
       let point = closestReading(to: selectedDate) {
      let reading = point.reading
      let pressureHPa = reading.pressure.converted(to: .hectopascals).value
      
      // 1. Vertical cursor line (drawn in the background)
      RuleMark(x: .value("Time", reading.timestamp))
        .foregroundStyle(marineTheme.colors.textSecondary.opacity(0.6))
        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
      
      // 2. Highlighted point on the pressure curve (drawn below the callout bubble)
      PointMark(
        x: .value("Time", reading.timestamp),
        y: .value("hPa", pressureHPa)
      )
      .symbolSize(60)
      .foregroundStyle(marineTheme.colors.primary)
      
      // 3. Top anchor for the floating inspection badge.
      // The badge is centered on the point in the viewport, but clamps continuously to the
      // edges using its exact typographical width so it remains smoothly blocked against the screen limits.
      let clampedDate = clampedCalloutDate(for: reading)
      PointMark(
        x: .value("Time", clampedDate),
        y: .value("hPa", topY)
      )
      .opacity(0)
      .annotation(
        position: .bottom,
        spacing: 6
      ) {
        selectionCalloutView(for: reading)
      }
    }
  }
  
  // MARK: - Axis Marks Builders
  
  /// Midnight vertical grid lines aligned strictly to startOfDay (00:00:00)
  @AxisContentBuilder
  private var topMidnightGridMarks: some AxisContent {
    AxisMarks(position: .top, values: .stride(by: .day)) { (_: AxisValue) in
      AxisGridLine(stroke: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
        .foregroundStyle(marineTheme.colors.textSecondary.opacity(0.45))
    }
  }
  
  /// Day name labels dynamically positioned following rules:
  /// 1. Never crosses day boundaries (previous/next day)
  /// 2. If insufficient visible space, placed at day edge and clipped by chart bounds
  /// 3. When sufficient space is available, centered in the visible day section
  @AxisContentBuilder
  private var topDayLabelMarks: some AxisContent {
    AxisMarks(position: .top, values: visibleDayAnchors.map(\.date)) { (value: AxisValue) in
      if let date = value.as(Date.self),
         let label = visibleDayAnchors.first(where: { $0.date == date })?.label {
        AxisValueLabel(anchor: .bottom, collisionResolution: .disabled) {
          Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(marineTheme.colors.textSecondary)
        }
      }
    }
  }
  
  /// Selects an even divisor of 24 hours (6, 8, 12, or 24) so bottom X-axis hour labels stay well-spaced
  /// across the 24-hour visible viewport and always align on midnight (`00:00`).
  static func resolvedXAxisHourStride(
    plotWidth: CGFloat,
    dynamicTypeSize: DynamicTypeSize,
    sampleLabel: String? = nil,
    minLabelSpacing: CGFloat = 24.0
  ) -> Int {
    let label = sampleLabel ?? sampleHourLabel()
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
    let baseFont = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
    let font = UIFont.monospacedDigitSystemFont(ofSize: baseFont.pointSize, weight: .regular)
    let labelWidth = ceil((label as NSString).size(withAttributes: [.font: font]).width)
    let requiredSlotWidth = labelWidth + minLabelSpacing
    let effectivePlotWidth = max(plotWidth, 100.0)

    for stride in [6, 8, 12, 24] {
      let visibleTickCount = 24.0 / Double(stride)
      if CGFloat(visibleTickCount) * requiredSlotWidth <= effectivePlotWidth {
        return stride
      }
    }
    return 24
  }

  /// Builds midnight-anchored hour ticks (`00:00`, `06:00`, `12:00`, `18:00`, ...) within `domain`.
  /// Anchoring to `startOfDay` prevents ticks from drifting as `latestTimestamp` advances.
  static func xAxisHourTicks(
    in domain: ClosedRange<Date>,
    hourStride: Int,
    calendar: Calendar = .current
  ) -> [Date] {
    guard hourStride > 0, domain.lowerBound <= domain.upperBound else { return [] }
    var ticks: [Date] = []
    var dayStart = calendar.startOfDay(for: domain.lowerBound)

    while dayStart <= domain.upperBound {
      for hour in stride(from: 0, to: 24, by: hourStride) {
        let tick: Date? = hour == 0
          ? dayStart
          : calendar.date(bySettingHour: hour, minute: 0, second: 0, of: dayStart)
        if let tick, domain.contains(tick) {
          ticks.append(tick)
        }
      }
      guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
      let nextDayStart = calendar.startOfDay(for: nextDay)
      guard nextDayStart > dayStart else { break }
      dayStart = nextDayStart
    }
    return ticks
  }

  private static func sampleHourLabel(calendar: Calendar = .current) -> String {
    var components = DateComponents()
    components.year = 2026
    components.month = 1
    components.day = 1
    components.hour = 23
    components.minute = 0
    let date = calendar.date(from: components) ?? Date(timeIntervalSinceReferenceDate: 0)
    return date.formatted(.dateTime.hour().minute())
  }

  /// Bottom axis hour markers anchored to midnight at synoptic intervals (6h/8h/12h/24h).
  @AxisContentBuilder
  private func bottomHourAxisMarks(values: [Date]) -> some AxisContent {
    let calendar = Calendar.current
    AxisMarks(position: .bottom, values: values) { (value: AxisValue) in
      if let date = value.as(Date.self) {
        // Start-of-day already has a dedicated dashed separator in `topMidnightGridMarks`.
        if date != calendar.startOfDay(for: date) {
          AxisGridLine()
        }
        AxisTick(length: 5, stroke: StrokeStyle(lineWidth: 1))
          .foregroundStyle(marineTheme.colors.textSecondary.opacity(0.6))
        // Center each timestamp directly beneath its vertical gridline/tick rather than Swift Charts'
        // default `.topLeading` interval alignment, so exact curve timestamps remain unambiguous.
        AxisValueLabel(anchor: .top) {
          Text(date, format: .dateTime.hour().minute())
            .monospacedDigit()
            .lineLimit(1)
        }
      }
    }
  }
  
  /// Resolved Y-axis domain and integer hPa ticks for the chart.
  struct YAxisScale: Equatable, Sendable {
    let domain: ClosedRange<Double>
    let ticks: [Double]
  }

  /// Active Y-axis scale adapted to the current domain and Dynamic Type density.
  private var yAxisScale: YAxisScale {
    Self.resolvedYAxisScale(
      for: viewModel.chartDomain,
      maxTickCount: dynamicTypeSize.isAccessibilitySize ? 4 : 6
    )
  }

  /// Formats a Y-axis pressure tick as an integer hPa string without decimals or grouping separators.
  static func formatYAxisPressure(_ hpa: Double) -> String {
    guard let rounded = Int(exactly: hpa.rounded()) else { return "" }
    return String(rounded)
  }

  /// Computes an integer-aligned Y-axis tick set (and expands the domain to at least a 1 hPa integer span
  /// if needed) so labels never display decimals, never repeat the same integer, and at worst span
  /// two consecutive integers (e.g., 1016 at the bottom and 1017 at the top).
  static func resolvedYAxisScale(
    for rawDomain: ClosedRange<Double>,
    maxTickCount: Int = 6
  ) -> YAxisScale {
    let effectiveMaxTicks = max(maxTickCount, 2)
    let fallbackScale = YAxisScale(
      domain: 1011.0...1016.0,
      ticks: [1011.0, 1012.0, 1013.0, 1014.0, 1015.0, 1016.0]
    )
    guard let ceilLower = Int(exactly: ceil(rawDomain.lowerBound)),
          let floorUpper = Int(exactly: floor(rawDomain.upperBound)),
          let floorLower = Int(exactly: floor(rawDomain.lowerBound)),
          let ceilUpper = Int(exactly: ceil(rawDomain.upperBound)) else {
      return fallbackScale
    }

    let effectiveDomain: ClosedRange<Double>
    let minInt: Int
    let maxInt: Int

    let (innerSpan, innerOverflow) = floorUpper.subtractingReportingOverflow(ceilLower)
    if !innerOverflow && innerSpan >= 1 {
      effectiveDomain = rawDomain
      minInt = ceilLower
      maxInt = floorUpper
    } else {
      let (nextInt, addOverflow) = floorLower.addingReportingOverflow(1)
      guard !addOverflow else { return fallbackScale }
      minInt = floorLower
      maxInt = max(ceilUpper, nextInt)
      effectiveDomain = Double(minInt)...Double(maxInt)
    }

    let (span, spanOverflow) = maxInt.subtractingReportingOverflow(minInt)
    guard !spanOverflow, span >= 1 else {
      return YAxisScale(domain: effectiveDomain, ticks: [Double(minInt), Double(maxInt)])
    }

    let intRange = minInt...maxInt
    var magnitude = 1
    while true {
      var exceededSmallCount = false
      for base in [1, 2, 5] {
        let (step, stepOverflow) = base.multipliedReportingOverflow(by: magnitude)
        guard !stepOverflow else {
          exceededSmallCount = true
          break
        }
        let result = integerMultiples(of: step, in: intRange, limit: effectiveMaxTicks)
        if result.count >= 2 && result.count <= effectiveMaxTicks {
          return YAxisScale(domain: effectiveDomain, ticks: result.ticks.map(Double.init))
        }
        if result.count < 2 {
          exceededSmallCount = true
          break
        }
      }
      if exceededSmallCount {
        break
      }
      let (nextMagnitude, magOverflow) = magnitude.multipliedReportingOverflow(by: 10)
      guard !magOverflow else { break }
      magnitude = nextMagnitude
    }

    // Fallback when a 1-2-5 stride jumps from > maxTickCount straight to < 2 ticks (e.g. [1006, 1014] with max 4).
    let intervals = max(effectiveMaxTicks - 1, 1)
    let (paddedSpan, paddedOverflow) = span.addingReportingOverflow(intervals - 1)
    let startStep = paddedOverflow ? max(1, span / intervals) : max(1, paddedSpan / intervals)
    for step in startStep...max(span, 1) {
      let result = integerMultiples(of: step, in: intRange, limit: effectiveMaxTicks)
      if result.count >= 2 && result.count <= effectiveMaxTicks {
        return YAxisScale(domain: effectiveDomain, ticks: result.ticks.map(Double.init))
      }
    }

    return YAxisScale(domain: effectiveDomain, ticks: [Double(minInt), Double(maxInt)])
  }

  private static func integerMultiples(
    of step: Int,
    in range: ClosedRange<Int>,
    limit: Int
  ) -> (count: Int, ticks: [Int]) {
    guard step > 0 else { return (0, []) }
    let remainder = range.lowerBound % step
    let first: Int
    if remainder == 0 {
      first = range.lowerBound
    } else if range.lowerBound >= 0 {
      let (candidate, overflow) = range.lowerBound.addingReportingOverflow(step - remainder)
      guard !overflow else { return (0, []) }
      first = candidate
    } else {
      first = range.lowerBound - remainder
    }
    guard first <= range.upperBound else { return (0, []) }
    let count = ((range.upperBound - first) / step) + 1
    guard count <= limit else { return (count, []) }
    return (count, Array(stride(from: first, through: range.upperBound, by: step)))
  }

  /// Leading Y-axis pressure markers placed strictly on integer hPa values.
  @AxisContentBuilder
  private func leadingPressureAxisMarks(values: [Double]) -> some AxisContent {
    AxisMarks(position: .leading, values: values) { (value: AxisValue) in
      AxisGridLine()
      AxisTick()
      AxisValueLabel {
        if let hpa = value.as(Double.self) {
          Text(Self.formatYAxisPressure(hpa))
            .monospacedDigit()
            .lineLimit(1)
        }
      }
    }
  }
  
  /// Finds the closest recorded barometric reading point within a 1-hour proximity of the selected timestamp,
  /// strictly bounded within the currently visible viewport.
  /// Uses a single-pass O(N) search to guarantee fluid 60/120 FPS scrubbing.
  private func closestReading(to targetDate: Date) -> BarometerViewModel.ChartDataPoint? {
    let visibleStart = scrollPosition
    let visibleEnd = scrollPosition.addingTimeInterval(visibleDurationSeconds)
    
    // 1. Ensure the user's touch coordinate is within the current visible 24-hour viewport
    guard targetDate >= visibleStart && targetDate <= visibleEnd else {
      return nil
    }
    
    let maxThresholdSeconds: TimeInterval = 3600
    // 2. Find the candidate point with minimum absolute time delta in a single pass
    guard let closest = viewModel.chartData.min(by: {
      abs($0.reading.timestamp.timeIntervalSince(targetDate)) < abs($1.reading.timestamp.timeIntervalSince(targetDate))
    }) else { return nil }
    
    // 3. Strictly ensure the resolved point is visible on screen and within the 1-hour tolerance
    let pointTimestamp = closest.reading.timestamp
    guard pointTimestamp >= visibleStart && pointTimestamp <= visibleEnd else {
      return nil
    }
    
    if abs(pointTimestamp.timeIntervalSince(targetDate)) <= maxThresholdSeconds {
      return closest
    }
    return nil
  }
  
  /// Maximum width allowed for the callout badge so it always fits inside the plot area with edge clearance.
  private var maxCalloutWidth: CGFloat {
    max(plotWidth - 8.0, 80.0)
  }

  /// High-contrast MarineTheme callout badge displaying the exact pressure value and formatted timestamp.
  @ViewBuilder
  private func selectionCalloutView(for reading: BarometricReading) -> some View {
    BoundedIdealWidthLayout(maxWidth: maxCalloutWidth) {
      VStack(alignment: .center, spacing: 2) {
        Text(String(format: "%.1f hPa", reading.pressure.converted(to: .hectopascals).value))
          .marineFont(.subheadline)
          .fontWeight(.bold)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .foregroundColor(marineTheme.colors.textPrimary)
        Text(reading.timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
          .marineFont(.caption)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .foregroundColor(marineTheme.colors.textSecondary)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(
        RoundedRectangle(cornerRadius: 6)
          .fill(marineTheme.colors.panelBackground)
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .stroke(marineTheme.colors.border, lineWidth: 1)
          )
          .shadow(color: marineTheme.colors.shadow, radius: 3, x: 0, y: 2)
      )
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { newWidth in
      if newWidth > 0 && newWidth != measuredCalloutWidth {
        measuredCalloutWidth = newWidth
      }
    }
    .onTapGesture {
      selectedDate = nil
    }
  }
  
  /// Proposes a fixed ceiling width (`maxWidth`) regardless of narrow Chart annotation proposals,
  /// returning the child's natural width when smaller and capping it at `maxWidth` under large Dynamic Type.
  struct BoundedIdealWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      guard let subview = subviews.first else { return .zero }
      return subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      guard let subview = subviews.first else { return }
      subview.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
  }

  /// Resolves the visible plot viewport width (excluding the leading Y-axis) on a horizontally scrollable chart.
  /// Uses the pixel span of one `visibleDuration` via `proxy.position(forX:)` because `proxy.plotFrame.width`
  /// spans the full scrollable content domain (7 days) rather than the visible 24-hour viewport.
  static func visiblePlotWidth(
    proxy: ChartProxy,
    geometry: GeometryProxy,
    domainEnd: Date,
    visibleDuration: TimeInterval
  ) -> CGFloat {
    let domainStart = domainEnd.addingTimeInterval(-visibleDuration)
    if let xStart = proxy.position(forX: domainStart),
       let xEnd = proxy.position(forX: domainEnd),
       abs(xEnd - xStart) > 0 {
      return abs(xEnd - xStart)
    }
    if let plotFrame = proxy.plotFrame {
      return max(geometry.size.width - geometry[plotFrame].minX, 0)
    }
    return geometry.size.width
  }

  /// Estimates the callout badge width for the active Dynamic Type size before geometry measurement reports.
  static func estimatedCalloutWidth(
    title: String,
    subtitle: String,
    dynamicTypeSize: DynamicTypeSize
  ) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
    let titleBase = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
    let titleFont = UIFont.systemFont(ofSize: titleBase.pointSize, weight: .bold)
    let subtitleFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)

    let titleWidth = (title as NSString).size(withAttributes: [.font: titleFont]).width
    let subtitleWidth = (subtitle as NSString).size(withAttributes: [.font: subtitleFont]).width
    let horizontalPadding: CGFloat = 16.0 // 8pt horizontal padding on each side
    return ceil(max(titleWidth, subtitleWidth)) + horizontalPadding
  }

  /// Computes a continuous time anchor for the callout badge so it stays centered on the selected point
  /// while clamping smoothly inside the visible plot bounds.
  /// If the badge fills the entire plot width, centers it in the viewport instead of inverting bounds.
  static func clampedCalloutDate(
    for timestamp: Date,
    visibleStart: Date,
    visibleDuration: TimeInterval,
    badgeWidth: CGFloat,
    plotWidth: CGFloat,
    edgeClearance: CGFloat = 4.0
  ) -> Date {
    let effectivePlotWidth = max(plotWidth, 100.0)
    let halfWidthPoints = (badgeWidth / 2.0) + edgeClearance
    let halfWidthDuration = (Double(halfWidthPoints) / Double(effectivePlotWidth)) * visibleDuration
    let minCenterDate = visibleStart.addingTimeInterval(halfWidthDuration)
    let maxCenterDate = visibleStart.addingTimeInterval(visibleDuration - halfWidthDuration)

    guard minCenterDate < maxCenterDate else {
      return visibleStart.addingTimeInterval(visibleDuration / 2.0)
    }
    return min(max(timestamp, minCenterDate), maxCenterDate)
  }

  /// Resolves the clamped callout date for `reading` using the rendered badge width (or Dynamic Type estimate on frame 0).
  private func clampedCalloutDate(for reading: BarometricReading) -> Date {
    let title = String(format: "%.1f hPa", reading.pressure.converted(to: .hectopascals).value)
    let subtitle = reading.timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    let estimatedWidth = Self.estimatedCalloutWidth(
      title: title,
      subtitle: subtitle,
      dynamicTypeSize: dynamicTypeSize
    )
    let effectiveBadgeWidth = min(max(measuredCalloutWidth ?? 0, estimatedWidth), maxCalloutWidth)
    return Self.clampedCalloutDate(
      for: reading.timestamp,
      visibleStart: scrollPosition,
      visibleDuration: visibleDurationSeconds,
      badgeWidth: effectiveBadgeWidth,
      plotWidth: plotWidth
    )
  }
  
  // MARK: - Day Label Positioning Helpers
  
  private struct DayAnchorItem: Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let label: String
  }
  
  /// Converts the exact typographic point width of a label into a TimeInterval in the 24-hour viewport
  private func labelWidthTime(for label: String) -> TimeInterval {
    let size = (label as NSString).size(withAttributes: [.font: labelFont])
    let widthInPoints = size.width
    let effectiveChartWidth = max(plotWidth, 100.0)
    return (Double(widthInPoints) / Double(effectiveChartWidth)) * visibleDurationSeconds
  }
  
  /// Computes the dynamic horizontal anchors for day labels adhering to rules 1, 2, and 3
  private var visibleDayAnchors: [DayAnchorItem] {
    let calendar = Calendar.current
    let visibleStart = scrollPosition
    let visibleEnd = scrollPosition.addingTimeInterval(visibleDurationSeconds)
    let startOfToday = calendar.startOfDay(for: viewModel.latestTimestamp)
    
    return (0...7).compactMap { daysAgo -> DayAnchorItem? in
      guard let dayStart = calendar.date(byAdding: .day, value: -daysAgo, to: startOfToday),
            let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
        return nil
      }
      
      let dayEnd = min(nextDayStart, viewModel.latestTimestamp)
      let segmentStart = max(dayStart, visibleStart)
      let segmentEnd = min(dayEnd, visibleEnd)
      
      // Ensure the day intersects the current viewport
      guard segmentEnd > segmentStart else {
        return nil
      }
      
      let label = formatDayLabel(dayStart)
      // Exact typographic half-width converted to time domain
      let exactLabelDuration = labelWidthTime(for: label)
      let labelMargin: TimeInterval = exactLabelDuration / 2.0
      
      let fullDayDuration = dayEnd.timeIntervalSince(dayStart)
      let visibleDuration = segmentEnd.timeIntervalSince(segmentStart)
      let visibleMidpoint = segmentStart.addingTimeInterval(visibleDuration / 2.0)
      let minAnchor = dayStart.addingTimeInterval(labelMargin)
      let maxAnchor = dayEnd.addingTimeInterval(-labelMargin)
      
      let anchorDate: Date
      if fullDayDuration < labelMargin * 2 {
        anchorDate = dayStart.addingTimeInterval(fullDayDuration / 2.0)
      } else {
        anchorDate = min(max(visibleMidpoint, minAnchor), maxAnchor)
      }
      
      return DayAnchorItem(date: anchorDate, label: label)
    }
  }
  
  /// Formats a legible day label for a given midnight boundary date ("Today", "Yesterday", or "<Weekday> (D-<N>)").
  private func formatDayLabel(_ date: Date) -> String {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: viewModel.latestTimestamp)
    let dateDay = calendar.startOfDay(for: date)
    
    let daysAgo = calendar.dateComponents([.day], from: dateDay, to: today).day ?? 0
    let fullWeekday = date.formatted(.dateTime.weekday(.wide))
    
    if daysAgo == 0 {
      return String(localized: "Today")
    } else if daysAgo == 1 {
      return String(localized: "Yesterday")
    } else {
      return String(localized: "\(fullWeekday) (D-\(daysAgo))")
    }
  }
  
  // MARK: - UI Logic
  
  /// Computes the thematic color based on the strict weather alarm level.
  private var alarmColor: Color {
    switch viewModel.alarmLevel {
    case .gale, .storm, .squall:
      return marineTheme.colors.destructive
    case .vigilance:
      return marineTheme.colors.warning
    default:
      return marineTheme.colors.primary
    }
  }
}

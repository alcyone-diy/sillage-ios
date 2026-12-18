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
  @Environment(\.locale) private var locale
  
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

  /// Horizontal leading offset of the visible plot viewport in Chart coordinates (width of the leading Y-axis)
  @State private var plotLeadingX: CGFloat = 0.0

  /// Live rendered width of the inspection callout badge so clamping matches actual Dynamic Type layout
  @State private var measuredCalloutWidth: CGFloat?

  /// Non-observed memoization cache for X-axis stride and ticks so scrolling or scrubbing never re-measures UIFont or re-builds 7-day calendar ticks.
  @State private var xAxisCache = XAxisCache()

  /// In-flight refresh task triggered by live `BarometricService.lastHistoryUpdate` changes (cancelled on re-trigger or disappear).
  @State private var historyUpdateTask: Task<Void, Never>?

  /// Minimum visual clearance (in points) between a day label and the dashed midnight divider
  private let dayBoundaryPadding: CGFloat = 4.0
  
  public init(viewModel: BarometerViewModel) {
    self.viewModel = viewModel
  }
  
  public var body: some View {
    let xDomain = viewModel.latestTimestamp.addingTimeInterval(-maxHistorySpanSeconds)...viewModel.latestTimestamp
    let xAxisTicks = xAxisCache.ticks(
      in: xDomain,
      plotWidth: plotWidth,
      dynamicTypeSize: dynamicTypeSize,
      locale: locale
    )
    let yAxis = yAxisScale
    VStack(spacing: 2) {
      // Isolated child view binding `scrollPosition`: horizontal scroll frames only invalidate this strip,
      // never the 5,000-point `Chart` below.
      BarometricDayHeaderStrip(
        scrollPosition: $scrollPosition,
        visibleDuration: visibleDurationSeconds,
        domain: xDomain,
        plotWidth: plotWidth,
        plotLeadingX: plotLeadingX,
        boundaryPadding: dayBoundaryPadding,
        onScrollPositionChanged: handleScrollPositionChange
      )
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
        // Midnight gridlines stay in `Chart` while day names render in `BarometricDayHeaderStrip` above.
        topMidnightGridMarks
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
        // Keep plot metrics independent of `scrollPosition` and `plotFrame.minX` so scrolling never mutates `@State`.
        GeometryReader { geometry in
          let metrics = Self.visiblePlotMetrics(
            proxy: proxy,
            geometry: geometry,
            domainEnd: viewModel.latestTimestamp,
            visibleDuration: visibleDurationSeconds
          )
          Color.clear
            .onAppear {
              updatePlotMetrics(metrics)
            }
            .onChange(of: metrics) { _, newMetrics in
              updatePlotMetrics(newMetrics)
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
    .onChange(of: viewModel.latestTimestamp) { oldTimestamp, newTimestamp in
      // When anchored to the rightmost trailing edge (present time), automatically advance the scroll window
      let wasAtTrailingEdge = scrollPosition >= oldTimestamp.addingTimeInterval(-visibleDurationSeconds - trailingEdgeToleranceSeconds)
      if wasAtTrailingEdge {
        scrollPosition = newTimestamp.addingTimeInterval(-visibleDurationSeconds)
      }
    }
    // Fetch the 7-day SQLite history once on mount; subsequent persistence updates arrive via `.onChange(of: lastHistoryUpdate)`,
    // while the 60s loop only advances `latestTimestamp` so the rightmost edge keeps tracking present time without redundant DB scans.
    .task {
      viewModel.updateLatestTimestamp()
      await viewModel.refreshFullHistory()
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(60))
        } catch {
          break
        }
        viewModel.updateLatestTimestamp()
      }
    }
    // Uses `.onChange` (not `.task(id:)`) so live barometer persistence updates refresh the chart without triggering a duplicate fetch on mount.
    .onChange(of: viewModel.service.lastHistoryUpdate) { _, _ in
      refreshHistoryForServiceUpdate()
    }
    .onDisappear {
      historyUpdateTask?.cancel()
      historyUpdateTask = nil
    }
  }

  private func handleScrollPositionChange(_ newPosition: Date) {
    viewModel.updateVisibleWindow(start: newPosition, duration: visibleDurationSeconds)
    // Dismiss selection callout if the selected point scrolls out of the visible viewport
    if let selDate = selectedDate {
      let visibleEnd = newPosition.addingTimeInterval(visibleDurationSeconds)
      if selDate < newPosition || selDate > visibleEnd {
        selectedDate = nil
      }
    }
  }

  private func refreshHistoryForServiceUpdate() {
    let viewModel = self.viewModel
    historyUpdateTask?.cancel()
    historyUpdateTask = Task { @MainActor [weak viewModel] in
      await viewModel?.refreshFullHistory()
    }
  }

  /// Plain non-observed cache memoizing X-axis stride (`UIFont` metrics) and midnight-anchored ticks.
  /// Why not `@State` values mutated in `body`: memoizing synchronously guarantees valid ticks on frame 0 with zero flicker.
  @MainActor
  final class XAxisCache {
    private struct StrideKey: Equatable {
      let plotWidth: CGFloat
      let dynamicTypeSize: DynamicTypeSize
      let locale: Locale
    }

    private struct TicksKey: Equatable {
      let domain: ClosedRange<Date>
      let hourStride: Int
      let timeZone: TimeZone
    }

    private var cachedStrideKey: StrideKey?
    private var cachedHourStride: Int = 6
    private var cachedTicksKey: TicksKey?
    private var cachedTicks: [Date] = []

    func ticks(
      in domain: ClosedRange<Date>,
      plotWidth: CGFloat,
      dynamicTypeSize: DynamicTypeSize,
      locale: Locale,
      calendar: Calendar = .current
    ) -> [Date] {
      let strideKey = StrideKey(plotWidth: plotWidth, dynamicTypeSize: dynamicTypeSize, locale: locale)
      if cachedStrideKey != strideKey {
        cachedHourStride = BarometricHistoryChartView.resolvedXAxisHourStride(
          plotWidth: plotWidth,
          dynamicTypeSize: dynamicTypeSize,
          locale: locale,
          calendar: calendar
        )
        cachedStrideKey = strideKey
      }

      let ticksKey = TicksKey(domain: domain, hourStride: cachedHourStride, timeZone: calendar.timeZone)
      if cachedTicksKey != ticksKey {
        cachedTicks = BarometricHistoryChartView.xAxisHourTicks(
          in: domain,
          hourStride: cachedHourStride,
          calendar: calendar
        )
        cachedTicksKey = ticksKey
      }

      return cachedTicks
    }
  }
  
  // MARK: - Chart Content Builders
  
  /// Pressure curve continuous line marks
  @ChartContentBuilder
  private var pressureLineMarks: some ChartContent {
    ForEach(viewModel.chartData) { dataPoint in
      LineMark(
        x: .value("Time", dataPoint.reading.timestamp),
        y: .value("hPa", dataPoint.pressureHPa),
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
      let pressureHPa = point.pressureHPa
      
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
      let clampedDate = clampedCalloutDate(for: point)
      PointMark(
        x: .value("Time", clampedDate),
        y: .value("hPa", topY)
      )
      .opacity(0)
      .annotation(
        position: .bottom,
        spacing: 6
      ) {
        selectionCalloutView(for: point)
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
  
  /// Selects an even divisor of 24 hours (6, 8, 12, or 24) so bottom X-axis hour labels stay well-spaced
  /// across the 24-hour visible viewport and always align on midnight (`00:00`).
  static func resolvedXAxisHourStride(
    plotWidth: CGFloat,
    dynamicTypeSize: DynamicTypeSize,
    locale: Locale = .current,
    calendar: Calendar = .current,
    sampleLabel: String? = nil,
    minLabelSpacing: CGFloat = 24.0
  ) -> Int {
    let label = sampleLabel ?? sampleHourLabel(calendar: calendar, locale: locale)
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

  private static func sampleHourLabel(
    calendar: Calendar = .current,
    locale: Locale = .current
  ) -> String {
    var components = DateComponents()
    components.year = 2026
    components.month = 1
    components.day = 1
    components.hour = 23
    components.minute = 0
    let date = calendar.date(from: components) ?? Date(timeIntervalSinceReferenceDate: 0)
    return date.formatted(
      Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        .hour()
        .minute()
    )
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
  /// strictly bounded within the currently visible viewport, using O(log N) binary search.
  static func closestReading(
    in points: [BarometerViewModel.ChartDataPoint],
    to targetDate: Date,
    visibleStart: Date,
    visibleDuration: TimeInterval,
    maxThresholdSeconds: TimeInterval = 3600
  ) -> BarometerViewModel.ChartDataPoint? {
    let visibleEnd = visibleStart.addingTimeInterval(visibleDuration)

    // 1. Ensure the user's touch coordinate is within the current visible 24-hour viewport
    guard targetDate >= visibleStart && targetDate <= visibleEnd, !points.isEmpty else {
      return nil
    }

    // 2. Binary search for the nearest neighbor(s) around `targetDate` in O(log N)
    let index = BarometerViewModel.lowerBoundIndex(in: points, for: targetDate)
    let closest: BarometerViewModel.ChartDataPoint
    if index == 0 {
      closest = points[0]
    } else if index == points.count {
      closest = points[points.count - 1]
    } else {
      let before = points[index - 1]
      let after = points[index]
      let beforeDelta = abs(before.reading.timestamp.timeIntervalSince(targetDate))
      let afterDelta = abs(after.reading.timestamp.timeIntervalSince(targetDate))
      // Preserve earlier-point tie-breaking identical to linear `min(by: <)`.
      closest = beforeDelta <= afterDelta ? before : after
    }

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

  private func closestReading(to targetDate: Date) -> BarometerViewModel.ChartDataPoint? {
    Self.closestReading(
      in: viewModel.chartData,
      to: targetDate,
      visibleStart: scrollPosition,
      visibleDuration: visibleDurationSeconds
    )
  }
  
  /// Maximum width allowed for the callout badge so it always fits inside the plot area with edge clearance.
  private var maxCalloutWidth: CGFloat {
    max(plotWidth - 8.0, 80.0)
  }

  /// High-contrast MarineTheme callout badge displaying the exact pressure value and formatted timestamp.
  @ViewBuilder
  private func selectionCalloutView(for point: BarometerViewModel.ChartDataPoint) -> some View {
    BoundedIdealWidthLayout(maxWidth: maxCalloutWidth) {
      VStack(alignment: .center, spacing: 2) {
        Text(String(format: "%.1f hPa", point.pressureHPa))
          .marineFont(.subheadline)
          .fontWeight(.bold)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .foregroundColor(marineTheme.colors.textPrimary)
        Text(point.reading.timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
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

  /// Measured horizontal geometry of the visible 24-hour plot viewport in the Chart's coordinate space.
  struct VisiblePlotMetrics: Equatable, Sendable {
    let leadingX: CGFloat
    let width: CGFloat
  }

  /// Resolves both the leading X offset (Y-axis width) and visible 24-hour plot width on a horizontally scrollable chart.
  /// Strictly independent of `scrollPosition` and `plotFrame.minX` so it never triggers `@State` updates mid-scroll.
  static func visiblePlotMetrics(
    proxy: ChartProxy,
    geometry: GeometryProxy,
    domainEnd: Date,
    visibleDuration: TimeInterval
  ) -> VisiblePlotMetrics {
    let width = visiblePlotWidth(
      proxy: proxy,
      geometry: geometry,
      domainEnd: domainEnd,
      visibleDuration: visibleDuration
    )
    // Only a leading Y-axis is present (no trailing Y-axis), so the remaining leading inset equals `totalWidth - plotWidth`.
    let leadingX = max(geometry.size.width - width, 0)
    return VisiblePlotMetrics(leadingX: leadingX, width: width)
  }

  private func updatePlotMetrics(_ metrics: VisiblePlotMetrics) {
    // Ignore transient zero-width layout passes (e.g. rotation or sheet transitions) so `plotLeadingX`
    // is never reset to 0 over the leading Y-axis.
    guard metrics.width > 0 else { return }
    if abs(metrics.width - plotWidth) > 0.5 {
      plotWidth = metrics.width
    }
    if metrics.leadingX >= 0 && abs(metrics.leadingX - plotLeadingX) > 0.5 {
      plotLeadingX = metrics.leadingX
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

  /// Resolves the clamped callout date for `point` using the rendered badge width (or Dynamic Type estimate on frame 0).
  private func clampedCalloutDate(for point: BarometerViewModel.ChartDataPoint) -> Date {
    let title = String(format: "%.1f hPa", point.pressureHPa)
    let subtitle = point.reading.timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    let estimatedWidth = Self.estimatedCalloutWidth(
      title: title,
      subtitle: subtitle,
      dynamicTypeSize: dynamicTypeSize
    )
    let effectiveBadgeWidth = min(max(measuredCalloutWidth ?? 0, estimatedWidth), maxCalloutWidth)
    return Self.clampedCalloutDate(
      for: point.reading.timestamp,
      visibleStart: scrollPosition,
      visibleDuration: visibleDurationSeconds,
      badgeWidth: effectiveBadgeWidth,
      plotWidth: plotWidth
    )
  }
  
  // MARK: - Day Label Positioning Helpers

  /// Represents a calendar day overlapping the visible 24-hour chart viewport, with its midnight bounds expressed
  /// as normalized fractions of the visible 24-hour viewport (`0.0` = leading plot edge, `1.0` = trailing plot edge).
  struct DayHeaderSegment: Identifiable, Equatable, Sendable {
    var id: Date { dayStart }
    let dayStart: Date
    let nextDayStart: Date
    let label: String
    let leftFraction: CGFloat
    let rightFraction: CGFloat

    /// Returns whether this day's label has at least one visible pixel inside `[0, plotWidth]` after respecting
    /// `boundaryPadding` from midnight. Independent of `labelWidth` because narrow labels pin to their midnight edge.
    nonisolated func hasVisibleLabelPixels(plotWidth: CGFloat, boundaryPadding: CGFloat = 4.0) -> Bool {
      guard plotWidth.isFinite, plotWidth > 0 else { return false }
      let dayLeftX = leftFraction * plotWidth
      let dayRightX = rightFraction * plotWidth
      return (dayLeftX + boundaryPadding) < plotWidth && (dayRightX - boundaryPadding) > 0
    }
  }

  /// Positions day header labels using their exact rendered SwiftUI widths so they stay centered when space allows,
  /// clamp smoothly against midnight boundaries when space is narrow, and clip cleanly at the plot viewport edges.
  ///
  /// `segmentFractions` is stored directly on the `Layout` (not via `LayoutValueKey`) so SwiftUI reliably invalidates
  /// and re-runs `placeSubviews` on every scroll frame even when the visible day labels and IDs remain unchanged.
  struct DayHeaderStripLayout: Layout {
    let segmentFractions: [ClosedRange<CGFloat>]
    let boundaryPadding: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let width = proposal.width ?? 0
      let maxHeight = subviews.reduce(CGFloat.zero) { currentMax, subview in
        max(currentMax, subview.sizeThatFits(.unspecified).height)
      }
      return CGSize(width: width, height: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      for (subview, fraction) in zip(subviews, segmentFractions) {
        let dayLeftX = fraction.lowerBound * bounds.width
        let dayRightX = fraction.upperBound * bounds.width
        let labelSize = subview.sizeThatFits(.unspecified)
        let centerX = BarometricHistoryChartView.dayLabelCenterX(
          dayLeftX: dayLeftX,
          dayRightX: dayRightX,
          plotWidth: bounds.width,
          labelWidth: labelSize.width,
          boundaryPadding: boundaryPadding
        )
        // If an entire calendar day were ever narrower than the label itself (extreme narrow viewport),
        // constrain the proposed width to the day band so the text still cannot cross midnight.
        let maxDayWidth = max(dayRightX - dayLeftX - (boundaryPadding * 2.0), 0)
        let placedWidth = labelSize.width <= maxDayWidth ? labelSize.width : maxDayWidth
        subview.place(
          at: CGPoint(x: bounds.minX + centerX, y: bounds.midY),
          anchor: .center,
          proposal: ProposedViewSize(width: placedWidth, height: labelSize.height)
        )
      }
    }
  }

  /// Enumerates all calendar days intersecting both the visible 24-hour viewport and the chart's history domain,
  /// projecting each day's midnight boundaries (`dayStart`, `nextDayStart`) into normalized viewport fractions (`0...1`).
  static func visibleDayHeaderSegments(
    visibleStart: Date,
    visibleDuration: TimeInterval,
    domain: ClosedRange<Date>,
    calendar: Calendar = .current,
    labelProvider: (Date) -> String
  ) -> [DayHeaderSegment] {
    guard visibleDuration.isFinite, visibleDuration > 0, domain.lowerBound <= domain.upperBound else { return [] }
    let visibleEnd = visibleStart.addingTimeInterval(visibleDuration)
    var segments: [DayHeaderSegment] = []
    var dayStart = calendar.startOfDay(for: visibleStart)

    while dayStart < visibleEnd {
      guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
      let nextDayStart = calendar.startOfDay(for: nextDay)
      guard nextDayStart > dayStart else { break }

      if dayStart < domain.upperBound && nextDayStart > domain.lowerBound {
        // Project full calendar midnight bounds [dayStart, nextDayStart] — never clamp to `domain`.
        // Clamping Today (e.g. at 00:16) or D-7 (at 23:45) to `domain` would collapse the day span
        // below the label width and cause the label to spill across midnight into the adjacent day.
        let leftFraction = CGFloat(dayStart.timeIntervalSince(visibleStart) / visibleDuration)
        let rightFraction = CGFloat(nextDayStart.timeIntervalSince(visibleStart) / visibleDuration)
        segments.append(
          DayHeaderSegment(
            dayStart: dayStart,
            nextDayStart: nextDayStart,
            label: labelProvider(dayStart),
            leftFraction: leftFraction,
            rightFraction: rightFraction
          )
        )
      }
      dayStart = nextDayStart
    }
    return segments
  }

  /// Computes the continuous horizontal center X (in plot coordinates `0...plotWidth`) for a day header label.
  ///
  /// - Rule 1: Never crosses either midnight boundary (`dayLeftX` / `dayRightX`), preserving `boundaryPadding` clearance.
  /// - Rule 2: When the visible portion of the day is wide enough for the full label, centers the label in that visible band.
  /// - Rule 3: When the visible portion is narrower, pins the label symmetrically against the visible midnight boundary
  ///   with the adjacent day so it glides smoothly in/out behind the plot edge clip with zero jumps.
  nonisolated static func dayLabelCenterX(
    dayLeftX: CGFloat,
    dayRightX: CGFloat,
    plotWidth: CGFloat,
    labelWidth: CGFloat,
    boundaryPadding: CGFloat = 4.0
  ) -> CGFloat {
    let visibleLeft = max(dayLeftX, 0)
    let visibleRight = min(dayRightX, plotWidth)
    let visibleCenter = (visibleLeft + visibleRight) / 2.0

    let halfSpan = (labelWidth / 2.0) + boundaryPadding
    let minCenter = dayLeftX + halfSpan
    let maxCenter = dayRightX - halfSpan

    guard minCenter <= maxCenter else {
      return (dayLeftX + dayRightX) / 2.0
    }
    return min(max(visibleCenter, minCenter), maxCenter)
  }
  
  /// Formats a legible day label for a given midnight boundary date ("Today", "Yesterday", or "<Weekday> (D-<N>)").
  /// Defers ICU weekday formatting to the `else` branch so "Today" and "Yesterday" skip locale formatting completely.
  static func formatDayLabel(
    _ date: Date,
    relativeTo referenceDate: Date,
    calendar: Calendar = .current
  ) -> String {
    let today = calendar.startOfDay(for: referenceDate)
    let dateDay = calendar.startOfDay(for: date)
    let daysAgo = calendar.dateComponents([.day], from: dateDay, to: today).day ?? 0

    if daysAgo == 0 {
      return String(localized: "Today")
    } else if daysAgo == 1 {
      return String(localized: "Yesterday")
    } else {
      let fullWeekday = date.formatted(
        Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide)
      )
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

/// Horizontally clipped header strip aligned directly above the visible 24-hour plot area.
/// Isolated from `BarometricHistoryChartView` via `@Binding var scrollPosition` so scroll frames
/// only re-evaluate this lightweight strip rather than the entire `Chart` body.
@MainActor
private struct BarometricDayHeaderStrip: View {
  @Binding var scrollPosition: Date
  let visibleDuration: TimeInterval
  let domain: ClosedRange<Date>
  let plotWidth: CGFloat
  let plotLeadingX: CGFloat
  let boundaryPadding: CGFloat
  let onScrollPositionChanged: (Date) -> Void

  @Environment(\.marineTheme) private var marineTheme

  var body: some View {
    let calendar = Calendar.current
    let referenceDate = domain.upperBound
    let segments = BarometricHistoryChartView.visibleDayHeaderSegments(
      visibleStart: scrollPosition,
      visibleDuration: visibleDuration,
      domain: domain,
      calendar: calendar,
      labelProvider: { date in
        BarometricHistoryChartView.formatDayLabel(date, relativeTo: referenceDate, calendar: calendar)
      }
    )
    let accessibleDayLabels = segments
      .filter { $0.hasVisibleLabelPixels(plotWidth: plotWidth, boundaryPadding: boundaryPadding) }
      .map(\.label)

    ZStack(alignment: .leading) {
      // Invisible height baseline prevents vertical layout jitter if the strip ever re-evaluates with zero segments.
      Text(verbatim: "M")
        .marineFont(.caption2)
        .fontWeight(.bold)
        .hidden()
        .accessibilityHidden(true)

      BarometricHistoryChartView.DayHeaderStripLayout(
        segmentFractions: segments.map { $0.leftFraction...$0.rightFraction },
        boundaryPadding: boundaryPadding
      ) {
        ForEach(segments) { segment in
          Text(segment.label)
            .marineFont(.caption2)
            .fontWeight(.bold)
            .lineLimit(1)
            .foregroundColor(marineTheme.colors.textSecondary)
        }
      }
    }
    // Cap Dynamic Type on the container so the `"M"` height baseline and day labels stay synced within the 175pt chart.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .frame(maxWidth: .infinity, alignment: .leading)
    .clipped()
    .padding(.leading, plotLeadingX)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibleDayLabels.joined(separator: ", "))
    .accessibilityHidden(accessibleDayLabels.isEmpty)
    .onChange(of: scrollPosition) { _, newPosition in
      onScrollPositionChanged(newPosition)
    }
  }
}

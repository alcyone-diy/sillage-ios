//
//  TelemetrySpotlightOverlay.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Temporary enlarged readout for a single telemetry instrument, triggered by tapping a cell in `VitalTelemetryHUD`.
/// Designed for quick cockpit glances: opens immediately, displays live values, auto-dismisses after a short timeout,
/// and supports swiping between active HUD metrics or pinning the readout open for extended helm use.
@MainActor
public struct TelemetrySpotlightOverlay: View {
  /// Default duration before the spotlight closes automatically when unpinned.
  static let autoDismissSeconds: TimeInterval = 6.0

  private static let swipeDistanceThresholdMin: CGFloat = 40.0
  private static let swipeDistanceThresholdMax: CGFloat = 80.0
  private static let swipeDistanceFraction: CGFloat = 0.2
  private static let swipeVelocityThresholdMin: CGFloat = 110.0
  private static let swipeVelocityFraction: CGFloat = 0.35
  private static let verticalDismissDistance: CGFloat = 60.0
  private static let verticalDismissVelocity: CGFloat = 140.0
  private static let verticalDismissContinueDistance: CGFloat = 90.0
  private static let verticalFadeDistance: CGFloat = 240.0
  private static let dragMinimumDistance: CGFloat = 14.0
  private static let gloveDragMinimumDistance: CGFloat = 24.0

  private enum DragAxis {
    case horizontal
    case vertical
    case ignored
  }

  @Binding private var selectedMetric: TelemetryMetric?

  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService: InstrumentDampingService<ContinuousClock>?
  @Environment(ActiveNavigationService.self) private var activeNavigationService: ActiveNavigationService?
  @Environment(ActiveRouteService.self) private var activeRouteService: ActiveRouteService?
  @Environment(PreferencesService.self) private var preferencesService
  @Environment(SecondaryTelemetryViewModel.self) private var secondaryViewModel: SecondaryTelemetryViewModel?
  @Environment(\.locale) private var locale
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var isPinned: Bool = false
  /// Monotonic virtual page index for the wrap-around carousel. Incrementing/decrementing it
  /// alongside `selectedMetric` keeps each slide's view identity and world position constant
  /// across commit, so the strip animates continuously from the finger's release point to rest.
  @State private var pageIndex: Int = 0
  @State private var cardWidth: CGFloat = 0
  @State private var horizontalDragOffset: CGFloat = 0
  @State private var verticalDragOffset: CGFloat = 0
  @State private var dragAxis: DragAxis?
  /// Tracks active gesture lifetime so system-cancelled drags (which skip `onEnded`) still reset offsets and resume auto-dismiss.
  @GestureState private var isGestureActive: Bool = false

  public init(selectedMetric: Binding<TelemetryMetric?>) {
    self._selectedMetric = selectedMetric
  }

  private var activeMetrics: [TelemetryMetric] {
    preferencesService.activeTelemetryMetrics
  }

  private var itemFactory: TelemetryItemFactory {
    TelemetryItemFactory(
      instrumentDampingService: instrumentDampingService,
      activeNavigationService: activeNavigationService,
      activeRouteService: activeRouteService,
      secondaryViewModel: secondaryViewModel,
      locale: locale
    )
  }

  private struct TimerTrigger: Hashable {
    let metric: TelemetryMetric
    let isPinned: Bool
    let isDragging: Bool
  }

  private var settleAnimation: Animation {
    reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.25)
  }

  private var isActivelyDragging: Bool {
    dragAxis == .horizontal || dragAxis == .vertical
  }

  private func timerTrigger(for metric: TelemetryMetric) -> TimerTrigger {
    TimerTrigger(metric: metric, isPinned: isPinned, isDragging: isActivelyDragging)
  }

  private func canStep(from metric: TelemetryMetric) -> Bool {
    Self.steppedMetric(from: metric, in: activeMetrics, offset: 1) != nil
  }

  public var body: some View {
    Group {
      if let metric = selectedMetric {
        let verticalFade = reduceMotion ? 1.0 : max(0.0, 1.0 - verticalDragOffset / Self.verticalFadeDistance)
        let trigger = timerTrigger(for: metric)

        ZStack {
          // Light scrim keeps the surrounding chart perceptible while offering an effortless full-screen dismiss target.
          marineTheme.colors.overlay
            .opacity(verticalFade)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
              dismiss()
            }

          spotlightCard(for: metric, timerTrigger: trigger)
            .padding(.horizontal, MarineTheme.Spacing.large)
            .offset(y: reduceMotion ? 0 : verticalDragOffset)
            .opacity(reduceMotion ? 1.0 : max(0.35, verticalFade))
            .transition(
              .asymmetric(
                insertion: .scale(scale: 0.92).combined(with: .opacity),
                removal: (!reduceMotion && verticalDragOffset > 0)
                  ? .offset(y: Self.verticalDismissContinueDistance).combined(with: .opacity)
                  : .scale(scale: 0.92).combined(with: .opacity)
              )
            )
        }
        .sensoryFeedback(.selection, trigger: selectedMetric)
        .task(id: trigger) {
          // Hold auto-dismiss while pinned or actively dragging so the card never vanishes under the user's finger.
          guard !isPinned, !isActivelyDragging else { return }
          try? await Task.sleep(for: .seconds(Self.autoDismissSeconds))
          guard !Task.isCancelled else { return }
          dismiss()
        }
      }
    }
    // Reset on every `nil -> non-nil` transition so re-opening after an external dismiss (e.g. anchor alarm or panel)
    // or mid-dismiss animation never inherits stale pin or vertical drag state.
    .onChange(of: selectedMetric) { oldValue, newValue in
      if oldValue == nil, newValue != nil {
        resetOverlayState()
      }
    }
    .onChange(of: isGestureActive) { _, active in
      // System-cancelled drags (e.g. Control Center, palm rejection) skip `onEnded`; recover offsets and auto-dismiss.
      guard !active, dragAxis != nil else { return }
      dragAxis = nil
      withAnimation(settleAnimation) {
        horizontalDragOffset = 0
        verticalDragOffset = 0
      }
    }
  }

  private func spotlightCard(for metric: TelemetryMetric, timerTrigger: TimerTrigger) -> some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      accessibleMetricCarousel(for: metric)

      if canStep(from: metric) {
        paginationDots(for: metric)
      }
    }
    .padding(.top, MarineTheme.Spacing.medium)
    .padding(.bottom, MarineTheme.Spacing.large)
    .frame(maxWidth: MarineTheme.Metrics.spotlightCardMaxWidth)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
    .overlay(alignment: .topTrailing) {
      pinButton
        .padding(.top, MarineTheme.Spacing.medium)
        .padding(.trailing, MarineTheme.Spacing.large)
    }
    .overlay(alignment: .bottomLeading) {
      if !isPinned {
        SpotlightCountdownBar(
          duration: Self.autoDismissSeconds,
          isActive: !isActivelyDragging,
          accentColor: marineTheme.colors.accent
        )
        .id(timerTrigger)
        // Prevent SwiftUI from cross-fading old and new bars (double-alpha flash) when `timerTrigger` changes inside an animation.
        .transition(.identity)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
    .marineHUDSurface(isHighlighted: isPinned)
    .contentShape(Rectangle())
    .onTapGesture {
      dismiss()
    }
    .gesture(swipeGesture(for: metric))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder
  private func accessibleMetricCarousel(for metric: TelemetryMetric) -> some View {
    if canStep(from: metric) {
      metricCarousel(for: metric)
        .accessibilityElement(children: .combine)
        .accessibilityAdjustableAction { direction in
          let step: Int
          switch direction {
          case .increment: step = 1
          case .decrement: step = -1
          @unknown default: return
          }
          stepMetric(from: metric, by: step)
        }
    } else {
      metricCarousel(for: metric)
        .accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder
  private func metricCarousel(for metric: TelemetryMetric) -> some View {
    let canSlide = canStep(from: metric) && !reduceMotion && cardWidth > 0
    let pageWidth = max(cardWidth, 1)
    let indices = canSlide ? [pageIndex - 1, pageIndex, pageIndex + 1] : [pageIndex]
    let stripOffset = canSlide ? (-CGFloat(pageIndex) * pageWidth + horizontalDragOffset) : 0

    ZStack {
      ForEach(indices, id: \.self) { index in
        let delta = index - pageIndex
        if let slideMetric = slideMetric(from: metric, offset: delta) {
          metricSlide(for: itemFactory.item(for: slideMetric))
            .frame(maxWidth: .infinity)
            .offset(x: canSlide ? CGFloat(index) * pageWidth : 0)
            // Disable insertion/removal fade on recycled off-screen neighbor slides so rapid double-swipes never fade in mid-slide,
            // while preserving opacity crossfade when Reduce Motion replaces sliding with in-place metric swaps.
            .transition(canSlide ? .identity : .opacity)
            .accessibilityHidden(index != pageIndex)
        }
      }
    }
    .offset(x: stripOffset)
  }

  private func slideMetric(from current: TelemetryMetric, offset: Int) -> TelemetryMetric? {
    if offset == 0 {
      return current
    }
    return Self.steppedMetric(from: current, in: activeMetrics, offset: offset)
  }

  private func metricSlide(for item: MarineTelemetryItem) -> some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      headerLabel(for: item)
        .frame(minHeight: marineTheme.minTouchTarget)

      valueView(for: item)
        .frame(maxWidth: .infinity)
        // Primary, not secondary: `.secondary` over `.regularMaterial` + dimmed map scrim made `"---"` nearly invisible.
        .foregroundStyle(marineTheme.colors.textPrimary)
    }
    .padding(.horizontal, MarineTheme.Spacing.large)
  }

  private func headerLabel(for item: MarineTelemetryItem) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      if item.showsSteerDirection {
        Text(verbatim: "◀")
          .opacity(item.steerDirection == .port ? 1 : 0)
          .accessibilityHidden(true)
      }
      Text(item.label)
      if item.showsSteerDirection {
        Text(verbatim: "▶")
          .opacity(item.steerDirection == .starboard ? 1 : 0)
          .accessibilityHidden(true)
      }
    }
    .marineFont(.spotlightLabel)
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    // Reserve symmetric horizontal space for the top-trailing pin button so large Dynamic Type labels never collide with it.
    .padding(.horizontal, marineTheme.minTouchTarget)
    .foregroundColor(marineTheme.colors.textPrimary)
  }

  private var pinButton: some View {
    // Pin button respects Glove Mode (`minTouchTarget`) so the helmsman can lock the readout open in rough seas.
    Button {
      isPinned.toggle()
    } label: {
      Image(systemName: isPinned ? "pin.fill" : "pin")
        .marineFont(.headline)
        .foregroundColor(isPinned ? marineTheme.colors.accent : marineTheme.colors.textSecondary)
        .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isPinned ? Text("Unpin instrument") : Text("Pin instrument"))
  }

  @ViewBuilder
  private func valueView(for item: MarineTelemetryItem) -> some View {
    // Always render through the same segment layout (wrapping plain values / `"---"` as a single figure segment)
    // so switching between live values and placeholders never swaps structural view branches mid-animation.
    let display = item.displayValue ?? TelemetryDisplayValue(plain: item.value)
    let lastUnitIndex = display.segments.lastIndex(where: \.isUnit)
    HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.small) {
      ForEach(Array(display.segments.enumerated()), id: \.offset) { index, segment in
        if segment.isUnit {
          ZStack(alignment: .leading) {
            if index == lastUnitIndex, let reserved = display.reservedUnit {
              Text(verbatim: reserved).hidden()
            }
            Text(verbatim: segment.text)
          }
          .marineFont(.spotlightUnit)
          .fixedSize()
          .layoutPriority(2)
        } else {
          Text(verbatim: segment.text)
            .marineFont(.spotlightValue)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.spotlightFigureMinScaleFactor)
            .layoutPriority(1)
        }
      }
    }
  }

  private func paginationDots(for current: TelemetryMetric) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      ForEach(activeMetrics) { metric in
        Circle()
          .fill(metric == current ? marineTheme.colors.accent : marineTheme.colors.border)
          .frame(width: MarineTheme.Metrics.paginationDotSize, height: MarineTheme.Metrics.paginationDotSize)
      }
    }
    .accessibilityHidden(true)
  }

  private func swipeGesture(for metric: TelemetryMetric) -> some Gesture {
    // `.global` prevents translation oscillation when vertical swipe-down offsets the card itself.
    let minDistance = marineTheme.isGloveMode ? Self.gloveDragMinimumDistance : Self.dragMinimumDistance
    return DragGesture(minimumDistance: minDistance, coordinateSpace: .global)
      .updating($isGestureActive) { _, state, _ in
        state = true
      }
      .onChanged { value in
        handleDragChanged(value, metric: metric)
      }
      .onEnded { value in
        handleDragEnded(value, metric: metric)
      }
  }

  private func handleDragChanged(_ value: DragGesture.Value, metric: TelemetryMetric) {
    let horizontal = value.translation.width
    let vertical = value.translation.height

    if dragAxis == nil {
      if abs(horizontal) >= abs(vertical) {
        dragAxis = canStep(from: metric) ? .horizontal : .ignored
      } else if vertical > 0 {
        dragAxis = .vertical
      } else {
        // Lock upward drags as ignored so curving sideways later never snaps the carousel mid-gesture.
        dragAxis = .ignored
      }
    }

    guard !reduceMotion else { return }

    switch dragAxis {
    case .horizontal:
      let maxDrag = max(cardWidth, 1)
      horizontalDragOffset = min(maxDrag, max(-maxDrag, horizontal))
    case .vertical:
      verticalDragOffset = max(0, vertical)
    case .ignored, nil:
      break
    }
  }

  private func handleDragEnded(_ value: DragGesture.Value, metric: TelemetryMetric) {
    let activeAxis = dragAxis
    dragAxis = nil
    // Guard against stale gesture end firing right after an external dismiss (e.g. anchor drag alarm).
    guard selectedMetric == metric else { return }

    switch activeAxis {
    case .horizontal:
      commitHorizontalSwipe(
        translation: value.translation.width,
        predictedTranslation: value.predictedEndTranslation.width,
        from: metric
      )

    case .vertical:
      if Self.shouldDismissVertically(
        translation: value.translation.height,
        predictedTranslation: value.predictedEndTranslation.height
      ) {
        dismiss()
      } else {
        withAnimation(settleAnimation) {
          verticalDragOffset = 0
        }
      }

    case .ignored:
      break

    case nil:
      // Fallback for ultra-fast flicks that end before locking an axis.
      let horizontal = value.translation.width
      let vertical = value.translation.height
      if abs(horizontal) >= abs(vertical) {
        commitHorizontalSwipe(
          translation: horizontal,
          predictedTranslation: value.predictedEndTranslation.width,
          from: metric
        )
      } else if Self.shouldDismissVertically(
        translation: vertical,
        predictedTranslation: value.predictedEndTranslation.height
      ) {
        dismiss()
      }
    }
  }

  private func commitHorizontalSwipe(
    translation: CGFloat,
    predictedTranslation: CGFloat,
    from metric: TelemetryMetric
  ) {
    if let step = Self.swipeStep(
      translation: translation,
      predictedTranslation: predictedTranslation,
      pageWidth: cardWidth
    ) {
      stepMetric(from: metric, by: step)
    } else {
      withAnimation(settleAnimation) {
        horizontalDragOffset = 0
      }
    }
  }

  private func stepMetric(from metric: TelemetryMetric, by step: Int) {
    // Prevent a queued gesture or VoiceOver action from re-opening a spotlight dismissed externally.
    guard selectedMetric == metric else { return }
    guard let next = Self.steppedMetric(from: metric, in: activeMetrics, offset: step) else {
      withAnimation(settleAnimation) {
        horizontalDragOffset = 0
      }
      return
    }
    withAnimation(settleAnimation) {
      pageIndex += step
      selectedMetric = next
      horizontalDragOffset = 0
    }
  }

  private func resetOverlayState() {
    isPinned = false
    pageIndex = 0
    horizontalDragOffset = 0
    verticalDragOffset = 0
    dragAxis = nil
  }

  private func dismiss() {
    withAnimation(.easeOut(duration: 0.2)) {
      selectedMetric = nil
    } completion: {
      if selectedMetric == nil {
        resetOverlayState()
      }
    }
  }

  /// Resolves a horizontal drag into a metric step (`+1` next on left swipe, `-1` previous on right swipe)
  /// or `nil` when the drag was too short or flicked back in reverse to cancel.
  static func swipeStep(
    translation: CGFloat,
    predictedTranslation: CGFloat,
    pageWidth: CGFloat
  ) -> Int? {
    guard translation != 0 else { return nil }
    let direction = translation < 0 ? 1 : -1
    let signedDistance = abs(translation)
    let signedPredicted = translation < 0 ? -predictedTranslation : predictedTranslation
    guard signedPredicted >= 0 else { return nil }

    let distanceThreshold = min(
      swipeDistanceThresholdMax,
      max(swipeDistanceThresholdMin, pageWidth * swipeDistanceFraction)
    )
    let velocityThreshold = max(swipeVelocityThresholdMin, pageWidth * swipeVelocityFraction)
    if signedDistance >= distanceThreshold || signedPredicted >= velocityThreshold {
      return direction
    }
    return nil
  }

  /// Returns `true` when a downward drag crossed the distance or flick velocity needed to dismiss.
  static func shouldDismissVertically(
    translation: CGFloat,
    predictedTranslation: CGFloat
  ) -> Bool {
    guard translation > 0, predictedTranslation > 0 else { return false }
    return translation > verticalDismissDistance || predictedTranslation > verticalDismissVelocity
  }

  /// Steps forward (`offset > 0`) or backward (`offset < 0`) through `metrics` with wrap-around.
  /// Returns `nil` when fewer than 2 metrics are available or the current metric is absent.
  static func steppedMetric(
    from current: TelemetryMetric,
    in metrics: [TelemetryMetric],
    offset: Int
  ) -> TelemetryMetric? {
    guard metrics.count > 1, let index = metrics.firstIndex(of: current) else { return nil }
    let count = metrics.count
    let nextIndex = ((index + offset) % count + count) % count
    return metrics[nextIndex]
  }
}

/// Linear auto-dismiss progress bar keyed by countdown cycle identity so each metric switch
/// or cancelled drag reliably restarts from 100% without SwiftUI coalescing `0 -> 1 -> 0`.
private struct SpotlightCountdownBar: View {
  let duration: TimeInterval
  let isActive: Bool
  let accentColor: Color

  @State private var remaining: CGFloat = 1.0

  var body: some View {
    Rectangle()
      .fill(accentColor.opacity(0.6))
      .frame(height: MarineTheme.Metrics.spotlightProgressHeight)
      .scaleEffect(x: remaining, y: 1, anchor: .leading)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .task {
        guard isActive else { return }
        withAnimation(.linear(duration: duration)) {
          remaining = 0.0
        }
      }
  }
}

#if DEBUG
#Preview("Telemetry Spotlight - SOG") {
  @Previewable @State var selected: TelemetryMetric? = .sog
  ZStack {
    Color.blue.opacity(0.2).ignoresSafeArea()
    TelemetrySpotlightOverlay(selectedMetric: $selected)
  }
  .environment(PreferencesService.previewNovice)
}
#endif

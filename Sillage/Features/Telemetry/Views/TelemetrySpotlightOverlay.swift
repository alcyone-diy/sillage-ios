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

  @Binding private var selectedMetric: TelemetryMetric?

  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService: InstrumentDampingService<ContinuousClock>?
  @Environment(ActiveNavigationService.self) private var activeNavigationService: ActiveNavigationService?
  @Environment(ActiveRouteService.self) private var activeRouteService: ActiveRouteService?
  @Environment(PreferencesService.self) private var preferencesService
  @Environment(SecondaryTelemetryViewModel.self) private var secondaryViewModel: SecondaryTelemetryViewModel?
  @Environment(\.locale) private var locale
  @Environment(\.marineTheme) private var marineTheme

  @State private var isPinned: Bool = false
  @State private var progress: CGFloat = 1.0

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

  private struct TimerTrigger: Equatable {
    let metric: TelemetryMetric?
    let isPinned: Bool
  }

  public var body: some View {
    if let metric = selectedMetric {
      let item = itemFactory.item(for: metric)

      ZStack {
        // Light scrim keeps the surrounding chart perceptible while offering an effortless full-screen dismiss target.
        marineTheme.colors.overlay
          .ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture {
            dismiss()
          }

        spotlightCard(for: metric, item: item)
          .padding(.horizontal, MarineTheme.Spacing.large)
          .transition(.scale(scale: 0.92).combined(with: .opacity))
      }
      .sensoryFeedback(.selection, trigger: selectedMetric)
      .task(id: TimerTrigger(metric: metric, isPinned: isPinned)) {
        guard !isPinned else {
          progress = 1.0
          return
        }
        // Restart the linear countdown bar whenever the spotlight opens, switches metric, or is unpinned.
        progress = 1.0
        withAnimation(.linear(duration: Self.autoDismissSeconds)) {
          progress = 0.0
        }
        try? await Task.sleep(for: .seconds(Self.autoDismissSeconds))
        guard !Task.isCancelled else { return }
        dismiss()
      }
    }
  }

  private func spotlightCard(for metric: TelemetryMetric, item: MarineTelemetryItem) -> some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      headerRow(for: item)

      valueView(for: item)
        .frame(maxWidth: .infinity)
        // Primary, not secondary: `.secondary` over `.regularMaterial` + dimmed map scrim made `"---"` nearly invisible.
        .foregroundStyle(marineTheme.colors.textPrimary)

      if activeMetrics.count > 1 {
        paginationDots(for: metric)
      }
    }
    .padding(.horizontal, MarineTheme.Spacing.large)
    .padding(.top, MarineTheme.Spacing.medium)
    .padding(.bottom, MarineTheme.Spacing.large)
    .frame(maxWidth: MarineTheme.Metrics.spotlightCardMaxWidth)
    .overlay(alignment: .bottomLeading) {
      if !isPinned {
        countdownBar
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

  private func headerRow(for item: MarineTelemetryItem) -> some View {
    ZStack {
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
      .foregroundColor(marineTheme.colors.textPrimary)

      HStack {
        Spacer()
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
    }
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

  private var countdownBar: some View {
    Rectangle()
      .fill(marineTheme.colors.accent.opacity(0.6))
      .frame(height: MarineTheme.Metrics.spotlightProgressHeight)
      .scaleEffect(x: progress, y: 1, anchor: .leading)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private func swipeGesture(for metric: TelemetryMetric) -> some Gesture {
    DragGesture(minimumDistance: 24)
      .onEnded { value in
        let horizontal = value.translation.width
        let vertical = value.translation.height
        if abs(horizontal) > abs(vertical), abs(horizontal) > 40 {
          let offset = horizontal < 0 ? 1 : -1
          if let next = Self.steppedMetric(from: metric, in: activeMetrics, offset: offset) {
            withAnimation(.snappy(duration: 0.2)) {
              selectedMetric = next
            }
          }
        } else if vertical > 60, abs(vertical) > abs(horizontal) {
          dismiss()
        }
      }
  }

  private func dismiss() {
    withAnimation(.easeOut(duration: 0.2)) {
      isPinned = false
      selectedMetric = nil
    }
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

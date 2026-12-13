//
//  MeasureToolSheetView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Bottom sheet root content for the 2-point nautical measurement tool.
/// Hosted inside the shared `MapCalloutView` sheet so switching from a callout to Measure Distance
/// transitions seamlessly without dismissing and re-presenting the sheet.
struct MeasureToolSheetView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale

  let measureViewModel: MeasureToolViewModel
  let onCenterOnPin: @MainActor (ActiveMeasurePin) -> Void
  let onHeightChange: @MainActor (CGFloat) -> Void

  var body: some View {
    CalloutMeasuredSheetContainer(onHeightChange: onHeightChange) {
      // 1. Telemetry Section: BRG, RECIPROCAL, RNG
      measureTelemetryBar

      // 2. Contextual Actions: Active Pin Selection (Pin A / Pin B)
      HStack(spacing: MarineTheme.Spacing.small) {
        measurePinButton(title: "Pin A", pin: .start)
        measurePinButton(title: "Pin B", pin: .end)
      }
    }
    .navigationTitle("Measure Distance")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.visible, for: .navigationBar)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        MarineCloseButton {
          measureViewModel.stop()
        }
      }

      CalloutTrailingBalanceToolbarItem()

      ToolbarItem(placement: .principal) {
        CalloutNavigationPrincipalView(
          title: Text("Measure Distance"),
          subtitle: Text("Drag pins or long press chart to reposition")
        )
      }
    }
  }

  // MARK: - Telemetry Bar

  private var measureTelemetryBar: some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      CalloutTelemetryCard(label: "BRG", value: measureViewModel.bearing?.marineBearingFormatted)
      CalloutTelemetryCard(label: "RECIPROCAL", value: measureViewModel.reciprocalBearing?.marineBearingFormatted)
      CalloutTelemetryCard(label: "RNG", value: measureViewModel.distance?.marineContextualDistanceFormatted(locale: locale))
    }
  }

  // MARK: - Pin Selection

  @ViewBuilder
  private func measurePinButton(title: LocalizedStringKey, pin: ActiveMeasurePin) -> some View {
    let isSelected = measureViewModel.activePin == pin
    Button {
      measureViewModel.activePin = pin
      onCenterOnPin(pin)
    } label: {
      HStack(spacing: MarineTheme.Spacing.small) {
        Circle()
          .fill(isSelected ? marineTheme.colors.onPrimary : marineTheme.colors.textSecondary)
          .frame(width: MarineTheme.Metrics.indicatorDotSize, height: MarineTheme.Metrics.indicatorDotSize)
        Text(title)
          .marineFont(.headline)
      }
      .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
      .foregroundStyle(isSelected ? marineTheme.colors.onPrimary : marineTheme.colors.textPrimary)
      .background(
        isSelected ? marineTheme.colors.primary : marineTheme.colors.surfaceBackground,
        in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
      )
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
  }
}

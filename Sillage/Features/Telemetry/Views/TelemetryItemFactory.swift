//
//  TelemetryItemFactory.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Builds live `MarineTelemetryItem` snapshots for a `TelemetryMetric` from the active navigation
/// and instrumentation services. Shared by `VitalTelemetryHUD` and `TelemetrySpotlightOverlay`
/// so both always format values and degraded placeholders (`---`) identically.
@MainActor
struct TelemetryItemFactory {
  let instrumentDampingService: InstrumentDampingService<ContinuousClock>?
  let activeNavigationService: ActiveNavigationService?
  let secondaryViewModel: SecondaryTelemetryViewModel?
  let locale: Locale

  /// Waypoint progress for `WPT`: `n/N` along an active route, `1/1` during a single-waypoint Go To, `nil` when idle.
  private var waypointProgress: TelemetryDisplayValue? {
    guard let activeNavigationService else { return nil }
    switch activeNavigationService.activeNavigation {
    case .route:
      guard let resolved = activeNavigationService.resolvedRoute else { return nil }
      return TelemetryDisplayValue.waypointProgress(target: resolved.targetPosition, total: resolved.pointCount)
    case .goTo:
      return TelemetryDisplayValue.waypointProgress(target: 1, total: 1)
    case nil:
      return nil
    }
  }

  /// Strictly enforces "No Data" formatting ("---") when values are missing.
  func item(for metric: TelemetryMetric) -> MarineTelemetryItem {
    switch metric {
    case .sog:
      let value = instrumentDampingService?.state?.smoothedSOG
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineDisplayValue(locale: locale)
      )

    case .cog:
      let value = instrumentDampingService?.state?.smoothedCOG
      let display = value?.marineBearingDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineBearingFormatted ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .btw:
      let value = activeNavigationService?.bearingToWaypoint
      let display = value?.marineBearingDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineBearingFormatted ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .rng:
      let value = activeNavigationService?.rangeToWaypoint
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineContextualDistanceFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineContextualDistanceDisplayValue(locale: locale)
      )

    case .xte:
      let value = activeNavigationService?.crossTrackError
      let cross = value?.marineCrossTrackDisplay(locale: locale)
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineCrossTrackFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: cross?.value,
        showsSteerDirection: true, steerDirection: cross?.direction
      )

    case .ttg:
      let value = activeNavigationService?.timeToGo
      let display = value?.marineTimeToGoDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineTimeToGoFormatted ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .wpt:
      let display = waypointProgress
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display?.plainText ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .battery:
      let batteryItem = secondaryViewModel?.items.first(where: { $0.id == "BATTERY" })
      let string = batteryItem?.value ?? "---"
      let isPlaceholder = batteryItem?.isPlaceholder ?? true
      return MarineTelemetryItem(id: metric.id, label: metric.label, value: string, isPlaceholder: isPlaceholder)
    }
  }
}

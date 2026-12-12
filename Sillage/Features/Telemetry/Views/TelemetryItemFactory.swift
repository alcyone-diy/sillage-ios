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
  let activeRouteService: ActiveRouteService?
  let secondaryViewModel: SecondaryTelemetryViewModel?
  let locale: Locale

  /// The route being sailed drives BTW / RNG / XTE / TTG; otherwise the Go To leg does (only one is ever active).
  private var isRouteActive: Bool {
    activeRouteService?.activeRoute != nil
  }

  private var bearingToWaypoint: Measurement<UnitAngle>? {
    isRouteActive ? activeRouteService?.bearingToWaypoint : activeNavigationService?.bearingToWaypoint
  }

  private var rangeToWaypoint: Measurement<UnitLength>? {
    isRouteActive ? activeRouteService?.rangeToWaypoint : activeNavigationService?.rangeToWaypoint
  }

  private var crossTrackError: Measurement<UnitLength>? {
    isRouteActive ? activeRouteService?.crossTrackError : activeNavigationService?.crossTrackError
  }

  private var timeToGo: Measurement<UnitDuration>? {
    isRouteActive ? activeRouteService?.timeToGo : activeNavigationService?.timeToGo
  }

  /// Waypoint progress for `WPT`: `n/N` along an active route, `1/1` during a single-waypoint Go To, `nil` when idle.
  private var waypointProgress: TelemetryDisplayValue? {
    if let resolved = activeRouteService?.resolved {
      return TelemetryDisplayValue.waypointProgress(target: resolved.targetPosition, total: resolved.pointCount)
    }
    if activeNavigationService?.activeLeg != nil {
      return TelemetryDisplayValue.waypointProgress(target: 1, total: 1)
    }
    return nil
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
      let value = bearingToWaypoint
      let display = value?.marineBearingDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineBearingFormatted ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .rng:
      let value = rangeToWaypoint
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineContextualDistanceFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineContextualDistanceDisplayValue(locale: locale)
      )

    case .xte:
      let value = crossTrackError
      let cross = value?.marineCrossTrackDisplay(locale: locale)
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineCrossTrackFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: cross?.value,
        showsSteerDirection: true, steerDirection: cross?.direction
      )

    case .ttg:
      let value = timeToGo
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

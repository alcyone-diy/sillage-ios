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

  /// Joins figure and unit segments with a space in a single formatting pass so VoiceOver and Large Content Viewer
  /// stay strictly aligned with what the HUD cell displays (including abbreviated `1.2k NM` beyond 999 NM).
  static func spacedText(from display: TelemetryDisplayValue) -> String {
    display.segments.map(\.text).joined(separator: " ")
  }

  /// Formats TTG display segments into a readable plain string (`"1h 05m"`, `"2m 05s"`, `"13h"`, `"5d"`)
  /// without running a second formatting pass. Intentionally matches the HUD cell's coarse safety-rounded-up
  /// forms from 10 h upward (`"13h"`, `"5d"`) so visual and VoiceOver / Large Content Viewer readouts never diverge.
  static func timeToGoText(from display: TelemetryDisplayValue) -> String {
    if display.segments.count == 4 {
      return "\(display.segments[0].text)\(display.segments[1].text) \(display.segments[2].text)\(display.segments[3].text)"
    }
    return display.plainText
  }

  /// Strictly enforces "No Data" formatting ("---") when values are missing.
  func item(for metric: TelemetryMetric) -> MarineTelemetryItem {
    switch metric {
    case .sog:
      let display = instrumentDampingService?.state?.liveSpeedOverGround?.marineDisplayValue(locale: locale)
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display.map(Self.spacedText(from:)) ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .cog:
      let display = instrumentDampingService?.state?.liveCourseOverGround?.marineBearingDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display?.plainText ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .btw:
      let display = activeNavigationService?.bearingToWaypoint?.marineBearingDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display?.plainText ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .rng:
      let display = activeNavigationService?.rangeToWaypoint?.marineContextualDistanceDisplayValue(locale: locale)
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display.map(Self.spacedText(from:)) ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .xte:
      let cross = activeNavigationService?.crossTrackError?.marineCrossTrackDisplay(locale: locale)
      let text: String
      if let cross {
        let magnitude = Self.spacedText(from: cross.value)
        switch cross.direction {
        case .port:
          text = "◀ \(magnitude)"
        case .starboard:
          text = "▶ \(magnitude)"
        case nil:
          text = magnitude
        }
      } else {
        text = "---"
      }
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: text,
        isPlaceholder: cross == nil, displayValue: cross?.value,
        showsSteerDirection: true, steerDirection: cross?.direction
      )

    case .ttg:
      let display = activeNavigationService?.timeToGo?.marineTimeToGoDisplayValue
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display.map(Self.timeToGoText(from:)) ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .wpt:
      let display = waypointProgress
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display?.plainText ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .battery:
      let batteryItem = secondaryViewModel?.batteryItem
      let string = batteryItem?.value ?? "---"
      let isPlaceholder = batteryItem?.isPlaceholder ?? true
      return MarineTelemetryItem(id: metric.id, label: metric.label, value: string, isPlaceholder: isPlaceholder)
    }
  }
}

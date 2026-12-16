//
//  AnchorLiveActivityFormatters.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Shared distance formatting helpers for the anchor Live Activity and Widget Extension.
///
/// Kept under a scoped namespace (rather than extending `Measurement<UnitLength>` with
/// `marineAnchorDistanceFormatted`) to avoid symbol ambiguity in the main app target,
/// which defines its own `MarineFormatters` without importing `ActivityKit`.
public enum AnchorLiveActivityFormatters {
  /// Formats an optional short anchor distance strictly in meters (`.metric`) or feet
  /// (`.us`, `.uk`), locking `usage: .asProvided` with 0 decimal places so Foundation never
  /// scales down to centimeters, inches, or yards. Returns `"—"` when unavailable or invalid.
  /// Matches `MarineFormatters.marineAnchorDistanceFormatted`.
  public static func anchorDistance(
    _ measurement: Measurement<UnitLength>?,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    formatAnchorDistance(measurement, locale: locale, omitsGrouping: false)
  }

  /// Compact variant omitting thousands grouping separators (e.g., `"1600 ft"` instead of
  /// `"1,600 ft"`) so four-digit imperial distances fit inside tight Dynamic Island compact slots.
  public static func compactAnchorDistance(
    _ measurement: Measurement<UnitLength>?,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    formatAnchorDistance(measurement, locale: locale, omitsGrouping: true)
  }

  /// Formats a GNSS fix timestamp as a static 24-hour marine clock (`"HH:mm"`, e.g. `"03:14"`).
  /// Used during calm watch and Always-On Display so the Live Activity does not wake every second.
  public static func fixTime(
    _ date: Date,
    timeZone: TimeZone = .autoupdatingCurrent,
    calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    let style = Date.VerbatimFormatStyle(
      format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      timeZone: timeZone,
      calendar: calendar
    )
    return date.formatted(style)
  }

  private static func formatAnchorDistance(
    _ measurement: Measurement<UnitLength>?,
    locale: Locale,
    omitsGrouping: Bool
  ) -> String {
    guard let measurement else {
      return "—"
    }
    let meters = measurement.converted(to: .meters).value
    guard meters.isFinite, meters >= 0 else {
      return "—"
    }
    // Normalize IEEE-754 negative zero so formatted output never reads "-0 m".
    let normalized = meters == 0 ? Measurement<UnitLength>(value: 0, unit: .meters) : measurement
    let isMetric = locale.measurementSystem == .metric
    let targetUnit: UnitLength = isMetric ? .meters : .feet
    let numberStyle: FloatingPointFormatStyle<Double> = omitsGrouping
      ? .number.precision(.fractionLength(0)).grouping(.never)
      : .number.precision(.fractionLength(0))
    return normalized.converted(to: targetUnit).formatted(
      .measurement(
        width: .abbreviated,
        usage: .asProvided,
        numberFormatStyle: numberStyle
      ).locale(locale)
    )
  }

  /// Formats distance over swing radius (e.g., `"18 m / 35 m"` or `"— / 35 m"`).
  /// A non-positive or missing radius renders as `"—"` rather than `"0 m"`.
  public static func distanceOverRadius(
    distance: Measurement<UnitLength>?,
    radius: Measurement<UnitLength>?,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let distanceText = anchorDistance(distance, locale: locale)
    let radiusText: String
    if let radius {
      let radiusMeters = radius.converted(to: .meters).value
      radiusText = (radiusMeters.isFinite && radiusMeters > 0)
        ? anchorDistance(radius, locale: locale)
        : "—"
    } else {
      radiusText = "—"
    }
    return "\(distanceText) / \(radiusText)"
  }

  /// Formats horizontal GPS accuracy with a `±` prefix (e.g., `"±4 m"`), returning `nil`
  /// when unavailable or invalid.
  public static func gpsAccuracy(
    _ accuracy: Measurement<UnitLength>?,
    locale: Locale = .autoupdatingCurrent
  ) -> String? {
    guard let accuracy else {
      return nil
    }
    let meters = accuracy.converted(to: .meters).value
    guard meters.isFinite, meters >= 0 else {
      return nil
    }
    return "±\(anchorDistance(accuracy, locale: locale))"
  }
}

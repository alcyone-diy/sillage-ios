//
//  TelemetryDisplayValue.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Direction the helmsman must steer to get back on the route line.
public enum SteerDirection: Sendable, Equatable {
  case port
  case starboard
}

/// A telemetry value split into figures and unit symbols, so the UI can draw the unit smaller
/// on the same baseline (HUD option B) without ever slicing a formatted string.
public struct TelemetryDisplayValue: Sendable, Equatable {
  public struct Segment: Sendable, Equatable {
    public let text: String
    public let isUnit: Bool

    public init(text: String, isUnit: Bool) {
      self.text = text
      self.isUnit = isUnit
    }
  }

  public let segments: [Segment]
  /// Widest unit this value can switch to. The UI reserves its width so the figures never move
  /// when the unit changes (e.g. `m` to `NM` at the short-distance threshold).
  public let reservedUnit: String?

  public init(segments: [Segment], reservedUnit: String? = nil) {
    self.segments = segments
    self.reservedUnit = reservedUnit
  }

  /// Plain text, as a single figure segment without unit (e.g. "215°", "85%").
  public init(plain text: String) {
    self.init(segments: [Segment(text: text, isUnit: false)])
  }

  /// Waypoint progress along an active route (e.g. `[2][/3]`) or a single-waypoint Go To leg (`[1][/1]`):
  /// the active 1-based waypoint index is drawn at full figure size while `/total` uses unit size on the baseline,
  /// keeping two-digit legs (`22/25`) comfortable inside an 88 pt HUD cell.
  /// Returns `nil` when either bound is invalid (`target < 1`, `total < 1`, or `target > total`).
  public static func waypointProgress(target: Int, total: Int) -> TelemetryDisplayValue? {
    guard target >= 1, total >= 1, target <= total else { return nil }
    return TelemetryDisplayValue(segments: [
      Segment(text: String(target), isUnit: false),
      Segment(text: "/\(total)", isUnit: true)
    ])
  }

  /// Flat string, used for logs, tests and accessibility.
  public var plainText: String {
    segments.map(\.text).joined()
  }
}

/// Cross-track error: magnitude plus the steering direction, kept apart so the arrow lives in the HUD header.
public struct TelemetryCrossTrack: Sendable, Equatable {
  /// `nil` when the error is below the technical zero threshold.
  public let direction: SteerDirection?
  public let value: TelemetryDisplayValue
}

// MARK: - Segment extraction

extension Measurement {
  /// Formats with `.attributed` and keeps the value / unit tags Foundation puts on each run,
  /// so the result follows the locale (decimal separator, unit symbol) with no string slicing.
  fileprivate static func displaySegments(
    from attributed: AttributedString
  ) -> [TelemetryDisplayValue.Segment] {
    var segments: [TelemetryDisplayValue.Segment] = []
    for run in attributed.runs {
      let text = String(attributed[run.range].characters)
      let component = run[AttributeScopes.FoundationAttributes.MeasurementAttribute.self]
      switch component {
      case .unit:
        segments.append(.init(text: text, isUnit: true))
      case .value:
        // Merge "6", ",", "4" into one figure segment.
        if let last = segments.last, !last.isUnit {
          segments[segments.count - 1] = .init(text: last.text + text, isUnit: false)
        } else {
          segments.append(.init(text: text, isUnit: false))
        }
      default:
        // Separator between figure and unit: the UI spaces them itself.
        continue
      }
    }
    return segments
  }
}

extension Measurement where UnitType == UnitSpeed {
  /// Speed in knots with one decimal, as figure + unit segments.
  public func marineDisplayValue(locale: Locale = .autoupdatingCurrent) -> TelemetryDisplayValue {
    let attributed = converted(to: .marineKnots).formatted(
      .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1)))
        .locale(locale)
        .attributed
    )
    return TelemetryDisplayValue(segments: Self.displaySegments(from: attributed))
  }
}

extension Measurement where UnitType == UnitLength {
  /// Same rule as `marineContextualDistanceFormatted`, split in figure + unit, with `NM` reserved.
  public func marineContextualDistanceDisplayValue(locale: Locale = .autoupdatingCurrent) -> TelemetryDisplayValue {
    let isShort = converted(to: .meters) < MarineFormatters.shortDistanceThreshold
    let reserved = UnitLength.marineNauticalMiles.symbol
    if isShort {
      let target: UnitLength = locale.measurementSystem == .metric ? .meters : .feet
      let attributed = converted(to: target).formatted(
        .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
          .locale(locale)
          .attributed
      )
      return TelemetryDisplayValue(segments: Self.displaySegments(from: attributed), reservedUnit: reserved)
    }
    return nauticalMilesDisplayValue(locale: locale)
  }

  /// Nautical miles with the same dynamic precision as `marineNauticalMilesFormatted`.
  public func nauticalMilesDisplayValue(locale: Locale = .autoupdatingCurrent) -> TelemetryDisplayValue {
    let nm = converted(to: .marineNauticalMiles)
    let magnitude = abs(nm.value)
    // Past 999 NM, 4 digits would not fit a HUD cell at full size: show thousands ("1,2k").
    // Precision below 100 NM is meaningless at that range. Rounded first so 999.6 never reads "1000".
    if magnitude.rounded() >= 1000 {
      let thousands = Measurement(value: nm.value / 1000, unit: UnitLength.marineNauticalMiles)
      var segments = Self.displaySegments(
        from: thousands.formatted(
          .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1)))
            .locale(locale)
            .attributed
        )
      )
      if let figure = segments.firstIndex(where: { !$0.isUnit }) {
        segments[figure] = .init(text: segments[figure].text + "k", isUnit: false)
      }
      return TelemetryDisplayValue(segments: segments, reservedUnit: UnitLength.marineNauticalMiles.symbol)
    }
    let fractionDigits = magnitude < 10.0 ? 2 : (magnitude < 100.0 ? 1 : 0)
    let attributed = nm.formatted(
      .measurement(
        width: .abbreviated,
        usage: .asProvided,
        numberFormatStyle: .number.precision(.fractionLength(fractionDigits))
      )
      .locale(locale)
      .attributed
    )
    return TelemetryDisplayValue(
      segments: Self.displaySegments(from: attributed),
      reservedUnit: UnitLength.marineNauticalMiles.symbol
    )
  }

  /// Cross-track error. `crossTrackError > 0` means the vessel is to starboard of the route,
  /// so the correction is to steer to port (`◀`). The arrow is not part of the figures.
  public func marineCrossTrackDisplay(locale: Locale = .autoupdatingCurrent) -> TelemetryCrossTrack {
    let value = converted(to: .marineNauticalMiles).value
    let magnitude = Measurement(value: abs(value), unit: UnitLength.marineNauticalMiles)
    let direction: SteerDirection?
    if value > 0.0001 {
      direction = .port
    } else if value < -0.0001 {
      direction = .starboard
    } else {
      direction = nil
    }
    return TelemetryCrossTrack(direction: direction, value: magnitude.nauticalMilesDisplayValue(locale: locale))
  }
}

extension Measurement where UnitType == UnitAngle {
  /// Bearing with the degree sign glued to the figures (no separate unit).
  /// `nil` when the angle is not finite.
  public var marineBearingDisplayValue: TelemetryDisplayValue? {
    guard normalizedDegrees.isFinite else { return nil }
    return TelemetryDisplayValue(plain: marineBearingFormatted)
  }
}

extension Measurement where UnitType == UnitDuration {
  /// Time to go as `[1][h] [34][m]` segments, hours only from 10 h (`[12][h]`),
  /// days from 100 h (`[4][d]`). `nil` outside the range `marineTimeToGoFormatted` accepts.
  public var marineTimeToGoDisplayValue: TelemetryDisplayValue? {
    let seconds = converted(to: .seconds).value
    let limit = 100 * 3600
    guard seconds.isFinite, seconds >= 0, seconds < Double(1000 * 86_400) else { return nil }
    let total = Int(seconds.rounded())
    // Coarse forms round up: an arrival announced too early is the dangerous error (e.g. racing nightfall).
    let hoursRoundedUp = (total + 3599) / 3600
    if total >= limit || (total >= 10 * 3600 && hoursRoundedUp >= 100) {
      return TelemetryDisplayValue(segments: [
        .init(text: String((total + 86_399) / 86_400), isUnit: false), .init(text: "d", isUnit: true)
      ])
    }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    // Same units as `marineTimeToGoFormatted`: explicit, so "1:30" is never ambiguous.
    // From 10 h, minutes are noise on a passage ETA and the widest case ("99h 59m") would not fit a HUD cell.
    if hours >= 10 {
      return TelemetryDisplayValue(segments: [
        .init(text: String(hoursRoundedUp), isUnit: false), .init(text: "h", isUnit: true)
      ])
    }
    if hours > 0 {
      return TelemetryDisplayValue(segments: [
        .init(text: String(hours), isUnit: false), .init(text: "h", isUnit: true),
        .init(text: String(format: "%02d", minutes), isUnit: false), .init(text: "m", isUnit: true)
      ])
    }
    return TelemetryDisplayValue(segments: [
      .init(text: String(minutes), isUnit: false), .init(text: "m", isUnit: true),
      .init(text: String(format: "%02d", total % 60), isUnit: false), .init(text: "s", isUnit: true)
    ])
  }
}

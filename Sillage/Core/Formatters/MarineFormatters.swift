//
//  MarineFormatters.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

public struct MarineFormatters {
  /// The global boundary threshold (0.1 NM / 185.2 meters) between short distances
  /// (formatted using iOS system units) and long distances (formatted in nautical miles).
  public static let shortDistanceThreshold = Measurement<UnitLength>(value: 185.2, unit: .meters)
}

extension Duration {
  public var marineFormatted: String {
    return self.formatted(
      .units(
        allowed: [.days, .hours, .minutes],
        width: .abbreviated
      )
    )
  }
}

// MARK: - Maritime Units

extension UnitLength {
  /// Standard marine nautical miles unit with symbol "NM".
  public static let marineNauticalMiles = UnitLength(
    symbol: "NM",
    converter: UnitConverterLinear(coefficient: 1852.0)
  )
}

extension UnitSpeed {
  /// Standard marine knots unit with symbol "kts".
  public static let marineKnots = UnitSpeed(
    symbol: "kts",
    converter: UnitConverterLinear(coefficient: 1852.0 / 3600.0)
  )
}

extension UnitArea {
  /// Standard marine square nautical miles unit with symbol "NM²".
  public static let marineSquareNauticalMiles = UnitArea(
    symbol: "NM²",
    converter: UnitConverterLinear(coefficient: 3429904.0) // 1852.0 * 1852.0
  )

  /// Convenience alias for backward compatibility.
  public static let squareNauticalMiles = marineSquareNauticalMiles
}

extension Measurement where UnitType == UnitLength {
  /// Base formatter: formats strictly in Nautical Miles with dynamic precision based on magnitude.
  public func marineNauticalMilesFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    let nm = self.converted(to: .marineNauticalMiles)
    let magnitude = abs(nm.value)
    
    let fractionDigits: Int
    if magnitude < 10.0 {
      fractionDigits = 2
    } else if magnitude < 100.0 {
      fractionDigits = 1
    } else {
      fractionDigits = 0
    }
    
    return nm.formatted(
      .measurement(
        width: .abbreviated,
        usage: .asProvided,
        numberFormatStyle: .number.precision(.fractionLength(fractionDigits))
      ).locale(locale)
    )
  }

  public var marineNauticalMilesFormatted: String {
    marineNauticalMilesFormatted()
  }
  
  /// Formats a distance measurement for marine contextual displays.
  /// If the distance is below `MarineFormatters.shortDistanceThreshold` (0.1 NM / 185.2m), formats using the user's iOS measurement system settings (meters or feet).
  /// Otherwise, formats in nautical miles (NM).
  ///
  /// - Note: Technical Rationale: To prevent Foundation's `usage: .general` from scaling short distances down to sub-units (centimeters or inches),
  ///   we explicitly inspect `locale.measurementSystem`. If metric, we convert to `.meters`; otherwise (covering `.us` and `.uk`) to `.feet`.
  ///   We then format using `usage: .asProvided` with 0 decimal places, strictly locking the minimum display unit to `m` or `ft`.
  public func marineContextualDistanceFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    if self.converted(to: .meters) < MarineFormatters.shortDistanceThreshold {
      return marineAnchorDistanceFormatted(locale: locale)
    } else {
      return self.marineNauticalMilesFormatted(locale: locale)
    }
  }
  
  /// Technical Design Choice: Dynamic Anchor Distance Formatting
  /// Formats short distance measurements strictly according to the user's measurement system preference.
  /// Maps `.metric` -> `.meters`, and explicitly maps non-metric systems (`.us`, `.uk`) -> `.feet`.
  /// Locks display format to `.asProvided` with 0 decimal places to prevent Foundation from scaling
  /// down to sub-units like centimeters, inches, or yards.
  public func marineAnchorDistanceFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    let isMetric = locale.measurementSystem == .metric
    let targetUnit: UnitLength = isMetric ? .meters : .feet
    return self.converted(to: targetUnit).formatted(
      .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))).locale(locale)
    )
  }
  
  /// Formats a cross-track error measurement in nautical miles (NM) with 2 decimal places (e.g. "0.02 NM").
  public func marineCrossTrackFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    let value = self.converted(to: .marineNauticalMiles).value
    let absMeasurement = Measurement(value: abs(value), unit: UnitLength.marineNauticalMiles)
    let formattedMagnitude = absMeasurement.marineNauticalMilesFormatted(locale: locale)
    
    // Seuil de tolérance pour le zéro technique (0.0001 NM)
    if value > 0.0001 {
      return "◀ \(formattedMagnitude)"
    } else if value < -0.0001 {
      return "▶ \(formattedMagnitude)"
    } else {
      return formattedMagnitude
    }
  }

  public var marineCrossTrackFormatted: String {
    marineCrossTrackFormatted()
  }
}

extension Float {
  /// Formats a 0.0...1.0 fraction as a percentage string (e.g. 0.85 -> "85%").
  public var marinePercentageFormatted: String {
    let percentage = Int((self * 100).rounded())
    return "\(percentage)%"
  }
}

extension Measurement where UnitType == UnitSpeed {
  public func marineFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    self.converted(to: .marineKnots).formatted(
      .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))).locale(locale)
    )
  }

  public var marineFormatted: String {
    marineFormatted()
  }
}

extension Measurement where UnitType == UnitAngle {
  public func marineFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    self.converted(to: .degrees).formatted(
      .measurement(width: .narrow, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(6))).locale(locale)
    )
  }

  public var marineFormatted: String {
    marineFormatted()
  }

  /// Returns the normalized angle value in degrees clamped strictly to [0, 360).
  public var normalizedDegrees: Double {
    let degrees = self.converted(to: .degrees).value
    return (degrees.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
  }

  /// Formats compass bearings and course angles as a 3-digit normalized degree string (e.g. "045°" or "180°").
  public var marineBearingFormatted: String {
    let normalized = normalizedDegrees
    guard normalized.isFinite else {
      return "---"
    }
    let rounded = Int(normalized.rounded()) % 360
    return String(format: "%03d°", rounded)
  }

  /// Formats magnetic declination with degree symbol and cardinal direction (e.g. "1.5° W", "2.3° E", "0.0°").
  public var marineDeclinationFormatted: String {
    let degrees = self.converted(to: .degrees).value
    guard degrees.isFinite else {
      return "---"
    }
    let roundedTenths = (abs(degrees) * 10.0).rounded()
    guard roundedTenths.isFinite else {
      return "---"
    }
    if roundedTenths == 0 {
      return "0.0°"
    }
    let formattedNum = String(format: "%.1f°", roundedTenths / 10.0)
    return degrees > 0 ? "\(formattedNum) E" : "\(formattedNum) W"
  }

  /// Formats a concise conversion instruction between True and Magnetic bearings for UI section footers.
  public var marineDeclinationConversionFooter: String {
    let degrees = self.converted(to: .degrees).value
    let absVal = abs(degrees)
    if absVal < 0.05 {
      return String(localized: "No significant variation between True and Magnetic bearings.")
    }
    let formattedAngle = String(format: "%.1f°", absVal)
    if degrees > 0 {
      return String(localized: "True to Magnetic: subtract \(formattedAngle) • Magnetic to True: add \(formattedAngle)")
    } else {
      return String(localized: "True to Magnetic: add \(formattedAngle) • Magnetic to True: subtract \(formattedAngle)")
    }
  }
}

// MARK: - Date Formatting

extension Date {
  /// Formats time with abbreviated timezone according to user locale and timezone (e.g. "11:50 CET" or "11:50 UTC").
  public func marineTimeWithTimeZoneFormatted(
    timeZone: TimeZone = .current,
    locale: Locale = .current
  ) -> String {
    let format = Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute()
    let timeStr = self.formatted(format)
    if let abbreviation = timeZone.abbreviation(for: self) {
      return "\(timeStr) \(abbreviation)"
    } else {
      return timeStr
    }
  }

  /// Formats an ephemeris event time with timezone and optional calendar day offset suffix ("+1d" / "-1d")
  /// relative to `referenceDate` in `timeZone`.
  public func marineEphemerisTimeFormatted(
    relativeTo referenceDate: Date,
    timeZone: TimeZone = .current,
    locale: Locale = .current
  ) -> String {
    let base = self.marineTimeWithTimeZoneFormatted(timeZone: timeZone, locale: locale)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let refDay = calendar.startOfDay(for: referenceDate)
    let eventDay = calendar.startOfDay(for: self)
    let dayDiff = calendar.dateComponents([.day], from: refDay, to: eventDay).day ?? 0
    if dayDiff > 0 {
      return "\(base) +\(dayDiff)d"
    } else if dayDiff < 0 {
      return "\(base) \(dayDiff)d"
    }
    return base
  }
}

extension Measurement where UnitType == UnitDuration {
  /// Time to go with explicit units, so "1:30" can never be read as minutes or hours: `2m 05s` under an hour,
  /// `2h 05m` beyond, days rounded up from 100 h (`5d`). `---` from 1000 days, where it carries no navigational meaning.
  public var marineTimeToGoFormatted: String {
    let seconds = converted(to: .seconds).value
    let limit = 100 * 3600
    // Bounded before the conversion: `Int(_:)` traps on a huge finite value (e.g. a near-zero VMG gives ~1e20 s).
    guard seconds.isFinite, seconds >= 0, seconds < Double(1000 * 86_400) else { return "---" }
    // Rounded before comparing: 359 999.6 s must not slip through as "100h 00m".
    let total = Int(seconds.rounded())
    if total >= limit {
      // Rounded up: never announce an earlier arrival than computed.
      return String(format: "%dd", (total + 86_399) / 86_400)
    }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    if hours > 0 {
      return String(format: "%dh %02dm", hours, minutes)
    }
    return String(format: "%dm %02ds", minutes, total % 60)
  }
}

extension Measurement where UnitType == UnitArea {
  public func marineFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    self.converted(to: .marineSquareNauticalMiles).formatted(
      .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))).locale(locale)
    )
  }

  public var marineFormatted: String {
    marineFormatted()
  }
}

extension FormatStyle where Self == Measurement<UnitLength>.FormatStyle {
  /// Standardized format style for anchor distance measurements in meters (e.g. "50 m").
  public static var anchorDistance: Measurement<UnitLength>.FormatStyle {
    .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
  }
}

extension BinaryInteger {
  /// Formats a byte count into a human-readable file size string (e.g. "500 bytes", "25 kB", "15.4 MB", "3.2 GB").
  public func marineFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    guard self >= 0 else {
      return "---"
    }
    let bytes = Int64(clamping: self)
    return bytes.formatted(.byteCount(style: .file).locale(locale))
  }

  public var marineFormatted: String {
    marineFormatted()
  }
}

extension Measurement where UnitType == UnitInformationStorage {
  /// Formats an information storage measurement into a human-readable file size string (e.g. "500 bytes", "25 kB", "15.4 MB", "3.2 GB").
  public func marineFormatted(locale: Locale = .autoupdatingCurrent) -> String {
    let rawBytes = self.converted(to: .bytes).value.rounded()
    guard rawBytes.isFinite, rawBytes >= 0 else {
      return "---"
    }
    let clampedBytes: Int64 = rawBytes >= Double(Int64.max) ? Int64.max : Int64(rawBytes)
    return clampedBytes.marineFormatted(locale: locale)
  }

  public var marineFormatted: String {
    marineFormatted()
  }
}


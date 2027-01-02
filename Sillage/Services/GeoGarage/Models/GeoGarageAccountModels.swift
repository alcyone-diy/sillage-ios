//
//  GeoGarageAccountModels.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Response payload from GET /api/account/settings.
nonisolated struct GeoGarageSettingsResponse: Codable, Sendable {
  /// Unique customer account identifier from GeoGarage.
  /// Used to reconstruct the SQLCipher decryption key: `customerID + sharedSecret`.
  let customerID: String
  let layers: [GeoGarageLayer]

  enum CodingKeys: String, CodingKey {
    case customerID = "customer_id"
    case layers
  }
}

nonisolated struct GeoGarageLayer: Codable, Identifiable, Sendable {
  var id: String { layer }

  let layer: String
  let brandName: String
  let versionDate: String
  let validUntil: String

  enum CodingKeys: String, CodingKey {
    case layer
    case brandName = "brand_name"
    case versionDate = "version_date"
    case validUntil = "valid_until"
  }

  /// Formats `versionDate` for display as a localized calendar date.
  ///
  /// Supports ISO-8601 date-only strings (`YYYY-MM-DD`) and naive timestamps without an explicit
  /// timezone (`YYYY-MM-DD[T ]HH:MM:SS(.f+)?`), both kept in GMT so the calendar day never shifts
  /// across time zones, as well as full ISO-8601 timestamps with an explicit timezone (`Z`,
  /// `±HH:MM`, `±HHMM`, or `±HH`, with `T` or space separator and optional fractional seconds),
  /// converted into `timeZone`.
  /// Returns `nil` when `versionDate` is empty or whitespace-only, and falls back to the trimmed
  /// raw string for unrecognized or invalid non-empty server formats.
  func formattedVersionDate(
    locale: Locale = .autoupdatingCurrent,
    timeZone: TimeZone = .autoupdatingCurrent
  ) -> String? {
    let trimmed = versionDate.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard let parsed = Self.parseVersionDate(trimmed) else { return trimmed }

    let displayTimeZone = parsed.hasExplicitTimeZone ? timeZone : .gmt
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = displayTimeZone
    let outputStyle = Date.FormatStyle(
      date: .abbreviated,
      time: .omitted,
      locale: locale,
      calendar: calendar,
      timeZone: displayTimeZone
    )
    return parsed.date.formatted(outputStyle)
  }

  private struct ParsedVersionDate {
    let date: Date
    let hasExplicitTimeZone: Bool
  }

  /// Strictly parses an entire ISO-8601 date or timestamp string into a validated Gregorian `Date`.
  ///
  /// Why: `Date.ISO8601FormatStyle` and `ISO8601DateFormatter` perform prefix matching (letting a
  /// date-only style swallow full timestamps and silently dropping trailing text) and roll over
  /// invalid calendar dates or clock values (e.g. `2026-02-30` → March 2).
  private static func parseVersionDate(_ raw: String) -> ParsedVersionDate? {
    let pattern = #/^(?<year>[0-9]{4})-(?<month>[0-9]{2})-(?<day>[0-9]{2})(?:[Tt ](?<hour>[0-9]{2}):(?<minute>[0-9]{2}):(?<second>[0-9]{2})(?:\.[0-9]+)?(?:(?<utc>[Zz])|(?<offsetSign>[+-])(?<offsetHours>[0-9]{2})(?::?(?<offsetMinutes>[0-9]{2}))?)?)?$/#
    guard let match = raw.wholeMatch(of: pattern),
          let year = Int(match.output.year),
          let month = Int(match.output.month),
          let day = Int(match.output.day) else {
      return nil
    }

    guard let hourText = match.output.hour,
          let minuteText = match.output.minute,
          let secondText = match.output.second else {
      guard let date = makeValidatedDate(year: year, month: month, day: day, timeZone: .gmt) else {
        return nil
      }
      return ParsedVersionDate(date: date, hasExplicitTimeZone: false)
    }

    guard let hour = Int(hourText),
          let minute = Int(minuteText),
          let second = Int(secondText) else {
      return nil
    }

    let sourceTimeZone: TimeZone
    let hasExplicitTimeZone: Bool
    if match.output.utc != nil {
      sourceTimeZone = .gmt
      hasExplicitTimeZone = true
    } else if let sign = match.output.offsetSign, let offsetHourText = match.output.offsetHours {
      guard let offsetHours = Int(offsetHourText) else { return nil }
      let offsetMinutes: Int
      if let offsetMinuteText = match.output.offsetMinutes {
        guard let parsedMinutes = Int(offsetMinuteText) else { return nil }
        offsetMinutes = parsedMinutes
      } else {
        offsetMinutes = 0
      }
      guard (0...23).contains(offsetHours), (0...59).contains(offsetMinutes) else {
        return nil
      }
      let offsetSeconds = (offsetHours * 3600 + offsetMinutes * 60) * (sign == "-" ? -1 : 1)
      guard let parsedTimeZone = TimeZone(secondsFromGMT: offsetSeconds) else {
        return nil
      }
      sourceTimeZone = parsedTimeZone
      hasExplicitTimeZone = true
    } else {
      // Naive timestamp without timezone: keep the calendar day in GMT so it does not shift across time zones.
      sourceTimeZone = .gmt
      hasExplicitTimeZone = false
    }

    guard let date = makeValidatedDate(
      year: year,
      month: month,
      day: day,
      hour: hour,
      minute: minute,
      second: second,
      timeZone: sourceTimeZone
    ) else {
      return nil
    }
    return ParsedVersionDate(date: date, hasExplicitTimeZone: hasExplicitTimeZone)
  }

  private static func makeValidatedDate(
    year: Int,
    month: Int,
    day: Int,
    hour: Int = 0,
    minute: Int = 0,
    second: Int = 0,
    timeZone: TimeZone
  ) -> Date? {
    guard (1...9999).contains(year),
          (1...12).contains(month),
          (1...31).contains(day),
          (0...23).contains(hour),
          (0...59).contains(minute),
          (0...59).contains(second) else {
      return nil
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = DateComponents(
      calendar: calendar,
      timeZone: timeZone,
      year: year,
      month: month,
      day: day,
      hour: hour,
      minute: minute,
      second: second
    )
    guard components.isValidDate(in: calendar),
          let date = calendar.date(from: components) else {
      return nil
    }
    return date
  }
}

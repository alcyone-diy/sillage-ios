//
//  CoordinateParser.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation

/// Validation errors raised when structured coordinate fields cannot produce a valid axis value.
public enum CoordinateValidationError: LocalizedError, Equatable, Sendable {
  case incomplete
  case invalidNumber
  case degreesOutOfRange(max: Int)
  case minutesOutOfRange
  case secondsOutOfRange
  case exceedsMaximum(max: Int)

  public var errorDescription: String? {
    switch self {
    case .incomplete:
      return String(
        localized: "Enter all coordinate fields.",
        comment: "Validation error when one or more coordinate input fields are empty"
      )
    case .invalidNumber:
      return String(
        localized: "Enter a valid number.",
        comment: "Validation error when a coordinate input field is not a valid number"
      )
    case .degreesOutOfRange(let max):
      return String(
        localized: "Degrees must be between 0 and \(max).",
        comment: "Validation error when degrees exceed the allowed latitude or longitude range"
      )
    case .minutesOutOfRange:
      return String(
        localized: "Minutes must be less than 60.",
        comment: "Validation error when arcminutes are negative or 60 or greater"
      )
    case .secondsOutOfRange:
      return String(
        localized: "Seconds must be less than 60.",
        comment: "Validation error when arcseconds are negative or 60 or greater"
      )
    case .exceedsMaximum(let max):
      return String(
        localized: "Value cannot exceed \(max)°.",
        comment: "Validation error when combined degrees, minutes, and seconds exceed 90° or 180°"
      )
    }
  }
}

/// Result of parsing a freeform coordinate string (Smart Paste).
public struct ParsedCoordinate: Equatable, Sendable {
  public let coordinate: CLLocationCoordinate2D
  public let detectedFormat: CoordinateFormat

  public init(coordinate: CLLocationCoordinate2D, detectedFormat: CoordinateFormat) {
    self.coordinate = coordinate
    self.detectedFormat = detectedFormat
  }
}

/// Stateless parser for structured coordinate editing (DDM, DMS, DD) and freeform Smart Paste.
public enum CoordinateParser {

  // MARK: - Structured Axis Parsing

  /// Parses a single axis entered in Degrees & Decimal Minutes (`D° M.m'`).
  public static func parseDDMAxis(
    degreesText: String,
    minutesText: String,
    hemisphere: CoordinateHemisphere,
    axis: CoordinateAxis
  ) throws(CoordinateValidationError) -> CLLocationDegrees {
    guard hemisphere.axis == axis else {
      throw .invalidNumber
    }

    let trimmedDegrees = degreesText.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedMinutes = minutesText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDegrees.isEmpty, !trimmedMinutes.isEmpty else {
      throw .incomplete
    }

    let degrees = try parseStructuredInteger(trimmedDegrees, outOfRangeError: .degreesOutOfRange(max: axis.maxDegrees))
    guard (0...axis.maxDegrees).contains(degrees) else {
      throw .degreesOutOfRange(max: axis.maxDegrees)
    }

    let minutes = try parseStructuredDecimal(trimmedMinutes, outOfRangeError: .minutesOutOfRange)
    guard minutes.isFinite, minutes >= 0.0, minutes < 60.0 else {
      throw .minutesOutOfRange
    }

    // Reject 90° 00.0001' or 180° 00.0001' explicitly even when Double addition could round to the bound.
    if degrees == axis.maxDegrees && minutes > 0.0 {
      throw .exceedsMaximum(max: axis.maxDegrees)
    }

    let magnitude = Double(degrees) + (minutes / 60.0)
    guard magnitude.isFinite, magnitude <= Double(axis.maxDegrees) else {
      throw .exceedsMaximum(max: axis.maxDegrees)
    }

    return applySign(magnitude, hemisphere: hemisphere)
  }

  /// Parses a single axis entered in Degrees, Minutes & Seconds (`D° M' S"`).
  public static func parseDMSAxis(
    degreesText: String,
    minutesText: String,
    secondsText: String,
    hemisphere: CoordinateHemisphere,
    axis: CoordinateAxis
  ) throws(CoordinateValidationError) -> CLLocationDegrees {
    guard hemisphere.axis == axis else {
      throw .invalidNumber
    }

    let trimmedDegrees = degreesText.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedMinutes = minutesText.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSeconds = secondsText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDegrees.isEmpty, !trimmedMinutes.isEmpty, !trimmedSeconds.isEmpty else {
      throw .incomplete
    }

    let degrees = try parseStructuredInteger(trimmedDegrees, outOfRangeError: .degreesOutOfRange(max: axis.maxDegrees))
    guard (0...axis.maxDegrees).contains(degrees) else {
      throw .degreesOutOfRange(max: axis.maxDegrees)
    }

    let minutes = try parseStructuredInteger(trimmedMinutes, outOfRangeError: .minutesOutOfRange)
    guard (0..<60).contains(minutes) else {
      throw .minutesOutOfRange
    }

    let seconds = try parseStructuredDecimal(trimmedSeconds, outOfRangeError: .secondsOutOfRange)
    guard seconds.isFinite, seconds >= 0.0, seconds < 60.0 else {
      throw .secondsOutOfRange
    }

    if degrees == axis.maxDegrees && (minutes > 0 || seconds > 0.0) {
      throw .exceedsMaximum(max: axis.maxDegrees)
    }

    let magnitude = Double(degrees) + (Double(minutes) / 60.0) + (seconds / 3_600.0)
    guard magnitude.isFinite, magnitude <= Double(axis.maxDegrees) else {
      throw .exceedsMaximum(max: axis.maxDegrees)
    }

    return applySign(magnitude, hemisphere: hemisphere)
  }

  /// Parses a single axis entered in Decimal Degrees (`D.d°`).
  public static func parseDDAxis(
    degreesText: String,
    hemisphere: CoordinateHemisphere,
    axis: CoordinateAxis
  ) throws(CoordinateValidationError) -> CLLocationDegrees {
    guard hemisphere.axis == axis else {
      throw .invalidNumber
    }

    let trimmedDegrees = degreesText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDegrees.isEmpty else {
      throw .incomplete
    }

    let magnitude = try parseStructuredDecimal(trimmedDegrees, outOfRangeError: .degreesOutOfRange(max: axis.maxDegrees))
    guard magnitude.isFinite, magnitude >= 0.0, magnitude <= Double(axis.maxDegrees) else {
      throw .degreesOutOfRange(max: axis.maxDegrees)
    }

    return applySign(magnitude, hemisphere: hemisphere)
  }

  /// Combines validated latitude and longitude values and verifies them with `CLLocationCoordinate2DIsValid`.
  public static func coordinate(
    latitude: CLLocationDegrees,
    longitude: CLLocationDegrees
  ) -> CLLocationCoordinate2D? {
    let candidate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    return CLLocationCoordinate2DIsValid(candidate) ? candidate : nil
  }

  // MARK: - Freeform Smart Paste Parsing

  /// Parses a clipboard/freeform coordinate pair in DDM, DMS, or DD notation.
  ///
  /// Accepts English (`N/S/E/W`) and French (`O` for West) cardinals in prefix or suffix position,
  /// `.` or `,` decimal separators, and typographic primes (`′`, `″`, `’`, `”`).
  /// Returns `nil` for any ambiguous, malformed, or out-of-bounds input.
  public static func parseFreeform(_ text: String) -> ParsedCoordinate? {
    let normalized = normalizeFreeformText(text)
    guard !normalized.isEmpty, normalized.count <= 256 else {
      return nil
    }

    guard let (rawFirst, rawSecond) = splitFreeformAxes(normalized) else {
      return nil
    }

    guard let first = parseFreeformAxis(rawFirst),
          let second = parseFreeformAxis(rawSecond) else {
      return nil
    }

    // Reject mixed notations (e.g. DDM latitude paired with DMS longitude) as ambiguous.
    guard first.format == second.format else {
      return nil
    }

    // Require symmetric degree symbols in DD so a truncated single-axis DDM string
    // (`46° 08.268`) is never misinterpreted as a DD lat/lon pair (`46.0° N, 8.268° E`).
    if first.format == .dd && first.hasDegreeSymbol != second.hasDegreeSymbol {
      return nil
    }

    let latAxis: FreeformAxis
    let lonAxis: FreeformAxis

    switch (first.explicitAxis, second.explicitAxis) {
    case (.latitude?, .longitude?):
      latAxis = first
      lonAxis = second
    case (.longitude?, .latitude?):
      latAxis = second
      lonAxis = first
    case (nil, nil):
      latAxis = first
      lonAxis = second
    default:
      // Reject duplicate axes (N + S, E + W) or half-labeled pairs as ambiguous.
      return nil
    }

    guard let latitude = resolveFreeformAxisValue(latAxis, axis: .latitude),
          let longitude = resolveFreeformAxisValue(lonAxis, axis: .longitude),
          let coordinate = coordinate(latitude: latitude, longitude: longitude) else {
      return nil
    }

    return ParsedCoordinate(coordinate: coordinate, detectedFormat: first.format)
  }

  // MARK: - Structured Numeric Helpers

  private static func parseStructuredInteger(
    _ text: String,
    outOfRangeError: CoordinateValidationError
  ) throws(CoordinateValidationError) -> Int {
    guard !text.isEmpty else {
      throw .incomplete
    }

    let isNegative = text.hasPrefix("-")
    let digitsSlice = isNegative ? text.dropFirst() : text[...]
    guard !digitsSlice.isEmpty, digitsSlice.allSatisfy(\.isASCIIDigit) else {
      throw .invalidNumber
    }

    if isNegative {
      throw outOfRangeError
    }

    guard let value = Int(digitsSlice) else {
      throw outOfRangeError
    }

    return value
  }

  private static func parseStructuredDecimal(
    _ text: String,
    outOfRangeError: CoordinateValidationError
  ) throws(CoordinateValidationError) -> Double {
    guard !text.isEmpty else {
      throw .incomplete
    }

    let isNegative = text.hasPrefix("-")
    let body = isNegative ? text.dropFirst() : text[...]
    guard !body.isEmpty else {
      throw .invalidNumber
    }

    var normalized = String()
    normalized.reserveCapacity(body.count)
    var digitCount = 0
    var separatorCount = 0

    for ch in body {
      if ch.isASCIIDigit {
        digitCount += 1
        normalized.append(ch)
      } else if ch == "." || ch == "," {
        separatorCount += 1
        if separatorCount > 1 {
          throw .invalidNumber
        }
        normalized.append(".")
      } else {
        throw .invalidNumber
      }
    }

    guard digitCount > 0 else {
      throw .invalidNumber
    }

    if isNegative {
      throw outOfRangeError
    }

    guard let value = Double(normalized), value.isFinite else {
      throw outOfRangeError
    }

    return value
  }

  private static func applySign(_ magnitude: Double, hemisphere: CoordinateHemisphere) -> CLLocationDegrees {
    magnitude == 0.0 ? 0.0 : magnitude * hemisphere.sign
  }

  // MARK: - Freeform Normalization & Splitting

  private static func normalizeFreeformText(_ text: String) -> String {
    var result = text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      // Normalize single-prime variants before converting doubled apostrophes so iOS Smart Punctuation (`’’`) becomes `"`.
      .replacingOccurrences(of: "′", with: "'")
      .replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: "‘", with: "'")
      .replacingOccurrences(of: "`", with: "'")
      .replacingOccurrences(of: "''", with: "\"")
      .replacingOccurrences(of: "″", with: "\"")
      .replacingOccurrences(of: "”", with: "\"")
      .replacingOccurrences(of: "“", with: "\"")
      .replacingOccurrences(of: "º", with: "°")
      .replacingOccurrences(of: "˚", with: "°")
      .replacingOccurrences(of: "−", with: "-")
      .replacingOccurrences(of: "–", with: "-")
      .replacingOccurrences(of: "\u{00A0}", with: " ")
      .replacingOccurrences(of: "\u{202F}", with: " ")
      .replacingOccurrences(of: "\u{2009}", with: " ")
      .replacingOccurrences(of: "\t", with: " ")

    result = result.trimmingCharacters(in: .whitespacesAndNewlines)
    return result
  }

  private static func splitFreeformAxes(_ text: String) -> (String, String)? {
    // 1. Multiline pair (e.g. copied from two stacked rows, optionally with a trailing separator on line 1).
    if text.contains("\n") {
      var lines = text
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      guard lines.count == 2 else { return nil }

      if let last = lines[0].last, last == "," || last == ";" || last == "/" {
        let stripped = String(lines[0].dropLast()).trimmingCharacters(in: .whitespaces)
        guard let newLast = stripped.last, newLast != ",", newLast != ";", newLast != "/" else {
          return nil
        }
        lines[0] = stripped
      }
      return (!lines[0].isEmpty && !lines[1].isEmpty) ? (lines[0], lines[1]) : nil
    }

    // 2. Explicit unambiguous pair separators (`/`, `;`, `|`).
    for separator in [Character("/"), Character(";"), Character("|")] {
      let indices = text.indices.filter { text[$0] == separator }
      if !indices.isEmpty {
        guard indices.count == 1, let splitIndex = indices.first else {
          return nil
        }
        let first = text[..<splitIndex].trimmingCharacters(in: .whitespaces)
        let second = text[text.index(after: splitIndex)...].trimmingCharacters(in: .whitespaces)
        return (!first.isEmpty && !second.isEmpty) ? (first, second) : nil
      }
    }

    // 3. Pair-separating comma (distinguished from French decimal commas like `08,268`).
    let pairCommaIndices = text.indices.filter { index in
      text[index] == "," && !isDecimalComma(at: index, in: text)
    }
    if !pairCommaIndices.isEmpty {
      guard pairCommaIndices.count == 1, let splitIndex = pairCommaIndices.first else {
        return nil
      }
      let first = text[..<splitIndex].trimmingCharacters(in: .whitespaces)
      let second = text[text.index(after: splitIndex)...].trimmingCharacters(in: .whitespaces)
      return (!first.isEmpty && !second.isEmpty) ? (first, second) : nil
    }

    // 4. Cardinal-delimited pair with no punctuation separator (e.g. `N46 08.268 W001 10.752` or `46°08,268'N 1°10,752'O`).
    let letterIndices = text.indices.filter { text[$0].isLetter }
    if !letterIndices.isEmpty {
      guard letterIndices.count == 2,
            letterIndices.allSatisfy({ hemisphere(forCardinal: text[$0]) != nil }) else {
        return nil
      }
      let firstIdx = letterIndices[0]
      let secondIdx = letterIndices[1]
      let lastIdx = text.index(before: text.endIndex)

      if firstIdx != text.startIndex && secondIdx == lastIdx {
        // Suffix cardinals: split right after the first cardinal.
        let afterFirst = text.index(after: firstIdx)
        let first = text[..<afterFirst].trimmingCharacters(in: .whitespaces)
        let second = text[afterFirst...].trimmingCharacters(in: .whitespaces)
        return (!first.isEmpty && !second.isEmpty) ? (first, second) : nil
      } else if firstIdx == text.startIndex && secondIdx != lastIdx {
        // Prefix cardinals: split right before the second cardinal.
        let first = text[..<secondIdx].trimmingCharacters(in: .whitespaces)
        let second = text[secondIdx...].trimmingCharacters(in: .whitespaces)
        return (!first.isEmpty && !second.isEmpty) ? (first, second) : nil
      } else {
        return nil
      }
    }

    // 5. Whitespace-separated pair with no cardinals (e.g. `46.13780 -1.17920` or `46° 08.268' -1° 10.752'`).
    let tokens = text.split(separator: " ", omittingEmptySubsequences: true)
    if tokens.count == 2 {
      return (String(tokens[0]), String(tokens[1]))
    }
    if (tokens.count == 4 || tokens.count == 6) && text.contains("°") {
      let half = tokens.count / 2
      let first = tokens[..<half].joined(separator: " ")
      let second = tokens[half...].joined(separator: " ")
      return (first, second)
    }

    return nil
  }

  /// Determines whether a comma acts as a decimal separator inside a number (`08,268`)
  /// rather than separating latitude from longitude (`46.13780, -1.17920` or `46.13780,1.17920`).
  private static func isDecimalComma(at index: String.Index, in text: String) -> Bool {
    // If `.` is already used anywhere in the string, commas cannot act as decimal separators
    // (prevents mixed triplets like `46.13,12,34` from parsing as `(46.13, 12.34)`).
    guard !text.contains(".") else { return false }
    guard index > text.startIndex else { return false }
    let nextIndex = text.index(after: index)
    guard nextIndex < text.endIndex else { return false }

    let prevIndex = text.index(before: index)
    return text[prevIndex].isASCIIDigit && text[nextIndex].isASCIIDigit
  }

  // MARK: - Single Freeform Axis Parsing

  private struct FreeformAxis {
    let format: CoordinateFormat
    let explicitAxis: CoordinateAxis?
    let hasDegreeSymbol: Bool
    let sign: Double
    let degrees: Double
    let minutes: Double
    let seconds: Double
  }

  private struct FreeformNumberToken {
    let value: Double
    let isIntegerText: Bool
    let unit: Character?
  }

  private static func parseFreeformAxis(_ raw: String) -> FreeformAxis? {
    var body = raw.trimmingCharacters(in: .whitespaces)
    guard !body.isEmpty else { return nil }

    // 1. Extract optional prefix or suffix cardinal (never both).
    var cardinalHemisphere: CoordinateHemisphere?
    if let first = body.first, let hemisphere = hemisphere(forCardinal: first) {
      cardinalHemisphere = hemisphere
      body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
    if let last = body.last, let hemisphere = hemisphere(forCardinal: last) {
      guard cardinalHemisphere == nil else { return nil }
      cardinalHemisphere = hemisphere
      body = String(body.dropLast()).trimmingCharacters(in: .whitespaces)
    }
    guard !body.isEmpty else { return nil }

    // Reject any remaining letters anywhere inside the axis body.
    guard !body.contains(where: \.isLetter) else { return nil }

    // 2. Extract optional leading sign (forbidden alongside a cardinal letter).
    let sign: Double
    if let first = body.first, first == "+" || first == "-" {
      guard cardinalHemisphere == nil else { return nil }
      sign = first == "-" ? -1.0 : 1.0
      body = String(body.dropFirst())
      guard let next = body.first, next.isASCIIDigit || next == "." || next == "," else {
        return nil
      }
    } else {
      sign = cardinalHemisphere?.sign ?? 1.0
    }

    // 3. Tokenize numeric components with optional `°`, `'`, `"` units.
    guard let components = tokenizeFreeformAxisBody(body) else {
      return nil
    }

    let hasCardinal = cardinalHemisphere != nil
    let explicitAxis = cardinalHemisphere?.axis

    switch components.count {
    case 1:
      let deg = components[0]
      guard deg.unit == nil || deg.unit == "°" else { return nil }
      return FreeformAxis(
        format: .dd,
        explicitAxis: explicitAxis,
        hasDegreeSymbol: deg.unit == "°",
        sign: sign,
        degrees: deg.value,
        minutes: 0.0,
        seconds: 0.0
      )

    case 2:
      let deg = components[0]
      let min = components[1]
      let validUnits: Bool
      switch (deg.unit, min.unit) {
      case ("°", "'"), ("°", nil), (nil, "'"):
        validUnits = true
      case (nil, nil):
        validUnits = hasCardinal
      default:
        validUnits = false
      }
      guard validUnits, deg.isIntegerText, min.value < 60.0 else { return nil }
      return FreeformAxis(
        format: .ddm,
        explicitAxis: explicitAxis,
        hasDegreeSymbol: deg.unit == "°",
        sign: sign,
        degrees: deg.value,
        minutes: min.value,
        seconds: 0.0
      )

    case 3:
      let deg = components[0]
      let min = components[1]
      let sec = components[2]
      let validUnits: Bool
      switch (deg.unit, min.unit, sec.unit) {
      case ("°", "'", "\""), ("°", "'", nil):
        validUnits = true
      case (nil, nil, nil):
        validUnits = hasCardinal
      default:
        validUnits = false
      }
      guard validUnits, deg.isIntegerText, min.isIntegerText, min.value < 60.0, sec.value < 60.0 else {
        return nil
      }
      return FreeformAxis(
        format: .dms,
        explicitAxis: explicitAxis,
        hasDegreeSymbol: deg.unit == "°",
        sign: sign,
        degrees: deg.value,
        minutes: min.value,
        seconds: sec.value
      )

    default:
      return nil
    }
  }

  private static func tokenizeFreeformAxisBody(_ body: String) -> [FreeformNumberToken]? {
    var tokens: [FreeformNumberToken] = []
    var index = body.startIndex

    while index < body.endIndex {
      while index < body.endIndex && body[index] == " " {
        index = body.index(after: index)
      }
      guard index < body.endIndex else { break }

      // Each component must begin with a digit or decimal separator.
      var numberBuffer = String()
      var digitCount = 0
      var separatorCount = 0

      while index < body.endIndex {
        let ch = body[index]
        if ch.isASCIIDigit {
          digitCount += 1
          numberBuffer.append(ch)
          index = body.index(after: index)
        } else if ch == "." || ch == "," {
          separatorCount += 1
          if separatorCount > 1 { return nil }
          numberBuffer.append(".")
          index = body.index(after: index)
        } else {
          break
        }
      }

      guard digitCount > 0, let value = Double(numberBuffer), value.isFinite, value >= 0.0 else {
        return nil
      }

      // Allow optional whitespace before a unit marker (`°`, `'`, `"`).
      var lookahead = index
      while lookahead < body.endIndex && body[lookahead] == " " {
        lookahead = body.index(after: lookahead)
      }

      var unit: Character?
      if lookahead < body.endIndex {
        let ch = body[lookahead]
        if ch == "°" || ch == "'" || ch == "\"" {
          unit = ch
          index = body.index(after: lookahead)
        } else if ch != " " && !ch.isASCIIDigit && ch != "." && ch != "," {
          return nil
        }
      }

      tokens.append(
        FreeformNumberToken(
          value: value,
          isIntegerText: separatorCount == 0,
          unit: unit
        )
      )

      if tokens.count > 3 {
        return nil
      }
    }

    return tokens.isEmpty ? nil : tokens
  }

  private static func resolveFreeformAxisValue(
    _ parsed: FreeformAxis,
    axis: CoordinateAxis
  ) -> CLLocationDegrees? {
    let maxDegrees = Double(axis.maxDegrees)
    guard parsed.degrees.isFinite, parsed.degrees >= 0.0, parsed.degrees <= maxDegrees else {
      return nil
    }

    if parsed.degrees == maxDegrees && (parsed.minutes > 0.0 || parsed.seconds > 0.0) {
      return nil
    }

    let magnitude = parsed.degrees + (parsed.minutes / 60.0) + (parsed.seconds / 3_600.0)
    guard magnitude.isFinite, magnitude <= maxDegrees else {
      return nil
    }

    return magnitude == 0.0 ? 0.0 : magnitude * parsed.sign
  }

  private static func hemisphere(forCardinal character: Character) -> CoordinateHemisphere? {
    switch character.uppercased() {
    case "N": return .north
    case "S": return .south
    case "E": return .east
    case "W", "O": return .west
    default: return nil
    }
  }
}

private extension Character {
  var isASCIIDigit: Bool {
    guard let ascii = asciiValue else { return false }
    return ascii >= 48 && ascii <= 57
  }
}

//
//  CoordinateFormat.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation

/// Supported geographic coordinate notation formats for display and input.
public enum CoordinateFormat: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  /// Degrees and decimal minutes (e.g. `46° 08.268' N`). Standard marine default.
  case ddm
  /// Degrees, minutes, and decimal seconds (e.g. `46° 08' 16.1" N`).
  case dms
  /// Decimal degrees (e.g. `46.13780° N`).
  case dd

  public var id: String { rawValue }

  /// Compact notation pattern for segmented pickers and compact labels.
  public var shortPattern: String {
    switch self {
    case .ddm:
      return "D° M.m'"
    case .dms:
      return "D° M' S\""
    case .dd:
      return "D.d°"
    }
  }

  /// Localized full format name for accessibility labels and settings.
  public var localizedName: String {
    switch self {
    case .ddm:
      return String(localized: "Degrees and decimal minutes", comment: "Coordinate format full name")
    case .dms:
      return String(localized: "Degrees, minutes, and seconds", comment: "Coordinate format full name")
    case .dd:
      return String(localized: "Decimal degrees", comment: "Coordinate format full name")
    }
  }

  /// Representative latitude example rendered in this format.
  public var exampleLatitude: String {
    let north = CoordinateHemisphere.north.localizedSymbol
    switch self {
    case .ddm:
      return "46° 08.268' \(north)"
    case .dms:
      return "46° 08' 16.1\" \(north)"
    case .dd:
      return "46.13780° \(north)"
    }
  }

  /// Localized footer hint showing an example for the active format.
  public var exampleFooter: String {
    String(
      localized: "Example: \(exampleLatitude)",
      comment: "Footer example showing a formatted coordinate for the selected input format"
    )
  }
}

/// Geographic coordinate axis with its valid degree bounds and hemisphere options.
public enum CoordinateAxis: String, CaseIterable, Identifiable, Hashable, Sendable {
  case latitude
  case longitude

  public var id: String { rawValue }

  /// Maximum absolute degree magnitude permitted on this axis (`90` for latitude, `180` for longitude).
  public var maxDegrees: Int {
    switch self {
    case .latitude: return 90
    case .longitude: return 180
    }
  }

  /// Zero-padded degree width used in DDM and DMS marine display (`2` for latitude, `3` for longitude).
  public var degreeDigitWidth: Int {
    switch self {
    case .latitude: return 2
    case .longitude: return 3
    }
  }

  /// Hemispheres selectable for this axis in standard nautical order (`N/S`, `W/E`).
  public var validHemispheres: [CoordinateHemisphere] {
    switch self {
    case .latitude: return [.north, .south]
    case .longitude: return [.west, .east]
    }
  }

  /// Returns the canonical hemisphere for a signed degree value (`0.0` maps to `.north` / `.east`).
  public func defaultHemisphere(for degrees: CLLocationDegrees) -> CoordinateHemisphere {
    switch self {
    case .latitude:
      return degrees >= 0 ? .north : .south
    case .longitude:
      return degrees >= 0 ? .east : .west
    }
  }
}

/// Cardinal hemisphere associated with a latitude or longitude axis.
public enum CoordinateHemisphere: String, CaseIterable, Identifiable, Hashable, Sendable {
  case north = "N"
  case south = "S"
  case east = "E"
  case west = "W"

  public var id: String { rawValue }

  /// Axis governed by this hemisphere.
  public var axis: CoordinateAxis {
    switch self {
    case .north, .south: return .latitude
    case .east, .west: return .longitude
    }
  }

  /// Opposite cardinal hemisphere on the same axis (`N` ↔ `S`, `E` ↔ `W`).
  public var opposite: CoordinateHemisphere {
    switch self {
    case .north: return .south
    case .south: return .north
    case .east: return .west
    case .west: return .east
    }
  }

  /// Signed multiplier applied when recomposing decimal degrees (`+1` for N/E, `-1` for S/W).
  public var sign: Double {
    switch self {
    case .north, .east: return 1.0
    case .south, .west: return -1.0
    }
  }

  /// Localized single-letter cardinal symbol matching `CoordinateFormatStyle`.
  /// Why `W` in French: follows SHOM/IHO nautical charting convention to avoid visual confusion between `O` and zero (`0`).
  public var localizedSymbol: String {
    switch self {
    case .north: return String(localized: "N", comment: "North cardinal point")
    case .south: return String(localized: "S", comment: "South cardinal point")
    case .east: return String(localized: "E", comment: "East cardinal point")
    case .west: return String(localized: "W", comment: "West cardinal point")
    }
  }

  /// Localized full cardinal name for accessibility.
  public var localizedName: String {
    switch self {
    case .north: return String(localized: "North", comment: "North hemisphere name")
    case .south: return String(localized: "South", comment: "South hemisphere name")
    case .east: return String(localized: "East", comment: "East hemisphere name")
    case .west: return String(localized: "West", comment: "West hemisphere name")
    }
  }
}

/// Structured Degrees & Decimal Minutes (`D° M.m'`) decomposition for one axis.
public struct DDMAxisComponents: Equatable, Hashable, Sendable {
  public let hemisphere: CoordinateHemisphere
  public let degrees: Int
  public let minutes: Double

  public init?(hemisphere: CoordinateHemisphere, degrees: Int, minutes: Double) {
    let maxDegrees = hemisphere.axis.maxDegrees
    guard (0...maxDegrees).contains(degrees),
          minutes.isFinite,
          minutes >= 0.0,
          minutes < 60.0,
          !(degrees == maxDegrees && minutes > 0.0) else {
      return nil
    }

    // Carry thousandth-minute rounding overflow (e.g. 59.9997') into degrees so formattedMinutes never emits "60.000".
    let roundedThousandths = Int((minutes * 1_000.0).rounded())
    if roundedThousandths >= 60_000 {
      let carriedDegrees = degrees + 1
      guard carriedDegrees <= maxDegrees else { return nil }
      self.hemisphere = hemisphere
      self.degrees = carriedDegrees
      self.minutes = 0.0
    } else {
      self.hemisphere = hemisphere
      self.degrees = degrees
      self.minutes = minutes
    }
  }

  /// Decomposes signed decimal degrees into DDM rounded to thousandths of an arcminute.
  ///
  /// Uses scaled integer rounding before splitting so `59.9997'` carries cleanly into `+1° 00.000'`
  /// rather than formatting as an invalid `60.000'` minute value.
  public init?(decimalDegrees: CLLocationDegrees, axis: CoordinateAxis) {
    guard decimalDegrees.isFinite, abs(decimalDegrees) <= Double(axis.maxDegrees) else {
      return nil
    }
    let hemisphere = axis.defaultHemisphere(for: decimalDegrees)
    let totalThousandths = Int((abs(decimalDegrees) * 60_000.0).rounded())
    let degrees = totalThousandths / 60_000
    let minuteThousandths = totalThousandths % 60_000

    self.hemisphere = hemisphere
    self.degrees = degrees
    self.minutes = Double(minuteThousandths) / 1_000.0
  }

  /// Recomposes the components into signed decimal degrees, avoiding `-0.0`.
  public var decimalDegrees: CLLocationDegrees {
    let magnitude = Double(degrees) + (minutes / 60.0)
    return magnitude == 0 ? 0.0 : magnitude * hemisphere.sign
  }

  /// Locale-independent zero-padded minutes string (`"08.268"`).
  public var formattedMinutes: String {
    let totalThousandths = Int((minutes * 1_000.0).rounded())
    let wholeMinutes = totalThousandths / 1_000
    let fracMinutes = totalThousandths % 1_000
    return String(format: "%02d.%03d", wholeMinutes, fracMinutes)
  }
}

/// Structured Degrees, Minutes & Seconds (`D° M' S"`) decomposition for one axis.
public struct DMSAxisComponents: Equatable, Hashable, Sendable {
  public let hemisphere: CoordinateHemisphere
  public let degrees: Int
  public let minutes: Int
  public let seconds: Double

  public init?(hemisphere: CoordinateHemisphere, degrees: Int, minutes: Int, seconds: Double) {
    let maxDegrees = hemisphere.axis.maxDegrees
    guard (0...maxDegrees).contains(degrees),
          (0..<60).contains(minutes),
          seconds.isFinite,
          seconds >= 0.0,
          seconds < 60.0,
          !(degrees == maxDegrees && (minutes > 0 || seconds > 0.0)) else {
      return nil
    }

    // Carry tenth-second rounding overflow (e.g. 59.96") into minutes/degrees so formattedSeconds never emits "60.0".
    let roundedTenths = Int((seconds * 10.0).rounded())
    if roundedTenths >= 600 {
      var carriedDegrees = degrees
      var carriedMinutes = minutes + 1
      if carriedMinutes >= 60 {
        carriedMinutes = 0
        carriedDegrees += 1
      }
      guard carriedDegrees <= maxDegrees else { return nil }
      self.hemisphere = hemisphere
      self.degrees = carriedDegrees
      self.minutes = carriedMinutes
      self.seconds = 0.0
    } else {
      self.hemisphere = hemisphere
      self.degrees = degrees
      self.minutes = minutes
      self.seconds = seconds
    }
  }

  /// Decomposes signed decimal degrees into DMS rounded to tenths of an arcsecond.
  ///
  /// Uses scaled integer rounding before splitting so `59.96"` carries into `+1' 00.0"`
  /// and `59' 59.96"` carries into `+1° 00' 00.0"`.
  public init?(decimalDegrees: CLLocationDegrees, axis: CoordinateAxis) {
    guard decimalDegrees.isFinite, abs(decimalDegrees) <= Double(axis.maxDegrees) else {
      return nil
    }
    let hemisphere = axis.defaultHemisphere(for: decimalDegrees)
    let totalTenthsOfSecond = Int((abs(decimalDegrees) * 36_000.0).rounded())
    let degrees = totalTenthsOfSecond / 36_000
    let remainingTenths = totalTenthsOfSecond % 36_000
    let minutes = remainingTenths / 600
    let secondTenths = remainingTenths % 600

    self.hemisphere = hemisphere
    self.degrees = degrees
    self.minutes = minutes
    self.seconds = Double(secondTenths) / 10.0
  }

  /// Recomposes the components into signed decimal degrees, avoiding `-0.0`.
  public var decimalDegrees: CLLocationDegrees {
    let magnitude = Double(degrees) + (Double(minutes) / 60.0) + (seconds / 3_600.0)
    return magnitude == 0 ? 0.0 : magnitude * hemisphere.sign
  }

  /// Locale-independent zero-padded minutes string (`"08"`).
  public var formattedMinutes: String {
    String(format: "%02d", minutes)
  }

  /// Locale-independent zero-padded seconds string (`"16.1"`).
  public var formattedSeconds: String {
    let totalTenths = Int((seconds * 10.0).rounded())
    let wholeSeconds = totalTenths / 10
    let fracSeconds = totalTenths % 10
    return String(format: "%02d.%01d", wholeSeconds, fracSeconds)
  }
}

/// Structured Decimal Degrees (`D.d°`) decomposition for one axis.
public struct DDAxisComponents: Equatable, Hashable, Sendable {
  public let hemisphere: CoordinateHemisphere
  public let degrees: Double

  public init?(hemisphere: CoordinateHemisphere, degrees: Double) {
    guard degrees.isFinite,
          degrees >= 0.0,
          degrees <= Double(hemisphere.axis.maxDegrees) else {
      return nil
    }
    self.hemisphere = hemisphere
    self.degrees = degrees
  }

  /// Decomposes signed decimal degrees rounded to 5 decimal places (~1.1 m at the equator).
  public init?(decimalDegrees: CLLocationDegrees, axis: CoordinateAxis) {
    guard decimalDegrees.isFinite, abs(decimalDegrees) <= Double(axis.maxDegrees) else {
      return nil
    }
    let hemisphere = axis.defaultHemisphere(for: decimalDegrees)
    let totalHundredThousandths = Int((abs(decimalDegrees) * 100_000.0).rounded())

    self.hemisphere = hemisphere
    self.degrees = Double(totalHundredThousandths) / 100_000.0
  }

  /// Recomposes the components into signed decimal degrees, avoiding `-0.0`.
  public var decimalDegrees: CLLocationDegrees {
    degrees == 0 ? 0.0 : degrees * hemisphere.sign
  }

  /// Locale-independent 5-decimal degrees string (`"46.13780"`).
  public var formattedDegrees: String {
    let totalHundredThousandths = Int((degrees * 100_000.0).rounded())
    let intPart = totalHundredThousandths / 100_000
    let fracPart = totalHundredThousandths % 100_000
    return String(format: "%d.%05d", intPart, fracPart)
  }
}

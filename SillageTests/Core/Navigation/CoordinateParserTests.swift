//
//  CoordinateParserTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Coordinate Format & Parser Tests")
struct CoordinateParserTests {

  // MARK: - Decomposition & Recomposition

  @Test("Decomposes and recomposes DDM across all four hemispheres, origin, poles, and anti-meridian")
  func ddmDecompositionAndRecomposition() throws {
    // 46° 08.268' N = 46.1378, 001° 10.752' W = -1.1792
    let latNW = try #require(DDMAxisComponents(decimalDegrees: 46.1378, axis: .latitude))
    #expect(latNW.hemisphere == .north)
    #expect(latNW.degrees == 46)
    #expect(abs(latNW.minutes - 8.268) < 1e-9)
    #expect(latNW.formattedMinutes == "08.268")
    #expect(abs(latNW.decimalDegrees - 46.1378) < 1e-9)

    let lonNW = try #require(DDMAxisComponents(decimalDegrees: -1.1792, axis: .longitude))
    #expect(lonNW.hemisphere == .west)
    #expect(lonNW.degrees == 1)
    #expect(abs(lonNW.minutes - 10.752) < 1e-9)
    #expect(lonNW.formattedMinutes == "10.752")
    #expect(abs(lonNW.decimalDegrees - (-1.1792)) < 1e-9)

    // Southern & Eastern hemispheres
    let latSE = try #require(DDMAxisComponents(decimalDegrees: -33.859, axis: .latitude))
    #expect(latSE.hemisphere == .south)
    #expect(latSE.degrees == 33)
    #expect(abs(latSE.minutes - 51.54) < 1e-9)
    #expect(abs(latSE.decimalDegrees - (-33.859)) < 1e-9)

    let lonSE = try #require(DDMAxisComponents(decimalDegrees: 151.21, axis: .longitude))
    #expect(lonSE.hemisphere == .east)
    #expect(lonSE.degrees == 151)
    #expect(abs(lonSE.minutes - 12.6) < 1e-9)
    #expect(abs(lonSE.decimalDegrees - 151.21) < 1e-9)

    // Origin, poles, and anti-meridian
    let zeroLat = try #require(DDMAxisComponents(decimalDegrees: 0.0, axis: .latitude))
    #expect(zeroLat == DDMAxisComponents(hemisphere: .north, degrees: 0, minutes: 0.0))

    let zeroLon = try #require(DDMAxisComponents(decimalDegrees: 0.0, axis: .longitude))
    #expect(zeroLon == DDMAxisComponents(hemisphere: .east, degrees: 0, minutes: 0.0))

    let southPole = try #require(DDMAxisComponents(decimalDegrees: -90.0, axis: .latitude))
    #expect(southPole == DDMAxisComponents(hemisphere: .south, degrees: 90, minutes: 0.0))
    #expect(southPole.decimalDegrees == -90.0)

    let antiMeridian = try #require(DDMAxisComponents(decimalDegrees: -180.0, axis: .longitude))
    #expect(antiMeridian == DDMAxisComponents(hemisphere: .west, degrees: 180, minutes: 0.0))
    #expect(antiMeridian.decimalDegrees == -180.0)

    // Out-of-bounds and non-finite return nil
    #expect(DDMAxisComponents(decimalDegrees: 90.001, axis: .latitude) == nil)
    #expect(DDMAxisComponents(decimalDegrees: -180.001, axis: .longitude) == nil)
    #expect(DDMAxisComponents(decimalDegrees: .nan, axis: .latitude) == nil)
    #expect(DDMAxisComponents(decimalDegrees: .infinity, axis: .longitude) == nil)
  }

  @Test("Decomposes and recomposes DMS across all four hemispheres, poles, and anti-meridian")
  func dmsDecompositionAndRecomposition() throws {
    // 46° 08' 16.1" N = 46 + 8/60 + 16.1/3600
    let latDeg = 46.0 + (8.0 / 60.0) + (16.1 / 3_600.0)
    let lat = try #require(DMSAxisComponents(decimalDegrees: latDeg, axis: .latitude))
    #expect(lat.hemisphere == .north)
    #expect(lat.degrees == 46)
    #expect(lat.minutes == 8)
    #expect(abs(lat.seconds - 16.1) < 1e-9)
    #expect(lat.formattedMinutes == "08")
    #expect(lat.formattedSeconds == "16.1")
    #expect(abs(lat.decimalDegrees - latDeg) < 1e-9)

    // 001° 10' 45.1" W
    let lonDeg = -(1.0 + (10.0 / 60.0) + (45.1 / 3_600.0))
    let lon = try #require(DMSAxisComponents(decimalDegrees: lonDeg, axis: .longitude))
    #expect(lon.hemisphere == .west)
    #expect(lon.degrees == 1)
    #expect(lon.minutes == 10)
    #expect(abs(lon.seconds - 45.1) < 1e-9)
    #expect(abs(lon.decimalDegrees - lonDeg) < 1e-9)

    let northPole = try #require(DMSAxisComponents(decimalDegrees: 90.0, axis: .latitude))
    #expect(northPole == DMSAxisComponents(hemisphere: .north, degrees: 90, minutes: 0, seconds: 0.0))

    let eastAntiMeridian = try #require(DMSAxisComponents(decimalDegrees: 180.0, axis: .longitude))
    #expect(eastAntiMeridian == DMSAxisComponents(hemisphere: .east, degrees: 180, minutes: 0, seconds: 0.0))

    #expect(DMSAxisComponents(decimalDegrees: -90.1, axis: .latitude) == nil)
    #expect(DMSAxisComponents(decimalDegrees: 180.1, axis: .longitude) == nil)
  }

  @Test("Decomposes and recomposes DD across hemispheres and boundaries")
  func ddDecompositionAndRecomposition() throws {
    let lat = try #require(DDAxisComponents(decimalDegrees: 46.1378, axis: .latitude))
    #expect(lat.hemisphere == .north)
    #expect(abs(lat.degrees - 46.1378) < 1e-9)
    #expect(lat.formattedDegrees == "46.13780")
    #expect(abs(lat.decimalDegrees - 46.1378) < 1e-9)

    let lon = try #require(DDAxisComponents(decimalDegrees: -1.1792, axis: .longitude))
    #expect(lon.hemisphere == .west)
    #expect(abs(lon.degrees - 1.1792) < 1e-9)
    #expect(lon.formattedDegrees == "1.17920")
    #expect(abs(lon.decimalDegrees - (-1.1792)) < 1e-9)

    // Avoids negative zero when recomposing 0° S / 0° W
    let zeroSouth = try #require(DDAxisComponents(hemisphere: .south, degrees: 0.0))
    #expect(zeroSouth.decimalDegrees == 0.0)
    #expect(zeroSouth.decimalDegrees.sign == .plus)

    #expect(DDAxisComponents(decimalDegrees: 90.01, axis: .latitude) == nil)
    #expect(DDAxisComponents(decimalDegrees: -180.01, axis: .longitude) == nil)
  }

  @Test("Validated memberwise component initializers reject invalid values and carry rounding overflow")
  func memberwiseComponentValidation() throws {
    // Invalid / non-finite / negative / out-of-bounds values return nil instead of trapping on format
    #expect(DDMAxisComponents(hemisphere: .north, degrees: -1, minutes: 0.0) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 91, minutes: 0.0) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 90, minutes: 0.001) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 46, minutes: -0.5) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 46, minutes: 60.0) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 46, minutes: .nan) == nil)
    #expect(DDMAxisComponents(hemisphere: .north, degrees: 46, minutes: .infinity) == nil)

    #expect(DMSAxisComponents(hemisphere: .east, degrees: 180, minutes: 0, seconds: 0.1) == nil)
    #expect(DMSAxisComponents(hemisphere: .east, degrees: 46, minutes: 60, seconds: 0.0) == nil)
    #expect(DMSAxisComponents(hemisphere: .east, degrees: 46, minutes: 8, seconds: -1.0) == nil)
    #expect(DMSAxisComponents(hemisphere: .east, degrees: 46, minutes: 8, seconds: .nan) == nil)

    #expect(DDAxisComponents(hemisphere: .north, degrees: -0.1) == nil)
    #expect(DDAxisComponents(hemisphere: .north, degrees: 90.1) == nil)
    #expect(DDAxisComponents(hemisphere: .west, degrees: .infinity) == nil)

    // Rounding carry-over in memberwise initializers prevents "60.000" / "60.0" formatting
    let carriedDDM = try #require(DDMAxisComponents(hemisphere: .north, degrees: 45, minutes: 59.9997))
    #expect(carriedDDM.degrees == 46)
    #expect(carriedDDM.minutes == 0.0)
    #expect(carriedDDM.formattedMinutes == "00.000")

    let carriedDMS = try #require(DMSAxisComponents(hemisphere: .north, degrees: 45, minutes: 59, seconds: 59.96))
    #expect(carriedDMS.degrees == 46)
    #expect(carriedDMS.minutes == 0)
    #expect(carriedDMS.seconds == 0.0)
    #expect(carriedDMS.formattedSeconds == "00.0")
  }

  @Test("Rounding carry-over promotes 59.9997' and 59.96\" cleanly without emitting 60")
  func roundingCarryOver() throws {
    // DDM: 45° 59.9997' -> 46° 00.000'
    let ddmValue = 45.0 + (59.9997 / 60.0)
    let ddm = try #require(DDMAxisComponents(decimalDegrees: ddmValue, axis: .latitude))
    #expect(ddm.degrees == 46)
    #expect(ddm.minutes == 0.0)
    #expect(ddm.formattedMinutes == "00.000")

    // DMS: 46° 08' 59.96" -> 46° 09' 00.0"
    let dmsMinCarry = 46.0 + (8.0 / 60.0) + (59.96 / 3_600.0)
    let dms1 = try #require(DMSAxisComponents(decimalDegrees: dmsMinCarry, axis: .latitude))
    #expect(dms1.degrees == 46)
    #expect(dms1.minutes == 9)
    #expect(dms1.seconds == 0.0)
    #expect(dms1.formattedSeconds == "00.0")

    // DMS: 45° 59' 59.96" -> 46° 00' 00.0"
    let dmsDegCarry = 45.0 + (59.0 / 60.0) + (59.96 / 3_600.0)
    let dms2 = try #require(DMSAxisComponents(decimalDegrees: dmsDegCarry, axis: .latitude))
    #expect(dms2.degrees == 46)
    #expect(dms2.minutes == 0)
    #expect(dms2.seconds == 0.0)
    #expect(dms2.formattedMinutes == "00")
    #expect(dms2.formattedSeconds == "00.0")

    // DMS near pole: -89° 59' 59.96" -> 90° 00' 00.0" S
    let dmsPoleCarry = -(89.0 + (59.0 / 60.0) + (59.96 / 3_600.0))
    let dmsPole = try #require(DMSAxisComponents(decimalDegrees: dmsPoleCarry, axis: .latitude))
    #expect(dmsPole == DMSAxisComponents(hemisphere: .south, degrees: 90, minutes: 0, seconds: 0.0))
  }

  // MARK: - Structured Parsing

  @Test("Structured parsing accepts both decimal dot and decimal comma across DDM, DMS, and DD")
  func structuredDecimalSeparatorTolerance() throws {
    let ddmDot = try CoordinateParser.parseDDMAxis(
      degreesText: "46",
      minutesText: "08.268",
      hemisphere: .north,
      axis: .latitude
    )
    let ddmComma = try CoordinateParser.parseDDMAxis(
      degreesText: "46",
      minutesText: "08,268",
      hemisphere: .north,
      axis: .latitude
    )
    #expect(abs(ddmDot - 46.1378) < 1e-9)
    #expect(ddmDot == ddmComma)

    // Intermediate typing states with trailing decimal separator parse smoothly without flashing errors
    let ddmTrailingDot = try CoordinateParser.parseDDMAxis(
      degreesText: "46",
      minutesText: "08.",
      hemisphere: .north,
      axis: .latitude
    )
    let ddmTrailingComma = try CoordinateParser.parseDDMAxis(
      degreesText: "46",
      minutesText: "08,",
      hemisphere: .north,
      axis: .latitude
    )
    #expect(abs(ddmTrailingDot - (46.0 + 8.0 / 60.0)) < 1e-9)
    #expect(ddmTrailingDot == ddmTrailingComma)

    let dmsComma = try CoordinateParser.parseDMSAxis(
      degreesText: "1",
      minutesText: "10",
      secondsText: "45,1",
      hemisphere: .west,
      axis: .longitude
    )
    let expectedLon = -(1.0 + 10.0 / 60.0 + 45.1 / 3_600.0)
    #expect(abs(dmsComma - expectedLon) < 1e-9)

    let ddComma = try CoordinateParser.parseDDAxis(
      degreesText: "46,13780",
      hemisphere: .south,
      axis: .latitude
    )
    #expect(abs(ddComma - (-46.1378)) < 1e-9)

    // Exact bounds 90° 00' 00" and 180° 00.000' are valid
    let latMax = try CoordinateParser.parseDMSAxis(
      degreesText: "90",
      minutesText: "0",
      secondsText: "0",
      hemisphere: .north,
      axis: .latitude
    )
    #expect(latMax == 90.0)

    let lonMax = try CoordinateParser.parseDDMAxis(
      degreesText: "180",
      minutesText: "0",
      hemisphere: .west,
      axis: .longitude
    )
    #expect(lonMax == -180.0)
  }

  @Test("Structured parsing rejects out-of-bounds, negative, empty, and non-numeric values with typed errors")
  func structuredValidationErrors() {
    // Exceeding maximum at 90° / 180°
    #expect(throws: CoordinateValidationError.exceedsMaximum(max: 90)) {
      try CoordinateParser.parseDDMAxis(degreesText: "90", minutesText: "01", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.exceedsMaximum(max: 180)) {
      try CoordinateParser.parseDDMAxis(degreesText: "180", minutesText: "00.001", hemisphere: .west, axis: .longitude)
    }
    #expect(throws: CoordinateValidationError.exceedsMaximum(max: 90)) {
      try CoordinateParser.parseDMSAxis(degreesText: "90", minutesText: "0", secondsText: "0.1", hemisphere: .south, axis: .latitude)
    }

    // Degrees out of range
    #expect(throws: CoordinateValidationError.degreesOutOfRange(max: 90)) {
      try CoordinateParser.parseDDMAxis(degreesText: "91", minutesText: "0", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.degreesOutOfRange(max: 180)) {
      try CoordinateParser.parseDDAxis(degreesText: "180.0001", hemisphere: .east, axis: .longitude)
    }

    // Minutes / seconds >= 60
    #expect(throws: CoordinateValidationError.minutesOutOfRange) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: "60", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.minutesOutOfRange) {
      try CoordinateParser.parseDMSAxis(degreesText: "46", minutesText: "60", secondsText: "0", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.secondsOutOfRange) {
      try CoordinateParser.parseDMSAxis(degreesText: "46", minutesText: "08", secondsText: "60", hemisphere: .north, axis: .latitude)
    }

    // Negative numbers in structured fields
    #expect(throws: CoordinateValidationError.degreesOutOfRange(max: 90)) {
      try CoordinateParser.parseDDMAxis(degreesText: "-46", minutesText: "08", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.minutesOutOfRange) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: "-1.5", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.secondsOutOfRange) {
      try CoordinateParser.parseDMSAxis(degreesText: "46", minutesText: "08", secondsText: "-0.1", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.degreesOutOfRange(max: 180)) {
      try CoordinateParser.parseDDAxis(degreesText: "-1.1792", hemisphere: .west, axis: .longitude)
    }

    // Empty / incomplete fields
    #expect(throws: CoordinateValidationError.incomplete) {
      try CoordinateParser.parseDDMAxis(degreesText: "", minutesText: "08", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.incomplete) {
      try CoordinateParser.parseDMSAxis(degreesText: "46", minutesText: "08", secondsText: "  ", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.incomplete) {
      try CoordinateParser.parseDDAxis(degreesText: "", hemisphere: .north, axis: .latitude)
    }

    // Non-numeric / malformed fields
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDMAxis(degreesText: "46.5", minutesText: "08", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: "abc", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: "1e2", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: ".", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDMSAxis(degreesText: "46", minutesText: "8.5", secondsText: "10", hemisphere: .north, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDAxis(degreesText: "46.1.2", hemisphere: .north, axis: .latitude)
    }

    // Mismatched hemisphere and axis
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDMAxis(degreesText: "46", minutesText: "08", hemisphere: .north, axis: .longitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDMSAxis(degreesText: "1", minutesText: "10", secondsText: "45", hemisphere: .west, axis: .latitude)
    }
    #expect(throws: CoordinateValidationError.invalidNumber) {
      try CoordinateParser.parseDDAxis(degreesText: "46.1", hemisphere: .east, axis: .latitude)
    }
  }

  // MARK: - Smart Paste (Freeform)

  @Test("Smart Paste recognizes common DDM formats including marineCoordinate output and French O cardinal")
  func smartPasteDDM() throws {
    let inputs = [
      "46° 08.268' N / 001° 10.752' W",
      "46° 08.268' N / 001° 10.752' O",
      "46° 08.268' n / 001° 10.752' w",
      "46° 08.268' n / 001° 10.752' o",
      "N46 08.268 W001 10.752",
      "N 46° 08.268', W 001° 10.752'",
      "46°08,268'N 1°10,752'O",
      "46° 08.268′ N, 001° 10.752′ W",
      "46° 08.268' N\n001° 10.752' W",
      "46° 08.268' N,\n001° 10.752' W",
      "46° 08.268' N /\n001° 10.752' W",
      "001° 10.752' W / 46° 08.268' N"
    ]

    for input in inputs {
      let parsed = try #require(CoordinateParser.parseFreeform(input), "Failed to parse DDM input: \(input)")
      #expect(parsed.detectedFormat == .ddm, "Unexpected format for input: \(input)")
      #expect(abs(parsed.coordinate.latitude - 46.1378) < 1e-6)
      #expect(abs(parsed.coordinate.longitude - (-1.1792)) < 1e-6)
    }

    // Negative zero-degree coordinates between 0° and -1° preserve the minus sign
    let subDegreeNegative = try #require(CoordinateParser.parseFreeform("-0° 08.268', -0° 10.752'"))
    #expect(subDegreeNegative.detectedFormat == .ddm)
    #expect(abs(subDegreeNegative.coordinate.latitude - (-(8.268 / 60.0))) < 1e-6)
    #expect(abs(subDegreeNegative.coordinate.longitude - (-(10.752 / 60.0))) < 1e-6)
  }

  @Test("Smart Paste recognizes DMS formats with ASCII quotes, typographic primes, and French cardinals")
  func smartPasteDMS() throws {
    let expectedLat = 46.0 + (8.0 / 60.0) + (16.1 / 3_600.0)
    let expectedLon = -(1.0 + (10.0 / 60.0) + (45.1 / 3_600.0))

    let inputs = [
      "46° 08' 16.1\" N, 1° 10' 45.1\" W",
      "46°8'16,1\"N 1°10'45,1\"O",
      "46° 08′ 16.1″ N / 001° 10′ 45.1″ W",
      "46° 08’ 16.1” N / 001° 10’ 45.1” O",
      "46° 08’ 16.1’’ N / 001° 10’ 45.1’’ W",
      "46°08'16.1''N / 001°10'45.1''W",
      "N46° 08' 16.1\" W001° 10' 45.1\"",
      "46 08 16.1 N, 001 10 45.1 W"
    ]

    for input in inputs {
      let parsed = try #require(CoordinateParser.parseFreeform(input), "Failed to parse DMS input: \(input)")
      #expect(parsed.detectedFormat == .dms, "Unexpected format for input: \(input)")
      #expect(abs(parsed.coordinate.latitude - expectedLat) < 1e-6)
      #expect(abs(parsed.coordinate.longitude - expectedLon) < 1e-6)
    }
  }

  @Test("Smart Paste recognizes DD formats from Google Maps, marine symbols, and whitespace pairs")
  func smartPasteDD() throws {
    let inputs = [
      "46.13780, -1.17920",
      "46.13780,-1.17920",
      "46.13780° N / 1.17920° W",
      "46.13780° N / 1.17920° O",
      "46.13780 -1.17920",
      "46,13780; -1,17920",
      "46,13780 / -1,17920",
      "+46.13780, -1.17920",
      "46.13780,\n-1.17920",
      "N 46.13780° W 1.17920°"
    ]

    for input in inputs {
      let parsed = try #require(CoordinateParser.parseFreeform(input), "Failed to parse DD input: \(input)")
      #expect(parsed.detectedFormat == .dd, "Unexpected format for input: \(input)")
      #expect(abs(parsed.coordinate.latitude - 46.1378) < 1e-6)
      #expect(abs(parsed.coordinate.longitude - (-1.1792)) < 1e-6)
    }

    // Positive DD without space after comma still parses unambiguously because of decimal dots
    let compactPositive = try #require(CoordinateParser.parseFreeform("46.13780,1.17920"))
    #expect(compactPositive.detectedFormat == .dd)
    #expect(abs(compactPositive.coordinate.latitude - 46.1378) < 1e-6)
    #expect(abs(compactPositive.coordinate.longitude - 1.1792) < 1e-6)
  }

  @Test("Smart Paste round-trips CoordinateFormatStyle output for all formats")
  func smartPasteRoundTripsFormatStyleOutput() throws {
    let original = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)

    for format in CoordinateFormat.allCases {
      let formatted = CoordinateFormatStyle(format: format).format(original)
      let parsed = try #require(CoordinateParser.parseFreeform(formatted), "Failed to parse formatted \(format): \(formatted)")
      #expect(parsed.detectedFormat == format)
      #expect(abs(parsed.coordinate.latitude - original.latitude) < 1e-4)
      #expect(abs(parsed.coordinate.longitude - original.longitude) < 1e-4)
    }
  }

  @Test("Smart Paste returns nil for invalid, ambiguous, or out-of-bounds strings")
  func smartPasteRejectsInvalidInputs() {
    let invalidInputs = [
      "",
      "   ",
      "Hello world",
      "46.13780",
      "46,13",
      "06 12 34 56",
      "91.0, 0.0",
      "46.0, 181.0",
      "90° 00.001' N / 000° 00.000' E",
      "46° 60.000' N / 001° 10.000' W",
      "46° 08' 60.0\" N / 001° 10' 00.0\" W",
      "46° 08.000' N / 47° 08.000' S",
      "001° 10.000' W / 002° 10.000' E",
      "-46° 08.268' N / 001° 10.752' W",
      "46° 08.268' N / -1.17920",
      "46° 08.268' N / 001° 10' 45.1\" W",
      "46° 08.268",
      "46° 08",
      "46°, 08.268",
      "46.13,12,34",
      "46.1,1,2",
      "46,,\n-1",
      "46.1, -1.2, 3.4"
    ]

    for input in invalidInputs {
      #expect(CoordinateParser.parseFreeform(input) == nil, "Expected nil for invalid input: \(input)")
    }
  }

  @Test("CoordinateHemisphere.opposite toggles paired hemispheres on the same axis")
  func hemisphereOpposite() {
    #expect(CoordinateHemisphere.north.opposite == .south)
    #expect(CoordinateHemisphere.south.opposite == .north)
    #expect(CoordinateHemisphere.east.opposite == .west)
    #expect(CoordinateHemisphere.west.opposite == .east)

    for hemisphere in CoordinateHemisphere.allCases {
      #expect(hemisphere.opposite.axis == hemisphere.axis)
      #expect(hemisphere.opposite.opposite == hemisphere)
      #expect(hemisphere.opposite.sign == -hemisphere.sign)
    }
  }

  @Test("French localization keeps SHOM/IHO 'W' symbol for West cardinal point")
  func frenchWestSymbolUsesMarineWConvention() throws {
    let frBundlePath = try #require(Bundle.main.path(forResource: "fr", ofType: "lproj"))
    let frBundle = try #require(Bundle(path: frBundlePath))

    #expect(frBundle.localizedString(forKey: "W", value: nil, table: nil) == "W")
    #expect(frBundle.localizedString(forKey: "N", value: nil, table: nil) == "N")
    #expect(frBundle.localizedString(forKey: "S", value: nil, table: nil) == "S")
    #expect(frBundle.localizedString(forKey: "E", value: nil, table: nil) == "E")
  }
}

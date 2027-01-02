//
//  GeoGarageAccountModelsTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-30.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

struct GeoGarageAccountModelsTests {

  private func makeLayer(versionDate: String) -> GeoGarageLayer {
    GeoGarageLayer(
      layer: "shom",
      brandName: "SHOM France",
      versionDate: versionDate,
      validUntil: "2027-12-31T23:59:59Z"
    )
  }

  @Test
  func formattedVersionDate_parsesISO8601TimestampInEnglishAndFrench() throws {
    let layer = makeLayer(versionDate: "2025-01-14T22:11:39Z")
    let gmt = try #require(TimeZone(secondsFromGMT: 0))

    let enFormatted = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
    )
    #expect(enFormatted == "Jan 14, 2025")

    let frFormatted = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "fr_FR"), timeZone: gmt)
    )
    #expect(frFormatted == "14 janv. 2025")
  }

  @Test
  func formattedVersionDate_parsesISO8601TimestampWithFractionalSeconds() throws {
    let layer = makeLayer(versionDate: "2025-01-14T22:11:39.123456Z")
    let gmt = try #require(TimeZone(secondsFromGMT: 0))

    let formatted = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
    )
    #expect(formatted == "Jan 14, 2025")
  }

  @Test
  func formattedVersionDate_parsesISO8601TimestampWithTimezoneOffset() throws {
    let layer = makeLayer(versionDate: "2025-01-14T23:30:00+02:00")
    let gmt = try #require(TimeZone(secondsFromGMT: 0))

    let formatted = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
    )
    #expect(formatted == "Jan 14, 2025")
  }

  @Test
  func formattedVersionDate_convertsTimestampsAcrossMidnightIntoTargetTimeZone() throws {
    let gmt = try #require(TimeZone(secondsFromGMT: 0))
    let paris = try #require(TimeZone(identifier: "Europe/Paris"))

    let lateUTCLayer = makeLayer(versionDate: "2025-01-14T23:30:00Z")
    #expect(
      lateUTCLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: paris)
        == "Jan 15, 2025"
    )
    #expect(
      lateUTCLayer.formattedVersionDate(locale: Locale(identifier: "fr_FR"), timeZone: paris)
        == "15 janv. 2025"
    )

    let earlyOffsetLayer = makeLayer(versionDate: "2025-01-14T00:30:00+02:00")
    #expect(
      earlyOffsetLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
        == "Jan 13, 2025"
    )

    let negativeOffsetLayer = makeLayer(versionDate: "2025-01-14T23:30:00-02:00")
    #expect(
      negativeOffsetLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
        == "Jan 15, 2025"
    )

    let halfHourNegativeOffsetLayer = makeLayer(versionDate: "2025-01-14T22:00:00-03:30")
    #expect(
      halfHourNegativeOffsetLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
        == "Jan 15, 2025"
    )
  }

  @Test
  func formattedVersionDate_parsesSpaceSeparatedTimestampsWithFractionalSecondsAndCompactOffset() throws {
    let gmt = try #require(TimeZone(secondsFromGMT: 0))
    let paris = try #require(TimeZone(identifier: "Europe/Paris"))

    let utcSpaceLayer = makeLayer(versionDate: "2025-01-14 23:30:00Z")
    #expect(
      utcSpaceLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: paris)
        == "Jan 15, 2025"
    )

    let compactOffsetLayer = makeLayer(versionDate: "2025-01-14 00:30:00.123456+0200")
    #expect(
      compactOffsetLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
        == "Jan 13, 2025"
    )

    let hourOnlyOffsetLayer = makeLayer(versionDate: "2025-01-14T00:30:00+02")
    #expect(
      hourOnlyOffsetLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt)
        == "Jan 13, 2025"
    )

    let lowercaseTimestampLayer = makeLayer(versionDate: "  2025-01-14t23:30:00z \n")
    #expect(
      lowercaseTimestampLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: paris)
        == "Jan 15, 2025"
    )
  }

  @Test
  func formattedVersionDate_dateOnlyDoesNotShiftAcrossTimeZones() throws {
    let layer = makeLayer(versionDate: "2026-01-15")
    let newYork = try #require(TimeZone(identifier: "America/New_York"))
    let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))

    let formattedWestern = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: newYork)
    )
    let formattedEastern = try #require(
      layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: auckland)
    )

    #expect(formattedWestern == "Jan 15, 2026")
    #expect(formattedEastern == "Jan 15, 2026")

    let trimmedDateLayer = makeLayer(versionDate: "  2026-01-15 \n")
    #expect(trimmedDateLayer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: newYork) == "Jan 15, 2026")
  }

  @Test
  func formattedVersionDate_naiveTimestampDoesNotShiftAcrossTimeZones() throws {
    let newYork = try #require(TimeZone(identifier: "America/New_York"))
    let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))

    for raw in ["2026-01-15T00:00:00", "2026-01-15 00:00:00.500"] {
      let layer = makeLayer(versionDate: raw)
      #expect(layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: newYork) == "Jan 15, 2026")
      #expect(layer.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: auckland) == "Jan 15, 2026")
    }
  }

  @Test
  func formattedVersionDate_validatesLeapDaysAndRejectsInvalidCalendarOrClockValues() throws {
    let gmt = try #require(TimeZone(secondsFromGMT: 0))

    let leapDay = makeLayer(versionDate: "2024-02-29")
    #expect(leapDay.formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt) == "Feb 29, 2024")

    let invalidInputs = [
      "0000-01-01",
      "2025-00-01",
      "2025-01-00",
      "2026-02-29",
      "2026-02-30",
      "2026-13-01",
      "2025-01-14T24:00:00Z",
      "2025-01-14T99:99:99Z",
      "2025-01-14T12:00:00+19:00",
      "2025-01-14T12:00:00-23:00",
      "2025-01-14T12:00:00+25:00",
      "2025-01-14T12:00:00+00:60",
    ]
    for raw in invalidInputs {
      #expect(makeLayer(versionDate: raw).formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt) == raw)
    }
  }

  @Test
  func formattedVersionDate_returnsNilWhenEmptyOrWhitespace() {
    #expect(makeLayer(versionDate: "").formattedVersionDate() == nil)
    #expect(makeLayer(versionDate: "   \n\t ").formattedVersionDate() == nil)
  }

  @Test
  func formattedVersionDate_fallsBackToTrimmedRawStringWhenUnrecognizedOrWithTrailingText() throws {
    let gmt = try #require(TimeZone(secondsFromGMT: 0))

    #expect(makeLayer(versionDate: "  2026-W12  ").formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt) == "2026-W12")
    #expect(makeLayer(versionDate: "2025-01-14 rev 2").formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt) == "2025-01-14 rev 2")
    #expect(makeLayer(versionDate: "2025-01-14T22:11:39Z garbage").formattedVersionDate(locale: Locale(identifier: "en_US"), timeZone: gmt) == "2025-01-14T22:11:39Z garbage")
  }
}

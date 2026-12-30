//
//  GoldenEarthAndCartographyTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Golden Conformance — Earth, Cartography & Coordinates")
struct GoldenEarthAndCartographyTests {

  // MARK: - WMM-2025

  @Test("WMM decimal year conversion vectors (strict UTC)")
  func wmmDecimalYear() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.wmmDecimalYear
    #expect(!vectors.isEmpty)

    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = .gmt

    for v in vectors {
      let date = try GoldenTestVectorsFixture.parseISO8601UTC(v.inputIso8601Utc)
      let actual = try #require(
        MagneticDeclinationService.decimalYear(from: date, calendar: utcCalendar),
        "[\(v.id)] decimalYear returned nil"
      )
      #expect(abs(actual - v.expectedDecimalYear) <= v.tolerance, "[\(v.id)] expected \(v.expectedDecimalYear), got \(actual)")
    }
  }

  @Test("WMM-2025 magnetic declination vectors")
  func wmmDeclination() async throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.wmmDeclination
    #expect(!vectors.isEmpty)

    let wmmURL = try #require(locateWMMFile(), "WMM.COF not found")
    let wmmContent = try String(contentsOf: wmmURL, encoding: .utf8)
    let model = try WorldMagneticModel.parse(content: wmmContent)
    let emptyService = MagneticDeclinationService(bundle: Bundle())

    for v in vectors {
      let actual: Double?
      if !v.modelPresent {
        actual = await emptyService.calculateDeclination(
          for: CLLocationCoordinate2D(latitude: v.latDeg, longitude: v.lonDeg),
          date: Date(timeIntervalSince1970: 1_767_225_600),
          altitudeMeters: v.altitudeM
        )?.converted(to: .degrees).value
      } else if abs(v.latDeg) > 90.0 || abs(v.lonDeg) > 180.0 {
        let validService = MagneticDeclinationService(model: model)
        actual = await validService.calculateDeclination(
          for: CLLocationCoordinate2D(latitude: v.latDeg, longitude: v.lonDeg),
          date: Date(timeIntervalSince1970: 1_767_225_600),
          altitudeMeters: v.altitudeM
        )?.converted(to: .degrees).value
      } else {
        actual = model.calculateDeclination(
          latitudeDegrees: v.latDeg,
          longitudeDegrees: v.lonDeg,
          altitudeMeters: v.altitudeM,
          decimalYear: v.decimalYear
        )
      }

      if let expected = v.expectedDeclinationDeg, let tol = v.toleranceDeg {
        let deg = try #require(actual, "[\(v.id)] expected declination \(expected)°, got nil")
        #expect(abs(deg - expected) <= tol, "[\(v.id)] expected \(expected)° ±\(tol)°, got \(deg)°")
      } else {
        #expect(actual == nil, "[\(v.id)] expected nil declination, got \(String(describing: actual))")
      }
    }
  }

  // MARK: - Solar Ephemeris

  @Test("Solar ephemeris vectors (NOAA / Jean Meeus)")
  func solarEphemeris() async throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.solarEphemeris
    #expect(!vectors.isEmpty)

    let service = AstronomicalService()

    for v in vectors {
      let tz = try #require(TimeZone(identifier: v.timeZoneIana), "Unknown timezone: \(v.timeZoneIana)")
      let refDate = try GoldenTestVectorsFixture.parseISO8601UTC(v.referenceIso8601Utc)
      let ephemeris = try #require(
        await service.calculateEphemeris(
          for: CLLocationCoordinate2D(latitude: v.latDeg, longitude: v.lonDeg),
          date: refDate,
          timeZone: tz
        ),
        "[\(v.id)] calculateEphemeris returned nil"
      )

      switch (v.expectedDaylightKind, ephemeris.daylight) {
      case let ("cycle", .cycle(sunrise, sunset)):
        let timeTol = try #require(v.timeToleranceS, "[\(v.id)] cycle daylight requires time_tolerance_s")
        let expectedSunrise = try GoldenTestVectorsFixture.parseISO8601UTC(try #require(v.expectedSunriseIso8601Utc))
        let expectedSunset = try GoldenTestVectorsFixture.parseISO8601UTC(try #require(v.expectedSunsetIso8601Utc))
        #expect(abs(sunrise.timeIntervalSince(expectedSunrise)) <= timeTol, "[\(v.id)] sunrise mismatch")
        #expect(abs(sunset.timeIntervalSince(expectedSunset)) <= timeTol, "[\(v.id)] sunset mismatch")
      case ("polar_day", .polarDay), ("polar_night", .polarNight):
        break
      default:
        Issue.record("[\(v.id)] daylight state mismatch: expected \(v.expectedDaylightKind), got \(ephemeris.daylight)")
      }

      switch (v.expectedTwilightKind, ephemeris.nauticalTwilight) {
      case let ("cycle", .cycle(dawn, dusk)):
        let timeTol = try #require(v.timeToleranceS, "[\(v.id)] cycle twilight requires time_tolerance_s")
        let expectedDawn = try GoldenTestVectorsFixture.parseISO8601UTC(try #require(v.expectedDawnIso8601Utc))
        let expectedDusk = try GoldenTestVectorsFixture.parseISO8601UTC(try #require(v.expectedDuskIso8601Utc))
        #expect(abs(dawn.timeIntervalSince(expectedDawn)) <= timeTol, "[\(v.id)] dawn mismatch")
        #expect(abs(dusk.timeIntervalSince(expectedDusk)) <= timeTol, "[\(v.id)] dusk mismatch")
      case ("continuous_twilight", .continuousTwilight), ("continuous_dark", .continuousDark):
        break
      default:
        Issue.record("[\(v.id)] twilight state mismatch: expected \(v.expectedTwilightKind), got \(ephemeris.nauticalTwilight)")
      }

      let actualElev = ephemeris.solarNoonElevation.converted(to: .degrees).value
      #expect(abs(actualElev - v.expectedSolarNoonElevationDeg) <= v.elevationToleranceDeg, "[\(v.id)] solar noon elevation mismatch: expected \(v.expectedSolarNoonElevationDeg)°, got \(actualElev)°")
    }
  }

  // MARK: - MBTiles & GeoGarage Cartography

  @Test("MBTiles point projection & TMS row inversion vectors")
  func mbtilesPointProjection() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.mbtilesPointProjection
    #expect(!vectors.isEmpty)

    for v in vectors {
      let x = MBTilesCoordinateMath.tileX(longitude: v.lonDeg, zoom: v.zoom)
      let y = MBTilesCoordinateMath.tileY(latitude: v.latDeg, zoom: v.zoom)
      let tms = y.flatMap { MBTilesCoordinateMath.tmsRow(slippyY: $0, zoom: v.zoom) }

      #expect(x == v.expectedTileX, "[\(v.id)] tileX mismatch")
      #expect(y == v.expectedTileY, "[\(v.id)] tileY mismatch")
      #expect(tms == v.expectedTmsRow, "[\(v.id)] tmsRow mismatch")
    }
  }

  @Test("MBTiles bounding-box tile coverage vectors")
  func mbtilesBoundsTiles() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.mbtilesBoundsTiles
    #expect(!vectors.isEmpty)

    for v in vectors {
      let box = GeographicBoundingBox(southWest: v.southWest.clCoordinate, northEast: v.northEast.clCoordinate)
      let count = MBTilesCoordinateMath.tileCount(for: box, zoom: v.zoom, clampLatitude: v.clampLatitude)
      #expect(count == v.expectedTileCount, "[\(v.id)] tileCount mismatch")

      if let expectedColumns = v.expectedXColumns {
        let coords = MBTilesCoordinateMath.tileCoordinates(for: box, zoom: v.zoom)
        let columns = Array(Set(coords.map(\.x))).sorted()
        #expect(coords.count == v.expectedTileCount, "[\(v.id)] tileCoordinates.count mismatch")
        #expect(columns == expectedColumns, "[\(v.id)] xColumns mismatch")
      }
    }
  }

  @Test("MBTiles inverse tile bounds vectors")
  func mbtilesTileBounds() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.mbtilesTileBounds
    #expect(!vectors.isEmpty)

    for v in vectors {
      let actual = MBTilesCoordinateMath.tileBounds(zoom: v.zoom, x: v.x, y: v.y)
      if let expectedSW = v.expectedSouthWest,
         let expectedNE = v.expectedNorthEast,
         let tol = v.toleranceDeg {
        let bounds = try #require(actual, "[\(v.id)] expected tile bounds, got nil")
        #expect(abs(bounds.southWest.latitude - expectedSW.latDeg) <= tol, "[\(v.id)] SW lat mismatch")
        #expect(abs(bounds.southWest.longitude - expectedSW.lonDeg) <= tol, "[\(v.id)] SW lon mismatch")
        #expect(abs(bounds.northEast.latitude - expectedNE.latDeg) <= tol, "[\(v.id)] NE lat mismatch")
        #expect(abs(bounds.northEast.longitude - expectedNE.lonDeg) <= tol, "[\(v.id)] NE lon mismatch")
      } else {
        #expect(
          v.expectedSouthWest == nil && v.expectedNorthEast == nil && v.toleranceDeg == nil,
          "[\(v.id)] inconsistent nullability in mbtiles_tile_bounds vector"
        )
        #expect(actual == nil, "[\(v.id)] expected nil tile bounds, got \(String(describing: actual))")
      }
    }
  }

  @Test("Geographic bounding box strict containment vectors (including ±180° anti-meridian)")
  func boundingBoxContains() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.boundingBoxContains
    #expect(!vectors.isEmpty)

    for v in vectors {
      let outer = GeographicBoundingBox(southWest: v.outer.southWestCoordinate, northEast: v.outer.northEastCoordinate)
      let inner = GeographicBoundingBox(southWest: v.inner.southWestCoordinate, northEast: v.inner.northEastCoordinate)
      let actual = outer.contains(inner)
      #expect(actual == v.expectedContains, "[\(v.id)] expected contains=\(v.expectedContains), got \(actual)")
    }
  }

  @Test("Local ancestor overzoom crop geometry vectors")
  func tileOverzoomCrop() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.tileOverzoomCrop
    #expect(!vectors.isEmpty)

    for v in vectors {
      let geometry = TileProxyURLProtocol.ancestorCropGeometry(
        targetZ: v.targetZ,
        targetX: v.targetX,
        targetY: v.targetY,
        zoomOffset: v.zoomOffset,
        tileWidth: v.tileWidthPx,
        tileHeight: v.tileHeightPx
      )

      if v.expectedCroppable {
        let actual = try #require(geometry, "[\(v.id)] expected croppable ancestor geometry, got nil")
        #expect(actual.ancestorZ == v.expectedAncestorZ, "[\(v.id)] ancestorZ mismatch")
        #expect(actual.ancestorX == v.expectedAncestorX, "[\(v.id)] ancestorX mismatch")
        #expect(actual.ancestorY == v.expectedAncestorY, "[\(v.id)] ancestorY mismatch")
        #expect(actual.cropX == v.expectedCropXPx, "[\(v.id)] cropX mismatch")
        #expect(actual.cropY == v.expectedCropYPx, "[\(v.id)] cropY mismatch")
        #expect(actual.cropWidth == v.expectedCropWidthPx, "[\(v.id)] cropW mismatch")
        #expect(actual.cropHeight == v.expectedCropHeightPx, "[\(v.id)] cropH mismatch")
      } else {
        #expect(geometry == nil, "[\(v.id)] expected nil (uncroppable) geometry, got \(String(describing: geometry))")
      }
    }
  }

  @Test("GeoGarage SQLCipher key derivation vectors (dummy inputs)")
  func geogarageKeyDerivation() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.geogarageKeyDerivation
    #expect(!vectors.isEmpty)

    for v in vectors {
      let actual = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: v.sharedSecret, customerID: v.customerId)
      #expect(actual == v.expectedPassphrase, "[\(v.id)] passphrase mismatch")
    }
  }

  // MARK: - Coordinate Parsing & Rounding Carry

  @Test("Structured coordinate parsing vectors")
  func coordinateStructuredParse() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.coordinateStructuredParse
    #expect(!vectors.isEmpty)

    for v in vectors {
      let axis: CoordinateAxis = v.axis == "latitude" ? .latitude : .longitude
      let hemisphere: CoordinateHemisphere = switch v.hemisphere {
      case "N": .north
      case "S": .south
      case "E": .east
      default: .west
      }

      do {
        let parsed: CLLocationDegrees = switch v.format {
        case "ddm":
          try CoordinateParser.parseDDMAxis(
            degreesText: v.degreesText,
            minutesText: v.minutesText ?? "",
            hemisphere: hemisphere,
            axis: axis
          )
        case "dms":
          try CoordinateParser.parseDMSAxis(
            degreesText: v.degreesText,
            minutesText: v.minutesText ?? "",
            secondsText: v.secondsText ?? "",
            hemisphere: hemisphere,
            axis: axis
          )
        default:
          try CoordinateParser.parseDDAxis(
            degreesText: v.degreesText,
            hemisphere: hemisphere,
            axis: axis
          )
        }

        let expected = try #require(v.expectedDecimalDeg, "[\(v.id)] expected error \(String(describing: v.expectedError)), but parsed \(parsed)")
        let tol = try #require(v.toleranceDeg)
        #expect(abs(parsed - expected) <= tol, "[\(v.id)] expected \(expected), got \(parsed)")
      } catch let error as CoordinateValidationError {
        let actualKind = mapValidationError(error)
        #expect(actualKind == v.expectedError, "[\(v.id)] expected error \(String(describing: v.expectedError)), got \(actualKind)")
      }
    }
  }

  @Test("Freeform coordinate Smart Paste vectors")
  func coordinateFreeformParse() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.coordinateFreeformParse
    #expect(!vectors.isEmpty)

    for v in vectors {
      let parsed = CoordinateParser.parseFreeform(v.inputText)
      if let expectedCoord = v.expectedCoordinate, let tol = v.toleranceDeg {
        let result = try #require(parsed, "[\(v.id)] failed to parse '\(v.inputText)'")
        let actualFmt: String = switch result.detectedFormat {
        case .ddm: "ddm"
        case .dms: "dms"
        case .dd: "dd"
        }
        #expect(actualFmt == v.expectedFormat, "[\(v.id)] format mismatch")
        #expect(abs(result.coordinate.latitude - expectedCoord.latDeg) <= tol, "[\(v.id)] lat mismatch")
        #expect(abs(result.coordinate.longitude - expectedCoord.lonDeg) <= tol, "[\(v.id)] lon mismatch")
      } else {
        #expect(parsed == nil, "[\(v.id)] expected nil for '\(v.inputText)'")
      }
    }
  }

  @Test("Coordinate rounding carry-over vectors")
  func coordinateRoundingCarry() throws {
    let vectors = try GoldenTestVectorsFixture.load().suites.coordinateRoundingCarry
    #expect(!vectors.isEmpty)

    for v in vectors {
      let axis: CoordinateAxis = v.axis == "latitude" ? .latitude : .longitude
      switch v.format {
      case "ddm":
        let comp = try #require(DDMAxisComponents(decimalDegrees: v.decimalDeg, axis: axis), "[\(v.id)] nil DDM")
        #expect(hemisphereCode(comp.hemisphere) == v.expectedHemisphere, "[\(v.id)] hemisphere mismatch")
        #expect(comp.degrees == v.expectedDegrees, "[\(v.id)] degrees mismatch")
        #expect(comp.formattedMinutes == v.expectedMinutesFormatted, "[\(v.id)] formattedMinutes mismatch")
      case "dms":
        let comp = try #require(DMSAxisComponents(decimalDegrees: v.decimalDeg, axis: axis), "[\(v.id)] nil DMS")
        #expect(hemisphereCode(comp.hemisphere) == v.expectedHemisphere, "[\(v.id)] hemisphere mismatch")
        #expect(comp.degrees == v.expectedDegrees, "[\(v.id)] degrees mismatch")
        #expect(comp.minutes == v.expectedMinutesInt, "[\(v.id)] minutes mismatch")
        #expect(comp.formattedMinutes == v.expectedMinutesFormatted, "[\(v.id)] formattedMinutes mismatch")
        #expect(comp.formattedSeconds == v.expectedSecondsFormatted, "[\(v.id)] formattedSeconds mismatch")
      default:
        Issue.record("[\(v.id)] unsupported format \(v.format)")
      }
    }
  }

  // MARK: - Helpers

  private func locateWMMFile() -> URL? {
    if let url = Bundle.main.url(forResource: "WMM", withExtension: "COF") {
      return url
    }
    let sourcePath = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // Conformance
      .deletingLastPathComponent() // SillageTests
      .deletingLastPathComponent() // sillage-ios
      .appendingPathComponent("Sillage/Resources/WMM.COF")
    return FileManager.default.fileExists(atPath: sourcePath.path) ? sourcePath : nil
  }

  private func mapValidationError(_ error: CoordinateValidationError) -> String {
    switch error {
    case .incomplete: return "incomplete"
    case .invalidNumber: return "invalid_number"
    case .degreesOutOfRange: return "degrees_out_of_range"
    case .minutesOutOfRange: return "minutes_out_of_range"
    case .secondsOutOfRange: return "seconds_out_of_range"
    case .exceedsMaximum: return "exceeds_maximum"
    }
  }

  private func hemisphereCode(_ h: CoordinateHemisphere) -> String {
    switch h {
    case .north: return "N"
    case .south: return "S"
    case .east: return "E"
    case .west: return "W"
    }
  }
}

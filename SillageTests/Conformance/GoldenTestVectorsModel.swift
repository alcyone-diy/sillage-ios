//
//  GoldenTestVectorsModel.swift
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

/// Strongly-typed Swift `Decodable` mirror of `golden-vectors.json` (schema v5).
/// Every suite is decoded directly by standard `JSONDecoder` with zero wildcards and no custom per-vector switches.
struct GoldenTestVectorsFile: Decodable, Sendable {
  let schemaVersion: Int
  let vectorsVersion: Int
  let title: String
  let description: String
  let suites: GoldenTestSuites

  enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version"
    case vectorsVersion = "vectors_version"
    case title
    case description
    case suites
  }
}

struct GoldenTestSuites: Decodable, Sendable {
  let geodesicDistance: [GoldenGeodesicDistanceVector]
  let greatCircleBearing: [GoldenGreatCircleBearingVector]
  let invalidCoordinates: [GoldenInvalidCoordinateVector]
  let crossTrackError: [GoldenCrossTrackErrorVector]
  let activeLegEvaluation: [GoldenActiveLegEvaluationVector]
  let projections: [GoldenProjectionVector]
  let measureToolInitialPin: [GoldenMeasureToolInitialPinVector]
  let antimeridianPolylineSplit: [GoldenAntiMeridianSplitVector]
  let angleNormalization: [GoldenAngleNormalizationVector]
  let trueMagneticConversion: [GoldenTrueMagneticConversionVector]
  let wmmDecimalYear: [GoldenWmmDecimalYearVector]
  let wmmDeclination: [GoldenWmmDeclinationVector]
  let solarEphemeris: [GoldenSolarEphemerisVector]
  let mbtilesPointProjection: [GoldenMbtilesPointProjectionVector]
  let mbtilesBoundsTiles: [GoldenMbtilesBoundsTilesVector]
  let mbtilesTileBounds: [GoldenMbtilesTileBoundsVector]
  let boundingBoxContains: [GoldenBoundingBoxContainsVector]
  let tileOverzoomCrop: [GoldenTileOverzoomCropVector]
  let geogarageKeyDerivation: [GoldenGeoGarageKeyDerivationVector]
  let coordinateStructuredParse: [GoldenCoordinateStructuredParseVector]
  let coordinateFreeformParse: [GoldenCoordinateFreeformParseVector]
  let coordinateRoundingCarry: [GoldenCoordinateRoundingCarryVector]
  let activeRouteTransitions: [GoldenActiveRouteTransitionVector]
  let activeNavigationScenarios: [GoldenActiveNavigationScenarioVector]
  let instrumentDampingScenarios: [GoldenInstrumentDampingScenarioVector]
  let trackTelemetryScenarios: [GoldenTrackTelemetryScenarioVector]
  let anchorWatchScenarios: [GoldenAnchorWatchScenarioVector]
  let barometerEvaluation: [GoldenBarometerEvaluationVector]
  let barometerOlsRegression: [GoldenBarometerOlsRegressionVector]
  let barometerScenarios: [GoldenBarometerScenarioVector]

  enum CodingKeys: String, CodingKey {
    case geodesicDistance = "geodesic_distance"
    case greatCircleBearing = "great_circle_bearing"
    case invalidCoordinates = "invalid_coordinates"
    case crossTrackError = "cross_track_error"
    case activeLegEvaluation = "active_leg_evaluation"
    case projections
    case measureToolInitialPin = "measure_tool_initial_pin"
    case antimeridianPolylineSplit = "antimeridian_polyline_split"
    case angleNormalization = "angle_normalization"
    case trueMagneticConversion = "true_magnetic_conversion"
    case wmmDecimalYear = "wmm_decimal_year"
    case wmmDeclination = "wmm_declination"
    case solarEphemeris = "solar_ephemeris"
    case mbtilesPointProjection = "mbtiles_point_projection"
    case mbtilesBoundsTiles = "mbtiles_bounds_tiles"
    case mbtilesTileBounds = "mbtiles_tile_bounds"
    case boundingBoxContains = "bounding_box_contains"
    case tileOverzoomCrop = "tile_overzoom_crop"
    case geogarageKeyDerivation = "geogarage_key_derivation"
    case coordinateStructuredParse = "coordinate_structured_parse"
    case coordinateFreeformParse = "coordinate_freeform_parse"
    case coordinateRoundingCarry = "coordinate_rounding_carry"
    case activeRouteTransitions = "active_route_transitions"
    case activeNavigationScenarios = "active_navigation_scenarios"
    case instrumentDampingScenarios = "instrument_damping_scenarios"
    case trackTelemetryScenarios = "track_telemetry_scenarios"
    case anchorWatchScenarios = "anchor_watch_scenarios"
    case barometerEvaluation = "barometer_evaluation"
    case barometerOlsRegression = "barometer_ols_regression"
    case barometerScenarios = "barometer_scenarios"
  }
}

// MARK: - Shared Primitives

enum GoldenConformanceBasis: String, Decodable, Sendable {
  case verifiedInTests = "verified_in_tests"
  case safetyInvariantTarget = "safety_invariant_target"
}

struct GoldenCoordinate: Decodable, Sendable {
  let latDeg: Double
  let lonDeg: Double

  enum CodingKeys: String, CodingKey {
    case latDeg = "lat_deg"
    case lonDeg = "lon_deg"
  }

  var clCoordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latDeg, longitude: lonDeg)
  }
}

struct GoldenFloatInput: Decodable, Sendable {
  enum Kind: String, Decodable, Sendable {
    case finite
    case nan
    case posInfinity = "pos_infinity"
    case negInfinity = "neg_infinity"
  }

  let kind: Kind
  let valueDeg: Double?

  enum CodingKeys: String, CodingKey {
    case kind
    case valueDeg = "value_deg"
  }

  var doubleValue: Double {
    switch kind {
    case .finite: return valueDeg ?? .nan
    case .nan: return .nan
    case .posInfinity: return .infinity
    case .negInfinity: return -.infinity
    }
  }
}

struct GoldenRawBoundingBox: Decodable, Sendable {
  let southWestLat: GoldenFloatInput
  let southWestLon: GoldenFloatInput
  let northEastLat: GoldenFloatInput
  let northEastLon: GoldenFloatInput

  enum CodingKeys: String, CodingKey {
    case southWestLat = "south_west_lat"
    case southWestLon = "south_west_lon"
    case northEastLat = "north_east_lat"
    case northEastLon = "north_east_lon"
  }

  var southWestCoordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: southWestLat.doubleValue, longitude: southWestLon.doubleValue)
  }

  var northEastCoordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: northEastLat.doubleValue, longitude: northEastLon.doubleValue)
  }
}

// MARK: - Geodesy & Navigation Vectors

struct GoldenGeodesicDistanceVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let origin: GoldenCoordinate
  let destination: GoldenCoordinate
  let expectedDistanceM: Double
  let toleranceM: Double
  let expectedDistanceNm: Double?
  let toleranceNm: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, origin, destination
    case conformanceBasis = "conformance_basis"
    case expectedDistanceM = "expected_distance_m"
    case toleranceM = "tolerance_m"
    case expectedDistanceNm = "expected_distance_nm"
    case toleranceNm = "tolerance_nm"
  }
}

struct GoldenGreatCircleBearingVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let origin: GoldenCoordinate
  let destination: GoldenCoordinate
  let expectedBearingDegTrue: Double?
  let toleranceDeg: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, origin, destination
    case conformanceBasis = "conformance_basis"
    case expectedBearingDegTrue = "expected_bearing_deg_true"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenInvalidCoordinateVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let origin: GoldenCoordinate
  let destinationLat: GoldenFloatInput
  let destinationLon: GoldenFloatInput

  enum CodingKeys: String, CodingKey {
    case id, description, origin
    case conformanceBasis = "conformance_basis"
    case destinationLat = "destination_lat"
    case destinationLon = "destination_lon"
  }
}

struct GoldenCrossTrackErrorVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let legOrigin: GoldenCoordinate
  let legDestination: GoldenCoordinate
  let vessel: GoldenCoordinate
  let expectedXteM: Double?
  let toleranceM: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, vessel
    case conformanceBasis = "conformance_basis"
    case legOrigin = "leg_origin"
    case legDestination = "leg_destination"
    case expectedXteM = "expected_xte_m"
    case toleranceM = "tolerance_m"
  }
}

struct GoldenActiveLegEvaluationVector: Decodable, Sendable {
  struct Vessel: Decodable, Sendable {
    let latDeg: Double
    let lonDeg: Double
    let sogKt: Double?
    let cogDegTrue: Double?
    let courseState: String
    let gpsState: String

    enum CodingKeys: String, CodingKey {
      case latDeg = "lat_deg"
      case lonDeg = "lon_deg"
      case sogKt = "sog_kt"
      case cogDegTrue = "cog_deg_true"
      case courseState = "course_state"
      case gpsState = "gps_state"
    }
  }

  struct Expected: Decodable, Sendable {
    let eligibleForOriginLock: Bool
    let hasArrived: Bool
    let btwDegTrue: Double?
    let rngM: Double?
    let xteM: Double?
    let vmgKt: Double?
    let ttgS: Double?

    enum CodingKeys: String, CodingKey {
      case eligibleForOriginLock = "eligible_for_origin_lock"
      case hasArrived = "has_arrived"
      case btwDegTrue = "btw_deg_true"
      case rngM = "rng_m"
      case xteM = "xte_m"
      case vmgKt = "vmg_kt"
      case ttgS = "ttg_s"
    }
  }

  struct Tolerance: Decodable, Sendable {
    let btwDegTrue: Double?
    let rngM: Double?
    let xteM: Double?
    let vmgKt: Double?
    let ttgS: Double?

    enum CodingKeys: String, CodingKey {
      case btwDegTrue = "btw_deg_true"
      case rngM = "rng_m"
      case xteM = "xte_m"
      case vmgKt = "vmg_kt"
      case ttgS = "ttg_s"
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let legOrigin: GoldenCoordinate?
  let legDestination: GoldenCoordinate
  let arrivalRadiusM: Double
  let vessel: Vessel
  let expected: Expected
  let tolerance: Tolerance

  enum CodingKeys: String, CodingKey {
    case id, description, vessel, expected, tolerance
    case conformanceBasis = "conformance_basis"
    case legOrigin = "leg_origin"
    case legDestination = "leg_destination"
    case arrivalRadiusM = "arrival_radius_m"
  }
}

struct GoldenProjectionVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let model: String
  let origin: GoldenCoordinate
  let distanceM: Double
  let bearingDegTrue: Double
  let expectedDestination: GoldenCoordinate?
  let toleranceDeg: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, model, origin
    case conformanceBasis = "conformance_basis"
    case distanceM = "distance_m"
    case bearingDegTrue = "bearing_deg_true"
    case expectedDestination = "expected_destination"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenMeasureToolInitialPinVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let origin: GoldenCoordinate
  let mapScaleMPerPt: Double?
  let zoomLevel: Double
  let chartDirectionDeg: Double
  let screenDistancePt: Double
  let expectedDistanceM: Double
  let toleranceDistanceM: Double
  let expectedBearingDegTrue: Double
  let toleranceBearingDeg: Double

  enum CodingKeys: String, CodingKey {
    case id, description, origin
    case conformanceBasis = "conformance_basis"
    case mapScaleMPerPt = "map_scale_m_per_pt"
    case zoomLevel = "zoom_level"
    case chartDirectionDeg = "chart_direction_deg"
    case screenDistancePt = "screen_distance_pt"
    case expectedDistanceM = "expected_distance_m"
    case toleranceDistanceM = "tolerance_distance_m"
    case expectedBearingDegTrue = "expected_bearing_deg_true"
    case toleranceBearingDeg = "tolerance_bearing_deg"
  }
}

struct GoldenAntiMeridianSplitVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let inputCoordinates: [GoldenCoordinate]
  let expectedParts: [[GoldenCoordinate]]
  let toleranceDeg: Double

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case inputCoordinates = "input_coordinates"
    case expectedParts = "expected_parts"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenAngleNormalizationVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let inputDeg: Double
  let expectedNormalizedDeg: Double
  let toleranceDeg: Double
  let expectedBearingFormatted: String

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case inputDeg = "input_deg"
    case expectedNormalizedDeg = "expected_normalized_deg"
    case toleranceDeg = "tolerance_deg"
    case expectedBearingFormatted = "expected_bearing_formatted"
  }
}

struct GoldenTrueMagneticConversionVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let trueDeg: Double
  let declinationDeg: Double
  let expectedMagneticDeg: Double
  let toleranceDeg: Double
  let expectedDeclinationFormatted: String

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case trueDeg = "true_deg"
    case declinationDeg = "declination_deg"
    case expectedMagneticDeg = "expected_magnetic_deg"
    case toleranceDeg = "tolerance_deg"
    case expectedDeclinationFormatted = "expected_declination_formatted"
  }
}

// MARK: - Earth, Magnetism, Ephemeris & Cartography Vectors

struct GoldenWmmDecimalYearVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let inputIso8601Utc: String
  let expectedDecimalYear: Double
  let tolerance: Double

  enum CodingKeys: String, CodingKey {
    case id, description, tolerance
    case conformanceBasis = "conformance_basis"
    case inputIso8601Utc = "input_iso8601_utc"
    case expectedDecimalYear = "expected_decimal_year"
  }
}

struct GoldenWmmDeclinationVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let latDeg: Double
  let lonDeg: Double
  let altitudeM: Double
  let decimalYear: Double
  let modelPresent: Bool
  let expectedDeclinationDeg: Double?
  let toleranceDeg: Double?

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case latDeg = "lat_deg"
    case lonDeg = "lon_deg"
    case altitudeM = "altitude_m"
    case decimalYear = "decimal_year"
    case modelPresent = "model_present"
    case expectedDeclinationDeg = "expected_declination_deg"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenSolarEphemerisVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let latDeg: Double
  let lonDeg: Double
  let referenceIso8601Utc: String
  let timeZoneIana: String
  let expectedDaylightKind: String
  let expectedSunriseIso8601Utc: String?
  let expectedSunsetIso8601Utc: String?
  let expectedTwilightKind: String
  let expectedDawnIso8601Utc: String?
  let expectedDuskIso8601Utc: String?
  let expectedSolarNoonElevationDeg: Double
  let timeToleranceS: Double?
  let elevationToleranceDeg: Double

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case latDeg = "lat_deg"
    case lonDeg = "lon_deg"
    case referenceIso8601Utc = "reference_iso8601_utc"
    case timeZoneIana = "time_zone_iana"
    case expectedDaylightKind = "expected_daylight_kind"
    case expectedSunriseIso8601Utc = "expected_sunrise_iso8601_utc"
    case expectedSunsetIso8601Utc = "expected_sunset_iso8601_utc"
    case expectedTwilightKind = "expected_twilight_kind"
    case expectedDawnIso8601Utc = "expected_dawn_iso8601_utc"
    case expectedDuskIso8601Utc = "expected_dusk_iso8601_utc"
    case expectedSolarNoonElevationDeg = "expected_solar_noon_elevation_deg"
    case timeToleranceS = "time_tolerance_s"
    case elevationToleranceDeg = "elevation_tolerance_deg"
  }
}

struct GoldenMbtilesPointProjectionVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let latDeg: Double
  let lonDeg: Double
  let zoom: Int
  let expectedTileX: Int?
  let expectedTileY: Int?
  let expectedTmsRow: Int?

  enum CodingKeys: String, CodingKey {
    case id, description, zoom
    case conformanceBasis = "conformance_basis"
    case latDeg = "lat_deg"
    case lonDeg = "lon_deg"
    case expectedTileX = "expected_tile_x"
    case expectedTileY = "expected_tile_y"
    case expectedTmsRow = "expected_tms_row"
  }
}

struct GoldenMbtilesBoundsTilesVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let southWest: GoldenCoordinate
  let northEast: GoldenCoordinate
  let zoom: Int
  let clampLatitude: Bool
  let expectedTileCount: Int
  let expectedXColumns: [Int]?

  enum CodingKeys: String, CodingKey {
    case id, description, zoom
    case conformanceBasis = "conformance_basis"
    case southWest = "south_west"
    case northEast = "north_east"
    case clampLatitude = "clamp_latitude"
    case expectedTileCount = "expected_tile_count"
    case expectedXColumns = "expected_x_columns"
  }
}

struct GoldenMbtilesTileBoundsVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let zoom: Int
  let x: Int
  let y: Int
  let expectedSouthWest: GoldenCoordinate?
  let expectedNorthEast: GoldenCoordinate?
  let toleranceDeg: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, zoom, x, y
    case conformanceBasis = "conformance_basis"
    case expectedSouthWest = "expected_south_west"
    case expectedNorthEast = "expected_north_east"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenBoundingBoxContainsVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let outer: GoldenRawBoundingBox
  let inner: GoldenRawBoundingBox
  let expectedContains: Bool

  enum CodingKeys: String, CodingKey {
    case id, description, outer, inner
    case conformanceBasis = "conformance_basis"
    case expectedContains = "expected_contains"
  }
}

struct GoldenTileOverzoomCropVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let targetZ: Int
  let targetX: Int
  let targetY: Int
  let zoomOffset: Int
  let tileWidthPx: Int
  let tileHeightPx: Int
  let expectedCroppable: Bool
  let expectedAncestorZ: Int?
  let expectedAncestorX: Int?
  let expectedAncestorY: Int?
  let expectedCropXPx: Int?
  let expectedCropYPx: Int?
  let expectedCropWidthPx: Int?
  let expectedCropHeightPx: Int?

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case targetZ = "target_z"
    case targetX = "target_x"
    case targetY = "target_y"
    case zoomOffset = "zoom_offset"
    case tileWidthPx = "tile_width_px"
    case tileHeightPx = "tile_height_px"
    case expectedCroppable = "expected_croppable"
    case expectedAncestorZ = "expected_ancestor_z"
    case expectedAncestorX = "expected_ancestor_x"
    case expectedAncestorY = "expected_ancestor_y"
    case expectedCropXPx = "expected_crop_x_px"
    case expectedCropYPx = "expected_crop_y_px"
    case expectedCropWidthPx = "expected_crop_width_px"
    case expectedCropHeightPx = "expected_crop_height_px"
  }
}

struct GoldenGeoGarageKeyDerivationVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let sharedSecret: String
  let customerId: String
  let expectedPassphrase: String

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case sharedSecret = "shared_secret"
    case customerId = "customer_id"
    case expectedPassphrase = "expected_passphrase"
  }
}

// MARK: - Coordinate Parsing Vectors

struct GoldenCoordinateStructuredParseVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let format: String
  let axis: String
  let hemisphere: String
  let degreesText: String
  let minutesText: String?
  let secondsText: String?
  let expectedDecimalDeg: Double?
  let toleranceDeg: Double?
  let expectedError: String?

  enum CodingKeys: String, CodingKey {
    case id, description, format, axis, hemisphere
    case conformanceBasis = "conformance_basis"
    case degreesText = "degrees_text"
    case minutesText = "minutes_text"
    case secondsText = "seconds_text"
    case expectedDecimalDeg = "expected_decimal_deg"
    case toleranceDeg = "tolerance_deg"
    case expectedError = "expected_error"
  }
}

struct GoldenCoordinateFreeformParseVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let inputText: String
  let expectedFormat: String?
  let expectedCoordinate: GoldenCoordinate?
  let toleranceDeg: Double?

  enum CodingKeys: String, CodingKey {
    case id, description
    case conformanceBasis = "conformance_basis"
    case inputText = "input_text"
    case expectedFormat = "expected_format"
    case expectedCoordinate = "expected_coordinate"
    case toleranceDeg = "tolerance_deg"
  }
}

struct GoldenCoordinateRoundingCarryVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let format: String
  let axis: String
  let decimalDeg: Double
  let expectedHemisphere: String
  let expectedDegrees: Int
  let expectedMinutesInt: Int?
  let expectedMinutesFormatted: String
  let expectedSecondsFormatted: String?

  enum CodingKeys: String, CodingKey {
    case id, description, format, axis
    case conformanceBasis = "conformance_basis"
    case decimalDeg = "decimal_deg"
    case expectedHemisphere = "expected_hemisphere"
    case expectedDegrees = "expected_degrees"
    case expectedMinutesInt = "expected_minutes_int"
    case expectedMinutesFormatted = "expected_minutes_formatted"
    case expectedSecondsFormatted = "expected_seconds_formatted"
  }
}

// MARK: - Route, Instrument, Track, Anchor & Barometer Scenarios

struct GoldenActiveRouteStateSnapshot: Decodable, Sendable {
  let direction: String
  let targetIndex: Int
  let originKind: String
  let lockedOrigin: GoldenCoordinate?

  enum CodingKeys: String, CodingKey {
    case direction
    case targetIndex = "target_index"
    case originKind = "origin_kind"
    case lockedOrigin = "locked_origin"
  }
}

struct GoldenActiveRouteTransitionVector: Decodable, Sendable {
  struct Command: Decodable, Sendable {
    let kind: String
    let targetIndex: Int?
    let coordinate: GoldenCoordinate?

    enum CodingKeys: String, CodingKey {
      case kind, coordinate
      case targetIndex = "target_index"
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let pointCount: Int
  let initial: GoldenActiveRouteStateSnapshot
  let command: Command
  let expectedResult: GoldenActiveRouteStateSnapshot?

  enum CodingKeys: String, CodingKey {
    case id, description, initial, command
    case conformanceBasis = "conformance_basis"
    case pointCount = "point_count"
    case expectedResult = "expected_result"
  }
}

struct GoldenActiveNavigationScenarioVector: Decodable, Sendable {
  struct Vessel: Decodable, Sendable {
    let latDeg: Double
    let lonDeg: Double
    let gpsState: String

    enum CodingKeys: String, CodingKey {
      case latDeg = "lat_deg"
      case lonDeg = "lon_deg"
      case gpsState = "gps_state"
    }
  }

  struct Expected: Decodable, Sendable {
    let isActive: Bool
    let direction: String?
    let targetIndex: Int?

    enum CodingKeys: String, CodingKey {
      case isActive = "is_active"
      case direction
      case targetIndex = "target_index"
    }
  }

  struct Step: Decodable, Sendable {
    let eventType: String
    let direction: String?
    let targetIndex: Int?
    let vessel: Vessel?
    let expected: Expected

    enum CodingKeys: String, CodingKey {
      case eventType = "event_type"
      case direction
      case targetIndex = "target_index"
      case vessel, expected
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let divergenceNote: String?
  let routePoints: [GoldenCoordinate]
  let steps: [Step]

  enum CodingKeys: String, CodingKey {
    case id, description, steps
    case conformanceBasis = "conformance_basis"
    case divergenceNote = "divergence_note"
    case routePoints = "route_points"
  }
}

struct GoldenInstrumentDampingScenarioVector: Decodable, Sendable {
  struct Config: Decodable, Sendable {
    let cogDampingDurationS: Double
    let staleThresholdS: Double
    let unfilteredHeartbeat: Bool

    enum CodingKeys: String, CodingKey {
      case cogDampingDurationS = "cog_damping_duration_s"
      case staleThresholdS = "stale_threshold_s"
      case unfilteredHeartbeat = "unfiltered_heartbeat"
    }
  }

  struct Fix: Decodable, Sendable {
    let latDeg: Double
    let lonDeg: Double
    let horizontalAccuracyM: Double
    let sogKt: Double?
    let cogDegTrue: Double?
    let signalState: String
    let fixAgeS: Double

    enum CodingKeys: String, CodingKey {
      case latDeg = "lat_deg"
      case lonDeg = "lon_deg"
      case horizontalAccuracyM = "horizontal_accuracy_m"
      case sogKt = "sog_kt"
      case cogDegTrue = "cog_deg_true"
      case signalState = "signal_state"
      case fixAgeS = "fix_age_s"
    }
  }

  struct Expected: Decodable, Sendable {
    let gpsState: String
    let courseState: String
    let smoothedCogDegTrue: Double?
    let cogToleranceDeg: Double?
    let smoothedSogKt: Double?
    let sogToleranceKt: Double?

    enum CodingKeys: String, CodingKey {
      case gpsState = "gps_state"
      case courseState = "course_state"
      case smoothedCogDegTrue = "smoothed_cog_deg_true"
      case cogToleranceDeg = "cog_tolerance_deg"
      case smoothedSogKt = "smoothed_sog_kt"
      case sogToleranceKt = "sog_tolerance_kt"
    }
  }

  struct Step: Decodable, Sendable {
    let tSeconds: Double
    let eventType: String
    let fix: Fix?
    let expected: Expected

    enum CodingKeys: String, CodingKey {
      case tSeconds = "t_seconds"
      case eventType = "event_type"
      case fix, expected
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let divergenceNote: String?
  let config: Config
  let steps: [Step]

  enum CodingKeys: String, CodingKey {
    case id, description, config, steps
    case conformanceBasis = "conformance_basis"
    case divergenceNote = "divergence_note"
  }
}

struct GoldenTrackTelemetryScenarioVector: Decodable, Sendable {
  struct Filters: Decodable, Sendable {
    let minDistanceM: Double
    let minTimeIntervalS: Double

    enum CodingKeys: String, CodingKey {
      case minDistanceM = "min_distance_m"
      case minTimeIntervalS = "min_time_interval_s"
    }
  }

  struct Fix: Decodable, Sendable {
    let latDeg: Double
    let lonDeg: Double
    let horizontalAccuracyM: Double
    let sogKt: Double?

    enum CodingKeys: String, CodingKey {
      case latDeg = "lat_deg"
      case lonDeg = "lon_deg"
      case horizontalAccuracyM = "horizontal_accuracy_m"
      case sogKt = "sog_kt"
    }
  }

  struct Expected: Decodable, Sendable {
    let outcome: String?
    let state: String
    let totalPointCount: Int
    let totalDistanceM: Double?
    let distanceToleranceM: Double?
    let totalDurationS: Double?
    let durationToleranceS: Double?

    enum CodingKeys: String, CodingKey {
      case outcome, state
      case totalPointCount = "total_point_count"
      case totalDistanceM = "total_distance_m"
      case distanceToleranceM = "distance_tolerance_m"
      case totalDurationS = "total_duration_s"
      case durationToleranceS = "duration_tolerance_s"
    }
  }

  struct Step: Decodable, Sendable {
    let tSeconds: Double
    let eventType: String
    let fix: Fix?
    let expected: Expected

    enum CodingKeys: String, CodingKey {
      case tSeconds = "t_seconds"
      case eventType = "event_type"
      case fix, expected
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let filters: Filters
  let steps: [Step]

  enum CodingKeys: String, CodingKey {
    case id, description, filters, steps
    case conformanceBasis = "conformance_basis"
  }
}

struct GoldenAnchorWatchScenarioVector: Decodable, Sendable {
  struct Config: Decodable, Sendable {
    let anchor: GoldenCoordinate?
    let radiusM: Double
    let requiredAccuracyM: Double
    let fixesInsideToResolve: Int

    enum CodingKeys: String, CodingKey {
      case anchor
      case radiusM = "radius_m"
      case requiredAccuracyM = "required_accuracy_m"
      case fixesInsideToResolve = "fixes_inside_to_resolve"
    }
  }

  struct Fix: Decodable, Sendable {
    let latDeg: Double
    let lonDeg: Double
    let horizontalAccuracyM: Double
    let signalState: String
    let fixAgeS: Double

    enum CodingKeys: String, CodingKey {
      case latDeg = "lat_deg"
      case lonDeg = "lon_deg"
      case horizontalAccuracyM = "horizontal_accuracy_m"
      case signalState = "signal_state"
      case fixAgeS = "fix_age_s"
    }
  }

  struct Expected: Decodable, Sendable {
    let status: String
    let anchorCoordinate: GoldenCoordinate?
    let triggerReason: String?
    let isMuted: Bool
    let isSensorDegraded: Bool
    let isSignalUncertain: Bool
    let sirenActive: Bool
    let criticalNotificationSent: Bool
    let distanceM: Double?
    let distanceToleranceM: Double?

    enum CodingKeys: String, CodingKey {
      case status
      case anchorCoordinate = "anchor_coordinate"
      case triggerReason = "trigger_reason"
      case isMuted = "is_muted"
      case isSensorDegraded = "is_sensor_degraded"
      case isSignalUncertain = "is_signal_uncertain"
      case sirenActive = "siren_active"
      case criticalNotificationSent = "critical_notification_sent"
      case distanceM = "distance_m"
      case distanceToleranceM = "distance_tolerance_m"
    }
  }

  struct Step: Decodable, Sendable {
    let tSeconds: Double
    let eventType: String
    let fix: Fix?
    let expected: Expected

    enum CodingKeys: String, CodingKey {
      case tSeconds = "t_seconds"
      case eventType = "event_type"
      case fix, expected
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let divergenceNote: String?
  let config: Config
  let steps: [Step]

  enum CodingKeys: String, CodingKey {
    case id, description, config, steps
    case conformanceBasis = "conformance_basis"
    case divergenceNote = "divergence_note"
  }
}

struct GoldenBarometerSample: Decodable, Sendable {
  let tSeconds: Double
  let pressureHpa: Double

  enum CodingKeys: String, CodingKey {
    case tSeconds = "t_seconds"
    case pressureHpa = "pressure_hpa"
  }
}

struct GoldenBarometerEvaluationVector: Decodable, Sendable {
  struct ExpectedBySensitivity: Decodable, Sendable {
    let high: String?
    let medium: String?
    let low: String?
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let divergenceNote: String?
  let samples: [GoldenBarometerSample]
  let expectedMaxDrop1hHpa: Double?
  let expectedMaxDrop3hHpa: Double?
  let expectedTrend3hHpa: Double?
  let toleranceHpa: Double
  let expectedAlarmBySensitivity: ExpectedBySensitivity

  enum CodingKeys: String, CodingKey {
    case id, description, samples
    case conformanceBasis = "conformance_basis"
    case divergenceNote = "divergence_note"
    case expectedMaxDrop1hHpa = "expected_max_drop_1h_hpa"
    case expectedMaxDrop3hHpa = "expected_max_drop_3h_hpa"
    case expectedTrend3hHpa = "expected_trend_3h_hpa"
    case toleranceHpa = "tolerance_hpa"
    case expectedAlarmBySensitivity = "expected_alarm_by_sensitivity"
  }
}

struct GoldenBarometerOlsRegressionVector: Decodable, Sendable {
  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let windowDurationS: Double
  let samples: [GoldenBarometerSample]
  let expectedTrendHpa: Double?
  let toleranceHpa: Double?

  enum CodingKeys: String, CodingKey {
    case id, description, samples
    case conformanceBasis = "conformance_basis"
    case windowDurationS = "window_duration_s"
    case expectedTrendHpa = "expected_trend_hpa"
    case toleranceHpa = "tolerance_hpa"
  }
}

struct GoldenBarometerScenarioVector: Decodable, Sendable {
  struct Config: Decodable, Sendable {
    let sensitivity: String
    let alarmEnabled: Bool
    let initialOffsetHpa: Double

    enum CodingKeys: String, CodingKey {
      case sensitivity
      case alarmEnabled = "alarm_enabled"
      case initialOffsetHpa = "initial_offset_hpa"
    }
  }

  struct Expected: Decodable, Sendable {
    let published: Bool
    let currentPressureHpa: Double?
    let pressureToleranceHpa: Double?
    let sensorState: String
    let alarmLevel: String?
    let notificationSent: Bool

    enum CodingKeys: String, CodingKey {
      case published
      case currentPressureHpa = "current_pressure_hpa"
      case pressureToleranceHpa = "pressure_tolerance_hpa"
      case sensorState = "sensor_state"
      case alarmLevel = "alarm_level"
      case notificationSent = "notification_sent"
    }
  }

  struct Step: Decodable, Sendable {
    let tSeconds: Double
    let eventType: String
    let rawPressureHpa: Double?
    let offsetHpa: Double?
    let sensitivity: String?
    let alarmEnabled: Bool?
    let expected: Expected

    enum CodingKeys: String, CodingKey {
      case tSeconds = "t_seconds"
      case eventType = "event_type"
      case rawPressureHpa = "raw_pressure_hpa"
      case offsetHpa = "offset_hpa"
      case sensitivity
      case alarmEnabled = "alarm_enabled"
      case expected
    }
  }

  let id: String
  let description: String
  let conformanceBasis: GoldenConformanceBasis
  let divergenceNote: String?
  let config: Config
  let steps: [Step]

  enum CodingKeys: String, CodingKey {
    case id, description, config, steps
    case conformanceBasis = "conformance_basis"
    case divergenceNote = "divergence_note"
  }
}

// MARK: - Fixture Loader

private final class GoldenVectorsBundleFinder {}

enum GoldenTestVectorsFixture {
  static let expectedSchemaVersion = 5

  /// Resolves `golden-vectors.json` from the `SillageTests` test bundle (with a same-folder
  /// `#filePath` fallback for non-bundled test runners).
  private static func locateFileURL() -> URL? {
    let testBundle = Bundle(for: GoldenVectorsBundleFinder.self)
    if let bundleURL = testBundle.url(forResource: "golden-vectors", withExtension: "json") {
      return bundleURL
    }
    let localURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .appendingPathComponent("golden-vectors.json")
    return FileManager.default.fileExists(atPath: localURL.path) ? localURL : nil
  }

  static func load() throws -> GoldenTestVectorsFile {
    let url = try #require(
      locateFileURL(),
      "golden-vectors.json not found in SillageTests bundle"
    )
    let data = try Data(contentsOf: url)
    let decoded = try JSONDecoder().decode(GoldenTestVectorsFile.self, from: data)
    #expect(decoded.schemaVersion == expectedSchemaVersion)
    #expect(decoded.vectorsVersion >= 1)
    return decoded
  }

  static func parseISO8601UTC(_ string: String) throws -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    formatter.timeZone = .gmt
    return try #require(formatter.date(from: string), "Invalid ISO-8601 UTC timestamp: \(string)")
  }
}

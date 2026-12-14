//
//  ScreenshotConfig.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation
import CoreLocation

/// Declarative per-locale configuration loaded from `AppStore/screenshots/<locale>/config.json`
/// when launching the app with `--screenshot-config <path> --screenshot-shot <shotID>`.
struct ScreenshotConfig: Codable, Sendable {
  let locale: String
  let appleLanguage: String
  let appleLocale: String
  let regionName: String
  let chart: ScreenshotChartConfig
  let vessel: ScreenshotVesselConfig
  let waypoints: [ScreenshotWaypointConfig]
  let track: ScreenshotTrackConfig
  let shots: [String: ScreenshotShotConfig]

  /// Loads and decodes a JSON screenshot config file from disk.
  static func load(from path: String) throws -> ScreenshotConfig {
    let url = URL(fileURLWithPath: path)
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(ScreenshotConfig.self, from: data)
  }
}

struct ScreenshotChartConfig: Codable, Sendable {
  enum ChartType: String, Codable, Sendable {
    case openSeaMap
    case geoGarage
    case localMBTiles
  }

  let type: ChartType
  let layerId: String?
  let fileName: String?
}

struct ScreenshotCoordinate: Codable, Sendable {
  let lat: Double
  let lon: Double

  var clCoordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: lat, longitude: lon)
  }
}

struct ScreenshotCamera: Codable, Sendable {
  let lat: Double
  let lon: Double
  let zoom: Double

  var clCoordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: lat, longitude: lon)
  }
}

struct ScreenshotVesselConfig: Codable, Sendable {
  let legOrigin: ScreenshotCoordinate
  let coordinate: ScreenshotCoordinate
  let sogKnots: Double
  let cogDeg: Double
  let horizontalAccuracyMeters: Double
}

struct ScreenshotWaypointConfig: Codable, Sendable {
  let id: String
  let name: String
  let description: String
  let colorHex: String
  let lat: Double
  let lon: Double

  func toDomainModel(timestamp: Date) -> Waypoint {
    Waypoint(
      id: id,
      name: name,
      description: description,
      colorHex: colorHex,
      isVisible: true,
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      timestamp: timestamp
    )
  }
}

struct ScreenshotTrackConfig: Codable, Sendable {
  let id: String
  let name: String
  let description: String
  let startLocation: String
  let endLocation: String
  let colorHex: String
  let start: ScreenshotCoordinate
  let end: ScreenshotCoordinate
  let durationMinutes: Double
}

struct ScreenshotBoundsConfig: Codable, Sendable {
  let southWest: ScreenshotCoordinate
  let northEast: ScreenshotCoordinate

  var geographicBounds: GeographicBoundingBox {
    GeographicBoundingBox(
      southWest: southWest.clCoordinate,
      northEast: northEast.clCoordinate
    )
  }
}

struct ScreenshotShotConfig: Codable, Sendable {
  enum ShotType: String, Codable, Sendable {
    case navigation
    case anchor
    case routeBuilder
    case barometer
    case measure
    case offline
    case pointInfo
  }

  let type: ShotType
  let targetWaypointId: String?
  let target: ScreenshotCoordinate?
  let anchor: ScreenshotCoordinate?
  let radiusMeters: Double?
  let swingRadiusMeters: Double?
  let points: [ScreenshotCoordinate]?
  let aimAt: ScreenshotCoordinate?
  let preset: String?
  let pinA: ScreenshotCoordinate?
  let pinB: ScreenshotCoordinate?
  let bounds: ScreenshotBoundsConfig?
  let camera: ScreenshotCamera
}

/// Resolved launch request pairing a decoded locale config with the single shot being captured.
struct ScreenshotShotRequest: Sendable {
  let config: ScreenshotConfig
  let shotID: String
  let shot: ScreenshotShotConfig
  let readyFilePath: String?
}
#endif

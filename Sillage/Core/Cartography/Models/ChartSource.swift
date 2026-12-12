//
//  ChartSource.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Pure domain identifier for the active nautical chart basemap source.
public enum ChartSource: Equatable, Sendable {
  case localMBTiles(url: URL)
  case remoteGeoGarage(clientID: String, layerID: String)
  case openSeaMap
}

/// Geographic bounding box extracted from an MBTiles `metadata` table.
public struct MBTilesBounds: Equatable, Sendable {
  public let minLon: Double
  public let minLat: Double
  public let maxLon: Double
  public let maxLat: Double

  nonisolated public init(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double) {
    self.minLon = minLon
    self.minLat = minLat
    self.maxLon = maxLon
    self.maxLat = maxLat
  }
}

/// Metadata extracted from a local `.mbtiles` archive.
public struct MBTilesMetadata: Equatable, Sendable {
  public let center: CLLocationCoordinate2D?
  public let defaultZoom: Double?
  public let bounds: MBTilesBounds?
  public let minZoom: Double?
  public let maxZoom: Double?

  nonisolated public init(
    center: CLLocationCoordinate2D? = nil,
    defaultZoom: Double? = nil,
    bounds: MBTilesBounds? = nil,
    minZoom: Double? = nil,
    maxZoom: Double? = nil
  ) {
    self.center = center
    self.defaultZoom = defaultZoom
    self.bounds = bounds
    self.minZoom = minZoom
    self.maxZoom = maxZoom
  }
}

/// Underlying cause preventing offline GeoGarage region selection or package downloading.
public enum OfflineAreaWarningReason: Equatable, Sendable {
  case unauthenticated
  case nonGeoGarageChartActive
}

//
//  GeoGarageOfflineTileProviderProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Defines the contract for providing offline raster tile data directly from downloaded SQLCipher packages.
protocol GeoGarageOfflineTileProviderProtocol: Sendable {
  /// Returns `true` if at least one downloaded offline package is registered for `layerID`.
  /// Awaits startup sync if pending so cold-launch callers never miss local packages.
  func hasPackages(forLayerID layerID: String) async -> Bool

  /// Returns `true` if a reusable downloaded offline package for `layerID` completely covers the
  /// geographic footprint of tile `(z, x, y)` and was downloaded with `zoomMax >= z`.
  /// Does not eagerly open unopened SQLCipher readers; returns `false` when bounds are absent
  /// or when the tile straddles a package boundary (fail-open to network).
  func coversTile(layerID: String, z: Int, x: Int, y: Int) async -> Bool

  /// Concurrently retrieves decrypted tile bytes for a given layer ID and XYZ coordinates.
  /// - Parameters:
  ///   - layerID: GeoGarage layer identifier (e.g. "shom", "ukho").
  ///   - z: Zoom level.
  ///   - x: Tile column.
  ///   - y: Tile row.
  /// - Returns: Decrypted tile data if found in any downloaded package for the layer, or `nil`.
  func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data?

  /// Synchronizes active offline packages and readers with the current download registry.
  /// - Parameters:
  ///   - downloads: Array of downloaded offline packages.
  ///   - sharedSecret: Partner shared secret for key derivation.
  ///   - customerID: User customer ID for key derivation.
  func reloadDownloads(
    _ downloads: [OfflineChartDownload],
    sharedSecret: String,
    customerID: String
  ) async

  /// Marks that an asynchronous startup sync is about to populate offline package descriptors
  /// so concurrent tile requests wait briefly instead of missing offline charts during cold launch.
  func beginInitialSync()

  /// Signals that the startup sync has finished (or been aborted) and unblocks any waiting tile requests.
  func completeInitialSync()

  /// Closes all active database readers and releases all resources.
  func close() async
}

extension GeoGarageOfflineTileProviderProtocol {
  func beginInitialSync() {}
  func completeInitialSync() {}
}

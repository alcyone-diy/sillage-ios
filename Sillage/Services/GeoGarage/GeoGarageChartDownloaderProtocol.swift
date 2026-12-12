//
//  GeoGarageChartDownloaderProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Protocol defining the chart download, streaming MD5 validation, and local storage lifecycle.
protocol GeoGarageChartDownloaderProtocol: Sendable {
  /// Downloads a generated package archive using background URLSession, validates its MD5 checksum in streaming mode,
  /// moves it into `Library/Application Support/GeoGarage/` (excluded from iCloud backup), deletes the server package,
  /// and records the download in the repository.
  func download(
    packageID: UUID,
    downloadURL: URL,
    expectedMD5: String,
    layerID: String,
    layerName: String,
    boundsWKT: String,
    zoomMax: Int?,
    accessToken: String,
    localID: UUID?,
    progressHandler: (@Sendable (Int64, Int64) -> Void)?
  ) async throws(CaasError) -> OfflineChartDownload

  /// Deletes the local MBTiles file from disk and removes the record from the download repository.
  func deleteLocalChart(id: UUID) async throws(CaasError)

  /// Cancels any background download tasks and deletes any staged files not matching `retainingPackageIDs`.
  func cleanupOrphanedDownloads(retainingPackageIDs: Set<UUID>) async
}

extension GeoGarageChartDownloaderProtocol {
  func cleanupOrphanedDownloads(retainingPackageIDs: Set<UUID>) async {}

  func download(
    packageID: UUID,
    downloadURL: URL,
    expectedMD5: String,
    layerID: String,
    layerName: String,
    boundsWKT: String,
    zoomMax: Int? = nil,
    accessToken: String,
    localID: UUID? = nil
  ) async throws(CaasError) -> OfflineChartDownload {
    try await download(
      packageID: packageID,
      downloadURL: downloadURL,
      expectedMD5: expectedMD5,
      layerID: layerID,
      layerName: layerName,
      boundsWKT: boundsWKT,
      zoomMax: zoomMax,
      accessToken: accessToken,
      localID: localID,
      progressHandler: nil
    )
  }
}

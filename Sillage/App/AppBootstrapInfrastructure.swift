//
//  AppBootstrapInfrastructure.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import MapLibre
import OSLog

/// Stateless low-level filesystem and network-protocol bootstrap helpers invoked by `AppEnvironment`.
enum AppBootstrapInfrastructure {

  /// Ensures the `Charts/` and `GeoGarage/` folders exist and are excluded from iCloud backup,
  /// migrates any legacy root `Documents/*.mbtiles` into `Documents/Charts/` and any legacy
  /// `Documents/GeoGarage/` archives into `Application Support/GeoGarage/`, schedules background
  /// creation of the user `ReadMe` file if absent, and schedules background cleanup of temporary
  /// GPX exports.
  nonisolated static func setupFileSystem(
    documentsDirectory: URL? = nil,
    applicationSupportDirectory: URL? = nil,
    temporaryDirectory: URL? = nil,
    fileManager: FileManager = .default
  ) throws {
    guard let docsURL = documentsDirectory ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
      throw NSError(
        domain: "AppEnvironmentError",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Document directory not found"]
      )
    }

    let chartsURL = try ChartStorageLocations.prepareChartsDirectory(in: docsURL, fileManager: fileManager)
    ChartStorageLocations.migrateLegacyRootMBTilesIfNeeded(
      fromDocuments: docsURL,
      toCharts: chartsURL,
      fileManager: fileManager
    )

    if let appSupportURL = applicationSupportDirectory
      ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      try prepareGeoGarageDirectory(in: appSupportURL, fileManager: fileManager)
      ChartStorageLocations.migrateLegacyGeoGarageChartsIfNeeded(
        fromDocuments: docsURL,
        toApplicationSupport: appSupportURL,
        fileManager: fileManager
      )
    } else {
      Logger.storage.error("❌ Application Support directory not found during filesystem bootstrap.")
    }

    let readmeURL = docsURL.appendingPathComponent("\(AppConstants.appName)_ReadMe.txt")
    if !fileManager.fileExists(atPath: readmeURL.path) {
      Task.detached(priority: .background) {
        writeReadMeIfMissing(at: readmeURL)
      }
    }

    let resolvedTempDir = temporaryDirectory ?? fileManager.temporaryDirectory
    Task.detached(priority: .background) {
      removeGPXExportsDirectoryIfPresent(in: resolvedTempDir)
    }

    Logger.storage.debug("⚓️ FileSystem ready: \(docsURL.path)")
  }

  /// Creates `<documentsDirectory>/Charts` synchronously if it does not already exist
  /// and excludes it from iCloud backups.
  nonisolated static func prepareChartsDirectory(
    in documentsDirectory: URL,
    fileManager: FileManager = .default
  ) throws {
    try ChartStorageLocations.prepareChartsDirectory(in: documentsDirectory, fileManager: fileManager)
  }

  /// Creates `<applicationSupportDirectory>/GeoGarage` synchronously if it does not already exist
  /// and excludes it from iCloud backups.
  nonisolated static func prepareGeoGarageDirectory(
    in applicationSupportDirectory: URL,
    fileManager: FileManager = .default
  ) throws {
    try ChartStorageLocations.prepareGeoGarageDirectory(in: applicationSupportDirectory, fileManager: fileManager)
  }

  /// Writes the default `Charts` ReadMe file synchronously if it does not already exist.
  nonisolated static func writeReadMeIfMissing(
    at readmeURL: URL,
    fileManager: FileManager = .default
  ) {
    guard !fileManager.fileExists(atPath: readmeURL.path) else { return }
    let text = "\(AppConstants.appName) - Chart Plotter.\nPlease place your .mbtiles files in the 'Charts' directory."
    do {
      try text.write(to: readmeURL, atomically: true, encoding: .utf8)
    } catch {
      Logger.storage.error("❌ Failed to write ReadMe file: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Removes `<temporaryDirectory>/GPXExports` synchronously if present.
  nonisolated static func removeGPXExportsDirectoryIfPresent(
    in temporaryDirectory: URL,
    fileManager: FileManager = .default
  ) {
    let gpxTempDir = temporaryDirectory.appendingPathComponent("GPXExports", isDirectory: true)
    guard fileManager.fileExists(atPath: gpxTempDir.path) else { return }
    do {
      try fileManager.removeItem(at: gpxTempDir)
      Logger.storage.debug("🧹 GPX temporary folder cleanup successful.")
    } catch {
      Logger.storage.error("❌ Failed to clean GPX temporary folder: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Registers `TileProxyURLProtocol` on MapLibre's shared `URLSessionConfiguration` before any map or pack starts.
  nonisolated static func configureMapLibreProtocol() {
    guard let config = MLNNetworkConfiguration.sharedManager.sessionConfiguration else { return }
    registerTileProxyURLProtocol(in: config)
    MLNNetworkConfiguration.sharedManager.sessionConfiguration = config
  }

  /// Idempotently inserts `TileProxyURLProtocol` at index 0 of `configuration.protocolClasses`.
  nonisolated static func registerTileProxyURLProtocol(in configuration: URLSessionConfiguration) {
    if var protocolClasses = configuration.protocolClasses {
      if !protocolClasses.contains(where: { $0 == TileProxyURLProtocol.self }) {
        protocolClasses.insert(TileProxyURLProtocol.self, at: 0)
      }
      configuration.protocolClasses = protocolClasses
    } else {
      configuration.protocolClasses = [TileProxyURLProtocol.self]
    }
  }
}

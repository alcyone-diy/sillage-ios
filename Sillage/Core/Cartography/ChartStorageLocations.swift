//
//  ChartStorageLocations.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog

/// Single source of truth for offline chart storage directories, iCloud backup exclusion,
/// legacy GeoGarage migration, and sandbox-safe path resolution.
public nonisolated enum ChartStorageLocations {
  public static let chartsFolderName = "Charts"
  public static let geoGarageFolderName = "GeoGarage"

  /// Marks a directory as excluded from iCloud/iTunes backups.
  ///
  /// Offline nautical charts are large re-downloadable assets that must comply with iOS Data
  /// Storage Guidelines without being placed in `Library/Caches`, which iOS may purge while
  /// offline at sea. Applying the flag to the parent directory covers all `.mbtiles` files and
  /// SQLite `-wal`/`-shm` sidecars across atomic writes and moves.
  public static func excludeFromBackup(_ url: URL) {
    var mutableURL = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try mutableURL.setResourceValues(values)
    } catch {
      Logger.storage.error(
        "Failed to exclude \(url.lastPathComponent, privacy: .public) from iCloud backup: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  /// Creates `<documentsDirectory>/Charts` if needed and enforces `isExcludedFromBackup = true`.
  @discardableResult
  public static func prepareChartsDirectory(
    in documentsDirectory: URL,
    fileManager: FileManager = .default
  ) throws -> URL {
    let chartsURL = documentsDirectory.appendingPathComponent(chartsFolderName, isDirectory: true)
    if !fileManager.fileExists(atPath: chartsURL.path) {
      try fileManager.createDirectory(at: chartsURL, withIntermediateDirectories: true)
    }
    excludeFromBackup(chartsURL)
    return chartsURL
  }

  /// Creates a directory with background-compatible file protection if needed and enforces
  /// `isExcludedFromBackup = true`.
  @discardableResult
  public static func prepareProtectedExcludedDirectory(
    at directoryURL: URL,
    fileManager: FileManager = .default
  ) throws -> URL {
    if !fileManager.fileExists(atPath: directoryURL.path) {
      // Allow background URLSession downloads to move completed `.mbtiles` packages here while locked.
      try fileManager.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
      )
    }
    excludeFromBackup(directoryURL)
    return directoryURL
  }

  /// Creates `<applicationSupportDirectory>/GeoGarage` if needed with background-compatible file
  /// protection and enforces `isExcludedFromBackup = true`.
  @discardableResult
  public static func prepareGeoGarageDirectory(
    in applicationSupportDirectory: URL,
    fileManager: FileManager = .default
  ) throws -> URL {
    let geoGarageURL = applicationSupportDirectory.appendingPathComponent(geoGarageFolderName, isDirectory: true)
    return try prepareProtectedExcludedDirectory(at: geoGarageURL, fileManager: fileManager)
  }

  /// Best-effort one-time startup migration moving legacy `.mbtiles` files placed directly in
  /// `Documents/` into `Documents/Charts/`. Never throws so app startup is never blocked at sea.
  public static func migrateLegacyRootMBTilesIfNeeded(
    fromDocuments documentsDirectory: URL,
    toCharts chartsDirectory: URL,
    fileManager: FileManager = .default
  ) {
    guard let rootFiles = try? fileManager.contentsOfDirectory(
      at: documentsDirectory,
      includingPropertiesForKeys: nil,
      options: .skipsHiddenFiles
    ) else { return }

    for fileURL in rootFiles where fileURL.pathExtension.lowercased() == "mbtiles" {
      let destinationURL = uniqueDestinationURL(for: fileURL, in: chartsDirectory, fileManager: fileManager)
      do {
        try fileManager.moveItem(at: fileURL, to: destinationURL)
        Logger.storage.info("Migrated legacy MBTiles from Documents root to \(destinationURL.lastPathComponent, privacy: .public)")
      } catch {
        Logger.storage.error("Failed to migrate legacy MBTiles \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Resolves a collision-free destination URL for `sourceURL` inside `directory`.
  public static func uniqueDestinationURL(
    for sourceURL: URL,
    in directory: URL,
    fileManager: FileManager = .default
  ) -> URL {
    let originalFileName = sourceURL.lastPathComponent
    var destinationURL = directory.appendingPathComponent(originalFileName)

    var fileCount = 1
    let nameWithoutExtension = sourceURL.deletingPathExtension().lastPathComponent
    let fileExtension = sourceURL.pathExtension

    while fileManager.fileExists(atPath: destinationURL.path) {
      let newFileName = fileExtension.isEmpty
        ? "\(nameWithoutExtension)_\(fileCount)"
        : "\(nameWithoutExtension)_\(fileCount).\(fileExtension)"
      destinationURL = directory.appendingPathComponent(newFileName)
      fileCount += 1
    }

    return destinationURL
  }

  /// Best-effort migration moving legacy GeoGarage `.mbtiles` from `Documents/GeoGarage/` into
  /// `Library/Application Support/GeoGarage/` so licensed charts stay hidden from `UIFileSharingEnabled`
  /// and excluded from iCloud backups. Never throws so app startup is never blocked at sea.
  public static func migrateLegacyGeoGarageChartsIfNeeded(
    fromDocuments documentsDirectory: URL,
    toApplicationSupport applicationSupportDirectory: URL,
    fileManager: FileManager = .default
  ) {
    let legacyDir = documentsDirectory.appendingPathComponent(geoGarageFolderName, isDirectory: true)
    guard fileManager.fileExists(atPath: legacyDir.path) else { return }

    let destinationDir: URL
    do {
      destinationDir = try prepareGeoGarageDirectory(in: applicationSupportDirectory, fileManager: fileManager)
    } catch {
      Logger.storage.error(
        "Failed to prepare Application Support GeoGarage directory for migration: \(error.localizedDescription, privacy: .public)"
      )
      return
    }

    guard let items = try? fileManager.contentsOfDirectory(
      at: legacyDir,
      includingPropertiesForKeys: nil,
      options: []
    ) else { return }

    for sourceURL in items {
      let destinationURL = destinationDir.appendingPathComponent(sourceURL.lastPathComponent)
      if fileManager.fileExists(atPath: destinationURL.path) {
        // Destination already migrated (e.g., interrupted previous run); drop duplicate legacy copy.
        do {
          try fileManager.removeItem(at: sourceURL)
          Logger.storage.info(
            "Removed duplicate legacy GeoGarage file \(sourceURL.lastPathComponent, privacy: .public)"
          )
        } catch {
          Logger.storage.error(
            "Failed to remove duplicate legacy GeoGarage file \(sourceURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
          )
        }
        continue
      }

      do {
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
        Logger.storage.info(
          "Migrated legacy GeoGarage file \(sourceURL.lastPathComponent, privacy: .public) to Application Support"
        )
      } catch {
        Logger.storage.error(
          "Failed to migrate legacy GeoGarage file \(sourceURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    if let remaining = try? fileManager.contentsOfDirectory(atPath: legacyDir.path), remaining.isEmpty {
      try? fileManager.removeItem(at: legacyDir)
    }
  }

  /// Resolves a stored GeoGarage `relativePath` (e.g., `"GeoGarage/<file>.mbtiles"`) inside
  /// `Library/Application Support/`, falling back to `Documents/` when a legacy file has not yet
  /// been migrated.
  public static func resolveGeoGarageFileURL(
    relativePath: String,
    applicationSupportDirectory: URL? = nil,
    documentsDirectory: URL? = nil,
    fileManager: FileManager = .default
  ) -> URL? {
    let cleanRelative: String
    if relativePath.hasPrefix("/") {
      let fileName = (relativePath as NSString).lastPathComponent
      cleanRelative = "\(geoGarageFolderName)/\(fileName)"
    } else {
      cleanRelative = relativePath
    }

    let appSupportURL = applicationSupportDirectory
      ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    let docsURL = documentsDirectory
      ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first

    let primaryURL = appSupportURL?.appendingPathComponent(cleanRelative)
    if let primaryURL, fileManager.fileExists(atPath: primaryURL.path) {
      return primaryURL
    }

    if let legacyURL = docsURL?.appendingPathComponent(cleanRelative),
       fileManager.fileExists(atPath: legacyURL.path) {
      return legacyURL
    }

    return primaryURL ?? docsURL?.appendingPathComponent(cleanRelative)
  }
}

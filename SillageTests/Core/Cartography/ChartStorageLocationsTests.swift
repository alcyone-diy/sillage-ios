//
//  ChartStorageLocationsTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@Suite("ChartStorageLocations")
struct ChartStorageLocationsTests {

  private func makeIsolatedDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ChartStorageLocationsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func isExcludedFromBackup(_ url: URL) throws -> Bool? {
    try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
  }

  @Test("prepareChartsDirectory creates Charts directory and excludes it from iCloud backup")
  func prepareChartsDirectoryExcludesFromBackup() throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let chartsURL = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    var isDir: ObjCBool = false
    #expect(fm.fileExists(atPath: chartsURL.path, isDirectory: &isDir))
    #expect(isDir.boolValue == true)
    #expect(try isExcludedFromBackup(chartsURL) == true)

    // Re-running on an existing directory re-enforces exclusion idempotently.
    var mutableURL = chartsURL
    var reset = URLResourceValues()
    reset.isExcludedFromBackup = false
    try mutableURL.setResourceValues(reset)

    let chartsURLAgain = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    #expect(try isExcludedFromBackup(chartsURLAgain) == true)
  }

  @Test("prepareGeoGarageDirectory creates GeoGarage directory in Application Support excluded from backup")
  func prepareGeoGarageDirectoryExcludesFromBackup() throws {
    let fm = FileManager.default
    let appSupportDir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: appSupportDir) }

    let geoGarageURL = try ChartStorageLocations.prepareGeoGarageDirectory(in: appSupportDir, fileManager: fm)
    var isDir: ObjCBool = false
    #expect(fm.fileExists(atPath: geoGarageURL.path, isDirectory: &isDir))
    #expect(isDir.boolValue == true)
    #expect(geoGarageURL.lastPathComponent == ChartStorageLocations.geoGarageFolderName)
    #expect(try isExcludedFromBackup(geoGarageURL) == true)
  }

  @Test("resolveGeoGarageFileURL resolves relative paths inside Application Support")
  func resolveGeoGarageFileURLResolvesInApplicationSupport() throws {
    let fm = FileManager.default
    let appSupportDir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: appSupportDir) }

    let relativePath = "GeoGarage/shom_test.mbtiles"
    let resolved = ChartStorageLocations.resolveGeoGarageFileURL(
      relativePath: relativePath,
      applicationSupportDirectory: appSupportDir,
      fileManager: fm
    )
    #expect(resolved == appSupportDir.appendingPathComponent(relativePath))
  }

  @Test("resolveGeoGarageFileURL normalizes legacy absolute paths under the GeoGarage subfolder")
  func resolveGeoGarageFileURLNormalizesAbsolutePath() throws {
    let fm = FileManager.default
    let appSupportDir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: appSupportDir) }

    let legacyAbsolutePath = "/var/mobile/Containers/Data/Application/OLD-UUID/Documents/GeoGarage/shom_abs.mbtiles"
    let resolved = ChartStorageLocations.resolveGeoGarageFileURL(
      relativePath: legacyAbsolutePath,
      applicationSupportDirectory: appSupportDir,
      fileManager: fm
    )
    #expect(resolved == appSupportDir.appendingPathComponent("GeoGarage/shom_abs.mbtiles"))
  }

  @Test("migrateLegacyRootMBTilesIfNeeded moves root mbtiles into Charts, avoids collisions, and ignores other files")
  func migrateLegacyRootMBTilesMovesAndDeduplicates() throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let chartsDir = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    try Data("existing".utf8).write(to: chartsDir.appendingPathComponent("harbor.mbtiles"))
    try Data("legacy-collision".utf8).write(to: docsDir.appendingPathComponent("harbor.mbtiles"))
    try Data("legacy-unique".utf8).write(to: docsDir.appendingPathComponent("coastal.mbtiles"))
    try Data("keep-me".utf8).write(to: docsDir.appendingPathComponent("readme.txt"))

    ChartStorageLocations.migrateLegacyRootMBTilesIfNeeded(
      fromDocuments: docsDir,
      toCharts: chartsDir,
      fileManager: fm
    )

    #expect(!fm.fileExists(atPath: docsDir.appendingPathComponent("harbor.mbtiles").path))
    #expect(!fm.fileExists(atPath: docsDir.appendingPathComponent("coastal.mbtiles").path))
    #expect(fm.fileExists(atPath: docsDir.appendingPathComponent("readme.txt").path))
    #expect(try Data(contentsOf: chartsDir.appendingPathComponent("harbor.mbtiles")) == Data("existing".utf8))
    #expect(try Data(contentsOf: chartsDir.appendingPathComponent("harbor_1.mbtiles")) == Data("legacy-collision".utf8))
    #expect(try Data(contentsOf: chartsDir.appendingPathComponent("coastal.mbtiles")) == Data("legacy-unique".utf8))
  }

  @Test("uniqueDestinationURL omits trailing dot for files without an extension")
  func uniqueDestinationURLHandlesExtensionlessFiles() throws {
    let fm = FileManager.default
    let dir = try makeIsolatedDirectory()
    defer { try? fm.removeItem(at: dir) }

    let existing = dir.appendingPathComponent("chart")
    try Data("a".utf8).write(to: existing)

    let resolved = ChartStorageLocations.uniqueDestinationURL(for: existing, in: dir, fileManager: fm)
    #expect(resolved.lastPathComponent == "chart_1")
  }
}

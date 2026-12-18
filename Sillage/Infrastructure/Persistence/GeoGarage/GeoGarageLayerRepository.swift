//
//  GeoGarageLayerRepository.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog
import GRDB

@Observable
@MainActor
final class GeoGarageLayerRepository: GeoGarageLayerRepositoryProtocol {
  static let legacyCacheMigrationCompletedDefaultsKey = "geogarage_layer_legacy_cache_migrated_v1"

  private(set) var layers: [GeoGarageLayer] = []
  private let databaseManager: DatabaseManager
  private let legacyCacheFileURL: URL?
  private let userDefaults: UserDefaults?
  @ObservationIgnored private var hasVerifiedLegacyCacheAbsent: Bool

  init(
    databaseManager: DatabaseManager,
    legacyCacheFileURL: URL? = nil,
    userDefaults: UserDefaults? = nil
  ) {
    self.databaseManager = databaseManager
    self.userDefaults = userDefaults
    if let legacyCacheFileURL {
      self.legacyCacheFileURL = legacyCacheFileURL
      self.hasVerifiedLegacyCacheAbsent = userDefaults?.bool(forKey: Self.legacyCacheMigrationCompletedDefaultsKey) ?? false
    } else if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
      self.legacyCacheFileURL = cachesDir.appendingPathComponent("geogarage_layers.json")
      self.hasVerifiedLegacyCacheAbsent = userDefaults?.bool(forKey: Self.legacyCacheMigrationCompletedDefaultsKey) ?? false
    } else {
      self.legacyCacheFileURL = nil
      self.hasVerifiedLegacyCacheAbsent = true
    }
  }

  func loadCachedLayers() async -> [GeoGarageLayer] {
    await migrateAndRemoveLegacyCacheFileIfNeeded()

    do {
      let loadedLayers = try await databaseManager.reader.read { db in
        try fetchSortedLayers(db)
      }
      self.layers = loadedLayers
      Logger.storage.info("Loaded \(loadedLayers.count, privacy: .public) GeoGarage layer(s) from database.")
      return loadedLayers
    } catch {
      Logger.storage.error("Failed to load cached GeoGarage layers from database: \(error, privacy: .public)")
      self.layers = []
      return []
    }
  }

  func saveLayers(_ newLayers: [GeoGarageLayer]) async {
    do {
      let sortedLayers = try await databaseManager.writer.write { db in
        try GeoGarageLayerRecord.deleteAll(db)
        for layer in newLayers {
          let record = GeoGarageLayerRecord(domainModel: layer)
          try record.save(db)
        }
        return try fetchSortedLayers(db)
      }
      self.layers = sortedLayers
      Logger.storage.debug("Successfully saved \(sortedLayers.count, privacy: .public) GeoGarage layers to database.")
      await removeLegacyCacheFile()
    } catch {
      Logger.storage.error("Failed to save GeoGarage layers to database: \(error, privacy: .public)")
    }
  }

  func clearCache() async {
    do {
      _ = try await databaseManager.writer.write { db in
        try GeoGarageLayerRecord.deleteAll(db)
      }
      self.layers = []
      Logger.storage.debug("GeoGarage layer cache cleared from database.")
      await removeLegacyCacheFile()
    } catch {
      Logger.storage.error("Failed to clear GeoGarage layer cache from database: \(error, privacy: .public)")
    }
  }

  // MARK: - Query Helper

  private nonisolated func fetchSortedLayers(_ db: Database) throws -> [GeoGarageLayer] {
    try GeoGarageLayerRecord
      .order(GeoGarageLayerRecord.Columns.brandName.asc, GeoGarageLayerRecord.Columns.layer.asc)
      .fetchAll(db)
      .map(\.domainModel)
  }

  // MARK: - Legacy Cache Cleanup

  private enum LegacyCacheLoadResult: Sendable {
    case notFound
    case loaded([GeoGarageLayer])
    case corrupted
    case readFailed
  }

  private func markLegacyCacheAbsent() {
    hasVerifiedLegacyCacheAbsent = true
    userDefaults?.set(true, forKey: Self.legacyCacheMigrationCompletedDefaultsKey)
  }

  private func migrateAndRemoveLegacyCacheFileIfNeeded() async {
    guard !hasVerifiedLegacyCacheAbsent, let legacyURL = legacyCacheFileURL else { return }

    let loadResult = await Self.readLegacyCacheFile(at: legacyURL)

    switch loadResult {
    case .notFound:
      markLegacyCacheAbsent()
    case .readFailed:
      return
    case .corrupted:
      await removeLegacyCacheFile()
    case .loaded(let legacyLayers):
      if legacyLayers.isEmpty {
        await removeLegacyCacheFile()
        return
      }
      do {
        try await databaseManager.writer.write { db in
          let existingCount = try GeoGarageLayerRecord.fetchCount(db)
          if existingCount == 0 {
            for layer in legacyLayers {
              let record = GeoGarageLayerRecord(domainModel: layer)
              try record.save(db)
            }
          }
        }
        await removeLegacyCacheFile()
      } catch {
        Logger.storage.error("Failed to migrate legacy GeoGarage layers to database: \(error, privacy: .public)")
      }
    }
  }

  private func removeLegacyCacheFile() async {
    guard !hasVerifiedLegacyCacheAbsent, let legacyURL = legacyCacheFileURL else { return }

    let removedOrMissing = await Self.deleteLegacyCacheFile(at: legacyURL)
    if removedOrMissing {
      markLegacyCacheAbsent()
    }
  }

  // Why `@concurrent`: keeps legacy file I/O off `@MainActor` under `SWIFT_APPROACHABLE_CONCURRENCY`
  // while inheriting the caller's priority instead of causing priority inversion via `.background` detached tasks.
  @concurrent
  private static func readLegacyCacheFile(at legacyURL: URL) async -> LegacyCacheLoadResult {
    guard FileManager.default.fileExists(atPath: legacyURL.path) else { return .notFound }
    let data: Data
    do {
      data = try Data(contentsOf: legacyURL)
    } catch {
      Logger.storage.error("Failed to read legacy GeoGarage layer cache file: \(error, privacy: .public)")
      return .readFailed
    }
    do {
      let layers = try JSONDecoder().decode([GeoGarageLayer].self, from: data)
      return .loaded(layers)
    } catch {
      Logger.storage.error("Failed to decode corrupted legacy GeoGarage layer cache file: \(error, privacy: .public)")
      return .corrupted
    }
  }

  @concurrent
  private static func deleteLegacyCacheFile(at legacyURL: URL) async -> Bool {
    guard FileManager.default.fileExists(atPath: legacyURL.path) else { return true }
    do {
      try FileManager.default.removeItem(at: legacyURL)
      Logger.storage.debug("Removed legacy GeoGarage layer cache file: \(legacyURL.path, privacy: .public)")
      return true
    } catch {
      Logger.storage.error("Failed to remove legacy GeoGarage layer cache file: \(error, privacy: .public)")
      return false
    }
  }
}

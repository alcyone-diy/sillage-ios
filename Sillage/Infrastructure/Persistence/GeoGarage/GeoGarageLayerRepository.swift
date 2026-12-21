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
  private(set) var layers: [GeoGarageLayer] = []
  private let databaseManager: DatabaseManager

  init(databaseManager: DatabaseManager) {
    self.databaseManager = databaseManager
  }

  func loadCachedLayers() async -> [GeoGarageLayer] {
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
}

//
//  MBTilesDownloadWorker.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import GRDB
import OSLog

/// Real-time download progress report strictly typed to physical domain measurements.
nonisolated public struct MBTilesDownloadProgress: Sendable, Equatable {
  public let completedTiles: Int
  public let totalTiles: Int
  public let writtenBytes: Measurement<UnitInformationStorage>
  public let percentage: Double

  public init(
    completedTiles: Int,
    totalTiles: Int,
    writtenBytes: Measurement<UnitInformationStorage>,
    percentage: Double
  ) {
    self.completedTiles = completedTiles
    self.totalTiles = totalTiles
    self.writtenBytes = writtenBytes
    self.percentage = percentage
  }
}

nonisolated public enum MBTilesWorkerError: LocalizedError, Sendable {
  case cancelled
  case invalidDestination
  case databaseFailure(String)

  public var errorDescription: String? {
    switch self {
    case .cancelled:
      return String(localized: "Download cancelled by user.")
    case .invalidDestination:
      return String(localized: "Invalid destination file path.")
    case .databaseFailure(let message):
      return String(localized: "MBTiles SQLite failure: \(message)")
    }
  }
}

/// A thread-safe, isolated Swift 6 `actor` responsible for orchestrating MBTiles 1.3 SQLite databases,
/// tile coordinate pyramid calculations, resume checks, and transactional batch writing using GRDB.
///
/// **Data-Agnostic Design:**
/// This worker knows nothing about raster composition or OpenSeaMap specifics. It delegates all fetching
/// to a `TileFetchPipeline`, enabling seamless support for vector tiles (MVT/PBF) or alternative raster sources.
public actor MBTilesDownloadWorker {

  private struct TileKey: Hashable {
    let zoom: Int
    let column: Int
    let row: Int
  }

  private struct BufferedTile: Sendable {
    let zoom: Int
    let column: Int
    let row: Int
    let data: Data
  }

  /// Maximum concurrent HTTP fetch operations permitted across the worker.
  private let maxConcurrentFetches: Int = 2

  /// Number of tiles committed per SQLite write transaction to optimize disk I/O.
  private let batchSize: Int = 50

  /// Throttle interval between consecutive progress notifications to prevent MainActor saturations.
  private let progressThrottleInterval: Duration = .milliseconds(200)

  private var isCancelled: Bool = false
  private var databaseQueue: DatabaseQueue?
  private var accumulatedBytes: Int64 = 0
  private var lastProgressReportInstant: ContinuousClock.Instant = .now - .seconds(10)

  public init() {}

  /// Cancels any active download operation cooperatively.
  public func cancel() {
    isCancelled = true
  }

  /// Executes or resumes an offline MBTiles chart download.
  ///
  /// - Parameters:
  ///   - bounds: The geographic bounding box to cover.
  ///   - minZoom: Minimum zoom level.
  ///   - maxZoom: Maximum zoom level (capped at 15 for OpenSeaMap/OSM).
  ///   - destinationURL: Target `.mbtiles` file URL in `Documents/Charts/`.
  ///   - regionName: Human-readable chart package name.
  ///   - pipeline: Data retrieval pipeline (raster or vector).
  ///   - progressHandler: Real-time progress callback emitting `MBTilesDownloadProgress`.
  public func executeDownload(
    bounds: GeographicBoundingBox,
    minZoom: Int,
    maxZoom: Int,
    destinationURL: URL,
    regionName: String,
    pipeline: any TileFetchPipeline,
    progressHandler: (@Sendable (MBTilesDownloadProgress) -> Void)? = nil
  ) async throws {
    isCancelled = false
    accumulatedBytes = 0
    lastProgressReportInstant = .now - .seconds(10)

    guard destinationURL.isFileURL else {
      throw MBTilesWorkerError.invalidDestination
    }

    // 1. Initialize destination directory and GRDB DatabaseQueue
    let directory = destinationURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let isTemporaryDestination = Self.isTemporaryDestination(destinationURL)
    let existedBeforeOpen = FileManager.default.fileExists(atPath: destinationURL.path)
    let config = Self.makeDatabaseConfiguration(for: destinationURL)
    var openedQueue: DatabaseQueue?

    do {
      let dbQueue = try DatabaseQueue(path: destinationURL.path, configuration: config)
      openedQueue = dbQueue
      self.databaseQueue = dbQueue
      // 2. Provision standard MBTiles 1.3 SQLite Schema
      try await initializeMBTilesSchema(
        dbQueue: dbQueue,
        regionName: regionName,
        bounds: bounds,
        minZoom: minZoom,
        maxZoom: maxZoom,
        format: pipeline.format
      )

      // 3. Resumability: Inspect existing tiles in database to avoid duplicate downloads
      let existingKeys = try await fetchExistingTileKeys(dbQueue: dbQueue)
      let allCoordinates = MBTilesCoordinateMath.allTileCoordinates(for: bounds, minZoom: minZoom, maxZoom: maxZoom)
      let totalExpectedTiles = allCoordinates.count

      // Filter to retain only missing coordinates with valid TMS conversions
      let missingCoordinates = allCoordinates.filter { coord in
        guard let tms = coord.tmsRow else { return false }
        let key = TileKey(zoom: coord.zoom, column: coord.x, row: tms)
        return !existingKeys.contains(key)
      }

      Logger.offline.info("MBTiles '\(regionName, privacy: .public)': Total \(totalExpectedTiles, privacy: .public) tiles, existing \(existingKeys.count, privacy: .public), remaining to download: \(missingCoordinates.count, privacy: .public)")

      var completedTilesCount = totalExpectedTiles - missingCoordinates.count

      if missingCoordinates.isEmpty {
        if isTemporaryDestination {
          try await finalizeTemporaryDatabase(dbQueue: dbQueue)
        }
        try dbQueue.close()
        self.databaseQueue = nil
        reportProgress(
          completedCount: completedTilesCount,
          totalCount: totalExpectedTiles,
          force: true,
          handler: progressHandler
        )
        Logger.offline.info("MBTiles '\(regionName, privacy: .public)': All tiles already downloaded and verified.")
        return
      }

      reportProgress(
        completedCount: completedTilesCount,
        totalCount: totalExpectedTiles,
        force: true,
        handler: progressHandler
      )

      // 4. Bounded Concurrency TaskGroup (Strictly 2 concurrent operations)
      // No retry here: `TileFetchPipeline` owns retry/backoff; retrying again would multiply attempts and break
      // the tile server's rate limits (429).
      var buffer: [BufferedTile] = []
      buffer.reserveCapacity(batchSize)

      try await withThrowingTaskGroup(of: BufferedTile?.self) { group in
        var iterator = missingCoordinates.makeIterator()

        // Seed initial tasks up to max concurrency
        for _ in 0..<min(maxConcurrentFetches, missingCoordinates.count) {
          if let nextCoord = iterator.next() {
            group.addTask { [pipeline] in
              guard !Task.isCancelled else { return nil }
              guard let tms = nextCoord.tmsRow else { return nil }
              guard let data = try await pipeline.fetchTileData(zoom: nextCoord.zoom, x: nextCoord.x, y: nextCoord.y) else {
                return nil
              }
              return BufferedTile(zoom: nextCoord.zoom, column: nextCoord.x, row: tms, data: data)
            }
          }
        }

        // Harvest completed results and schedule new ones
        while let result = try await group.next() {
          if isCancelled || Task.isCancelled {
            group.cancelAll()
            break
          }

          completedTilesCount += 1

          if let tile = result {
            accumulatedBytes += Int64(tile.data.count)
            buffer.append(tile)

            // 5. Batch Writing: Commit 50 tiles per GRDB transaction
            if buffer.count >= batchSize {
              let batchToFlush = buffer
              buffer.removeAll(keepingCapacity: true)
              try await writeBatch(batchToFlush, into: dbQueue)
            }
          }

          // Throttled progress notification (reserve 100% strictly for post-finalization & close).
          if completedTilesCount < totalExpectedTiles {
            reportProgress(
              completedCount: completedTilesCount,
              totalCount: totalExpectedTiles,
              force: false,
              handler: progressHandler
            )
          }

          // Schedule next tile
          if let nextCoord = iterator.next() {
            group.addTask { [pipeline] in
              guard !Task.isCancelled else { return nil }
              guard let tms = nextCoord.tmsRow else { return nil }
              guard let data = try await pipeline.fetchTileData(zoom: nextCoord.zoom, x: nextCoord.x, y: nextCoord.y) else {
                return nil
              }
              return BufferedTile(zoom: nextCoord.zoom, column: nextCoord.x, row: tms, data: data)
            }
          }
        }
      }

      if isCancelled || Task.isCancelled {
        throw MBTilesWorkerError.cancelled
      }

      // Flush any remaining buffered tiles
      if !buffer.isEmpty {
        try await writeBatch(buffer, into: dbQueue)
        buffer.removeAll()
      }

      if isTemporaryDestination {
        try await finalizeTemporaryDatabase(dbQueue: dbQueue)
      }

      // Close strictly before reporting 100% completion so a close failure aborts atomic promotion.
      try dbQueue.close()
      self.databaseQueue = nil

      // Force final progress report
      reportProgress(
        completedCount: completedTilesCount,
        totalCount: totalExpectedTiles,
        force: true,
        handler: progressHandler
      )

      Logger.offline.info("MBTiles '\(regionName, privacy: .public)' successfully completed and saved at \(destinationURL.lastPathComponent, privacy: .public)")
    } catch {
      self.databaseQueue = nil
      try? openedQueue?.close()
      // Preserve a pre-existing non-temporary `.mbtiles` archive if opening itself failed before any write.
      if openedQueue != nil || isTemporaryDestination || !existedBeforeOpen {
        Self.removeSQLiteFiles(at: destinationURL)
      }
      throw error
    }
  }

  private static func removeSQLiteFiles(at url: URL) {
    let fileManager = FileManager.default
    let paths = [
      url.path,
      url.path + "-wal",
      url.path + "-shm",
      url.path + "-journal"
    ]
    for path in paths where fileManager.fileExists(atPath: path) {
      do {
        try fileManager.removeItem(atPath: path)
      } catch {
        Logger.offline.error("Failed to remove partial MBTiles file at \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  // MARK: - SQLite & GRDB Configuration

  nonisolated static func isTemporaryDestination(_ url: URL) -> Bool {
    url.pathExtension.caseInsensitiveCompare("tmp") == .orderedSame
  }

  nonisolated static func makeDatabaseConfiguration(for destinationURL: URL) -> Configuration {
    var config = Configuration()
    config.qos = .userInitiated
    if isTemporaryDestination(destinationURL) {
      // Relax durability to WAL + NORMAL only on disposable `.tmp` archives during bulk tile writes
      // to avoid per-batch fsyncs without risking corruption of promoted `.mbtiles` charts.
      // `finalizeTemporaryDatabase` restores FULL + DELETE before closing and atomic promotion.
      config.prepareDatabase { db in
        try db.execute(sql: "PRAGMA journal_mode = WAL")
        try db.execute(sql: "PRAGMA synchronous = NORMAL")
      }
    }
    return config
  }

  // MARK: - SQLite & GRDB Transactions

  private func finalizeTemporaryDatabase(dbQueue: DatabaseQueue) async throws {
    try await dbQueue.writeWithoutTransaction { db in
      // Restore FULL durability before switching out of WAL so the checkpoint flush into the
      // main `.mbtiles` file is durably synced and `-wal`/`-shm` sidecars are removed before moveItem.
      try db.execute(sql: "PRAGMA synchronous = FULL")
      // SQLite returns the effective journal mode without throwing if exiting WAL fails (e.g. busy handle);
      // verify `"delete"` explicitly so callers never promote a `.tmp` file with uncheckpointed WAL pages.
      let effectiveJournalMode = try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE")?.lowercased()
      guard effectiveJournalMode == "delete" else {
        throw MBTilesWorkerError.databaseFailure(
          "Failed to exit WAL mode before promotion (effective mode: \(effectiveJournalMode ?? "unknown"))."
        )
      }
    }
  }

  private func initializeMBTilesSchema(
    dbQueue: DatabaseQueue,
    regionName: String,
    bounds: GeographicBoundingBox,
    minZoom: Int,
    maxZoom: Int,
    format: String
  ) async throws {
    try await dbQueue.write { db in
      // MBTiles 1.3 spec: omit a composite PRIMARY KEY on `tiles` because `UNIQUE INDEX tile_index`
      // already enforces uniqueness on `(zoom_level, tile_column, tile_row)` for `INSERT OR REPLACE`;
      // declaring both builds two identical B-tree indexes and doubles index writes/size.
      try db.execute(sql: """
        CREATE TABLE IF NOT EXISTS metadata (
          name TEXT PRIMARY KEY,
          value TEXT
        );
        CREATE TABLE IF NOT EXISTS tiles (
          zoom_level INTEGER,
          tile_column INTEGER,
          tile_row INTEGER,
          tile_data BLOB
        );
        CREATE UNIQUE INDEX IF NOT EXISTS tile_index ON tiles (zoom_level, tile_column, tile_row);
      """)

      let boundsString = "\(bounds.southWest.longitude),\(bounds.southWest.latitude),\(bounds.northEast.longitude),\(bounds.northEast.latitude)"
      let centerString = "\(bounds.center.longitude),\(bounds.center.latitude),\(minZoom)"

      let metadataEntries: [(String, String)] = [
        ("name", regionName),
        ("type", "baselayer"),
        ("version", "1.3"),
        ("description", "Generated by Alcyone Sillage"),
        ("format", format),
        ("bounds", boundsString),
        ("center", centerString),
        ("minzoom", "\(minZoom)"),
        ("maxzoom", "\(maxZoom)")
      ]

      for (key, val) in metadataEntries {
        try db.execute(
          sql: "INSERT OR REPLACE INTO metadata (name, value) VALUES (?, ?)",
          arguments: [key, val]
        )
      }
    }
  }

  private func fetchExistingTileKeys(dbQueue: DatabaseQueue) async throws -> Set<TileKey> {
    try await dbQueue.read { db in
      var keys: Set<TileKey> = []
      let rows = try Row.fetchCursor(db, sql: "SELECT zoom_level, tile_column, tile_row FROM tiles")
      while let row = try rows.next() {
        let zoom: Int = row[0]
        let column: Int = row[1]
        let tileRow: Int = row[2]
        keys.insert(TileKey(zoom: zoom, column: column, row: tileRow))
      }
      return keys
    }
  }

  private func writeBatch(_ batch: [BufferedTile], into dbQueue: DatabaseQueue) async throws {
    guard !batch.isEmpty else { return }
    try await dbQueue.write { db in
      let statement = try db.cachedStatement(
        sql: "INSERT OR REPLACE INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?)"
      )
      for tile in batch {
        try statement.execute(arguments: [tile.zoom, tile.column, tile.row, tile.data])
      }
    }
  }

  private func reportProgress(
    completedCount: Int,
    totalCount: Int,
    force: Bool = false,
    handler: (@Sendable (MBTilesDownloadProgress) -> Void)?
  ) {
    guard let handler else { return }

    if !force {
      let now = ContinuousClock.now
      guard now - lastProgressReportInstant >= progressThrottleInterval else { return }
      lastProgressReportInstant = now
    } else {
      lastProgressReportInstant = ContinuousClock.now
    }

    let percentage = totalCount > 0 ? min(1.0, Double(completedCount) / Double(totalCount)) : 0.0
    let storageMeasurement = Measurement<UnitInformationStorage>(value: Double(accumulatedBytes), unit: .bytes)
    let progress = MBTilesDownloadProgress(
      completedTiles: completedCount,
      totalTiles: totalCount,
      writtenBytes: storageMeasurement,
      percentage: percentage
    )

    handler(progress)
  }
}

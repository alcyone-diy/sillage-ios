//
//  MBTilesDownloadWorkerTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import Testing
import CoreLocation
import GRDB
import os
@testable import Sillage

/// Swift 6 Actor mock implementation of `TileFetchPipeline` ensuring actor-isolated
/// state tracking without manual locking primitives (`NSLock` / `DispatchQueue`).
actor MockTileFetchPipeline: TileFetchPipeline {
  nonisolated let format: String = "png"
  private(set) var fetchedCoordinates: [TileCoordinate] = []

  init() {}

  func fetchTileData(zoom: Int, x: Int, y: Int) async throws -> Data? {
    let coord = TileCoordinate(zoom: zoom, x: x, y: y)
    fetchedCoordinates.append(coord)
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, UInt8(zoom & 0xFF), UInt8(x & 0xFF), UInt8(y & 0xFF)])
  }

  var fetchCount: Int {
    fetchedCoordinates.count
  }
}

final class MBTilesDownloadWorkerTests: XCTestCase {

  private var tempDirectory: URL!

  override func setUp() {
    super.setUp()
    tempDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MBTilesWorkerTests_\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDirectory)
    super.tearDown()
  }

  // MARK: - Worker SQLite & Resumability Tests

  func testWorkerCreatesMBTilesAndWritesMetadataAndTiles() async throws {
    let worker = MBTilesDownloadWorker()
    let pipeline = MockTileFetchPipeline()
    let destinationURL = tempDirectory.appendingPathComponent("test_chart.mbtiles")

    // Bounding box around La Rochelle harbor
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.14, longitude: -1.18),
      northEast: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16)
    )

    let progressTracker = OSAllocatedUnfairLock<MBTilesDownloadProgress?>(initialState: nil)
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 11,
      destinationURL: destinationURL,
      regionName: "La Rochelle Test",
      pipeline: pipeline
    ) { progress in
      progressTracker.withLock { $0 = progress }
    }

    let lastProgress = progressTracker.withLock { $0 }
    XCTAssertTrue(FileManager.default.fileExists(atPath: destinationURL.path))
    XCTAssertNotNil(lastProgress)
    XCTAssertEqual(lastProgress?.percentage, 1.0)
    let fetchCount = await pipeline.fetchCount
    XCTAssertGreaterThan(fetchCount, 0)

    // Inspect generated SQLite via GRDB
    let dbQueue = try DatabaseQueue(path: destinationURL.path)
    try await dbQueue.read { db in
      // Verify metadata table
      let name = try String.fetchOne(db, sql: "SELECT value FROM metadata WHERE name = 'name'")
      XCTAssertEqual(name, "La Rochelle Test")

      let format = try String.fetchOne(db, sql: "SELECT value FROM metadata WHERE name = 'format'")
      XCTAssertEqual(format, "png")

      let minZoom = try String.fetchOne(db, sql: "SELECT value FROM metadata WHERE name = 'minzoom'")
      XCTAssertEqual(minZoom, "10")

      let maxZoom = try String.fetchOne(db, sql: "SELECT value FROM metadata WHERE name = 'maxzoom'")
      XCTAssertEqual(maxZoom, "11")

      // Verify tiles table
      let tileCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tiles")
      XCTAssertEqual(tileCount, fetchCount)
    }
  }

  func testWorkerResumabilitySkipsAlreadyDownloadedTiles() async throws {
    let worker = MBTilesDownloadWorker()
    let pipeline = MockTileFetchPipeline()
    let destinationURL = tempDirectory.appendingPathComponent("resumable_chart.mbtiles")

    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.14, longitude: -1.18),
      northEast: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16)
    )

    // First download run
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 11,
      destinationURL: destinationURL,
      regionName: "Resumable Test",
      pipeline: pipeline
    )
    let firstRunFetchCount = await pipeline.fetchCount
    XCTAssertGreaterThan(firstRunFetchCount, 0)

    // Second download run on the exact same file
    let secondPipeline = MockTileFetchPipeline()
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 11,
      destinationURL: destinationURL,
      regionName: "Resumable Test",
      pipeline: secondPipeline
    )

    // Crucial Resumability Check: 0 fetches must be performed since all tiles exist in SQLite!
    let secondRunFetchCount = await secondPipeline.fetchCount
    XCTAssertEqual(secondRunFetchCount, 0)
  }
}

@Suite("MBTilesDownloadWorker Optimizations")
struct MBTilesDownloadWorkerOptimizationTests {

  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MBTilesWorkerOptTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("tiles table defines only tile_index without a redundant composite PRIMARY KEY index")
  func tilesTableHasSingleUniqueIndex() async throws {
    let tempDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let destinationURL = tempDir.appendingPathComponent("single_index.mbtiles")
    let worker = MBTilesDownloadWorker()
    let pipeline = MockTileFetchPipeline()
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.14, longitude: -1.18),
      northEast: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16)
    )

    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 11,
      destinationURL: destinationURL,
      regionName: "Index Check",
      pipeline: pipeline
    )

    let dbQueue = try DatabaseQueue(path: destinationURL.path)
    defer { try? dbQueue.close() }
    let indexNames = try await dbQueue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA index_list('tiles')").map { row -> String in
        row["name"]
      }
    }
    #expect(indexNames == ["tile_index"])

    // Verify INSERT OR REPLACE still deduplicates via UNIQUE INDEX tile_index
    let countBefore = try await dbQueue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tiles")
    }
    let existingTile = try #require(
      try await dbQueue.read { db -> (Int, Int, Int)? in
        guard let row = try Row.fetchOne(db, sql: "SELECT zoom_level, tile_column, tile_row FROM tiles LIMIT 1") else {
          return nil
        }
        return (row[0], row[1], row[2])
      }
    )
    let replacementPayload = Data([0xDE, 0xAD, 0xBE, 0xEF])
    try await dbQueue.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?)",
        arguments: [existingTile.0, existingTile.1, existingTile.2, replacementPayload]
      )
    }
    let (countAfter, storedPayload) = try await dbQueue.read { db -> (Int?, Data?) in
      let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tiles")
      let data = try Data.fetchOne(
        db,
        sql: "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?",
        arguments: [existingTile.0, existingTile.1, existingTile.2]
      )
      return (count, data)
    }
    #expect(countAfter == countBefore)
    #expect(storedPayload == replacementPayload)
  }

  @Test("Database configuration enables WAL and NORMAL synchronous only for disposable .tmp files")
  func databaseConfigurationAppliesTemporaryPragmasOnlyToTmpFiles() async throws {
    let tempDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let tmpURL = tempDir.appendingPathComponent(".download.mbtiles.tmp")
    let finalURL = tempDir.appendingPathComponent("final.mbtiles")

    #expect(MBTilesDownloadWorker.isTemporaryDestination(tmpURL))
    #expect(!MBTilesDownloadWorker.isTemporaryDestination(finalURL))

    let tmpQueue = try DatabaseQueue(
      path: tmpURL.path,
      configuration: MBTilesDownloadWorker.makeDatabaseConfiguration(for: tmpURL)
    )
    defer { try? tmpQueue.close() }
    let tmpPragmas = try await tmpQueue.read { db -> (String?, Int?) in
      let journalMode = try String.fetchOne(db, sql: "PRAGMA journal_mode")
      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
      return (journalMode?.lowercased(), synchronous)
    }
    try tmpQueue.close()
    #expect(tmpPragmas.0 == "wal")
    #expect(tmpPragmas.1 == 1) // NORMAL

    let finalQueue = try DatabaseQueue(
      path: finalURL.path,
      configuration: MBTilesDownloadWorker.makeDatabaseConfiguration(for: finalURL)
    )
    defer { try? finalQueue.close() }
    let finalPragmas = try await finalQueue.read { db -> (String?, Int?) in
      let journalMode = try String.fetchOne(db, sql: "PRAGMA journal_mode")
      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
      return (journalMode?.lowercased(), synchronous)
    }
    try finalQueue.close()
    #expect(finalPragmas.0 == "delete")
    #expect(finalPragmas.1 == 2) // FULL
  }

  @Test("Temporary .mbtiles.tmp download writes multiple batches and finalizes back to DELETE mode without sidecars")
  func temporaryDownloadFinalizesToDeleteWithoutSidecars() async throws {
    let tempDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let tmpURL = tempDir.appendingPathComponent(".\(UUID().uuidString).mbtiles.tmp")
    let worker = MBTilesDownloadWorker()
    let pipeline = MockTileFetchPipeline()

    // Large enough to span > 50 tiles (batchSize = 50), exercising multiple cached-statement batches.
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.00, longitude: -1.35),
      northEast: CLLocationCoordinate2D(latitude: 46.30, longitude: -1.00)
    )
    let expectedTiles = MBTilesCoordinateMath.allTileCoordinates(for: bounds, minZoom: 10, maxZoom: 13).count
    #expect(expectedTiles > 50)

    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 13,
      destinationURL: tmpURL,
      regionName: "Multi-Batch Tmp",
      pipeline: pipeline
    )

    let fm = FileManager.default
    #expect(fm.fileExists(atPath: tmpURL.path))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-wal"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-shm"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-journal"))

    let dbQueue = try DatabaseQueue(path: tmpURL.path)
    defer { try? dbQueue.close() }
    let (journalMode, tileCount) = try await dbQueue.read { db -> (String?, Int?) in
      let mode = try String.fetchOne(db, sql: "PRAGMA journal_mode")
      let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tiles")
      return (mode?.lowercased(), count)
    }
    try dbQueue.close()

    #expect(journalMode == "delete")
    #expect(tileCount == expectedTiles)

    // Re-running on an already-complete .tmp (early-return path) must also finalize back to DELETE without sidecars.
    let secondPipeline = MockTileFetchPipeline()
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 13,
      destinationURL: tmpURL,
      regionName: "Multi-Batch Tmp",
      pipeline: secondPipeline
    )
    #expect(await secondPipeline.fetchCount == 0)
    #expect(!fm.fileExists(atPath: tmpURL.path + "-wal"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-shm"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-journal"))

    let reopenedQueue = try DatabaseQueue(path: tmpURL.path)
    defer { try? reopenedQueue.close() }
    let resumedJournalMode = try await reopenedQueue.read { db in
      try String.fetchOne(db, sql: "PRAGMA journal_mode")?.lowercased()
    }
    try reopenedQueue.close()
    #expect(resumedJournalMode == "delete")
  }

  private actor FailingAfterBatchPipeline: TileFetchPipeline {
    enum StubError: Error {
      case simulatedFailure
    }

    nonisolated let format: String = "png"
    private let failAfter: Int
    private var count: Int = 0

    init(failAfter: Int) {
      self.failAfter = failAfter
    }

    func fetchTileData(zoom: Int, x: Int, y: Int) async throws -> Data? {
      count += 1
      if count > failAfter {
        throw StubError.simulatedFailure
      }
      return Data([0x89, 0x50, 0x4E, 0x47, UInt8(zoom & 0xFF), UInt8(x & 0xFF), UInt8(y & 0xFF)])
    }
  }

  @Test("Failed temporary .mbtiles.tmp download removes archive and all SQLite sidecar files")
  func failedTemporaryDownloadCleansUpArchiveAndSidecars() async throws {
    let tempDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let tmpURL = tempDir.appendingPathComponent(".\(UUID().uuidString).mbtiles.tmp")
    let worker = MBTilesDownloadWorker()
    // Allow one full batch (50 tiles) to commit into WAL before failing.
    let pipeline = FailingAfterBatchPipeline(failAfter: 52)
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.00, longitude: -1.35),
      northEast: CLLocationCoordinate2D(latitude: 46.30, longitude: -1.00)
    )

    await #expect(throws: FailingAfterBatchPipeline.StubError.simulatedFailure) {
      try await worker.executeDownload(
        bounds: bounds,
        minZoom: 10,
        maxZoom: 13,
        destinationURL: tmpURL,
        regionName: "Failing Tmp",
        pipeline: pipeline
      )
    }

    let fm = FileManager.default
    #expect(!fm.fileExists(atPath: tmpURL.path))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-wal"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-shm"))
    #expect(!fm.fileExists(atPath: tmpURL.path + "-journal"))
  }

  private actor SlowFinalTilePipeline: TileFetchPipeline {
    nonisolated let format: String = "png"
    private let slowDelay: Duration

    init(slowDelay: Duration) {
      self.slowDelay = slowDelay
    }

    func fetchTileData(zoom: Int, x: Int, y: Int) async throws -> Data? {
      try await Task.sleep(for: slowDelay)
      return Data([0x89, 0x50, 0x4E, 0x47, UInt8(zoom & 0xFF), UInt8(x & 0xFF), UInt8(y & 0xFF)])
    }
  }

  @Test("100% progress is emitted once and strictly after WAL finalization and close on nominal and full-resume paths")
  func hundredPercentProgressEmittedOnlyAfterFinalizationAndClose() async throws {
    let tempDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let tmpURL = tempDir.appendingPathComponent(".\(UUID().uuidString).mbtiles.tmp")
    let worker = MBTilesDownloadWorker()
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.14, longitude: -1.18),
      northEast: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16)
    )

    // Delay > 200ms throttle interval so the final loop iteration would emit a premature 1.0 without the guard.
    let slowPipeline = SlowFinalTilePipeline(slowDelay: .milliseconds(250))

    struct ProgressSnapshot: Sendable {
      let percentage: Double
      let walExists: Bool
      let shmExists: Bool
    }

    let nominalEvents = OSAllocatedUnfairLock<[ProgressSnapshot]>(initialState: [])
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 10,
      destinationURL: tmpURL,
      regionName: "Progress Ordering Nominal",
      pipeline: slowPipeline
    ) { progress in
      let fm = FileManager.default
      let snapshot = ProgressSnapshot(
        percentage: progress.percentage,
        walExists: fm.fileExists(atPath: tmpURL.path + "-wal"),
        shmExists: fm.fileExists(atPath: tmpURL.path + "-shm")
      )
      nominalEvents.withLock { $0.append(snapshot) }
    }

    let recordedNominal = nominalEvents.withLock { $0 }
    let nominalCompletions = recordedNominal.filter { $0.percentage >= 1.0 }
    #expect(nominalCompletions.count == 1)
    let finalNominal = try #require(recordedNominal.last)
    #expect(finalNominal.percentage == 1.0)
    #expect(!finalNominal.walExists)
    #expect(!finalNominal.shmExists)

    // Full-resume path (`missingCoordinates.isEmpty`) must also emit 1.0 once, after WAL finalization and close.
    let resumeEvents = OSAllocatedUnfairLock<[ProgressSnapshot]>(initialState: [])
    try await worker.executeDownload(
      bounds: bounds,
      minZoom: 10,
      maxZoom: 10,
      destinationURL: tmpURL,
      regionName: "Progress Ordering Resume",
      pipeline: MockTileFetchPipeline()
    ) { progress in
      let fm = FileManager.default
      let snapshot = ProgressSnapshot(
        percentage: progress.percentage,
        walExists: fm.fileExists(atPath: tmpURL.path + "-wal"),
        shmExists: fm.fileExists(atPath: tmpURL.path + "-shm")
      )
      resumeEvents.withLock { $0.append(snapshot) }
    }

    let recordedResume = resumeEvents.withLock { $0 }
    #expect(recordedResume.count == 1)
    let finalResume = try #require(recordedResume.first)
    #expect(finalResume.percentage == 1.0)
    #expect(!finalResume.walExists)
    #expect(!finalResume.shmExists)
  }
}

//
//  GeoGarageOfflineTileProviderTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
import SQLCipher
import os
@testable import Sillage

@MainActor
final class GeoGarageOfflineTileProviderTests: XCTestCase {

  private var tempDirURL: URL?
  private var testSubdirName: String = ""

  override func setUp() async throws {
    try await super.setUp()
    let uniqueID = UUID().uuidString
    testSubdirName = "TestCharts_\(uniqueID)"
    guard let appSupportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
    let dir = appSupportDir.appendingPathComponent(testSubdirName, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    tempDirURL = dir
  }

  override func tearDown() async throws {
    if let tempDirURL {
      try? FileManager.default.removeItem(at: tempDirURL)
    }
    try await super.tearDown()
  }

  // MARK: - Test Helpers

  private func createEncryptedMBTiles(
    fileName: String,
    encryptionKey: String,
    tiles: [(z: Int, x: Int, y: Int, data: Data)],
    v3Compatibility: Bool = true
  ) throws -> URL {
    guard let tempDirURL else {
      throw CaasError.fileSystemError(underlying: "Missing tempDirURL")
    }

    let fileURL = tempDirURL.appendingPathComponent(fileName)
    var db: OpaquePointer?
    guard sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
      throw CaasError.fileSystemError(underlying: "Failed to create sqlite db")
    }

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    guard keyResult == SQLITE_OK else {
      sqlite3_close_v2(db)
      throw CaasError.decryptionFailed(reason: "sqlite3_key failed")
    }

    if v3Compatibility {
      let pragmaCommands = "PRAGMA cipher_compatibility = 3;"
      var pragmaErrMsg: UnsafeMutablePointer<CChar>?
      let pragmaCode = sqlite3_exec(db, pragmaCommands, nil, nil, &pragmaErrMsg)
      if pragmaCode != SQLITE_OK {
        let msg: String
        if let pragmaErrMsg {
          msg = String(cString: pragmaErrMsg)
          sqlite3_free(pragmaErrMsg)
        } else {
          msg = "Unknown"
        }
        sqlite3_close_v2(db)
        throw CaasError.decryptionFailed(reason: "PRAGMA failed: \(msg)")
      }
    }

    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    guard sqlite3_exec(db, createTableSQL, nil, nil, nil) == SQLITE_OK else {
      sqlite3_close_v2(db)
      throw CaasError.fileSystemError(underlying: "Create tables failed")
    }

    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    for tile in tiles {
      var insertStmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK, let insertStmt else {
        sqlite3_close_v2(db)
        throw CaasError.fileSystemError(underlying: "Prepare insert failed")
      }

      let tmsY = (1 << tile.z) - 1 - tile.y
      sqlite3_bind_int(insertStmt, 1, Int32(tile.z))
      sqlite3_bind_int(insertStmt, 2, Int32(tile.x))
      sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
      tile.data.withUnsafeBytes { rawBuffer in
        sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(tile.data.count), nil)
        _ = sqlite3_step(insertStmt)
      }
      sqlite3_finalize(insertStmt)
    }

    sqlite3_close_v2(db)
    return fileURL
  }

  // MARK: - Unit Tests

  func testTile_returnsTileFromMatchingLayer() async throws {
    let secret = "partnerSecret123"
    let customerID = "cus_abc999"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    guard let tileData = "SHOM_TILE_SAMPLE_DATA".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    let fileName = "shom_brest.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: key,
      tiles: [(z: 12, x: 2048, y: 1360, data: tileData)]
    )

    let downloadID = UUID()
    let download = OfflineChartDownload(
      id: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "mock_md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )

    let provider = GeoGarageOfflineTileProvider()
    await provider.reloadDownloads([download], sharedSecret: secret, customerID: customerID)

    let result = await provider.tile(layerID: "shom", z: 12, x: 2048, y: 1360)
    XCTAssertEqual(result, tileData)

    let missingResult = await provider.tile(layerID: "shom", z: 12, x: 9999, y: 9999)
    XCTAssertNil(missingResult)

    let wrongLayerResult = await provider.tile(layerID: "ukho", z: 12, x: 2048, y: 1360)
    XCTAssertNil(wrongLayerResult)

    await provider.close()
  }

  func testTile_returnsNilForInvalidParameters() async {
    let provider = GeoGarageOfflineTileProvider()

    let emptyLayer = await provider.tile(layerID: "", z: 10, x: 10, y: 10)
    XCTAssertNil(emptyLayer)

    let negativeZ = await provider.tile(layerID: "shom", z: -1, x: 10, y: 10)
    XCTAssertNil(negativeZ)

    let negativeX = await provider.tile(layerID: "shom", z: 10, x: -1, y: 10)
    XCTAssertNil(negativeX)

    let negativeY = await provider.tile(layerID: "shom", z: 10, x: 10, y: -1)
    XCTAssertNil(negativeY)
  }

  func testConcurrentTileFetching() async throws {
    let secret = "partnerSecret123"
    let customerID = "cus_abc999"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    var tiles: [(z: Int, x: Int, y: Int, data: Data)] = []
    for i in 0..<10 {
      let data = "TILE_PAYLOAD_\(i)".data(using: .utf8) ?? Data()
      tiles.append((z: 10, x: 100 + i, y: 200 + i, data: data))
    }

    let fileName = "concurrent_test.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: key,
      tiles: tiles
    )

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "mock_md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )

    let provider = GeoGarageOfflineTileProvider()
    await provider.reloadDownloads([download], sharedSecret: secret, customerID: customerID)

    // Execute 100 simultaneous concurrent tile requests
    let totalRequests = 100
    let successfulFetches = await withTaskGroup(of: (Int, Data?).self, returning: Int.self) { group in
      for requestIndex in 0..<totalRequests {
        let tileIndex = requestIndex % tiles.count
        let targetTile = tiles[tileIndex]

        group.addTask {
          let data = await provider.tile(layerID: "shom", z: targetTile.z, x: targetTile.x, y: targetTile.y)
          return (tileIndex, data)
        }
      }

      var successCount = 0
      for await (tileIndex, data) in group {
        let expectedData = tiles[tileIndex].data
        if data == expectedData {
          successCount += 1
        }
      }
      return successCount
    }

    XCTAssertEqual(successfulFetches, totalRequests, "All 100 concurrent tile queries must succeed without lock or contention errors")

    await provider.close()
  }

  func testReloadDownloads_replacesAndClosesReaders() async throws {
    let secret = "partnerSecret123"
    let customerID = "cus_abc999"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    let tileData1 = "DATA_1".data(using: .utf8) ?? Data()
    let tileData2 = "DATA_2".data(using: .utf8) ?? Data()

    let fileName1 = "db1.mbtiles"
    let fileName2 = "db2.mbtiles"

    _ = try createEncryptedMBTiles(
      fileName: fileName1,
      encryptionKey: key,
      tiles: [(z: 8, x: 10, y: 10, data: tileData1)]
    )
    _ = try createEncryptedMBTiles(
      fileName: fileName2,
      encryptionKey: key,
      tiles: [(z: 8, x: 20, y: 20, data: tileData2)]
    )

    let download1 = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Package 1",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName1)",
      md5: "md5_1",
      zoomMax: 10,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )
    let download2 = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Package 2",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName2)",
      md5: "md5_2",
      zoomMax: 10,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )

    let provider = GeoGarageOfflineTileProvider()

    // 1. Initial reload with package 1
    await provider.reloadDownloads([download1], sharedSecret: secret, customerID: customerID)
    let res1 = await provider.tile(layerID: "shom", z: 8, x: 10, y: 10)
    XCTAssertEqual(res1, tileData1)
    let res2Before = await provider.tile(layerID: "shom", z: 8, x: 20, y: 20)
    XCTAssertNil(res2Before)

    // 2. Reload replacing package 1 with package 2
    await provider.reloadDownloads([download2], sharedSecret: secret, customerID: customerID)
    let res1After = await provider.tile(layerID: "shom", z: 8, x: 10, y: 10)
    XCTAssertNil(res1After, "Old package 1 should no longer be queried")
    let res2After = await provider.tile(layerID: "shom", z: 8, x: 20, y: 20)
    XCTAssertEqual(res2After, tileData2)

    await provider.close()
  }

  func testTile_returnsNilWhenPassphraseIsInvalid() async throws {
    let validSecret = "correct_secret"
    let wrongSecret = "wrong_secret"
    let customerID = "cus_123"
    let validKey = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: validSecret, customerID: customerID)

    guard let tileData = "VALID_TILE_DATA".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    let fileName = "invalid_key_test.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: validKey,
      tiles: [(z: 10, x: 500, y: 300, data: tileData)],
      v3Compatibility: true
    )

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "mock_md5",
      zoomMax: 12,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )

    let provider = GeoGarageOfflineTileProvider()
    // Attempt reload with wrong secret -> decryption fails during reader initialization
    await provider.reloadDownloads([download], sharedSecret: wrongSecret, customerID: customerID)

    let result = await provider.tile(layerID: "shom", z: 10, x: 500, y: 300)
    XCTAssertNil(result, "Reader initialization failure due to wrong secret must result in nil tile")

    await provider.close()
  }

  func testTile_returnsTileFromSQLCipher4Package() async throws {
    let secret = "mock_secret_v4_test"
    let customerID = "mock_customer_v4_test"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    guard let tileData = "SQLCIPHER4_TILE_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    let fileName = "shom_v4_test.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: key,
      tiles: [(z: 10, x: 500, y: 300, data: tileData)],
      v3Compatibility: false
    )

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France V4",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "mock_v4_md5",
      zoomMax: 12,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))",
      requiresV3Compatibility: false
    )

    let provider = GeoGarageOfflineTileProvider()
    await provider.reloadDownloads([download], sharedSecret: secret, customerID: customerID)

    let result = await provider.tile(layerID: "shom", z: 10, x: 500, y: 300)
    XCTAssertEqual(result, tileData, "Must decrypt and read tiles from SQLCipher 4 package when requiresV3Compatibility is false")

    await provider.close()
  }

  func testTile_adaptiveFallback_readsTileEvenIfRequiresV3CompatibilityIsMismatched() async throws {
    let secret = "mock_secret_mismatch"
    let customerID = "mock_customer_mismatch"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    guard let tileData = "ADAPTIVE_TILE_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    // Create a legacy SQLCipher v3 package
    let fileName = "shom_adaptive_mismatch.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: key,
      tiles: [(z: 11, x: 1024, y: 680, data: tileData)],
      v3Compatibility: true
    )

    // Download record defaults to requiresV3Compatibility = false (modern v4 format)
    // The adaptive pool must transparently fall back to v3 and read the tile
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France Adaptive",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "mock_adaptive_md5",
      zoomMax: 12,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))"
    )

    let provider = GeoGarageOfflineTileProvider()
    await provider.reloadDownloads([download], sharedSecret: secret, customerID: customerID)

    let result = await provider.tile(layerID: "shom", z: 11, x: 1024, y: 680)
    XCTAssertEqual(result, tileData, "Must adaptively fall back and decrypt tile from v3 package even if record defaulted to v4")

    await provider.close()
  }

  func testReloadDownloads_triggersReconciliationCallbackOnMismatch() async throws {
    let secret = "reconcile_secret"
    let customerID = "reconcile_customer"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)

    guard let tileData = "RECONCILE_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    // 1. Create two legacy v3 MBTiles packages on disk
    let fileName1 = "shom_reconcile_test_1.mbtiles"
    let fileName2 = "shom_reconcile_test_2.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName1,
      encryptionKey: key,
      tiles: [(z: 8, x: 100, y: 50, data: tileData)],
      v3Compatibility: true
    )
    _ = try createEncryptedMBTiles(
      fileName: fileName2,
      encryptionKey: key,
      tiles: [(z: 8, x: 120, y: 60, data: tileData)],
      v3Compatibility: true
    )

    let downloadID1 = UUID()
    let downloadID2 = UUID()
    // Records initially claim false (v4) -> Mismatch on both packages!
    let downloadMismatch1 = OfflineChartDownload(
      id: downloadID1,
      layerID: "shom",
      layerName: "SHOM Reconcile Test 1",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName1)",
      md5: "mock_md5_1",
      zoomMax: 10,
      boundsWKT: "POLYGON((-5 48, -4 48, -4 49, -5 49, -5 48))",
      requiresV3Compatibility: false
    )
    let downloadMismatch2 = OfflineChartDownload(
      id: downloadID2,
      layerID: "shom",
      layerName: "SHOM Reconcile Test 2",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName2)",
      md5: "mock_md5_2",
      zoomMax: 10,
      boundsWKT: "POLYGON((-4 48, -3 48, -3 49, -4 49, -4 48))",
      requiresV3Compatibility: false
    )

    let batchesLock = OSAllocatedUnfairLock<[[GeoGarageOfflineTileProvider.CompatibilityReconciliation]]>(initialState: [])

    let provider = GeoGarageOfflineTileProvider(
      onCompatibilityMismatch: { batch in
        batchesLock.withLock { $0.append(batch) }
      }
    )

    // First reload registers lazy slots without opening any SQLCipher archive yet.
    await provider.reloadDownloads([downloadMismatch1, downloadMismatch2], sharedSecret: secret, customerID: customerID)
    XCTAssertTrue(batchesLock.withLock { $0 }.isEmpty, "reloadDownloads must stay lazy and not open readers before a tile request")

    // First tile request hits package 1 -> opens package 1 lazily and reconciles only package 1.
    let tile1 = await provider.tile(layerID: "shom", z: 8, x: 100, y: 50)
    XCTAssertEqual(tile1, tileData)
    let reconciledFirst = await waitUntil { batchesLock.withLock { $0.count == 1 } }
    XCTAssertTrue(reconciledFirst)
    XCTAssertEqual(
      batchesLock.withLock { $0 },
      [[.init(downloadID: downloadID1, requiresV3Compatibility: true)]]
    )

    // Second tile request misses package 1 (via SQLite bounds), opens package 2 lazily, and reconciles package 2.
    let tile2 = await provider.tile(layerID: "shom", z: 8, x: 120, y: 60)
    XCTAssertEqual(tile2, tileData)
    let reconciledSecond = await waitUntil { batchesLock.withLock { $0.count == 2 } }
    XCTAssertTrue(reconciledSecond)
    XCTAssertEqual(
      batchesLock.withLock { $0 },
      [
        [.init(downloadID: downloadID1, requiresV3Compatibility: true)],
        [.init(downloadID: downloadID2, requiresV3Compatibility: true)]
      ]
    )

    await provider.close()
  }

  func testTile_preFiltersOutOfBoundsReadersAndFailsOpenWhenBoundsNil() async throws {
    struct TileCoord: Equatable, Sendable {
      let z: Int
      let x: Int
      let y: Int
    }

    final class SpyReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      let tileBounds: MBTilesTileBounds?
      private let tiles: [String: Data]
      private let queriesLock = OSAllocatedUnfairLock<[TileCoord]>(initialState: [])

      var queriedCoords: [TileCoord] {
        queriesLock.withLock { $0 }
      }

      init(tileBounds: MBTilesTileBounds?, tiles: [String: Data]) {
        self.tileBounds = tileBounds
        self.tiles = tiles
      }

      func tile(z: Int, x: Int, y: Int) async -> Data? {
        queriesLock.withLock { $0.append(TileCoord(z: z, x: x, y: y)) }
        return tiles["\(z)/\(x)/\(y)"]
      }

      func close() async {}
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let file1 = tempDirURL.appendingPathComponent("pack_west.mbtiles")
    let file2 = tempDirURL.appendingPathComponent("pack_east.mbtiles")
    let file3 = tempDirURL.appendingPathComponent("pack_failopen.mbtiles")
    try Data("stub".utf8).write(to: file1)
    try Data("stub".utf8).write(to: file2)
    try Data("stub".utf8).write(to: file3)

    let westReader = SpyReader(
      tileBounds: MBTilesTileBounds(rangesByZoom: [
        12: .init(minX: 100, maxX: 110, minY: 200, maxY: 210)
      ]),
      tiles: ["12/105/205": Data("WEST".utf8)]
    )
    let eastReader = SpyReader(
      tileBounds: MBTilesTileBounds(rangesByZoom: [
        12: .init(minX: 500, maxX: 510, minY: 600, maxY: 610)
      ]),
      tiles: ["12/505/605": Data("EAST".utf8)]
    )
    let failOpenReader = SpyReader(
      tileBounds: nil,
      tiles: ["12/900/900": Data("FAIL_OPEN".utf8)]
    )

    let readersByFileName: [String: SpyReader] = [
      file1.lastPathComponent: westReader,
      file2.lastPathComponent: eastReader,
      file3.lastPathComponent: failOpenReader
    ]

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { url, _, _ in
        guard let reader = readersByFileName[url.lastPathComponent] else {
          throw CaasError.fileSystemError(underlying: "Unexpected URL \(url.lastPathComponent)")
        }
        return reader
      }
    )

    let downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "West",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(file1.lastPathComponent)",
        md5: "m1",
        zoomMax: 12,
        boundsWKT: ""
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "East",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(file2.lastPathComponent)",
        md5: "m2",
        zoomMax: 12,
        boundsWKT: ""
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "FailOpen",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(file3.lastPathComponent)",
        md5: "m3",
        zoomMax: 12,
        boundsWKT: ""
      )
    ]

    await provider.reloadDownloads(downloads, sharedSecret: "sec", customerID: "cust")

    // 1. Tile inside eastReader bounds: westReader must be skipped, eastReader returns immediately,
    //    failOpenReader is never reached.
    let eastTile = await provider.tile(layerID: "shom", z: 12, x: 505, y: 605)
    XCTAssertEqual(eastTile, Data("EAST".utf8))
    XCTAssertTrue(westReader.queriedCoords.isEmpty, "Out-of-bounds west reader must be skipped")
    XCTAssertEqual(eastReader.queriedCoords, [TileCoord(z: 12, x: 505, y: 605)])
    XCTAssertTrue(failOpenReader.queriedCoords.isEmpty)

    // 2. Tile outside both indexed readers, inside failOpenReader: both indexed readers skipped,
    //    failOpenReader (nil bounds) is queried and returns its tile.
    let failOpenTile = await provider.tile(layerID: "shom", z: 12, x: 900, y: 900)
    XCTAssertEqual(failOpenTile, Data("FAIL_OPEN".utf8))
    XCTAssertTrue(westReader.queriedCoords.isEmpty, "West reader must remain skipped for out-of-bounds tile")
    XCTAssertEqual(eastReader.queriedCoords.count, 1, "East reader must be skipped for out-of-bounds tile")
    XCTAssertEqual(failOpenReader.queriedCoords, [TileCoord(z: 12, x: 900, y: 900)])

    // 3. Zoom not present in indexed readers: both indexed readers skipped, failOpenReader still queried.
    let otherZoom = await provider.tile(layerID: "shom", z: 14, x: 100, y: 200)
    XCTAssertNil(otherZoom)
    XCTAssertTrue(westReader.queriedCoords.isEmpty)
    XCTAssertEqual(eastReader.queriedCoords.count, 1)
    XCTAssertEqual(failOpenReader.queriedCoords.count, 2)

    await provider.close()
  }

  func testReloadDownloads_reopensAndClosesPreviousReaderWhenKeyMd5PathOrLayerChangesForSameID() async throws {
    final class LifecycleSpyReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      let tag: String
      private let closeCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

      var closeCount: Int {
        closeCountLock.withLock { $0 }
      }

      init(tag: String) {
        self.tag = tag
      }

      func tile(z: Int, x: Int, y: Int) async -> Data? {
        Data(tag.utf8)
      }

      func close() async {
        closeCountLock.withLock { $0 += 1 }
      }
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileA = tempDirURL.appendingPathComponent("same_id_a.mbtiles")
    let fileB = tempDirURL.appendingPathComponent("same_id_b.mbtiles")
    try Data("stub".utf8).write(to: fileA)
    try Data("stub".utf8).write(to: fileB)

    let createdReadersLock = OSAllocatedUnfairLock<[LifecycleSpyReader]>(initialState: [])
    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { url, key, _ in
        let reader = LifecycleSpyReader(tag: "\(url.lastPathComponent)|\(key)")
        createdReadersLock.withLock { $0.append(reader) }
        return reader
      }
    )

    let sharedID = UUID()
    let initial = OfflineChartDownload(
      id: sharedID,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileA.lastPathComponent)",
      md5: "md5_v1",
      zoomMax: 12,
      boundsWKT: ""
    )

    // 1. Initial reload registers lazy slot (0 readers opened before first tile; duplicate deduplicated).
    await provider.reloadDownloads([initial, initial], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 0, "reloadDownloads must not eagerly open readers")
    _ = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 1)
    let r1 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r1.closeCount, 0)

    // 2. Same (id, layerID, relativePath, md5, key) -> reuses opened r1 without closing it.
    await provider.reloadDownloads([initial.updatingCustomName("Renamed")], sharedSecret: "sec1", customerID: "cust1")
    _ = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 1)
    XCTAssertEqual(r1.closeCount, 0)

    // 3. Same (id, layerID, relativePath), new md5 (in-place archive replacement) -> closes r1 and opens r2 lazily.
    let replacedArchive = OfflineChartDownload(
      id: sharedID,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: initial.relativePath,
      md5: "md5_v2",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([replacedArchive], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(r1.closeCount, 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 1, "Replacement slot must stay unopened until tile request")
    _ = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 2)
    let r2 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r2.closeCount, 0)

    // 4. Same id, new relativePath -> closes r2 and opens r3 lazily.
    let movedPath = OfflineChartDownload(
      id: sharedID,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileB.lastPathComponent)",
      md5: "md5_v2",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([movedPath], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(r2.closeCount, 1)
    _ = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 3)
    let r3 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r3.closeCount, 0)

    // 5. Same id & path, new layerID -> closes r3 and opens r4 lazily on the new layer.
    let movedLayer = OfflineChartDownload(
      id: sharedID,
      layerID: "ukho",
      layerName: "UKHO",
      downloadDate: Date(),
      relativePath: movedPath.relativePath,
      md5: "md5_v2",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([movedLayer], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(r3.closeCount, 1)
    _ = await provider.tile(layerID: "ukho", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 4)
    let r4 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r4.closeCount, 0)

    // 6. Same download, new customerID (new encryption key) -> closes r4 and opens r5 lazily.
    await provider.reloadDownloads([movedLayer], sharedSecret: "sec1", customerID: "cust2")
    XCTAssertEqual(r4.closeCount, 1)
    _ = await provider.tile(layerID: "ukho", z: 10, x: 1, y: 1)
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 5)
    let r5 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r5.closeCount, 0)

    await provider.close()
    XCTAssertEqual(r5.closeCount, 1)
  }

  func testReloadDownloads_supersededByCloseOrNewerReload_neverResurrectsOrClosesReusedReaders() async throws {
    final class TrackingReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool
      let label: String
      private let closeCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

      var closeCount: Int {
        closeCountLock.withLock { $0 }
      }

      init(label: String, effectiveRequiresV3Compatibility: Bool = false) {
        self.label = label
        self.effectiveRequiresV3Compatibility = effectiveRequiresV3Compatibility
      }

      func tile(z: Int, x: Int, y: Int) async -> Data? {
        Data(label.utf8)
      }

      func close() async {
        closeCountLock.withLock { $0 += 1 }
      }
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileKeep = tempDirURL.appendingPathComponent("concurrent_keep.mbtiles")
    let fileSlow = tempDirURL.appendingPathComponent("concurrent_slow.mbtiles")
    try Data("stub".utf8).write(to: fileKeep)
    try Data("stub".utf8).write(to: fileSlow)

    let keepDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Keep",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileKeep.lastPathComponent)",
      md5: "md5_keep",
      zoomMax: 12,
      boundsWKT: ""
    )
    let slowDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Slow",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileSlow.lastPathComponent)",
      md5: "md5_slow",
      zoomMax: 12,
      boundsWKT: ""
    )

    let stateLock = OSAllocatedUnfairLock<(
      keepReader: TrackingReader?,
      slowReader: TrackingReader?,
      slowEnterCount: Int,
      slowContinuation: CheckedContinuation<Void, Never>?,
      reconciliationCount: Int
    )>(initialState: (nil, nil, 0, nil, 0))

    let provider = GeoGarageOfflineTileProvider(
      onCompatibilityMismatch: { _ in
        stateLock.withLock { $0.reconciliationCount += 1 }
      },
      readerFactory: { url, _, _ in
        if url.lastPathComponent == fileKeep.lastPathComponent {
          let reader = TrackingReader(label: "KEEP")
          stateLock.withLock { $0.keepReader = reader }
          return reader
        }
        // Create a reader with a V3 mismatch, then suspend cooperatively until released so a
        // concurrent reload or close supersedes this reload without blocking any pool thread.
        let reader = TrackingReader(label: "SLOW", effectiveRequiresV3Compatibility: true)
        await withCheckedContinuation { continuation in
          stateLock.withLock {
            $0.slowReader = reader
            $0.slowEnterCount += 1
            $0.slowContinuation = continuation
          }
        }
        return reader
      }
    )

    func waitForSlowEnterCount(_ expected: Int) async -> Bool {
      let deadline = ContinuousClock.now + .seconds(2)
      while stateLock.withLock({ $0.slowEnterCount < expected || $0.slowContinuation == nil }) {
        if ContinuousClock.now >= deadline { return false }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(5))
      }
      return true
    }

    func releaseSlowFactory() {
      let continuation = stateLock.withLock { state -> CheckedContinuation<Void, Never>? in
        let cont = state.slowContinuation
        state.slowContinuation = nil
        return cont
      }
      continuation?.resume()
    }

    // 1. Prime registry with keepDownload and open keepReader lazily on first tile request.
    await provider.reloadDownloads([keepDownload], sharedSecret: "sec", customerID: "cust")
    let initialTile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(initialTile, Data("KEEP".utf8))
    let keepReader = try XCTUnwrap(stateLock.withLock { $0.keepReader })
    XCTAssertEqual(keepReader.closeCount, 0)

    // 2. Register slowDownload on a second layer and trigger a lazy open that suspends in readerFactory.
    let slowOtherLayer = OfflineChartDownload(
      id: slowDownload.id,
      layerID: "ukho",
      layerName: slowDownload.layerName,
      downloadDate: slowDownload.downloadDate,
      relativePath: slowDownload.relativePath,
      md5: slowDownload.md5,
      zoomMax: slowDownload.zoomMax,
      boundsWKT: slowDownload.boundsWKT
    )
    await provider.reloadDownloads([keepDownload, slowOtherLayer], sharedSecret: "sec", customerID: "cust")
    let slowTileTaskA = Task {
      await provider.tile(layerID: "ukho", z: 10, x: 1, y: 1)
    }
    let enteredA = await waitForSlowEnterCount(1)
    XCTAssertTrue(enteredA)
    let slowReader = try XCTUnwrap(stateLock.withLock { $0.slowReader })

    // 3. While slowOtherLayer is still opening, Reload B drops it while reusing keepReader.
    await provider.reloadDownloads([keepDownload], sharedSecret: "sec", customerID: "cust")
    let slowResultA = await slowTileTaskA.value
    XCTAssertNil(slowResultA, "Tile request on removed opening slot must unblock with nil")

    // 4. Release slowFactory: superseded slot must close slowReader, NEVER close keepReader,
    //    NEVER overwrite the registry, and NEVER invoke onCompatibilityMismatch.
    releaseSlowFactory()
    let slowClosed = await waitUntil { slowReader.closeCount == 1 }
    XCTAssertTrue(slowClosed, "Superseded opening slot must close its newly created reader once factory completes")
    XCTAssertEqual(keepReader.closeCount, 0, "Superseded slot must never close a reader reused by a newer reload")
    XCTAssertEqual(stateLock.withLock { $0.reconciliationCount }, 0, "Superseded opening slot must not fire reconciliation")
    let liveTile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(liveTile, Data("KEEP".utf8), "Registry must keep Reload B's live reader")

    // 5. Now verify close() superseding an in-flight lazy open never resurrects readers.
    await provider.reloadDownloads([keepDownload, slowOtherLayer], sharedSecret: "sec", customerID: "cust")
    let slowTileTaskC = Task {
      await provider.tile(layerID: "ukho", z: 10, x: 1, y: 1)
    }
    let enteredC = await waitForSlowEnterCount(2)
    XCTAssertTrue(enteredC)
    let slowReader2 = try XCTUnwrap(stateLock.withLock { $0.slowReader })

    await provider.close()
    let slowResultC = await slowTileTaskC.value
    XCTAssertNil(slowResultC)
    XCTAssertEqual(keepReader.closeCount, 1)

    releaseSlowFactory()
    let slow2Closed = await waitUntil { slowReader2.closeCount == 1 }
    XCTAssertTrue(slow2Closed, "Lazy open superseded by close() must close its newly created reader")
    XCTAssertEqual(keepReader.closeCount, 1, "keepReader must not be double-closed")
    XCTAssertEqual(stateLock.withLock { $0.reconciliationCount }, 0)
    let afterCloseTile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(afterCloseTile, "Lazy open finishing after close() must not resurrect readers")
  }

  private func waitUntil(
    timeout: Duration = TestWait.safetyTimeout,
    condition: @Sendable () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline { return false }
      await Task.yield()
      try? await Task.sleep(for: .milliseconds(5))
    }
    return true
  }

  func testLazyOpen_opensOnlyRequestedLayerAndCoalescesConcurrentFirstRequests() async throws {
    final class StubReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      let payload: Data

      init(payload: Data) {
        self.payload = payload
      }

      func tile(z: Int, x: Int, y: Int) async -> Data? {
        payload
      }

      func close() async {}
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let shomFile = tempDirURL.appendingPathComponent("lazy_shom.mbtiles")
    let ukhoFile = tempDirURL.appendingPathComponent("lazy_ukho.mbtiles")
    try Data("stub".utf8).write(to: shomFile)
    try Data("stub".utf8).write(to: ukhoFile)

    let openedFilesLock = OSAllocatedUnfairLock<[String]>(initialState: [])
    let (enteredOpenStream, enteredOpenContinuation) = AsyncStream<Void>.makeStream()
    let (releaseOpenStream, releaseOpenContinuation) = AsyncStream<Void>.makeStream()

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { url, _, _ in
        openedFilesLock.withLock { $0.append(url.lastPathComponent) }
        enteredOpenContinuation.yield()
        enteredOpenContinuation.finish()
        var iterator = releaseOpenStream.makeAsyncIterator()
        _ = await iterator.next()
        return StubReader(payload: Data(url.lastPathComponent.utf8))
      }
    )
    defer { releaseOpenContinuation.finish() }

    let shomDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(shomFile.lastPathComponent)",
      md5: "md5_shom",
      zoomMax: 12,
      boundsWKT: ""
    )
    let ukhoDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "ukho",
      layerName: "UKHO",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(ukhoFile.lastPathComponent)",
      md5: "md5_ukho",
      zoomMax: 12,
      boundsWKT: ""
    )

    await provider.reloadDownloads([shomDownload, ukhoDownload], sharedSecret: "sec", customerID: "cust")
    XCTAssertTrue(openedFilesLock.withLock { $0 }.isEmpty, "reloadDownloads must open zero readers eagerly")

    // Launch 16 concurrent tile requests for "shom" while the first open is suspended.
    let tileTasks = (0..<16).map { index in
      Task {
        await provider.tile(layerID: "shom", z: 10, x: index, y: index)
      }
    }

    var enteredIterator = enteredOpenStream.makeAsyncIterator()
    _ = await enteredIterator.next()
    // Give sibling tasks time to join the coalesced waiter queue before releasing.
    try? await Task.sleep(for: .milliseconds(30))
    releaseOpenContinuation.finish()

    var results: [Data?] = []
    for task in tileTasks {
      results.append(await task.value)
    }

    XCTAssertEqual(results.count, 16)
    XCTAssertTrue(results.allSatisfy { $0 == Data(shomFile.lastPathComponent.utf8) })
    XCTAssertEqual(
      openedFilesLock.withLock { $0 },
      [shomFile.lastPathComponent],
      "Concurrent first tile requests must coalesce into a single open and never open unused layers"
    )

    await provider.close()
  }

  func testInitialSyncGate_holdsEarlyTileRequestsUntilReloadCompletes() async throws {
    let secret = "gate_secret"
    let customerID = "cus_gate"
    let key = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)
    let payload = Data("GATED_OFFLINE_TILE".utf8)
    let fileName = "gated_sync.mbtiles"
    _ = try createEncryptedMBTiles(
      fileName: fileName,
      encryptionKey: key,
      tiles: [(z: 10, x: 500, y: 300, data: payload)],
      v3Compatibility: false
    )
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Gate",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileName)",
      md5: "md5_gate",
      zoomMax: 12,
      boundsWKT: ""
    )

    let provider = GeoGarageOfflineTileProvider()
    provider.beginInitialSync()

    let tileFinished = OSAllocatedUnfairLock<Bool>(initialState: false)
    let tileTask = Task { () -> Data? in
      let data = await provider.tile(layerID: "shom", z: 10, x: 500, y: 300)
      tileFinished.withLock { $0 = true }
      return data
    }

    let waiterEntered = await waitUntil { provider.initialSyncWaiterCount == 1 }
    XCTAssertTrue(waiterEntered, "Early tile request must suspend on the initial sync gate")
    XCTAssertFalse(tileFinished.withLock { $0 }, "Early tile request must wait while initial sync is pending")

    await provider.reloadDownloads([download], sharedSecret: secret, customerID: customerID)
    let data = await tileTask.value
    XCTAssertEqual(data, payload, "Early tile request must resume and read the offline tile once initial sync finishes")
    XCTAssertEqual(provider.initialSyncWaiterCount, 0)

    await provider.close()
  }

  func testReloadDownloads_replacesFailedSlotSoSubsequentTileRetriesOpen() async throws {
    final class StubReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      let payload: Data

      init(payload: Data) { self.payload = payload }
      func tile(z: Int, x: Int, y: Int) async -> Data? { payload }
      func close() async {}
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileURL = tempDirURL.appendingPathComponent("transient_fail.mbtiles")
    try Data("stub".utf8).write(to: fileURL)

    let attemptsLock = OSAllocatedUnfairLock<Int>(initialState: 0)
    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        let attempt = attemptsLock.withLock { count -> Int in
          count += 1
          return count
        }
        if attempt == 1 {
          throw CaasError.fileSystemError(underlying: "Transient EMFILE / I/O failure")
        }
        return StubReader(payload: Data("RECOVERED_TILE".utf8))
      }
    )

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Transient",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileURL.lastPathComponent)",
      md5: "md5_transient",
      zoomMax: 12,
      boundsWKT: ""
    )

    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")

    // First tile attempt triggers open and fails -> slot becomes `.failed`, no retry on immediate second tile.
    let firstResult = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(firstResult)
    let secondResult = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(secondResult)
    XCTAssertEqual(attemptsLock.withLock { $0 }, 1)

    // Subsequent reload with identical download metadata must NOT reuse the `.failed` slot.
    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")
    let recovered = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(recovered, Data("RECOVERED_TILE".utf8))
    XCTAssertEqual(attemptsLock.withLock { $0 }, 2)

    await provider.close()
  }

  func testReloadDownloads_supersededByNewerReloadOrCloseDuringDiskScan_neverResurrectsSlots() async throws {
    final class TagReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      let tag: String
      init(tag: String) { self.tag = tag }
      func tile(z: Int, x: Int, y: Int) async -> Data? { Data(tag.utf8) }
      func close() async {}
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileOld = tempDirURL.appendingPathComponent("scan_old.mbtiles")
    let fileNew = tempDirURL.appendingPathComponent("scan_new.mbtiles")
    try Data("stub".utf8).write(to: fileOld)
    try Data("stub".utf8).write(to: fileNew)

    let scanLock = OSAllocatedUnfairLock<(
      enteredCount: Int,
      continuation: CheckedContinuation<Void, Never>?
    )>(initialState: (0, nil))

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { url, _, _ in
        TagReader(tag: url.lastPathComponent)
      },
      fileExists: { url in
        if url.lastPathComponent == fileOld.lastPathComponent {
          await withCheckedContinuation { continuation in
            scanLock.withLock { state in
              state.enteredCount += 1
              state.continuation = continuation
            }
          }
        }
        return FileManager.default.fileExists(atPath: url.path)
      }
    )

    func releaseOldScan() {
      let cont = scanLock.withLock { state -> CheckedContinuation<Void, Never>? in
        let c = state.continuation
        state.continuation = nil
        return c
      }
      cont?.resume()
    }

    let oldDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Old",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileOld.lastPathComponent)",
      md5: "md5_old",
      zoomMax: 12,
      boundsWKT: ""
    )
    let newDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "New",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileNew.lastPathComponent)",
      md5: "md5_new",
      zoomMax: 12,
      boundsWKT: ""
    )

    // 1. Reload A (oldDownload) suspends inside fileExists while Reload B (newDownload) commits.
    let reloadATask = Task {
      await provider.reloadDownloads([oldDownload], sharedSecret: "sec", customerID: "cust")
    }
    let entered1 = await waitUntil { scanLock.withLock { $0.enteredCount == 1 && $0.continuation != nil } }
    XCTAssertTrue(entered1)

    await provider.reloadDownloads([newDownload], sharedSecret: "sec", customerID: "cust")
    releaseOldScan()
    await reloadATask.value

    let afterSupersededReload = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(
      afterSupersededReload,
      Data(fileNew.lastPathComponent.utf8),
      "Superseded reload must not overwrite a newer reload's registry"
    )

    // 2. Reload C (oldDownload) suspends inside fileExists while close() runs.
    let reloadCTask = Task {
      await provider.reloadDownloads([oldDownload], sharedSecret: "sec", customerID: "cust")
    }
    let entered2 = await waitUntil { scanLock.withLock { $0.enteredCount == 2 && $0.continuation != nil } }
    XCTAssertTrue(entered2)

    await provider.close()
    releaseOldScan()
    await reloadCTask.value

    let afterClose = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(afterClose, "Reload superseded by close() must not resurrect slots")
  }

  func testTile_cancellationWhileWaitingOnGateOrLazyOpen_unblocksCancelledCallerOnly() async throws {
    final class StubReader: SQLCipherMBTilesReaderProtocol, @unchecked Sendable {
      let effectiveRequiresV3Compatibility: Bool = false
      func tile(z: Int, x: Int, y: Int) async -> Data? { Data("OK".utf8) }
      func close() async {}
    }

    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileURL = tempDirURL.appendingPathComponent("cancel_waiter.mbtiles")
    try Data("stub".utf8).write(to: fileURL)

    let (enteredOpenStream, enteredOpenContinuation) = AsyncStream<Void>.makeStream()
    let (releaseOpenStream, releaseOpenContinuation) = AsyncStream<Void>.makeStream()
    defer { releaseOpenContinuation.finish() }

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        enteredOpenContinuation.yield()
        enteredOpenContinuation.finish()
        var iterator = releaseOpenStream.makeAsyncIterator()
        _ = await iterator.next()
        return StubReader()
      }
    )

    // 1. Cancellation while suspended on initial sync gate unblocks immediately.
    provider.beginInitialSync()
    let gatedTask = Task {
      await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    }
    let enteredGate = await waitUntil { provider.initialSyncWaiterCount == 1 }
    XCTAssertTrue(enteredGate)
    gatedTask.cancel()
    let gatedResult = await gatedTask.value
    XCTAssertNil(gatedResult)
    XCTAssertEqual(provider.initialSyncWaiterCount, 0)

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Cancel",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileURL.lastPathComponent)",
      md5: "md5_cancel",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")

    // 2. Cancelling caller 1 while opening must unblock caller 1 immediately without aborting caller 2.
    let caller1 = Task {
      await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    }
    var enteredIterator = enteredOpenStream.makeAsyncIterator()
    _ = await enteredIterator.next()

    let caller2 = Task {
      await provider.tile(layerID: "shom", z: 10, x: 2, y: 2)
    }
    try? await Task.sleep(for: .milliseconds(20))

    caller1.cancel()
    let result1 = await caller1.value
    XCTAssertNil(result1, "Cancelled caller must unblock immediately while lazy open is still running")

    releaseOpenContinuation.finish()
    let result2 = await caller2.value
    XCTAssertEqual(result2, Data("OK".utf8), "Sibling caller must still receive tile from shared lazy open")

    await provider.close()
  }

  func testHasPackages_tracksRegisteredLayersCaseInsensitivelyAndAwaitsInitialSync() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileURL = tempDirURL.appendingPathComponent("has_packages.mbtiles")
    try Data("stub".utf8).write(to: fileURL)

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        XCTFail("hasPackages(forLayerID:) must not eagerly open SQLCipher readers")
        throw CaasError.fileSystemError(underlying: "Unexpected reader open")
      }
    )

    // Before reload: no packages registered.
    let beforeReload = await provider.hasPackages(forLayerID: "shom")
    XCTAssertFalse(beforeReload)
    let emptyLayer = await provider.hasPackages(forLayerID: "")
    XCTAssertFalse(emptyLayer)

    // Await startup sync gate before checking registered layers.
    provider.beginInitialSync()
    let gatedCheck = Task {
      await provider.hasPackages(forLayerID: "SHOM")
    }
    let enteredGate = await waitUntil { provider.initialSyncWaiterCount == 1 }
    XCTAssertTrue(enteredGate)

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileURL.lastPathComponent)",
      md5: "md5_has_pkg",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")

    let afterReloadSHOM = await gatedCheck.value
    XCTAssertTrue(afterReloadSHOM, "hasPackages must unblock after reload and match layerID case-insensitively")
    let afterReloadUKHO = await provider.hasPackages(forLayerID: "ukho")
    XCTAssertFalse(afterReloadUKHO, "Unregistered layers must report false")

    await provider.close()
    let afterClose = await provider.hasPackages(forLayerID: "shom")
    XCTAssertFalse(afterClose, "Closed provider must report false for previously registered layers")
  }

  func testHasPackages_returnsFalseWhenAllLayerSlotsFailedToOpen() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileURL = tempDirURL.appendingPathComponent("failed_slot.mbtiles")
    try Data("stub".utf8).write(to: fileURL)

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        throw CaasError.decryptionFailed(reason: "Simulated SQLCipher open failure")
      }
    )

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Failed",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileURL.lastPathComponent)",
      md5: "md5_failed_slot",
      zoomMax: 12,
      boundsWKT: ""
    )
    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")

    let beforeOpen = await provider.hasPackages(forLayerID: "shom")
    XCTAssertTrue(beforeOpen, "Unopened slot must report true before open attempt")

    // Trigger lazy open -> transitions slot to terminal `.failed`.
    let tile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(tile)

    let afterFailedOpen = await provider.hasPackages(forLayerID: "shom")
    XCTAssertFalse(afterFailedOpen, "hasPackages must return false once all layer slots are in terminal .failed state")

    await provider.close()
  }

  func testCoversTile_checksStrictBoundsZoomMaxAntiMeridianAndDoesNotOpenReader() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let belleIleFile = tempDirURL.appendingPathComponent("belle_ile.mbtiles")
    let fijiFile = tempDirURL.appendingPathComponent("fiji_antimeridian.mbtiles")
    let partialFile = tempDirURL.appendingPathComponent("partial_z12.mbtiles")
    try Data("stub".utf8).write(to: belleIleFile)
    try Data("stub".utf8).write(to: fijiFile)
    try Data("stub".utf8).write(to: partialFile)

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        XCTFail("coversTile must not eagerly open SQLCipher readers")
        throw CaasError.fileSystemError(underlying: "Unexpected reader open")
      }
    )

    let belleIleBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.20, longitude: -3.30),
      northEast: CLLocationCoordinate2D(latitude: 47.45, longitude: -3.00)
    )
    let fijiBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -18.0, longitude: 179.0),
      northEast: CLLocationCoordinate2D(latitude: -16.0, longitude: -179.0)
    )
    let partialBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.00, longitude: -1.50),
      northEast: CLLocationCoordinate2D(latitude: 46.30, longitude: -1.00)
    )

    let downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "Belle-Ile",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(belleIleFile.lastPathComponent)",
        md5: "md5_bi",
        zoomMax: 16,
        boundsWKT: belleIleBox.toWKT()
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "Fiji",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(fijiFile.lastPathComponent)",
        md5: "md5_fiji",
        zoomMax: 16,
        boundsWKT: fijiBox.toWKT()
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "ukho",
        layerName: "Partial",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(partialFile.lastPathComponent)",
        md5: "md5_partial",
        zoomMax: 12,
        boundsWKT: partialBox.toWKT()
      )
    ]

    await provider.reloadDownloads(downloads, sharedSecret: "sec", customerID: "cust")

    // 1. Interior z=15 tile inside Belle-Ile z16 pack -> covered (case-insensitive layerID).
    let interiorX = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.15, zoom: 15))
    let interiorY = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 47.32, zoom: 15))
    let interiorCovered = await provider.coversTile(layerID: "SHOM", z: 15, x: interiorX, y: interiorY)
    XCTAssertTrue(interiorCovered)

    // 2. Border-straddling tile (contains west boundary longitude -3.30) -> NOT strictly covered.
    let borderX = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.30, zoom: 15))
    let borderCovered = await provider.coversTile(layerID: "shom", z: 15, x: borderX, y: interiorY)
    XCTAssertFalse(borderCovered, "Border-straddling tiles must fail open to network")

    // 3. Outside tile -> NOT covered.
    let outsideX = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -2.80, zoom: 15))
    let outsideCovered = await provider.coversTile(layerID: "shom", z: 15, x: outsideX, y: interiorY)
    XCTAssertFalse(outsideCovered)

    // 4. Anti-meridian crossing pack: tiles strictly inside on both West (+180°) and East (-180°) sides.
    let fijiY = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: -17.0, zoom: 15))
    let westDateLineX = (1 << 15) - 1
    let eastDateLineX = 0
    let westCovered = await provider.coversTile(layerID: "shom", z: 15, x: westDateLineX, y: fijiY)
    let eastCovered = await provider.coversTile(layerID: "shom", z: 15, x: eastDateLineX, y: fijiY)
    XCTAssertTrue(westCovered, "Rightmost tile ending at +180° inside anti-meridian pack must be covered")
    XCTAssertTrue(eastCovered, "Leftmost tile starting at -180° inside anti-meridian pack must be covered")

    // 5. Partial pack (zoomMax = 12): z=12 is covered, z=15 exceeds zoomMax -> NOT covered.
    let partialZ12X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -1.25, zoom: 12))
    let partialZ12Y = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 46.15, zoom: 12))
    let partialZ12Covered = await provider.coversTile(layerID: "ukho", z: 12, x: partialZ12X, y: partialZ12Y)
    XCTAssertTrue(partialZ12Covered)

    let partialZ15X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -1.25, zoom: 15))
    let partialZ15Y = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 46.15, zoom: 15))
    let partialZ15Covered = await provider.coversTile(layerID: "ukho", z: 15, x: partialZ15X, y: partialZ15Y)
    XCTAssertFalse(partialZ15Covered, "Requested zoom above package zoomMax must not short-circuit online fetch")

    await provider.close()
  }

  func testCoversTile_returnsFalseWhenSlotFailedToOpen() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let fileURL = tempDirURL.appendingPathComponent("failed_cover.mbtiles")
    try Data("stub".utf8).write(to: fileURL)

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        throw CaasError.decryptionFailed(reason: "Simulated SQLCipher open failure")
      }
    )

    let box = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.20, longitude: -3.30),
      northEast: CLLocationCoordinate2D(latitude: 47.45, longitude: -3.00)
    )
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Failed",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(fileURL.lastPathComponent)",
      md5: "md5_failed_cover",
      zoomMax: 16,
      boundsWKT: box.toWKT()
    )
    await provider.reloadDownloads([download], sharedSecret: "sec", customerID: "cust")

    let tileX = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.15, zoom: 15))
    let tileY = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 47.32, zoom: 15))

    let coveredBeforeOpen = await provider.coversTile(layerID: "shom", z: 15, x: tileX, y: tileY)
    XCTAssertTrue(coveredBeforeOpen)

    // Trigger lazy open failure -> slot transitions to terminal `.failed`.
    let tile = await provider.tile(layerID: "shom", z: 15, x: tileX, y: tileY)
    XCTAssertNil(tile)

    let coveredAfterFailure = await provider.coversTile(layerID: "shom", z: 15, x: tileX, y: tileY)
    XCTAssertFalse(coveredAfterFailure, "Failed reader slots must not claim tile coverage")

    await provider.close()
  }

  func testCoversTile_returnsFalseForEmptyOrCorruptBoundsWKTAndAwaitsInitialSync() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let emptyWKTFile = tempDirURL.appendingPathComponent("empty_wkt.mbtiles")
    let corruptWKTFile = tempDirURL.appendingPathComponent("corrupt_wkt.mbtiles")
    let validFile = tempDirURL.appendingPathComponent("gated_valid.mbtiles")
    try Data("stub".utf8).write(to: emptyWKTFile)
    try Data("stub".utf8).write(to: corruptWKTFile)
    try Data("stub".utf8).write(to: validFile)

    let provider = GeoGarageOfflineTileProvider(
      readerFactory: { _, _, _ in
        XCTFail("coversTile must not eagerly open SQLCipher readers")
        throw CaasError.fileSystemError(underlying: "Unexpected reader open")
      }
    )

    let tileX = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.15, zoom: 15))
    let tileY = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 47.32, zoom: 15))

    // 1. Empty or corrupt boundsWKT must fail open (return false).
    let invalidBoundsDownloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "Empty WKT",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(emptyWKTFile.lastPathComponent)",
        md5: "md5_empty_wkt",
        zoomMax: 16,
        boundsWKT: ""
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "Corrupt WKT",
        downloadDate: Date(),
        relativePath: "\(testSubdirName)/\(corruptWKTFile.lastPathComponent)",
        md5: "md5_corrupt_wkt",
        zoomMax: 16,
        boundsWKT: "NOT_A_VALID_WKT_POLYGON"
      )
    ]
    await provider.reloadDownloads(invalidBoundsDownloads, sharedSecret: "sec", customerID: "cust")

    let coveredInvalidWKT = await provider.coversTile(layerID: "shom", z: 15, x: tileX, y: tileY)
    XCTAssertFalse(coveredInvalidWKT, "Packages with empty or unparseable boundsWKT must fail open to network")

    // 2. Startup sync gate: coversTile must suspend until reloadDownloads finishes.
    provider.beginInitialSync()
    let gatedCoverageTask = Task {
      await provider.coversTile(layerID: "SHOM", z: 15, x: tileX, y: tileY)
    }
    let enteredGate = await waitUntil { provider.initialSyncWaiterCount == 1 }
    XCTAssertTrue(enteredGate)

    let validBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.20, longitude: -3.30),
      northEast: CLLocationCoordinate2D(latitude: 47.45, longitude: -3.00)
    )
    let validDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Valid Gated",
      downloadDate: Date(),
      relativePath: "\(testSubdirName)/\(validFile.lastPathComponent)",
      md5: "md5_valid_gated",
      zoomMax: 16,
      boundsWKT: validBox.toWKT()
    )
    await provider.reloadDownloads([validDownload], sharedSecret: "sec", customerID: "cust")

    let coveredAfterSync = await gatedCoverageTask.value
    XCTAssertTrue(coveredAfterSync, "coversTile must unblock after initial sync and detect coverage")

    await provider.close()
  }
}

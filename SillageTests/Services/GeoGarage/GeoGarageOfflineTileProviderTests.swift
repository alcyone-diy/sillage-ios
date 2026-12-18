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
    guard let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let dir = docDir.appendingPathComponent(testSubdirName, isDirectory: true)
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

    // First reload: mismatches detected -> batched callback must be invoked once with both packages
    await provider.reloadDownloads([downloadMismatch1, downloadMismatch2], sharedSecret: secret, customerID: customerID)

    let batches = batchesLock.withLock { $0 }
    XCTAssertEqual(batches.count, 1, "Reconciliation callback must be invoked once per reload with all mismatches batched")
    XCTAssertEqual(
      batches.first,
      [
        .init(downloadID: downloadID1, requiresV3Compatibility: true),
        .init(downloadID: downloadID2, requiresV3Compatibility: true)
      ]
    )

    // Tiles are readable immediately
    let tile1 = await provider.tile(layerID: "shom", z: 8, x: 100, y: 50)
    XCTAssertEqual(tile1, tileData)
    let tile2 = await provider.tile(layerID: "shom", z: 8, x: 120, y: 60)
    XCTAssertEqual(tile2, tileData)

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

    // 1. Initial open (also pass a duplicate entry to confirm deduplication opens only once).
    await provider.reloadDownloads([initial, initial], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 1)
    let r1 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r1.closeCount, 0)

    // 2. Same (id, layerID, relativePath, md5, key) -> reuses r1 without closing it.
    await provider.reloadDownloads([initial.updatingCustomName("Renamed")], sharedSecret: "sec1", customerID: "cust1")
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 1)
    XCTAssertEqual(r1.closeCount, 0)

    // 3. Same (id, layerID, relativePath), new md5 (in-place archive replacement) -> opens r2 and closes r1.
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
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 2)
    XCTAssertEqual(r1.closeCount, 1)
    let r2 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r2.closeCount, 0)

    // 4. Same id, new relativePath -> opens r3 and closes r2.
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
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 3)
    XCTAssertEqual(r2.closeCount, 1)
    let r3 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r3.closeCount, 0)

    // 5. Same id & path, new layerID -> opens r4 and closes r3.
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
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 4)
    XCTAssertEqual(r3.closeCount, 1)
    let r4 = try XCTUnwrap(createdReadersLock.withLock { $0.last })
    XCTAssertEqual(r4.closeCount, 0)

    // 6. Same download, new customerID (new encryption key) -> opens r5 and closes r4.
    await provider.reloadDownloads([movedLayer], sharedSecret: "sec1", customerID: "cust2")
    XCTAssertEqual(createdReadersLock.withLock { $0.count }, 5)
    XCTAssertEqual(r4.closeCount, 1)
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

    // 1. Prime registry with keepDownload (opens keepReader).
    await provider.reloadDownloads([keepDownload], sharedSecret: "sec", customerID: "cust")
    let keepReader = try XCTUnwrap(stateLock.withLock { $0.keepReader })
    XCTAssertEqual(keepReader.closeCount, 0)

    // 2. Start Reload A that drops keepDownload and opens slowDownload, suspending inside readerFactory.
    let reloadATask = Task {
      await provider.reloadDownloads([slowDownload], sharedSecret: "sec", customerID: "cust")
    }
    let enteredA = await waitForSlowEnterCount(1)
    XCTAssertTrue(enteredA)
    let slowReader = try XCTUnwrap(stateLock.withLock { $0.slowReader })

    // 3. While Reload A is in flight, Reload B runs and reuses keepReader.
    await provider.reloadDownloads([keepDownload], sharedSecret: "sec", customerID: "cust")

    // 4. Release Reload A: it is superseded, so it must close ONLY slowReader, NEVER close
    //    keepReader, NEVER overwrite the registry, and NEVER invoke onCompatibilityMismatch.
    releaseSlowFactory()
    await reloadATask.value

    XCTAssertEqual(slowReader.closeCount, 1, "Superseded reload must close its own newly opened reader")
    XCTAssertEqual(keepReader.closeCount, 0, "Superseded reload must never close a reader reused by a newer reload")
    XCTAssertEqual(stateLock.withLock { $0.reconciliationCount }, 0, "Superseded reload must not fire reconciliation")
    let liveTile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertEqual(liveTile, Data("KEEP".utf8), "Registry must keep Reload B's live reader")

    // 5. Now verify close() superseding an in-flight reload never resurrects readers.
    let reloadCTask = Task {
      await provider.reloadDownloads([slowDownload], sharedSecret: "sec", customerID: "cust")
    }
    let enteredC = await waitForSlowEnterCount(2)
    XCTAssertTrue(enteredC)
    let slowReader2 = try XCTUnwrap(stateLock.withLock { $0.slowReader })

    await provider.close()
    XCTAssertEqual(keepReader.closeCount, 1)

    releaseSlowFactory()
    await reloadCTask.value

    XCTAssertEqual(slowReader2.closeCount, 1, "Reload superseded by close() must close its newly opened reader")
    XCTAssertEqual(keepReader.closeCount, 1, "keepReader must not be double-closed")
    XCTAssertEqual(stateLock.withLock { $0.reconciliationCount }, 0)
    let afterCloseTile = await provider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    XCTAssertNil(afterCloseTile, "Reload finishing after close() must not resurrect readers")
  }
}

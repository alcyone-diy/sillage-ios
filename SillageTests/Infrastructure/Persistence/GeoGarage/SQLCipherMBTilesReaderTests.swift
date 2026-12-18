//
//  SQLCipherMBTilesReaderTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SQLCipher
@testable import Sillage

@MainActor
final class SQLCipherMBTilesReaderTests: XCTestCase {

  private var tempDirURL: URL?

  override func setUp() async throws {
    try await super.setUp()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    tempDirURL = dir
  }

  override func tearDown() async throws {
    if let tempDirURL {
      try? FileManager.default.removeItem(at: tempDirURL)
    }
    try await super.tearDown()
  }

  // MARK: - Error Handling

  func testReader_throwsFileSystemErrorOnMissingFile() {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let missingURL = tempDirURL.appendingPathComponent("nonexistent.mbtiles")

    do {
      _ = try SQLCipherMBTilesReader(fileURL: missingURL, encryptionKey: "key")
      XCTFail("Should have thrown CaasError.fileSystemError")
    } catch {
      guard case CaasError.fileSystemError = error else {
        XCTFail("Expected CaasError.fileSystemError, got \(error)")
        return
      }
    }
  }

  func testReader_throwsDecryptionFailedOnCorruptOrUnencryptedFile() throws {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let corruptURL = tempDirURL.appendingPathComponent("corrupt.mbtiles")
    guard let dummyData = "Not an encrypted sqlite database".data(using: .utf8) else {
      XCTFail("Failed to encode dummy string")
      return
    }
    try dummyData.write(to: corruptURL)

    do {
      _ = try SQLCipherMBTilesReader(fileURL: corruptURL, encryptionKey: "key")
      XCTFail("Should have thrown CaasError.decryptionFailed")
    } catch {
      guard case CaasError.decryptionFailed = error else {
        XCTFail("Expected CaasError.decryptionFailed, got \(error)")
        return
      }
    }
  }

  // MARK: - Decryption & Tile Retrieval

  func testReader_decryptsAndReadsTileWithTMSRowFlipping() async throws {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let dbURL = tempDirURL.appendingPathComponent("encrypted.mbtiles")
    let encryptionKey = "test_passphrase_12345"

    // 1. Create a genuine SQLCipher v3 encrypted MBTiles database
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    XCTAssertEqual(keyResult, SQLITE_OK)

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
      XCTFail("PRAGMA failed: \(msg)")
    }

    // Create MBTiles schema
    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(db, createTableSQL, nil, nil, nil), SQLITE_OK)

    // Insert tile: XYZ coordinates z=10, x=512, y=340
    // In MBTiles TMS coordinates: tmsY = (1 << 10) - 1 - 340 = 1024 - 1 - 340 = 683
    let z = 10
    let x = 512
    let y = 340
    let tmsY = (1 << z) - 1 - y
    guard let tileData = "PNG_DECRYPTED_TILE_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    var insertStmt: OpaquePointer?
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil), SQLITE_OK)
    sqlite3_bind_int(insertStmt, 1, Int32(z))
    sqlite3_bind_int(insertStmt, 2, Int32(x))
    sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
    tileData.withUnsafeBytes { rawBuffer in
      sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(tileData.count), nil)
      XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
    }
    sqlite3_finalize(insertStmt)
    sqlite3_close_v2(db)

    // 2. Open via SQLCipherMBTilesReader and retrieve tile using XYZ (z, x, y)
    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey,
      requiresV3Compatibility: true
    )
    let retrievedData = await reader.tile(z: z, x: x, y: y)

    XCTAssertEqual(retrievedData, tileData, "Reader must decrypt and retrieve exact tile bytes using TMS flipped row")

    // Retrieve missing tile
    let missingData = await reader.tile(z: z, x: 999, y: 999)
    XCTAssertNil(missingData)

    await reader.close()
  }

  func testReader_returnsNilWhenTaskIsCancelled() async throws {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let dbURL = tempDirURL.appendingPathComponent("cancel_test.mbtiles")
    let encryptionKey = "test_cancel_key"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)

    let keyData = Data(encryptionKey.utf8)
    _ = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    let pragmaCommands = "PRAGMA cipher_compatibility = 3;"
    sqlite3_exec(db, pragmaCommands, nil, nil, nil)
    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    sqlite3_exec(db, createTableSQL, nil, nil, nil)
    sqlite3_close_v2(db)

    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey,
      requiresV3Compatibility: true
    )

    // Launch task and cancel it immediately
    let task = Task { () -> Data? in
      return await reader.tile(z: 5, x: 10, y: 10)
    }
    task.cancel()

    let result = await task.value
    // If the task was cancelled before/during execution, it returns nil cleanly
    XCTAssertNil(result)

    await reader.close()
  }

  func testReader_decryptsAndReadsTileFromSQLCipher4Database() async throws {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let dbURL = tempDirURL.appendingPathComponent("encrypted_v4.mbtiles")
    let encryptionKey = "test_passphrase_v4"

    // Create a native SQLCipher v4 encrypted MBTiles database (without cipher_compatibility = 3)
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    XCTAssertEqual(keyResult, SQLITE_OK)

    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(db, createTableSQL, nil, nil, nil), SQLITE_OK)

    let z = 8
    let x = 120
    let y = 80
    let tmsY = (1 << z) - 1 - y
    guard let tileData = "PNG_V4_DECRYPTED_TILE_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    var insertStmt: OpaquePointer?
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil), SQLITE_OK)
    sqlite3_bind_int(insertStmt, 1, Int32(z))
    sqlite3_bind_int(insertStmt, 2, Int32(x))
    sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
    tileData.withUnsafeBytes { rawBuffer in
      sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(tileData.count), nil)
      XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
    }
    sqlite3_finalize(insertStmt)
    sqlite3_close_v2(db)

    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey
    )
    let retrievedData = await reader.tile(z: z, x: x, y: y)

    XCTAssertEqual(retrievedData, tileData, "Reader must decrypt and retrieve tile bytes from SQLCipher 4 databases by default")
    await reader.close()
  }

  func testReader_adaptiveFallback_readsTileFromV3DatabaseWithDefaultV4Setting() async throws {
    guard let tempDirURL else {
      XCTFail("tempDirURL must be non-nil")
      return
    }
    let dbURL = tempDirURL.appendingPathComponent("adaptive_reader_v3.mbtiles")
    let encryptionKey = "test_passphrase_adaptive_v3"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    XCTAssertEqual(keyResult, SQLITE_OK)

    let pragmaCommands = "PRAGMA cipher_compatibility = 3;"
    XCTAssertEqual(sqlite3_exec(db, pragmaCommands, nil, nil, nil), SQLITE_OK)

    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(db, createTableSQL, nil, nil, nil), SQLITE_OK)

    let z = 6
    let x = 12
    let y = 14
    let tmsY = (1 << z) - 1 - y
    guard let tileData = "PNG_V3_FALLBACK_PAYLOAD".data(using: .utf8) else {
      XCTFail("Failed to encode tileData")
      return
    }

    var insertStmt: OpaquePointer?
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil), SQLITE_OK)
    sqlite3_bind_int(insertStmt, 1, Int32(z))
    sqlite3_bind_int(insertStmt, 2, Int32(x))
    sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
    tileData.withUnsafeBytes { rawBuffer in
      sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(tileData.count), nil)
      XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
    }
    sqlite3_finalize(insertStmt)
    sqlite3_close_v2(db)

    // Open without specifying requiresV3Compatibility (defaults to false / SQLCipher 4)
    // The reader must adaptively fall back to v3 and read the tile
    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey
    )
    let retrievedData = await reader.tile(z: z, x: x, y: y)

    XCTAssertEqual(retrievedData, tileData, "Reader must adaptively fall back to v3 and read tile when v4 default fails")
    await reader.close()
  }

  // MARK: - Exact SQLite Tile Bounds Index

  func testReader_loadsExactPerZoomXYZBoundsFromSQLiteIndex() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let dbURL = tempDirURL.appendingPathComponent("bounds_multi_zoom.mbtiles")
    let encryptionKey = "test_bounds_key"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
    let openDB = try XCTUnwrap(db)

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(openDB, rawBuffer.baseAddress, Int32(keyData.count))
    }
    XCTAssertEqual(keyResult, SQLITE_OK)

    let schemaSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row);
    """
    XCTAssertEqual(sqlite3_exec(openDB, schemaSQL, nil, nil, nil), SQLITE_OK)

    let tiles: [(z: Int, x: Int, y: Int, payload: String)] = [
      (z: 10, x: 500, y: 300, payload: "Z10_MIN"),
      (z: 10, x: 505, y: 312, payload: "Z10_MAX"),
      (z: 12, x: 2048, y: 1360, payload: "Z12_ONLY")
    ]
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    for tile in tiles {
      var stmt: OpaquePointer?
      XCTAssertEqual(sqlite3_prepare_v2(openDB, insertSQL, -1, &stmt, nil), SQLITE_OK)
      let insertStmt = try XCTUnwrap(stmt)
      let tmsY = (1 << tile.z) - 1 - tile.y
      let payload = Data(tile.payload.utf8)
      sqlite3_bind_int(insertStmt, 1, Int32(tile.z))
      sqlite3_bind_int(insertStmt, 2, Int32(tile.x))
      sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
      payload.withUnsafeBytes { rawBuffer in
        sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(payload.count), nil)
        XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
      }
      sqlite3_finalize(insertStmt)
    }
    sqlite3_close_v2(openDB)

    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey
    )

    let bounds = try XCTUnwrap(reader.tileBounds)
    XCTAssertEqual(
      bounds.rangesByZoom[10],
      MBTilesTileBounds.ZoomRange(minX: 500, maxX: 505, minY: 300, maxY: 312)
    )
    XCTAssertEqual(
      bounds.rangesByZoom[12],
      MBTilesTileBounds.ZoomRange(minX: 2048, maxX: 2048, minY: 1360, maxY: 1360)
    )
    XCTAssertNil(bounds.rangesByZoom[11])

    XCTAssertTrue(bounds.mayContain(z: 10, x: 500, y: 300))
    XCTAssertTrue(bounds.mayContain(z: 10, x: 505, y: 312))
    XCTAssertFalse(bounds.mayContain(z: 10, x: 499, y: 300))
    XCTAssertFalse(bounds.mayContain(z: 10, x: 506, y: 312))
    XCTAssertFalse(bounds.mayContain(z: 10, x: 500, y: 299))
    XCTAssertFalse(bounds.mayContain(z: 10, x: 500, y: 313))
    XCTAssertFalse(bounds.mayContain(z: 11, x: 1000, y: 600))

    let hit = await reader.tile(z: 10, x: 500, y: 300)
    XCTAssertEqual(hit, Data("Z10_MIN".utf8))
    let miss = await reader.tile(z: 10, x: 499, y: 300)
    XCTAssertNil(miss)

    await reader.close()
  }

  func testReader_failsOpenWhenTileBoundsQueryEncountersInvalidRowTypes() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let dbURL = tempDirURL.appendingPathComponent("bounds_corrupt_row.mbtiles")
    let encryptionKey = "test_fail_open_key"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
    let openDB = try XCTUnwrap(db)

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(openDB, rawBuffer.baseAddress, Int32(keyData.count))
    }
    XCTAssertEqual(keyResult, SQLITE_OK)

    let schemaSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(openDB, schemaSQL, nil, nil, nil), SQLITE_OK)

    // Insert one valid tile plus one row with NULL coordinates so GROUP BY produces NULL min/max.
    let validPayload = Data("VALID_FAIL_OPEN_TILE".utf8)
    let z = 9
    let x = 250
    let y = 180
    let tmsY = (1 << z) - 1 - y
    var stmt: OpaquePointer?
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    XCTAssertEqual(sqlite3_prepare_v2(openDB, insertSQL, -1, &stmt, nil), SQLITE_OK)
    let insertStmt = try XCTUnwrap(stmt)
    sqlite3_bind_int(insertStmt, 1, Int32(z))
    sqlite3_bind_int(insertStmt, 2, Int32(x))
    sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
    validPayload.withUnsafeBytes { rawBuffer in
      sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(validPayload.count), nil)
      XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
    }
    sqlite3_finalize(insertStmt)

    let badRowSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (NULL, NULL, NULL, NULL);"
    XCTAssertEqual(sqlite3_exec(openDB, badRowSQL, nil, nil, nil), SQLITE_OK)
    sqlite3_close_v2(openDB)

    let reader = try SQLCipherMBTilesReader(
      fileURL: dbURL,
      encryptionKey: encryptionKey
    )

    XCTAssertNil(reader.tileBounds, "Unexpected NULL/non-integer rows must fail-open with nil bounds")
    let retrieved = await reader.tile(z: z, x: x, y: y)
    XCTAssertEqual(retrieved, validPayload, "Valid tiles must remain readable when bounds indexing fails open")

    await reader.close()
  }

  func testReader_loadsEmptyBoundsForEmptyTilesTable() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let dbURL = tempDirURL.appendingPathComponent("bounds_empty.mbtiles")
    let encryptionKey = "test_empty_bounds_key"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
    let openDB = try XCTUnwrap(db)
    let keyData = Data(encryptionKey.utf8)
    _ = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(openDB, rawBuffer.baseAddress, Int32(keyData.count))
    }
    let schemaSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(openDB, schemaSQL, nil, nil, nil), SQLITE_OK)
    sqlite3_close_v2(openDB)

    let reader = try SQLCipherMBTilesReader(fileURL: dbURL, encryptionKey: encryptionKey)
    XCTAssertEqual(reader.tileBounds, MBTilesTileBounds(rangesByZoom: [:]))
    let missing = await reader.tile(z: 10, x: 500, y: 300)
    XCTAssertNil(missing)
    await reader.close()
  }

  func testReader_failsOpenWhenTileCoordinatesAreOutOfRange() async throws {
    let tempDirURL = try XCTUnwrap(self.tempDirURL)
    let dbURL = tempDirURL.appendingPathComponent("bounds_out_of_range.mbtiles")
    let encryptionKey = "test_out_of_range_key"

    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
    let openDB = try XCTUnwrap(db)
    let keyData = Data(encryptionKey.utf8)
    _ = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(openDB, rawBuffer.baseAddress, Int32(keyData.count))
    }
    let schemaSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    XCTAssertEqual(sqlite3_exec(openDB, schemaSQL, nil, nil, nil), SQLITE_OK)

    // Insert one valid tile plus one out-of-range row (zoom > 30 and negative column).
    let validPayload = Data("VALID_OOR_TILE".utf8)
    let z = 8
    let x = 100
    let y = 70
    let tmsY = (1 << z) - 1 - y
    var stmt: OpaquePointer?
    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    XCTAssertEqual(sqlite3_prepare_v2(openDB, insertSQL, -1, &stmt, nil), SQLITE_OK)
    let insertStmt = try XCTUnwrap(stmt)
    sqlite3_bind_int(insertStmt, 1, Int32(z))
    sqlite3_bind_int(insertStmt, 2, Int32(x))
    sqlite3_bind_int(insertStmt, 3, Int32(tmsY))
    validPayload.withUnsafeBytes { rawBuffer in
      sqlite3_bind_blob(insertStmt, 4, rawBuffer.baseAddress, Int32(validPayload.count), nil)
      XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
    }
    sqlite3_finalize(insertStmt)

    let oorSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (31, -1, 0, X'01');"
    XCTAssertEqual(sqlite3_exec(openDB, oorSQL, nil, nil, nil), SQLITE_OK)
    sqlite3_close_v2(openDB)

    let reader = try SQLCipherMBTilesReader(fileURL: dbURL, encryptionKey: encryptionKey)
    XCTAssertNil(reader.tileBounds, "Out-of-range zoom or coordinates must fail-open with nil bounds")
    let retrieved = await reader.tile(z: z, x: x, y: y)
    XCTAssertEqual(retrieved, validPayload)
    await reader.close()
  }
}

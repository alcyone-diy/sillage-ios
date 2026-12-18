//
//  SQLCipherMBTilesReader.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import SQLCipher
import OSLog

/// High-performance MBTiles reader delegating connection lifecycle and bounded pooling to `SQLiteConnectionPool`.
final class SQLCipherMBTilesReader: SQLCipherMBTilesReaderProtocol, Sendable {

  private let pool: SQLiteConnectionPool

  var effectiveRequiresV3Compatibility: Bool {
    pool.effectiveRequiresV3Compatibility
  }

  var tileBounds: MBTilesTileBounds? {
    pool.tileBounds
  }

  // MARK: - Initializer

  /// Initializes the reader and pre-warms the SQLite connection pool.
  /// - Parameters:
  ///   - fileURL: Local `.mbtiles` file path.
  ///   - encryptionKey: Key derived from partner secret and customer ID.
  ///   - maxConnections: Strict upper bound of concurrent open database handles (default 6).
  ///   - prewarmCount: Number of connections to open immediately during init (default 1).
  /// - Throws: `CaasError.fileSystemError` or `CaasError.decryptionFailed`.
  init(
    fileURL: URL,
    encryptionKey: String,
    requiresV3Compatibility: Bool = false,
    maxConnections: Int = 6,
    prewarmCount: Int = 1
  ) throws(CaasError) {
    self.pool = try SQLiteConnectionPool(
      fileURL: fileURL,
      encryptionKey: encryptionKey,
      requiresV3Compatibility: requiresV3Compatibility,
      maxConnections: maxConnections,
      prewarmCount: prewarmCount
    )
  }

  // MARK: - Tile Retrieval

  @concurrent
  func tile(z: Int, x: Int, y: Int) async -> Data? {
    // Validate zoom level (max 30 so `1 << z` and `Int32` conversions never overflow/trap)
    // and ensure tile coordinates fall within [0, 2^z - 1].
    guard z >= 0, z <= 30 else { return nil }
    let gridSize = 1 << z
    guard x >= 0, x < gridSize, y >= 0, y < gridSize else { return nil }

    // Short-circuit before borrowing a SQLite handle when exact SQLite bounds exclude this tile.
    // Fails open when `tileBounds` is nil.
    if let bounds = pool.tileBounds, !bounds.mayContain(z: z, x: x, y: y) {
      return nil
    }

    let handle: SQLiteConnectionHandle
    do {
      handle = try await pool.borrow()
    } catch is CancellationError {
      return nil
    } catch {
      Logger.caas.error("Failed to borrow SQLite connection from pool: \(error.localizedDescription, privacy: .public)")
      return nil
    }

    // Short-circuit disk I/O if MapLibre or caller cancelled the task while waiting in the pool
    guard !Task.isCancelled else {
      await pool.returnHandle(handle)
      return nil
    }

    // Convert XYZ row (top-left origin) to TMS row (bottom-left origin)
    let tmsY = gridSize - 1 - y

    let statement = handle.statement
    sqlite3_bind_int(statement, 1, Int32(z))
    sqlite3_bind_int(statement, 2, Int32(x))
    sqlite3_bind_int(statement, 3, Int32(tmsY))

    var tileData: Data? = nil
    if sqlite3_step(statement) == SQLITE_ROW {
      if let blobPointer = sqlite3_column_blob(statement, 0) {
        let byteCount = Int(sqlite3_column_bytes(statement, 0))
        if byteCount > 0 {
          tileData = Data(bytes: blobPointer, count: byteCount)
        }
      }
    }

    // Reset the prepared statement off-actor before returning the handle so SQLite releases
    // the read cursor and decrypted page buffer immediately rather than serializing cleanup on the pool actor.
    sqlite3_reset(statement)
    await pool.returnHandle(handle)
    return tileData
  }

  // MARK: - Close

  func close() async {
    await pool.close()
  }
}

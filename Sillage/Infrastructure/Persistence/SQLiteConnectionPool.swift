//
//  SQLiteConnectionPool.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import SQLCipher
import OSLog

/// Holds a single open read-only SQLite database connection and its prepared tile query statement.
/// Conforms to `@unchecked Sendable` as it wraps C `OpaquePointer` handles managed exclusively by `SQLiteConnectionPool`.
nonisolated struct SQLiteConnectionHandle: @unchecked Sendable {
  let db: OpaquePointer
  let statement: OpaquePointer
}

/// Actor managing a bounded pool of read-only SQLite/SQLCipher connection handles.
///
/// **Concurrency Architecture**:
/// - Enforces a strict upper bound (`maxConnections`, default 6) to prevent thread starvation and file descriptor leaks.
/// - Pre-warms connection handle(s) upon initialization (default 1) and opens additional connections
///   off-actor (`@concurrent`) inside `borrow()` so warm handles stay unblocked during PBKDF2.
/// - Implements FIFO async suspension (`CheckedContinuation`) when all connections are currently in use.
/// - Manages proper cleanup upon `close()`, cancelling any pending waiters and finalizing all database handles.
actor SQLiteConnectionPool {

  typealias ConnectionOpener = @Sendable (URL, String, Bool) async throws -> SQLiteConnectionHandle

  private let fileURL: URL
  private let encryptionKey: String
  nonisolated let effectiveRequiresV3Compatibility: Bool
  /// Exact per-zoom XYZ tile bounds read from the SQLite `tiles` index at open time,
  /// or `nil` if the index query failed (fail-open).
  nonisolated let tileBounds: MBTilesTileBounds?
  private let maxConnections: Int
  private let openConnection: ConnectionOpener

  private struct Waiter {
    let id: UUID
    let continuation: CheckedContinuation<SQLiteConnectionHandle, any Error>
  }

  private var availableHandles: [SQLiteConnectionHandle] = []
  private var totalCreated: Int = 0
  private var waiters: [Waiter] = []
  private var isClosed: Bool = false

  // MARK: - Initializer

  init(
    fileURL: URL,
    encryptionKey: String,
    requiresV3Compatibility: Bool = false,
    maxConnections: Int = 6,
    prewarmCount: Int = 1,
    openConnection: @escaping ConnectionOpener = SQLiteConnectionPool.openAndPrepareOffActor
  ) throws(CaasError) {
    guard maxConnections > 0 else {
      throw CaasError.fileSystemError(underlying: "maxConnections must be greater than 0.")
    }
    self.fileURL = fileURL
    self.encryptionKey = encryptionKey
    self.maxConnections = maxConnections
    self.openConnection = openConnection

    // Open first connection using adaptive fallback (trying requested mode first, then alternative)
    let (firstHandle, resolvedV3) = try Self.openWithAdaptiveFallback(
      fileURL: fileURL,
      encryptionKey: encryptionKey,
      preferredV3Compatibility: requiresV3Compatibility
    )
    self.effectiveRequiresV3Compatibility = resolvedV3
    self.tileBounds = Self.loadTileBounds(db: firstHandle.db, fileURL: fileURL)
    self.availableHandles.append(firstHandle)
    self.totalCreated += 1

    // Pre-warm remaining connection handles directly using the resolved compatibility
    let initialCount = min(max(1, prewarmCount), maxConnections)
    for _ in 1..<initialCount {
      let handle = try Self.openAndPrepare(
        fileURL: fileURL,
        encryptionKey: encryptionKey,
        requiresV3Compatibility: resolvedV3
      )
      self.availableHandles.append(handle)
      self.totalCreated += 1
    }

    Logger.caas.info("SQLiteConnectionPool initialized with \(initialCount, privacy: .public)/\(maxConnections, privacy: .public) pre-warmed connection(s) [SQLCipher \(resolvedV3 ? "v3" : "v4", privacy: .public)] for \(fileURL.lastPathComponent, privacy: .public)")
  }

  deinit {
    for handle in availableHandles {
      sqlite3_finalize(handle.statement)
      sqlite3_close_v2(handle.db)
    }
  }

  // MARK: - Connection Borrow & Return

  /// Borrows a connection handle from the pool, asynchronously suspending if all `maxConnections` are currently checked out.
  func borrow() async throws -> SQLiteConnectionHandle {
    try Task.checkCancellation()

    if isClosed {
      throw CaasError.fileSystemError(underlying: "Connection pool is closed.")
    }

    // 1. Reuse existing available handle
    if let handle = availableHandles.popLast() {
      return handle
    }

    // 2. Reserve a connection slot inside the actor, then execute PBKDF2 + SQLite open
    //    off-actor (`@concurrent`) so warm connections can be borrowed/returned concurrently.
    if totalCreated < maxConnections {
      totalCreated += 1
      let handle: SQLiteConnectionHandle
      do {
        handle = try await openConnection(
          fileURL,
          encryptionKey,
          effectiveRequiresV3Compatibility
        )
      } catch {
        totalCreated -= 1
        // Defensive anti-deadlock: if no handles remain checked out or available, wake waiters.
        if !isClosed, totalCreated == 0, !waiters.isEmpty {
          let pendingWaiters = waiters
          waiters.removeAll()
          for waiter in pendingWaiters {
            waiter.continuation.resume(throwing: error)
          }
        }
        throw error
      }

      if isClosed {
        sqlite3_finalize(handle.statement)
        sqlite3_close_v2(handle.db)
        totalCreated -= 1
        throw CaasError.fileSystemError(underlying: "Connection pool is closed.")
      }

      if Task.isCancelled {
        // Keep the freshly derived SQLCipher handle warm for waiters/future callers instead of discarding it.
        returnHandle(handle)
        throw CancellationError()
      }

      return handle
    }

    // 3. Max connections reached: suspend task until a connection is returned (FIFO queue)
    let waiterID = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        if isClosed {
          continuation.resume(throwing: CaasError.fileSystemError(underlying: "Connection pool is closed."))
          return
        }
        waiters.append(Waiter(id: waiterID, continuation: continuation))
      }
    } onCancel: {
      Task { [weak self] in
        await self?.cancelWaiter(id: waiterID)
      }
    }
  }

  private func cancelWaiter(id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = waiters.remove(at: index)
    waiter.continuation.resume(throwing: CancellationError())
  }

  /// Returns a borrowed connection handle back to the pool or hands it off to the next waiting query.
  func returnHandle(_ handle: SQLiteConnectionHandle) {
    if isClosed {
      sqlite3_finalize(handle.statement)
      sqlite3_close_v2(handle.db)
      totalCreated -= 1
      return
    }

    // Reset statement bindings before reusing
    sqlite3_reset(handle.statement)
    sqlite3_clear_bindings(handle.statement)

    // Hand off to the first pending waiter (FIFO)
    if !waiters.isEmpty {
      let nextWaiter = waiters.removeFirst()
      nextWaiter.continuation.resume(returning: handle)
      return
    }

    // Otherwise return to the available pool
    availableHandles.append(handle)
  }

  // MARK: - Teardown

  func close() {
    guard !isClosed else { return }
    isClosed = true

    // Resume all pending waiters with error
    for waiter in waiters {
      waiter.continuation.resume(throwing: CaasError.fileSystemError(underlying: "Connection pool closed."))
    }
    waiters.removeAll()

    // Finalize all available handles (borrowed handles will be finalized and decremented upon returnHandle)
    for handle in availableHandles {
      sqlite3_finalize(handle.statement)
      sqlite3_close_v2(handle.db)
    }
    totalCreated -= availableHandles.count
    availableHandles.removeAll()

    Logger.caas.info("SQLiteConnectionPool closed.")
  }

  // MARK: - Open & Prepare Helpers

  /// Probes the MBTiles file by attempting to open it with the preferred format.
  /// If HMAC check or decryption fails, seamlessly falls back to the alternative format (v4 <-> v3).
  private static func openWithAdaptiveFallback(
    fileURL: URL,
    encryptionKey: String,
    preferredV3Compatibility: Bool
  ) throws(CaasError) -> (handle: SQLiteConnectionHandle, effectiveRequiresV3: Bool) {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw CaasError.fileSystemError(underlying: "MBTiles file does not exist at \(fileURL.path)")
    }

    let keyData = Data(encryptionKey.utf8)

    // 1. Attempt with preferred format (v4 by default, or v3 if explicitly requested)
    if let result = tryOpen(fileURL: fileURL, keyData: keyData, v3Compatibility: preferredV3Compatibility) {
      return (SQLiteConnectionHandle(db: result.db, statement: result.statement), preferredV3Compatibility)
    }

    // 2. Adaptive Fallback: Attempt with alternative format (v3 if v4 failed, or v4 if v3 failed)
    let fallbackV3Compatibility = !preferredV3Compatibility
    if let fallbackResult = tryOpen(fileURL: fileURL, keyData: keyData, v3Compatibility: fallbackV3Compatibility) {
      Logger.caas.info("Adaptive fallback: opened '\(fileURL.lastPathComponent, privacy: .public)' using SQLCipher \(fallbackV3Compatibility ? "v3" : "v4", privacy: .public) compatibility.")
      return (SQLiteConnectionHandle(db: fallbackResult.db, statement: fallbackResult.statement), fallbackV3Compatibility)
    }

    // 3. Both formats failed HMAC check or decryption
    throw CaasError.decryptionFailed(reason: "Invalid encryption key or corrupt MBTiles database.")
  }

  @concurrent
  static func openAndPrepareOffActor(
    fileURL: URL,
    encryptionKey: String,
    requiresV3Compatibility: Bool
  ) async throws(CaasError) -> SQLiteConnectionHandle {
    try openAndPrepare(
      fileURL: fileURL,
      encryptionKey: encryptionKey,
      requiresV3Compatibility: requiresV3Compatibility
    )
  }

  private static func openAndPrepare(
    fileURL: URL,
    encryptionKey: String,
    requiresV3Compatibility: Bool
  ) throws(CaasError) -> SQLiteConnectionHandle {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw CaasError.fileSystemError(underlying: "MBTiles file does not exist at \(fileURL.path)")
    }

    let keyData = Data(encryptionKey.utf8)

    guard let result = tryOpen(fileURL: fileURL, keyData: keyData, v3Compatibility: requiresV3Compatibility) else {
      throw CaasError.decryptionFailed(reason: "Invalid encryption key or corrupt MBTiles database.")
    }

    return SQLiteConnectionHandle(db: result.db, statement: result.statement)
  }

  private static func tryOpen(
    fileURL: URL,
    keyData: Data,
    v3Compatibility: Bool
  ) -> (db: OpaquePointer, statement: OpaquePointer)? {
    var localDB: OpaquePointer?
    guard sqlite3_open_v2(fileURL.path, &localDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let localDB else {
      if let localDB { sqlite3_close_v2(localDB) }
      return nil
    }

    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(localDB, rawBuffer.baseAddress, Int32(keyData.count))
    }
    guard keyResult == SQLITE_OK else {
      sqlite3_close_v2(localDB)
      return nil
    }

    if v3Compatibility {
      let v3Pragma = "PRAGMA cipher_compatibility = 3;"
      sqlite3_exec(localDB, v3Pragma, nil, nil, nil)
    }

    var testStmt: OpaquePointer?
    let testSQL = "SELECT count(*) FROM sqlite_master;"
    let prepareTest = sqlite3_prepare_v2(localDB, testSQL, -1, &testStmt, nil)
    let stepTest = prepareTest == SQLITE_OK ? sqlite3_step(testStmt) : SQLITE_ERROR
    sqlite3_finalize(testStmt)

    guard stepTest == SQLITE_ROW || stepTest == SQLITE_DONE else {
      sqlite3_close_v2(localDB)
      return nil
    }

    // Cap SQLite's per-connection page cache at 512 KiB so multi-connection pools across
    // offline packages stay well within iOS memory budgets.
    sqlite3_exec(localDB, "PRAGMA cache_size = -512;", nil, nil, nil)

    let tileSQL = "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ? LIMIT 1;"
    var localStmt: OpaquePointer?
    let prepResult = sqlite3_prepare_v2(localDB, tileSQL, -1, &localStmt, nil)
    guard prepResult == SQLITE_OK, let localStmt else {
      sqlite3_close_v2(localDB)
      return nil
    }

    return (localDB, localStmt)
  }

  /// Reads exact `(minX, maxX, minY, maxY)` bounds per zoom level directly from the MBTiles
  /// SQLite `tiles` index (ground truth, never external API metadata). Returns `nil` on any
  /// SQLite or schema anomaly so callers fail-open and never hide a valid offline tile.
  private static func loadTileBounds(
    db: OpaquePointer,
    fileURL: URL
  ) -> MBTilesTileBounds? {
    let boundsSQL = """
    SELECT zoom_level, MIN(tile_column), MAX(tile_column), MIN(tile_row), MAX(tile_row)
    FROM tiles
    GROUP BY zoom_level;
    """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, boundsSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      Logger.caas.warning("Failed to prepare MBTiles bounds query for '\(fileURL.lastPathComponent, privacy: .public)'; falling back to fail-open lookups.")
      return nil
    }
    defer { sqlite3_finalize(stmt) }

    var rangesByZoom: [Int: MBTilesTileBounds.ZoomRange] = [:]

    while true {
      let stepResult = sqlite3_step(stmt)
      switch stepResult {
      case SQLITE_ROW:
        guard sqlite3_column_type(stmt, 0) == SQLITE_INTEGER,
              sqlite3_column_type(stmt, 1) == SQLITE_INTEGER,
              sqlite3_column_type(stmt, 2) == SQLITE_INTEGER,
              sqlite3_column_type(stmt, 3) == SQLITE_INTEGER,
              sqlite3_column_type(stmt, 4) == SQLITE_INTEGER else {
          Logger.caas.warning("Non-integer tile coordinates encountered while indexing '\(fileURL.lastPathComponent, privacy: .public)'; falling back to fail-open lookups.")
          return nil
        }

        let z = Int(sqlite3_column_int64(stmt, 0))
        let minX = Int(sqlite3_column_int64(stmt, 1))
        let maxX = Int(sqlite3_column_int64(stmt, 2))
        let minTmsY = Int(sqlite3_column_int64(stmt, 3))
        let maxTmsY = Int(sqlite3_column_int64(stmt, 4))

        guard z >= 0, z <= 30 else {
          Logger.caas.warning("Out-of-range zoom level \(z, privacy: .public) in '\(fileURL.lastPathComponent, privacy: .public)'; falling back to fail-open lookups.")
          return nil
        }

        let maxCoord = (1 << z) - 1
        guard minX >= 0, maxX <= maxCoord, minX <= maxX,
              minTmsY >= 0, maxTmsY <= maxCoord, minTmsY <= maxTmsY else {
          Logger.caas.warning("Out-of-range tile coordinates at zoom \(z, privacy: .public) in '\(fileURL.lastPathComponent, privacy: .public)'; falling back to fail-open lookups.")
          return nil
        }

        // Convert TMS rows (bottom-left origin) to XYZ rows (top-left origin):
        // y = maxCoord - tmsY reverses min and max.
        let minY = maxCoord - maxTmsY
        let maxY = maxCoord - minTmsY
        rangesByZoom[z] = MBTilesTileBounds.ZoomRange(
          minX: minX,
          maxX: maxX,
          minY: minY,
          maxY: maxY
        )

      case SQLITE_DONE:
        return MBTilesTileBounds(rangesByZoom: rangesByZoom)

      default:
        Logger.caas.warning("SQLite error (\(stepResult, privacy: .public)) while indexing tile bounds for '\(fileURL.lastPathComponent, privacy: .public)'; falling back to fail-open lookups.")
        return nil
      }
    }
  }
}

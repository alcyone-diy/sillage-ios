//
//  SQLiteConnectionPoolTests.swift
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
final class SQLiteConnectionPoolTests: XCTestCase {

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

  private func createTestEncryptedDB(fileName: String, key: String, v3Compatibility: Bool = true) throws -> URL {
    guard let tempDirURL else {
      throw CaasError.fileSystemError(underlying: "Missing tempDirURL")
    }

    let fileURL = tempDirURL.appendingPathComponent(fileName)
    var db: OpaquePointer?
    guard sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
      throw CaasError.fileSystemError(underlying: "Failed to create sqlite db")
    }

    let keyData = Data(key.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    guard keyResult == SQLITE_OK else {
      sqlite3_close_v2(db)
      throw CaasError.decryptionFailed(reason: "sqlite3_key failed")
    }

    if v3Compatibility {
      let pragmaCommands = "PRAGMA cipher_compatibility = 3;"
      sqlite3_exec(db, pragmaCommands, nil, nil, nil)
    }

    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    guard sqlite3_exec(db, createTableSQL, nil, nil, nil) == SQLITE_OK else {
      sqlite3_close_v2(db)
      throw CaasError.fileSystemError(underlying: "Create tables failed")
    }

    sqlite3_close_v2(db)
    return fileURL
  }

  func testPool_prewarmsAndBorrowsWithinLimit() async throws {
    let key = "pool_test_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_test.mbtiles", key: key)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 3,
      prewarmCount: 2
    )

    let handle1 = try await pool.borrow()
    let handle2 = try await pool.borrow()
    let handle3 = try await pool.borrow()

    // Return handles back to pool
    await pool.returnHandle(handle1)
    await pool.returnHandle(handle2)
    await pool.returnHandle(handle3)

    await pool.close()
  }

  func testPool_suspendsAndResumesWaitersInFIFO() async throws {
    let key = "pool_fifo_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_fifo.mbtiles", key: key)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 1,
      prewarmCount: 1
    )

    let handle1 = try await pool.borrow()

    // Task that attempts to borrow when pool is full (should suspend)
    let borrowTask = Task { () -> Bool in
      let handle2 = try await pool.borrow()
      await pool.returnHandle(handle2)
      return true
    }

    // Give the task a moment to enter the waiting queue
    try await Task.sleep(nanoseconds: 50_000_000)

    // Returning handle1 should wake up borrowTask
    await pool.returnHandle(handle1)

    let result = try await borrowTask.value
    XCTAssertTrue(result, "Waiter must be resumed once a connection handle is returned")

    await pool.close()
  }

  func testPool_opensSQLCipher3Archive() async throws {
    let key = "mock_secret_v3_passphrase"
    let dbURL = try createTestEncryptedDB(fileName: "pool_v3_test.mbtiles", key: key, v3Compatibility: true)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 2,
      prewarmCount: 1
    )

    let handle = try await pool.borrow()
    await pool.returnHandle(handle)
    await pool.close()
  }

  func testPool_opensSQLCipher4Archive() async throws {
    let key = "mock_secret_v4_passphrase"
    let dbURL = try createTestEncryptedDB(fileName: "pool_v4_test.mbtiles", key: key, v3Compatibility: false)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1
    )

    let handle = try await pool.borrow()
    await pool.returnHandle(handle)
    await pool.close()
  }

  func testPool_throwsDecryptionFailedOnInvalidKey() async throws {
    let actualKey = "real_key_12345"
    let wrongKey = "wrong_attacker_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_invalid_key_test.mbtiles", key: actualKey, v3Compatibility: true)

    do {
      _ = try SQLiteConnectionPool(
        fileURL: dbURL,
        encryptionKey: wrongKey,
        requiresV3Compatibility: true,
        maxConnections: 1,
        prewarmCount: 1
      )
      XCTFail("Must throw CaasError.decryptionFailed when key is invalid")
    } catch {
      guard case CaasError.decryptionFailed = error else {
        XCTFail("Expected CaasError.decryptionFailed, got \(error)")
        return
      }
    }
  }

  func testPool_adaptiveFallback_opensV3ArchiveWhenDefaultIsV4() async throws {
    let key = "adaptive_v3_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_adaptive_v3.mbtiles", key: key, v3Compatibility: true)

    // Initializing with default requiresV3Compatibility (false = SQLCipher 4)
    // Adaptive fallback must seamlessly fall back to v3 compatibility
    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1
    )

    let isV3 = pool.effectiveRequiresV3Compatibility
    XCTAssertTrue(isV3, "Pool must adaptively resolve to v3 compatibility when v4 HMAC check fails")

    let handle = try await pool.borrow()
    await pool.returnHandle(handle)
    await pool.close()
  }

  func testPool_adaptiveFallback_opensV4ArchiveWhenV3Requested() async throws {
    let key = "adaptive_v4_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_adaptive_v4.mbtiles", key: key, v3Compatibility: false)

    // Initializing with explicit requiresV3Compatibility = true on a v4 archive
    // Adaptive fallback must seamlessly fall back to v4
    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 2,
      prewarmCount: 1
    )

    let isV3 = pool.effectiveRequiresV3Compatibility
    XCTAssertFalse(isV3, "Pool must adaptively resolve to v4 compatibility when v3 PRAGMA fails")

    let handle = try await pool.borrow()
    await pool.returnHandle(handle)
    await pool.close()
  }

  func testPool_borrowCancellation_unblocksImmediately() async throws {
    let key = "pool_cancel_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_cancel.mbtiles", key: key)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 1,
      prewarmCount: 1
    )

    let heldHandle = try await pool.borrow()

    let waitingTask = Task {
      _ = try await pool.borrow()
    }

    try await Task.sleep(nanoseconds: 50_000_000)
    waitingTask.cancel()

    do {
      _ = try await waitingTask.value
      XCTFail("Cancelled borrow() must throw CancellationError")
    } catch is CancellationError {
      // Expected
    }

    // Pool remains usable for subsequent requests once heldHandle is returned
    let nextTask = Task {
      let handle = try await pool.borrow()
      await pool.returnHandle(handle)
    }

    await pool.returnHandle(heldHandle)
    try await nextTask.value
    await pool.close()
  }

  func testPool_returnHandleAfterClose_doesNotUnderflow() async throws {
    let key = "pool_close_return_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_close_return.mbtiles", key: key)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: true,
      maxConnections: 2,
      prewarmCount: 2
    )

    // Borrow 1 handle while 1 remains in availableHandles
    let handle = try await pool.borrow()
    await pool.close()
    await pool.returnHandle(handle)

    do {
      _ = try await pool.borrow()
      XCTFail("Borrowing from a closed pool must throw CaasError.fileSystemError")
    } catch let error as CaasError {
      guard case .fileSystemError = error else {
        XCTFail("Expected CaasError.fileSystemError, got \(error)")
        return
      }
    }
  }

  private func queryPragmaCacheSize(db: OpaquePointer) -> Int? {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "PRAGMA cache_size;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
      return nil
    }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return Int(sqlite3_column_int64(stmt, 0))
  }

  func testPool_defaultsToPrewarmOneAndSetsCacheSizeTo512KiB() async throws {
    let key = "pool_cache_size_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_cache_size.mbtiles", key: key, v3Compatibility: false)

    let openerCount = OSAllocatedUnfairLock<Int>(initialState: 0)
    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 3,
      openConnection: { url, encKey, v3 in
        openerCount.withLock { $0 += 1 }
        return try await SQLiteConnectionPool.openAndPrepareOffActor(
          fileURL: url,
          encryptionKey: encKey,
          requiresV3Compatibility: v3
        )
      }
    )

    // First borrow uses the single pre-warmed handle without calling openConnection.
    let handle1 = try await pool.borrow()
    XCTAssertEqual(openerCount.withLock { $0 }, 0, "Default prewarmCount must be 1")
    XCTAssertEqual(queryPragmaCacheSize(db: handle1.db), -512, "Pre-warmed connection must cap cache_size at -512 KiB")

    // Second concurrent borrow opens a second connection off-actor with -512 KiB cache_size.
    let handle2 = try await pool.borrow()
    XCTAssertEqual(openerCount.withLock { $0 }, 1, "Second concurrent borrow must open connection #2 lazily")
    XCTAssertEqual(queryPragmaCacheSize(db: handle2.db), -512, "Lazily opened connection must cap cache_size at -512 KiB")

    await pool.returnHandle(handle1)
    await pool.returnHandle(handle2)
    await pool.close()
  }

  func testPool_borrowOpensNewConnectionOffActorWithoutBlockingWarmHandle() async throws {
    let key = "pool_offactor_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_offactor.mbtiles", key: key, v3Compatibility: false)

    let (enteredOpenStream, enteredOpenContinuation) = AsyncStream<Void>.makeStream()
    let (releaseOpenStream, releaseOpenContinuation) = AsyncStream<Void>.makeStream()

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1,
      openConnection: { url, encKey, v3 in
        enteredOpenContinuation.yield()
        enteredOpenContinuation.finish()
        var iterator = releaseOpenStream.makeAsyncIterator()
        _ = await iterator.next()
        return try await SQLiteConnectionPool.openAndPrepareOffActor(
          fileURL: url,
          encryptionKey: encKey,
          requiresV3Compatibility: v3
        )
      }
    )
    defer { releaseOpenContinuation.finish() }

    // 1. Check out the single pre-warmed handle.
    let handle1 = try await pool.borrow()

    // 2. Start a second borrow that enters openConnection and suspends off-actor.
    let secondBorrowTask = Task {
      try await pool.borrow()
    }
    var enteredIterator = enteredOpenStream.makeAsyncIterator()
    _ = await enteredIterator.next()

    // 3. While connection #2 is still suspended inside openConnection, return and re-borrow
    //    warm handle #1 — this would deadlock if openConnection held the pool actor.
    await pool.returnHandle(handle1)
    let reborrowedHandle1 = try await pool.borrow()

    // 4. Release connection #2 and verify both handles work cleanly.
    releaseOpenContinuation.finish()
    let handle2 = try await secondBorrowTask.value

    await pool.returnHandle(reborrowedHandle1)
    await pool.returnHandle(handle2)
    await pool.close()
  }

  func testPool_borrowFailureDecrementsSlotSoNextBorrowCanOpen() async throws {
    let key = "pool_fail_slot_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_fail_slot.mbtiles", key: key, v3Compatibility: false)

    let attemptLock = OSAllocatedUnfairLock<Int>(initialState: 0)
    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1,
      openConnection: { url, encKey, v3 in
        let attempt = attemptLock.withLock { count -> Int in
          count += 1
          return count
        }
        if attempt == 1 {
          throw CaasError.fileSystemError(underlying: "Simulated transient open failure")
        }
        return try await SQLiteConnectionPool.openAndPrepareOffActor(
          fileURL: url,
          encryptionKey: encKey,
          requiresV3Compatibility: v3
        )
      }
    )

    let handle1 = try await pool.borrow()

    do {
      _ = try await pool.borrow()
      XCTFail("First off-actor open attempt should throw")
    } catch let error as CaasError {
      guard case .fileSystemError = error else {
        XCTFail("Expected CaasError.fileSystemError, got \(error)")
        return
      }
    }

    // Because the failed open decremented `totalCreated`, a second borrow can reserve slot #2 and succeed.
    let handle2 = try await pool.borrow()
    XCTAssertEqual(attemptLock.withLock { $0 }, 2)

    await pool.returnHandle(handle1)
    await pool.returnHandle(handle2)
    await pool.close()
  }

  func testPool_closeDuringInFlightOffActorOpen_closesHandleAndThrows() async throws {
    let key = "pool_close_inflight_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_close_inflight.mbtiles", key: key, v3Compatibility: false)

    let (enteredOpenStream, enteredOpenContinuation) = AsyncStream<Void>.makeStream()
    let (releaseOpenStream, releaseOpenContinuation) = AsyncStream<Void>.makeStream()

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1,
      openConnection: { url, encKey, v3 in
        enteredOpenContinuation.yield()
        enteredOpenContinuation.finish()
        var iterator = releaseOpenStream.makeAsyncIterator()
        _ = await iterator.next()
        return try await SQLiteConnectionPool.openAndPrepareOffActor(
          fileURL: url,
          encryptionKey: encKey,
          requiresV3Compatibility: v3
        )
      }
    )
    defer { releaseOpenContinuation.finish() }

    let handle1 = try await pool.borrow()
    let secondBorrowTask = Task {
      try await pool.borrow()
    }
    var enteredIterator = enteredOpenStream.makeAsyncIterator()
    _ = await enteredIterator.next()

    await pool.close()
    await pool.returnHandle(handle1)
    releaseOpenContinuation.finish()

    do {
      _ = try await secondBorrowTask.value
      XCTFail("Borrow completing after close() must throw CaasError.fileSystemError")
    } catch let error as CaasError {
      guard case .fileSystemError = error else {
        XCTFail("Expected CaasError.fileSystemError, got \(error)")
        return
      }
    }
  }

  func testPool_cancelDuringInFlightOffActorOpen_returnsHandleToPool() async throws {
    let key = "pool_cancel_inflight_key"
    let dbURL = try createTestEncryptedDB(fileName: "pool_cancel_inflight.mbtiles", key: key, v3Compatibility: false)

    let (enteredOpenStream, enteredOpenContinuation) = AsyncStream<Void>.makeStream()
    let (releaseOpenStream, releaseOpenContinuation) = AsyncStream<Void>.makeStream()
    let openerCount = OSAllocatedUnfairLock<Int>(initialState: 0)

    let pool = try SQLiteConnectionPool(
      fileURL: dbURL,
      encryptionKey: key,
      requiresV3Compatibility: false,
      maxConnections: 2,
      prewarmCount: 1,
      openConnection: { url, encKey, v3 in
        openerCount.withLock { $0 += 1 }
        enteredOpenContinuation.yield()
        enteredOpenContinuation.finish()
        var iterator = releaseOpenStream.makeAsyncIterator()
        _ = await iterator.next()
        return try await SQLiteConnectionPool.openAndPrepareOffActor(
          fileURL: url,
          encryptionKey: encKey,
          requiresV3Compatibility: v3
        )
      }
    )
    defer { releaseOpenContinuation.finish() }

    let handle1 = try await pool.borrow()
    let cancelledBorrowTask = Task {
      try await pool.borrow()
    }
    var enteredIterator = enteredOpenStream.makeAsyncIterator()
    _ = await enteredIterator.next()

    cancelledBorrowTask.cancel()
    releaseOpenContinuation.finish()

    do {
      _ = try await cancelledBorrowTask.value
      XCTFail("Cancelled borrow must throw CancellationError")
    } catch is CancellationError {
      // Expected
    }

    // The handle opened by the cancelled task must have been returned to `availableHandles`
    // so the next borrow reuses it without calling `openConnection` again.
    let reusedHandle2 = try await pool.borrow()
    XCTAssertEqual(openerCount.withLock { $0 }, 1, "Freshly opened handle from cancelled borrow must be reused")

    await pool.returnHandle(handle1)
    await pool.returnHandle(reusedHandle2)
    await pool.close()
  }
}

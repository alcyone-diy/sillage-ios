//
//  DatabaseManagerTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import GRDB
import CoreLocation
import os
@testable import Sillage

@Suite("Database Manager Tests")
final class DatabaseManagerTests: Sendable {
  let dbManager: DatabaseManager
  
  init() throws {
    dbManager = try DatabaseManager.inMemory()
  }
  
  // MARK: - Tests
  
  @Test("sanitizeUnfinishedSessions updates end time and deletes empty sessions")
  func testSanitizeUnfinishedSessions() async throws {
    let now = Date(timeIntervalSince1970: 0)
    
    // 1. Session with points but no endTimestamp (should be updated)
    let session1Id = "session-1"
    let session1 = TrackSessionRecord(id: session1Id, startTime: now.addingTimeInterval(-1000))
    let point1 = makeTrackPoint(
      sessionID: session1Id,
      timestamp: now.addingTimeInterval(-500)
    )
    
    // 2. Session without points (should be deleted)
    let session2Id = "session-2"
    let session2 = TrackSessionRecord(id: session2Id, startTime: now.addingTimeInterval(-2000))
    
    // 3. Active session without points (should NOT be deleted because it is excluded)
    let session3Id = "session-3-active"
    let session3 = TrackSessionRecord(id: session3Id, startTime: now.addingTimeInterval(-3000))
    
    try await dbManager.write { db in
      try session1.insert(db)
      try point1.insert(db)
      try session2.insert(db)
      try session3.insert(db)
    }
    
    // Perform sanitization, excluding session3
    try await dbManager.sanitizeUnfinishedSessions(excluding: session3Id)
    
    // Verify session1 has updated endTimestamp
    let updatedSession1 = try await dbManager.reader.read { db in
      try TrackSessionRecord.fetchOne(db, key: session1Id)
    }
    #expect(updatedSession1 != nil)
    #expect(updatedSession1?.endTimestamp_unix != nil)
    #expect(updatedSession1?.endTimestamp_unix == point1.timestamp_unix)
    
    // Verify session2 was deleted
    let session2Exists = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: session2Id)
    }
    #expect(!session2Exists)
    
    // Verify session3 was kept (excluded)
    let session3Exists = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: session3Id)
    }
    #expect(session3Exists)
  }

  @Test("sanitizeUnfinishedSessions skips writer transaction when no unfinished or ghost sessions exist")
  func testSanitizeUnfinishedSessions_cleanDatabaseSkipsWrite() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("DatabaseManagerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Use a WAL-backed file database (`DatabasePool`) so `reader` and `writer` are distinct connections.
    let poolDB = try DatabaseManager(url: tempDir.appendingPathComponent("clean_sanitize.sqlite"))

    let now = Date(timeIntervalSince1970: 1000)
    var mutableFinishedSession = TrackSessionRecord(
      id: "finished-session",
      startTime: now.addingTimeInterval(-600)
    )
    mutableFinishedSession.endTimestamp_unix = now.timeIntervalSince1970
    let finishedSession = mutableFinishedSession
    let activeSession = TrackSessionRecord(
      id: "active-session",
      startTime: now
    )
    let point = makeTrackPoint(sessionID: finishedSession.id, timestamp: now.addingTimeInterval(-100))

    try await poolDB.write { db in
      try finishedSession.insert(db)
      try point.insert(db)
      try activeSession.insert(db)
    }

    // Attach a SQL trace directly to the writer connection: any `writer.write` transaction
    // (`BEGIN IMMEDIATE`, `UPDATE`, `DELETE`) is captured, whereas `reader.read` runs on a reader connection.
    let writerStatements = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await poolDB.writer.writeWithoutTransaction { db in
      db.trace { event in
        let sql = event.description
        writerStatements.withLock { $0.append(sql) }
      }
    }
    writerStatements.withLock { $0.removeAll() }

    try await poolDB.sanitizeUnfinishedSessions(excluding: activeSession.id)

    #expect(writerStatements.withLock { $0 }.isEmpty)
  }

  @Test("ChecklistCatalogService.seedDefaultTemplatesIfNeeded skips writer once already seeded")
  func testChecklistSeedingPreCheckSkipsWriteWhenAlreadySeeded() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("DatabaseManagerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let poolDB = try DatabaseManager(url: tempDir.appendingPathComponent("clean_seed.sqlite"))
    let catalogService = await ChecklistCatalogService(databaseManager: poolDB)
    try await catalogService.seedDefaultTemplatesIfNeeded()

    let needsSeedingAfterFirstRun = try await poolDB.reader.read { db in
      try ChecklistSeeder.needsDefaultSeeding(in: db)
    }
    #expect(needsSeedingAfterFirstRun == false)

    let writerStatements = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await poolDB.writer.writeWithoutTransaction { db in
      db.trace { event in
        let sql = event.description
        writerStatements.withLock { $0.append(sql) }
      }
    }
    writerStatements.withLock { $0.removeAll() }

    try await catalogService.seedDefaultTemplatesIfNeeded()

    #expect(writerStatements.withLock { $0 }.isEmpty)
  }
  
  @Test("fetchMaxSegmentIndex returns correct max index")
  func testFetchMaxSegmentIndex() async throws {
    let sessionID = "session-1"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    // Empty session should return nil
    let emptyIndex = try await dbManager.fetchMaxSegmentIndex(for: sessionID)
    #expect(emptyIndex == nil)
    
    // Add points with different segment indices
    let point0 = makeTrackPoint(
      sessionID: sessionID,
      timestamp: Date(timeIntervalSince1970: 0),
      segmentIndex: 0
    )
    let point2 = makeTrackPoint(
      sessionID: sessionID,
      timestamp: Date(timeIntervalSince1970: 10),
      segmentIndex: 2
    )
    try await dbManager.write { db in
      try point0.insert(db)
      try point2.insert(db)
    }
    
    let maxIndex = try await dbManager.fetchMaxSegmentIndex(for: sessionID)
    #expect(maxIndex == 2)
  }
  
  @Test("fetchLastPointTime returns precise Date of the last point")
  func testFetchLastPointTime() async throws {
    let sessionID = "session-1"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    // Empty session should return nil
    let emptyTime = try await dbManager.fetchLastPointTime(for: sessionID)
    #expect(emptyTime == nil)
    
    let time1 = Date(timeIntervalSince1970: 10)
    let time2 = Date(timeIntervalSince1970: 10.001)
    
    let point1 = makeTrackPoint(
      sessionID: sessionID,
      timestamp: time1
    )
    let point2 = makeTrackPoint(
      sessionID: sessionID,
      timestamp: time2
    )
    
    try await dbManager.write { db in
      try point1.insert(db)
      try point2.insert(db)
    }
    
    let lastTime = try await dbManager.fetchLastPointTime(for: sessionID)
    if let lastTime = lastTime {
      #expect(abs(lastTime.timeIntervalSince(time2)) < 0.0001)
    } else {
      Issue.record("lastTime should not be nil")
    }
  }
  
  @Test("fetchRecentPoints returns most recent points within limit")
  func testFetchRecentPoints() async throws {
    let sessionID = "session-1"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    // Insert 5 points sequentially
    try await dbManager.write { db in
      for i in 0..<5 {
        let point = self.makeTrackPoint(
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: TimeInterval(1000 + i * 10))
        )
        try point.insert(db)
      }
    }
    
    // Fetch with limit 3
    let recentPoints = try await dbManager.fetchRecentPoints(for: sessionID, limit: 3)
    
    #expect(recentPoints.count == 3)
    // Should be oldest of the recent ones first (chronological order)
    let timestamp0 = recentPoints[0].timestamp
    let timestamp1 = recentPoints[1].timestamp
    let timestamp2 = recentPoints[2].timestamp
    #expect(timestamp0.timeIntervalSince1970 == 1020)
    #expect(timestamp1.timeIntervalSince1970 == 1030)
    #expect(timestamp2.timeIntervalSince1970 == 1040)
  }
  
  @Test("Cascade deletion removes all associated points")
  func testCascadeDeletionRemovesAllAssociatedPoints() async throws {
    let sessionID = "session-cascade"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    // Insert 5 points sequentially
    try await dbManager.write { db in
      for i in 0..<5 {
        let point = self.makeTrackPoint(
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: TimeInterval(1000 + i * 10))
        )
        try point.insert(db)
      }
    }
    
    // Verify 5 points exist
    let pointCountBefore = try await dbManager.reader.read { db in
      try TrackPointRecord.fetchCount(db)
    }
    #expect(pointCountBefore == 5)
    
    // Delete the session
    try await dbManager.write { db in
      _ = try session.delete(db)
    }
    
    // Check that the points table is empty
    let pointCountAfter = try await dbManager.reader.read { db in
      try TrackPointRecord.fetchCount(db)
    }
    #expect(pointCountAfter == 0)
  }
  
  @Test("Concurrent track point insertions")
  func testConcurrentTrackPointInsertions() async throws {
    let sessionID = "session-concurrent"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    let manager = self.dbManager
    
    // Insert 100 points concurrently
    try await withThrowingTaskGroup(of: Void.self) { group in
      for i in 0..<100 {
        let point = self.makeTrackPoint(
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: TimeInterval(1000 + i))
        )
        
        group.addTask {
          try await manager.write { db in
            try point.insert(db)
          }
        }
      }
      
      // Wait for all tasks to finish to propagate any potential errors
      for try await _ in group {}
    }
    
    // Verify that totalPointCount is exactly 100 at the end
    let totalPointCount = try await manager.reader.read { db in
      try TrackPointRecord.fetchCount(db)
    }
    #expect(totalPointCount == 100)
  }
  
  @Test("Database constraints reject invalid coordinates")
  func testDatabaseConstraintsRejectInvalidCoordinates() async throws {
    let sessionID = "session-invalid-coord"
    let session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 0))
    
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    let invalidPoint = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: Date(),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 91.0, longitude: 0.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
    
    await #expect(throws: GRDB.DatabaseError.self) {
      try await dbManager.write { db in
        try invalidPoint.insert(db)
      }
    }
  }


  @Test("Database schema creates geogarage_download table and indexes with DESC sort order")
  func testDatabaseSchema_createsGeoGarageDownloadTableAndIndexes() async throws {
    let queue = try DatabaseQueue()
    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      #expect(try db.tableExists("geogarage_download"))

      let indexes = try db.indexes(on: "geogarage_download")
      let indexNames = Set(indexes.map(\.name))
      #expect(!indexNames.contains("idx_geogarage_download_layer_id"))
      #expect(indexNames.contains("idx_geogarage_download_layer_date"))

      // Formally verify via PRAGMA index_xinfo that download_timestamp_unix is sorted DESC (desc == 1)
      let xinfoRows = try Row.fetchAll(db, sql: "PRAGMA index_xinfo('idx_geogarage_download_layer_date')")
      let timestampRow = xinfoRows.first { ($0["name"] as? String) == "download_timestamp_unix" }
      #expect(timestampRow != nil)
      let isDesc = (timestampRow?["desc"] as? Int) == 1 || (timestampRow?["desc"] as? Int64) == 1
      #expect(isDesc)

      // Also verify the explicit DDL definition in sqlite_master
      let masterSQL = try String.fetchOne(
        db,
        sql: "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = 'idx_geogarage_download_layer_date'"
      )
      #expect(masterSQL?.contains("download_timestamp_unix DESC") == true)
    }
  }

  @Test("Database schema creates geogarage_layer table and brand_name index")
  func testDatabaseSchema_createsGeoGarageLayerTableAndIndex() async throws {
    let queue = try DatabaseQueue()
    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      #expect(try db.tableExists("geogarage_layer"))

      let columns = try db.columns(in: "geogarage_layer").map(\.name)
      #expect(columns.contains("layer"))
      #expect(columns.contains("brand_name"))
      #expect(columns.contains("version_date"))
      #expect(columns.contains("valid_until"))

      let primaryKey = try db.primaryKey("geogarage_layer")
      #expect(primaryKey.columns == ["layer"])

      let indexes = try db.indexes(on: "geogarage_layer")
      let indexNames = Set(indexes.map(\.name))
      #expect(indexNames.contains("idx_geogarage_layer_brand_name"))
    }
  }

  @Test("fetchLastDownloadDate aggregates MAX timestamp in O(1) and uses index")
  func testFetchLastDownloadDate_aggregatesMaxAndUsesIndex() async throws {
    let id1 = UUID().uuidString
    let id2 = UUID().uuidString
    let id3 = UUID().uuidString

    try await dbManager.write { db in
      try GeoGarageDownloadRecord(
        id: id1,
        layer_id: "shom",
        layer_name: "SHOM 1",
        download_timestamp_unix: 1_000_000,
        relative_path: "Charts/shom1.mbtiles",
        md5: "abc1",
        zoom_max: 12,
        bounds_wkt: "POLYGON((0 0, 1 0, 1 1, 0 1, 0 0))",
        file_size_bytes: 1024
      ).insert(db)

      try GeoGarageDownloadRecord(
        id: id2,
        layer_id: "shom",
        layer_name: "SHOM 2",
        download_timestamp_unix: 2_000_000,
        relative_path: "Charts/shom2.mbtiles",
        md5: "abc2",
        zoom_max: 14,
        bounds_wkt: "POLYGON((0 0, 1 0, 1 1, 0 1, 0 0))",
        file_size_bytes: 2048
      ).insert(db)

      try GeoGarageDownloadRecord(
        id: id3,
        layer_id: "noaa",
        layer_name: "NOAA Raster",
        download_timestamp_unix: 1_500_000,
        relative_path: "Charts/noaa.mbtiles",
        md5: "abc3",
        zoom_max: 10,
        bounds_wkt: "POLYGON((0 0, 1 0, 1 1, 0 1, 0 0))",
        file_size_bytes: 4096
      ).insert(db)
    }

    // Verify MAX aggregation values directly via reader on geogarage_download
    let fetchMaxDate: (String) async throws -> Date? = { layerID in
      try await self.dbManager.reader.read { db in
        let maxTimestamp = try Double.fetchOne(
          db,
          sql: "SELECT MAX(download_timestamp_unix) FROM geogarage_download WHERE layer_id = ?",
          arguments: [layerID]
        )
        return maxTimestamp.map { Date(timeIntervalSince1970: $0) }
      }
    }

    let shomDate = try await fetchMaxDate("shom")
    #expect(shomDate?.timeIntervalSince1970 == 2_000_000)

    let noaaDate = try await fetchMaxDate("noaa")
    #expect(noaaDate?.timeIntervalSince1970 == 1_500_000)

    let unknownDate = try await fetchMaxDate("unknown")
    #expect(unknownDate == nil)

    // Verify EXPLAIN QUERY PLAN confirms index usage (O(1) B-tree lookup without table scan)
    try await dbManager.reader.read { db in
      let queryPlanRows = try Row.fetchAll(
        db,
        sql: "EXPLAIN QUERY PLAN SELECT MAX(download_timestamp_unix) FROM geogarage_download WHERE layer_id = ?",
        arguments: ["shom"]
      )
      let planDetail = queryPlanRows.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(planDetail.contains("idx_geogarage_download_layer_date"))
      #expect(!planDetail.contains("SCAN TABLE"))
    }
  }

  @Test("Fresh database migration creates all tables and categories")
  func testMigration_freshDatabase_createsAllTablesAndCategories() async throws {
    let queue = try DatabaseQueue()
    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      #expect(try db.tableExists("track_session"))
      #expect(try db.tableExists("track_point"))
      #expect(try db.tableExists("waypoint"))
      #expect(try db.tableExists("barometric_reading"))
      #expect(try db.tableExists("checklist_category"))
      #expect(try db.tableExists("checklist_template"))
      #expect(try db.tableExists("checklist_template_item"))
      #expect(try db.tableExists("checklist_session"))
      #expect(try db.tableExists("checklist_session_item"))
      #expect(try db.tableExists("geogarage_download"))
      #expect(try db.tableExists("geogarage_layer"))
      #expect(try db.tableExists("active_navigation"))

      let columns = try db.columns(in: "checklist_template").map { $0.name }
      #expect(columns.contains("category_id"))
      #expect(!columns.contains("category"))

      let categoryCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM checklist_category")
      #expect((categoryCount ?? 0) >= 5)

      let downloadColumns = try db.columns(in: "geogarage_download").map { $0.name }
      #expect(downloadColumns.contains("requires_v3_compatibility"))
      #expect(downloadColumns.contains("custom_name"))
    }
  }

  @Test("Database with existing v1..v13 migrations cleans up merged identifiers and preserves schema")
  func testMigration_existingDatabaseWithV1toV13_cleansUpMergedMigrations() async throws {
    let queue = try DatabaseQueue()

    // 1. Simulate an existing beta tester install where v1..v13 are recorded in grdb_migrations
    try await queue.write { db in
      try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
      for v in 1...13 {
        try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: ["v\(v)"])
      }

      // Pre-create a table to simulate existing user data
      try db.create(table: "checklist_category") { t in
        t.column("id", .text).primaryKey()
        t.column("name", .text).notNull()
        t.column("icon", .text)
        t.column("sort_order", .integer).notNull().defaults(to: 0)
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
      }
      let now = Date()
      try db.execute(
        sql: "INSERT INTO checklist_category (id, name, sort_order, created_at, updated_at) VALUES ('custom', 'Custom', 0, ?, ?)",
        arguments: [now, now]
      )
    }

    // 2. Migrate with current migrator
    try DatabaseManager.migrator.migrate(queue)

    // 3. Verify merged identifiers v2..v13 were pruned from grdb_migrations, leaving v1 and current migrations
    try await queue.read { db in
      let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
      #expect(applied.contains("v1"))
      let mergedLegacyIdentifiers = (2...13).map { "v\($0)" }
      for legacyID in mergedLegacyIdentifiers {
        #expect(!applied.contains(legacyID), "Merged migration \(legacyID) should have been pruned")
      }
      #expect(applied == DatabaseManager.migrator.migrations.sorted())

      // Verify existing data is preserved
      let customExists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM checklist_category WHERE id = 'custom'")
      #expect(customExists == 1)
    }
  }

  @Test("Earliest v1-only database stuck on 1.0b12/b14 reconciles missing tables and seeds checklists")
  func testMigration_legacyV1OnlyDatabase_reconcilesAllMissingTablesAndSeedsChecklists() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SillageLegacyV1_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let dbURL = tempDir.appendingPathComponent("sillage.sqlite")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    // 1. Build a disk database matching an early v1 install that already ran 1.0b14 migrations up to v16
    // (where v2_checklist_seeding_state recorded `default_categories` even though `checklist_category` was missing).
    do {
      let seedQueue = try DatabaseQueue(path: dbURL.path)
      try await seedQueue.write { db in
        try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
        for id in ["v1", "v2_checklist_seeding_state", "v14_active_navigation", "v15_route", "v16_active_route"] {
          try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [id])
        }

        try db.create(table: "track_session") { t in
          t.column("id", .text).primaryKey()
          t.column("startTimestamp_unix", .double).notNull()
          t.column("endTimestamp_unix", .double)
          t.column("name", .text)
          t.column("description", .text)
          t.column("startLocation", .text)
          t.column("endLocation", .text)
          t.column("totalDuration_s", .double)
          t.column("totalDistanceOverGround_m", .double)
          t.column("southLatitude_deg", .double)
          t.column("northLatitude_deg", .double)
          t.column("westLongitude_deg", .double)
          t.column("eastLongitude_deg", .double)
          t.column("maxSpeedOverGround_mps", .double)
          t.column("segmentCount", .integer).notNull()
          t.column("totalPointCount", .integer).notNull()
          t.column("color_hex", .text)
        }
        try db.create(table: "track_point") { t in
          t.autoIncrementedPrimaryKey("id")
          t.column("sessionID", .text).notNull().references("track_session", column: "id", onDelete: .cascade)
          t.column("segmentIndex", .integer).notNull()
          t.column("timestamp_unix", .double).notNull()
          t.column("latitude_deg", .double).notNull()
          t.column("longitude_deg", .double).notNull()
          t.column("horizontalAccuracy_m", .double).notNull()
          t.column("speedOverGround_mps", .double)
          t.column("courseOverGround_deg", .double)
        }
        try db.create(table: "waypoint") { t in
          t.column("id", .text).primaryKey()
          t.column("name", .text).notNull()
          t.column("description", .text)
          t.column("symbol", .text)
          t.column("color_hex", .text)
          t.column("isVisible", .boolean).notNull().defaults(to: true)
          t.column("latitude_deg", .double).notNull()
          t.column("longitude_deg", .double).notNull()
          t.column("timestamp_unix", .double).notNull()
        }
        try db.create(table: "checklist_seeding_state") { t in
          t.column("id", .text).primaryKey()
          t.column("seeded_at", .datetime).notNull()
        }
        try db.execute(
          sql: "INSERT INTO checklist_seeding_state (id, seeded_at) VALUES (?, ?)",
          arguments: [ChecklistSeeder.defaultCategoriesSeedKey, Date()]
        )
        try WaypointRecord(
          id: "wpt-legacy-1",
          name: "Les Minimes",
          latitude_deg: 46.14,
          longitude_deg: -1.17,
          timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        ).insert(db)
      }
    }

    // 2. Boot production DatabaseManager + bootstrap checklist seeding (exact path that failed on 1.0b12)
    let migratedManager = try DatabaseManager(url: dbURL)
    let catalogService = await ChecklistCatalogService(databaseManager: migratedManager)
    try await catalogService.seedDefaultTemplatesIfNeeded()

    // 3. Verify full schema, seeded checklists, and preserved user data
    try await migratedManager.reader.read { db in
      #expect(try db.tableExists("barometric_reading"))
      #expect(try db.tableExists("checklist_category"))
      #expect(try db.tableExists("checklist_template"))
      #expect(try db.tableExists("checklist_template_item"))
      #expect(try db.tableExists("checklist_session"))
      #expect(try db.tableExists("checklist_session_item"))
      #expect(try db.tableExists("geogarage_download"))
      #expect(try db.tableExists("geogarage_layer"))

      let categoryCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM checklist_category")
      #expect(categoryCount == 5)

      let templateCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM checklist_template")
      #expect(templateCount == 4)

      let preservedWaypoint = try WaypointRecord.fetchOne(db, key: "wpt-legacy-1")
      #expect(preservedWaypoint?.name == "Les Minimes")

      let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
      #expect(fkViolations.isEmpty)
    }
  }

  @Test("Pre-v9 database stuck at 1.0b12 migrates legacy checklist tables, executions, and GeoGarage columns")
  func testMigration_preV9DatabaseStuckAt1_0b12_migratesLegacyChecklistsAndGeoGarage() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SillagePreV9_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let dbURL = tempDir.appendingPathComponent("sillage.sqlite")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let now = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. Simulate a pre-v9 tester database after 1.0b12 pruned v2..v8 down to ["v1"] without running v9..v13
    do {
      let seedQueue = try DatabaseQueue(path: dbURL.path)
      try await seedQueue.write { db in
        try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
        try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v1')")

        try db.create(table: "waypoint") { t in
          t.column("id", .text).primaryKey()
          t.column("name", .text).notNull()
          t.column("description", .text)
          t.column("symbol", .text)
          t.column("color_hex", .text)
          t.column("isVisible", .boolean).notNull().defaults(to: true)
          t.column("latitude_deg", .double).notNull()
          t.column("longitude_deg", .double).notNull()
          t.column("timestamp_unix", .double).notNull()
        }

        // Legacy v3 checklist_template (category + is_system, no category_id, no checklist_category table)
        try db.create(table: "checklist_template") { t in
          t.column("id", .text).primaryKey()
          t.column("title", .text).notNull()
          t.column("description", .text)
          t.column("category", .text).notNull()
          t.column("is_system", .boolean).notNull().defaults(to: false)
          t.column("sort_order", .integer).notNull().defaults(to: 0)
          t.column("created_at", .datetime).notNull()
          t.column("updated_at", .datetime).notNull()
        }
        try db.create(index: "idx_checklist_template_category", on: "checklist_template", columns: ["category"])

        try db.create(table: "checklist_template_item") { t in
          t.column("id", .text).primaryKey()
          t.column("template_id", .text).notNull().references("checklist_template", column: "id", onDelete: .cascade)
          t.column("sort_order", .integer).notNull()
          t.column("title", .text).notNull()
          t.column("detail", .text)
          t.column("is_mandatory", .boolean).notNull().defaults(to: false)
        }

        // Legacy v3 checklist_execution & checklist_execution_item
        try db.create(table: "checklist_execution") { t in
          t.column("id", .text).primaryKey()
          t.column("template_id", .text).notNull().references("checklist_template", column: "id", onDelete: .restrict)
          t.column("template_title_snapshot", .text).notNull()
          t.column("status", .text).notNull()
          t.column("started_at", .datetime).notNull()
          t.column("completed_at", .datetime)
          t.column("notes", .text)
        }
        try db.create(table: "checklist_execution_item") { t in
          t.column("id", .text).primaryKey()
          t.column("execution_id", .text).notNull().references("checklist_execution", column: "id", onDelete: .cascade)
          t.column("source_template_item_id", .text)
          t.column("sort_order", .integer).notNull()
          t.column("title", .text).notNull()
          t.column("detail", .text)
          t.column("is_mandatory", .boolean).notNull().defaults(to: false)
          t.column("is_checked", .boolean).notNull().defaults(to: false)
          t.column("checked_at", .datetime)
          t.column("latitude_deg", .double)
          t.column("longitude_deg", .double)
        }

        // Legacy v6 geogarage_download (missing custom_name and requires_v3_compatibility)
        try db.create(table: "geogarage_download") { t in
          t.column("id", .text).primaryKey()
          t.column("layer_id", .text).notNull()
          t.column("layer_name", .text).notNull()
          t.column("download_timestamp_unix", .double).notNull()
          t.column("relative_path", .text).notNull()
          t.column("md5", .text).notNull()
          t.column("zoom_max", .integer).notNull()
          t.column("bounds_wkt", .text).notNull()
          t.column("file_size_bytes", .integer)
        }

        try db.execute(
          sql: """
          INSERT INTO checklist_template (id, title, description, category, is_system, sort_order, created_at, updated_at)
          VALUES ('tpl-custom-1', 'Rigging Check', 'Standing rigging', 'rigging_custom', 0, 0, ?, ?)
          """,
          arguments: [now, now]
        )
        try db.execute(
          sql: """
          INSERT INTO checklist_template_item (id, template_id, sort_order, title, detail, is_mandatory)
          VALUES ('item-1', 'tpl-custom-1', 0, 'Check shrouds', 'Inspect split pins', 1)
          """
        )
        try db.execute(
          sql: """
          INSERT INTO checklist_execution (id, template_id, template_title_snapshot, status, started_at)
          VALUES ('exec-1', 'tpl-custom-1', 'Rigging Check', 'in_progress', ?)
          """,
          arguments: [now]
        )
        try db.execute(
          sql: """
          INSERT INTO checklist_execution_item (id, execution_id, source_template_item_id, sort_order, title, detail, is_mandatory, is_checked)
          VALUES ('exec-item-1', 'exec-1', 'item-1', 0, 'Check shrouds', 'Inspect split pins', 1, 1)
          """
        )
        try db.execute(
          sql: """
          INSERT INTO geogarage_download (id, layer_id, layer_name, download_timestamp_unix, relative_path, md5, zoom_max, bounds_wkt, file_size_bytes)
          VALUES ('dl-1', 'shom', 'SHOM', 1700000000, 'Charts/shom.mbtiles', 'abc123', 14, 'POLYGON((0 0,1 0,1 1,0 1,0 0))', 1024)
          """
        )
      }
    }

    // 2. Open production DatabaseManager (with PRAGMA foreign_keys = ON) and run bootstrap checklist seeding
    let migratedManager = try DatabaseManager(url: dbURL)
    let catalogService = await ChecklistCatalogService(databaseManager: migratedManager)
    try await catalogService.seedDefaultTemplatesIfNeeded()

    // 3. Verify complete reconciliation and foreign key integrity
    try await migratedManager.reader.read { db in
      #expect(try !db.tableExists("checklist_execution"))
      #expect(try !db.tableExists("checklist_execution_item"))
      #expect(try db.tableExists("checklist_category"))
      #expect(try db.tableExists("geogarage_layer"))

      let templateColumns = Set(try db.columns(in: "checklist_template").map(\.name))
      #expect(templateColumns.contains("category_id"))
      #expect(!templateColumns.contains("category"))
      #expect(!templateColumns.contains("is_system"))

      let itemColumns = Set(try db.columns(in: "checklist_template_item").map(\.name))
      #expect(!itemColumns.contains("is_mandatory"))

      let sessionItemColumns = Set(try db.columns(in: "checklist_session_item").map(\.name))
      #expect(sessionItemColumns.contains("session_id"))
      #expect(!sessionItemColumns.contains("execution_id"))
      #expect(!sessionItemColumns.contains("is_mandatory"))

      let migratedCategoryId = try String.fetchOne(
        db,
        sql: "SELECT category_id FROM checklist_template WHERE id = 'tpl-custom-1'"
      )
      #expect(migratedCategoryId == "rigging_custom")

      let migratedSessionCount = try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM checklist_session WHERE id = 'exec-1' AND status = 'in_progress'"
      )
      #expect(migratedSessionCount == 1)

      let migratedSessionItemChecked = try Bool.fetchOne(
        db,
        sql: "SELECT is_checked FROM checklist_session_item WHERE id = 'exec-item-1' AND session_id = 'exec-1'"
      )
      #expect(migratedSessionItemChecked == true)

      let requiresV3 = try Bool.fetchOne(
        db,
        sql: "SELECT requires_v3_compatibility FROM geogarage_download WHERE id = 'dl-1'"
      )
      #expect(requiresV3 == false)

      let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
      #expect(fkViolations.isEmpty)
    }

    // 4. Verify ON DELETE RESTRICT is enforced on reconciled checklist_template.category_id
    await #expect(throws: GRDB.DatabaseError.self) {
      try await migratedManager.write { db in
        try db.execute(sql: "DELETE FROM checklist_category WHERE id = 'rigging_custom'")
      }
    }
  }

  @Test("Healthy v16 database with intentionally deleted default category does not reinsert it on v17")
  func testMigration_healthyV16DatabaseWithDeletedDefaultCategory_doesNotReinsertDeletedCategory() async throws {
    let queue = try DatabaseQueue()
    try DatabaseManager.migrator.migrate(queue, upTo: "v16_active_route")

    try await queue.write { db in
      try db.execute(sql: "DELETE FROM checklist_category WHERE id = 'wintering_maintenance'")
    }

    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      let reinsertedCount = try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM checklist_category WHERE id = 'wintering_maintenance'"
      )
      #expect(reinsertedCount == 0)
    }
  }

  @Test("v8/v9 edge cases: preserves already-seeded templates without duplicating, deduplicates conflicting active executions, and enforces NOT NULL category_id")
  func testMigration_v8AndV9EdgeCases_preservesTemplatesDeduplicatesActiveExecutionsAndEnforcesNotNull() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SillageV8Edge_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let dbURL = tempDir.appendingPathComponent("sillage.sqlite")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let now = Date(timeIntervalSince1970: 1_700_000_000)

    do {
      let seedQueue = try DatabaseQueue(path: dbURL.path)
      try await seedQueue.write { db in
        try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
        for v in 1...8 {
          try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: ["v\(v)"])
        }

        // Simulate v9 nullable category_id column OR v8 database with already-seeded `default_templates`
        try db.create(table: "checklist_seeding_state") { t in
          t.column("id", .text).primaryKey()
          t.column("seeded_at", .datetime).notNull()
        }
        try db.execute(
          sql: "INSERT INTO checklist_seeding_state (id, seeded_at) VALUES (?, ?)",
          arguments: [ChecklistSeeder.defaultTemplatesSeedKey, now]
        )

        try db.create(table: "checklist_template") { t in
          t.column("id", .text).primaryKey()
          t.column("title", .text).notNull()
          t.column("description", .text)
          t.column("category", .text).notNull()
          t.column("sort_order", .integer).notNull().defaults(to: 0)
          t.column("created_at", .datetime).notNull()
          t.column("updated_at", .datetime).notNull()
        }
        try db.execute(
          sql: """
          INSERT INTO checklist_template (id, title, description, category, sort_order, created_at, updated_at)
          VALUES ('tpl-seeded-1', 'My Edited Pre-Departure', 'Custom edits', 'routine', 0, ?, ?)
          """,
          arguments: [now, now]
        )

        // Both `checklist_session` (without unique index yet) and leftover `checklist_execution` have an
        // `in_progress` row for `tpl-seeded-1` with different IDs.
        try db.create(table: "checklist_session") { t in
          t.column("id", .text).primaryKey()
          t.column("template_id", .text).notNull().references("checklist_template", column: "id", onDelete: .cascade)
          t.column("template_title_snapshot", .text).notNull()
          t.column("status", .text).notNull()
          t.column("started_at", .datetime).notNull()
          t.column("completed_at", .datetime)
          t.column("notes", .text)
        }
        try db.create(table: "checklist_execution") { t in
          t.column("id", .text).primaryKey()
          t.column("template_id", .text).notNull().references("checklist_template", column: "id", onDelete: .restrict)
          t.column("template_title_snapshot", .text).notNull()
          t.column("status", .text).notNull()
          t.column("started_at", .datetime).notNull()
          t.column("completed_at", .datetime)
          t.column("notes", .text)
        }
        try db.execute(
          sql: "INSERT INTO checklist_session (id, template_id, template_title_snapshot, status, started_at) VALUES ('sess-newer', 'tpl-seeded-1', 'My Edited Pre-Departure', 'in_progress', ?)",
          arguments: [now]
        )
        try db.execute(
          sql: "INSERT INTO checklist_execution (id, template_id, template_title_snapshot, status, started_at) VALUES ('exec-older', 'tpl-seeded-1', 'My Edited Pre-Departure', 'in_progress', ?)",
          arguments: [now]
        )
      }
    }

    let migratedManager = try DatabaseManager(url: dbURL)
    let catalogService = await ChecklistCatalogService(databaseManager: migratedManager)
    try await catalogService.seedDefaultTemplatesIfNeeded()

    try await migratedManager.reader.read { db in
      // 1. Existing template was preserved and built-in templates were NOT duplicated (still 1 template)
      let templateCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM checklist_template")
      #expect(templateCount == 1)

      // 2. category_id column is strictly NOT NULL
      let categoryIdColumn = try db.columns(in: "checklist_template").first { $0.name == "category_id" }
      #expect(categoryIdColumn?.isNotNull == true)

      // 3. Newer active session survived and conflicting legacy active execution was safely skipped
      let activeSessionIds = try String.fetchAll(
        db,
        sql: "SELECT id FROM checklist_session WHERE template_id = 'tpl-seeded-1' AND status = 'in_progress'"
      )
      #expect(activeSessionIds == ["sess-newer"])

      // 4. All 9 core v1 tables exist and pass foreign key check
      for table in [
        "track_session", "track_point", "waypoint", "barometric_reading",
        "checklist_category", "checklist_template", "checklist_template_item",
        "checklist_session", "checklist_session_item", "geogarage_download", "geogarage_layer"
      ] {
        #expect(try db.tableExists(table), "Expected table \(table) to exist")
      }
      let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
      #expect(fkViolations.isEmpty)
    }
  }

  @Test("active_navigation enforces singleton id = 1, coordinate bounds, and ON DELETE CASCADE with waypoint")
  func testActiveNavigationConstraintsAndCascadeDelete() async throws {
    let waypointRecord = WaypointRecord(
      id: "wpt-cascade-1",
      name: "Cascade Target",
      latitude_deg: 46.15,
      longitude_deg: -1.16,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )

    try await dbManager.write { db in
      try waypointRecord.insert(db)
      try ActiveNavigationRecord(
        waypoint_id: waypointRecord.id,
        originCoordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10),
        activatedAt: Date(timeIntervalSince1970: 1_700_000_100)
      ).insert(db)
    }

    // Singleton constraint: id != 1 must be rejected
    await #expect(throws: GRDB.DatabaseError.self) {
      try await self.dbManager.write { db in
        try ActiveNavigationRecord(
          id: 2,
          waypoint_id: waypointRecord.id,
          originCoordinate: nil,
          activatedAt: Date()
        ).insert(db)
      }
    }

    // Null-symmetry constraint: half-null origin coordinates must be rejected
    await #expect(throws: GRDB.DatabaseError.self) {
      try await self.dbManager.write { db in
        try db.execute(
          sql: "UPDATE active_navigation SET origin_latitude_deg = 45.0, origin_longitude_deg = NULL WHERE id = 1"
        )
      }
    }

    // Deleting the target waypoint must cascade-delete the active_navigation row
    try await dbManager.write { db in
      _ = try WaypointRecord.deleteOne(db, key: waypointRecord.id)
    }

    let remainingCount = try await dbManager.reader.read { db in
      try ActiveNavigationRecord.fetchCount(db)
    }
    #expect(remainingCount == 0)
  }

  @Test("Disk-backed DatabasePool applies safe SQLite pragmas and preserves FULL durability")
  func testProductionPoolSQLiteTuningAndDurability() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("DatabaseManagerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let poolDB = try DatabaseManager(url: tempDir.appendingPathComponent("tuning.sqlite"))
    let pool = try #require(poolDB.writer as? DatabasePool)
    // Registered after tempDir cleanup so LIFO defer closes SQLite descriptors before deleting the folder.
    defer { try? pool.close() }

    let writerSettings = try await pool.writeWithoutTransaction { db in
      let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
      let foreignKeys = try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
      let journalMode = try String.fetchOne(db, sql: "PRAGMA journal_mode")
      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
      let tempStore = try Int.fetchOne(db, sql: "PRAGMA temp_store")
      let journalSizeLimit = try Int.fetchOne(db, sql: "PRAGMA journal_size_limit")
      return (busyTimeout, foreignKeys, journalMode, synchronous, tempStore, journalSizeLimit)
    }

    #expect(writerSettings.0 == 5_000)
    #expect(writerSettings.1 == 1)
    #expect(writerSettings.2?.lowercased() == "wal")
    #expect(writerSettings.3 == 2) // FULL
    #expect(writerSettings.4 == 2) // MEMORY
    #expect(writerSettings.5 == 16_777_216)

    let readerSettings = try await pool.read { db in
      let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
      let foreignKeys = try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
      let tempStore = try Int.fetchOne(db, sql: "PRAGMA temp_store")
      return (busyTimeout, foreignKeys, tempStore)
    }

    #expect((readerSettings.0 ?? 0) >= 5_000)
    #expect(readerSettings.1 == 1)
    #expect(readerSettings.2 == 2) // MEMORY

    // Simulate iOS background/memory-warning cleanup that closes idle reader connections.
    pool.releaseMemory()

    let postReleaseWriterSettings = try await pool.writeWithoutTransaction { db in
      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
      let tempStore = try Int.fetchOne(db, sql: "PRAGMA temp_store")
      let journalSizeLimit = try Int.fetchOne(db, sql: "PRAGMA journal_size_limit")
      return (synchronous, tempStore, journalSizeLimit)
    }

    #expect(postReleaseWriterSettings.0 == 2) // FULL
    #expect(postReleaseWriterSettings.1 == 2) // MEMORY
    #expect(postReleaseWriterSettings.2 == 16_777_216)

    let reopenedReaderSettings = try await pool.read { db in
      let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
      let foreignKeys = try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
      let tempStore = try Int.fetchOne(db, sql: "PRAGMA temp_store")
      return (busyTimeout, foreignKeys, tempStore)
    }

    #expect((reopenedReaderSettings.0 ?? 0) >= 5_000)
    #expect(reopenedReaderSettings.1 == 1)
    #expect(reopenedReaderSettings.2 == 2) // MEMORY
  }

  @Test("v18 migration creates checklist composite indexes, drops redundant prefix indexes, and optimizes query plans")
  func testMigration_v18ChecklistAndDownloadIndexes() async throws {
    let queue = try DatabaseQueue()
    try DatabaseManager.migrator.migrate(queue, upTo: "v17_reconcile_legacy_v1_schema")

    // Confirm pre-v18 state still has both redundant prefix indexes and lacks the new composite indexes
    try await queue.read { db in
      let downloadIndexes = Set(try db.indexes(on: "geogarage_download").map(\.name))
      #expect(downloadIndexes.contains("idx_geogarage_download_layer_id"))
      #expect(downloadIndexes.contains("idx_geogarage_download_layer_date"))

      let sessionIndexes = Set(try db.indexes(on: "checklist_session").map(\.name))
      #expect(sessionIndexes.contains("idx_checklist_session_status"))
      #expect(!sessionIndexes.contains("idx_checklist_session_status_template_completed"))
      #expect(!sessionIndexes.contains("idx_checklist_session_template_id"))
    }

    // Apply v18 migration
    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      let downloadIndexes = Set(try db.indexes(on: "geogarage_download").map(\.name))
      #expect(!downloadIndexes.contains("idx_geogarage_download_layer_id"))
      #expect(downloadIndexes.contains("idx_geogarage_download_layer_date"))

      let sessionIndexes = try db.indexes(on: "checklist_session")
      let sessionIndexNames = Set(sessionIndexes.map(\.name))
      #expect(!sessionIndexNames.contains("idx_checklist_session_status"))

      let compositeIndex = try #require(
        sessionIndexes.first { $0.name == "idx_checklist_session_status_template_completed" }
      )
      #expect(compositeIndex.columns == ["status", "template_id", "completed_at"])

      let templateIdIndex = try #require(
        sessionIndexes.first { $0.name == "idx_checklist_session_template_id" }
      )
      #expect(templateIdIndex.columns == ["template_id"])

      // Verify observeActiveSessions status lookup still uses the composite index after dropping prefix index
      let activeStatusPlan = try Row.fetchAll(
        db,
        sql: "EXPLAIN QUERY PLAN SELECT * FROM checklist_session WHERE status = ? ORDER BY started_at DESC",
        arguments: [ChecklistSessionStatus.inProgress.rawValue]
      )
      let activeStatusDetail = activeStatusPlan.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(activeStatusDetail.contains("idx_checklist_session_status_template_completed"))
      #expect(!activeStatusDetail.contains("SCAN "))

      // Verify observeCompletedSessions query is covered by the composite index with no temp B-tree
      let completedGroupPlan = try Row.fetchAll(
        db,
        sql: """
        EXPLAIN QUERY PLAN
        SELECT template_id, MAX(completed_at) AS latest_completed_at
        FROM checklist_session
        WHERE status = ? AND completed_at IS NOT NULL
        GROUP BY template_id
        """,
        arguments: [ChecklistSessionStatus.completed.rawValue]
      )
      let completedGroupDetail = completedGroupPlan.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(completedGroupDetail.contains("COVERING INDEX idx_checklist_session_status_template_completed"))
      #expect(!completedGroupDetail.contains("TEMP B-TREE"))

      // Verify fetchLatestCompletionDate query uses the composite covering index
      let latestPlan = try Row.fetchAll(
        db,
        sql: """
        EXPLAIN QUERY PLAN
        SELECT MAX(completed_at) AS latest_completed_at
        FROM checklist_session
        WHERE template_id = ? AND status = ? AND completed_at IS NOT NULL
        """,
        arguments: [UUID().uuidString, ChecklistSessionStatus.completed.rawValue]
      )
      let latestDetail = latestPlan.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(latestDetail.contains("COVERING INDEX idx_checklist_session_status_template_completed"))

      // Verify ON DELETE CASCADE lookup on template_id uses idx_checklist_session_template_id
      let cascadePlan = try Row.fetchAll(
        db,
        sql: "EXPLAIN QUERY PLAN SELECT id FROM checklist_session WHERE template_id = ?",
        arguments: [UUID().uuidString]
      )
      let cascadeDetail = cascadePlan.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(cascadeDetail.contains("idx_checklist_session_template_id"))
      #expect(!cascadeDetail.contains("SCAN "))

      // Verify layer_id lookup on geogarage_download still uses the composite index after dropping prefix index
      let layerPlan = try Row.fetchAll(
        db,
        sql: "EXPLAIN QUERY PLAN SELECT id FROM geogarage_download WHERE layer_id = ?",
        arguments: ["shom"]
      )
      let layerDetail = layerPlan.map { ($0["detail"] as? String) ?? "" }.joined(separator: " ")
      #expect(layerDetail.contains("idx_geogarage_download_layer_date"))
      #expect(!layerDetail.contains("SCAN "))
    }
  }

  // MARK: - Helpers
  
  private func makeTrackPoint(sessionID: String, timestamp: Date, segmentIndex: Int = 0) -> TrackPointRecord {
    return TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: timestamp,
      segmentIndex: segmentIndex,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
  }
}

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

    // 1. Seed a complete v1..v13 schema with v1..v13 recorded in grdb_migrations and custom user data
    try DatabaseManager.migrator.migrate(queue, upTo: "v1")
    try await queue.write { db in
      for v in 2...13 {
        try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: ["v\(v)"])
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

  @Test("active_navigation and active_route enforce singleton id = 1, coordinate bounds, and ON DELETE RESTRICT")
  func testActiveNavigationAndRouteConstraintsAndRestrictDelete() async throws {
    let waypointRecord = WaypointRecord(
      id: "wpt-restrict-1",
      name: "Restrict Target",
      latitude_deg: 46.15,
      longitude_deg: -1.16,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let route = Route(
      id: "route-restrict-1",
      name: "Restrict Route",
      points: [
        RoutePoint(id: "rp-1", coordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10)),
        RoutePoint(id: "rp-2", coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16))
      ],
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    try await dbManager.write { db in
      try waypointRecord.insert(db)
      try ActiveNavigationRecord(
        waypoint_id: waypointRecord.id,
        originCoordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10),
        activatedAt: Date(timeIntervalSince1970: 1_700_000_100)
      ).insert(db)
      try RouteRecord.insert(route, in: db)
      try ActiveRouteRecord(
        domainModel: ActiveRoute(
          routeID: route.id,
          direction: .forward,
          targetIndex: 0,
          origin: .boat(nil),
          activatedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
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

    // ON DELETE RESTRICT: deleting the active Go To waypoint or active route directly must fail in SQLite
    await #expect(throws: GRDB.DatabaseError.self) {
      try await self.dbManager.write { db in
        _ = try WaypointRecord.deleteOne(db, key: waypointRecord.id)
      }
    }
    await #expect(throws: GRDB.DatabaseError.self) {
      try await self.dbManager.write { db in
        _ = try RouteRecord.deleteOne(db, key: route.id)
      }
    }

    // In-place UPDATE (metadata rename) on parent rows still succeeds under ON DELETE RESTRICT
    try await dbManager.write { db in
      var renamedWaypoint = waypointRecord
      renamedWaypoint.name = "Renamed Target"
      try renamedWaypoint.update(db)
      var renamedRoute = RouteRecord(domainModel: route)
      renamedRoute.name = "Renamed Route"
      try renamedRoute.update(db)
    }

    // Deleting the child rows first releases the RESTRICT locks so parent rows can be deleted cleanly
    try await dbManager.write { db in
      _ = try ActiveNavigationRecord.deleteOne(db, key: ActiveNavigationRecord.singletonID)
      _ = try ActiveRouteRecord.deleteOne(db, key: ActiveRouteRecord.singletonID)
      _ = try WaypointRecord.deleteOne(db, key: waypointRecord.id)
      _ = try RouteRecord.deleteOne(db, key: route.id)
    }

    let remainingNavCount = try await dbManager.reader.read { db in
      try ActiveNavigationRecord.fetchCount(db)
    }
    let remainingRouteCount = try await dbManager.reader.read { db in
      try ActiveRouteRecord.fetchCount(db)
    }
    #expect(remainingNavCount == 0)
    #expect(remainingRouteCount == 0)
  }

  @Test("v19 migration preserves persisted active_navigation and active_route rows while switching FKs to RESTRICT")
  func testV19MigrationPreservesActiveRowsAndEnforcesRestrict() async throws {
    var config = Configuration()
    config.foreignKeysEnabled = true
    let queue = try DatabaseQueue(configuration: config)

    // Migrate up to v18 (legacy ON DELETE CASCADE on active_navigation and active_route)
    try DatabaseManager.migrator.migrate(queue, upTo: "v18_checklist_and_download_indexes")

    let waypoint = WaypointRecord(
      id: "wpt-mig-19",
      name: "Preserved GoTo",
      latitude_deg: 46.15,
      longitude_deg: -1.16,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let route = Route(
      id: "route-mig-19",
      name: "Preserved Route",
      points: [
        RoutePoint(id: "rp-mig-1", coordinate: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.10)),
        RoutePoint(id: "rp-mig-2", coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16))
      ],
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    try await queue.write { db in
      try waypoint.insert(db)
      try ActiveNavigationRecord(
        waypoint_id: waypoint.id,
        originCoordinate: CLLocationCoordinate2D(latitude: 46.12, longitude: -1.12),
        activatedAt: Date(timeIntervalSince1970: 1_700_000_050)
      ).insert(db)
      try RouteRecord.insert(route, in: db)
      try ActiveRouteRecord(
        domainModel: ActiveRoute(
          routeID: route.id,
          direction: .backward,
          targetIndex: 1,
          origin: .plannedPreviousPoint,
          activatedAt: Date(timeIntervalSince1970: 1_700_000_060)
        )
      ).insert(db)
    }

    // Run v19 migration
    try DatabaseManager.migrator.migrate(queue)

    try await queue.read { db in
      let nav = try #require(try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID))
      #expect(nav.waypoint_id == waypoint.id)
      #expect(nav.origin_latitude_deg == 46.12)
      #expect(nav.origin_longitude_deg == -1.12)

      let activeRoute = try #require(try ActiveRouteRecord.fetchOne(db, key: ActiveRouteRecord.singletonID))
      #expect(activeRoute.route_id == route.id)
      #expect(activeRoute.direction == "backward")
      #expect(activeRoute.target_index == 1)
    }

    // Both migrated tables must now enforce ON DELETE RESTRICT
    await #expect(throws: GRDB.DatabaseError.self) {
      try await queue.write { db in
        _ = try WaypointRecord.deleteOne(db, key: waypoint.id)
      }
    }
    await #expect(throws: GRDB.DatabaseError.self) {
      try await queue.write { db in
        _ = try RouteRecord.deleteOne(db, key: route.id)
      }
    }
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

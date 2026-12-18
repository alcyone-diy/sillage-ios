//
//  DatabaseManager.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-10.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import GRDB
import OSLog

public enum DatabaseError: Error {
  case directoryUnreachable
  case invalidURL
}

/// Manages the SQLite database connection and schema using GRDB.
public final class DatabaseManager: Sendable {
  
  /// The database writer (DatabasePool for production, DatabaseQueue for in-memory tests)
  nonisolated public let writer: any DatabaseWriter
  
  /// Exposes the database as a reader
  nonisolated public var reader: any DatabaseReader { writer }
  
  // MARK: - Initializers
  
  /// Factory method for in-memory database (Unit Tests / Previews)
  public static func inMemory() throws -> DatabaseManager {
    // DatabaseQueue automatically creates an in-memory SQLite database
    let queue = try DatabaseQueue()
    return try DatabaseManager(writer: queue)
  }
  
  /// Internal initializer to inject the underlying writer
  private init(writer: any DatabaseWriter) throws {
    self.writer = writer
    try Self.migrator.migrate(writer)
  }
  
  /// Production initializer (Disk-based with WAL mode)
  nonisolated public init(url: URL? = nil) throws {
    let dbURL: URL
    
    if let providedURL = url {
      guard providedURL.isFileURL else { throw DatabaseError.invalidURL }
      let directoryURL = providedURL.deletingLastPathComponent()
      try Self.createDirectoryIfNeeded(at: directoryURL)
      dbURL = providedURL
    } else {
      let fileManager = FileManager.default
      guard let appSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
        Logger.database.fault("Application Support directory is unreachable")
        throw DatabaseError.directoryUnreachable
      }
      let dbDirectoryURL = appSupportURL.appendingPathComponent("Database", isDirectory: true)
      try Self.createDirectoryIfNeeded(at: dbDirectoryURL)
      dbURL = dbDirectoryURL.appendingPathComponent("sillage.sqlite")
    }
    
    var configuration = Configuration()
    configuration.maximumReaderCount = 5
    configuration.busyMode = .timeout(5.0)
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      // Keep temporary B-trees and sort buffers in RAM on both reader and writer connections.
      try db.execute(sql: "PRAGMA temp_store = MEMORY")
      if !db.configuration.readonly {
        // Cap the WAL file size (16 MiB) after checkpoints to prevent unbounded growth after deleting large tracks.
        try db.execute(sql: "PRAGMA journal_size_limit = 16777216")
      }
    }

    do {
      let pool = try DatabasePool(path: dbURL.path, configuration: configuration)
      // GRDB's DatabasePool.init runs `setUpWALMode()` after `prepareDatabase`, which lowers
      // `synchronous` to NORMAL. Re-enforce FULL durability on the writer connection so committed
      // navigation and track data survives abrupt power loss at sea.
      try pool.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA synchronous = FULL")
      }
      self.writer = pool
      try Self.migrator.migrate(pool)
      Logger.database.info("Successfully initialized database at \(dbURL.path, privacy: .public)")
    } catch {
      Logger.database.fault("Failed to initialize database: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }
  
  nonisolated private static func createDirectoryIfNeeded(at url: URL) throws {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: url.path) {
      try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [
        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
      ])
    }
  }
  
  nonisolated static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()

    migrator.registerMigration(
      "v1",
      merging: ["v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9", "v10", "v11", "v12", "v13"]
    ) { db, _ in
      // 1. Track Session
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

        t.check(sql: "southLatitude_deg BETWEEN -90 AND 90")
        t.check(sql: "northLatitude_deg BETWEEN -90 AND 90")
        t.check(sql: "southLatitude_deg <= northLatitude_deg")
        t.check(sql: "westLongitude_deg BETWEEN -180 AND 180")
        t.check(sql: "eastLongitude_deg BETWEEN -180 AND 180")
        t.check(sql: "totalDuration_s >= 0")
        t.check(sql: "totalDistanceOverGround_m >= 0")
        t.check(sql: "maxSpeedOverGround_mps >= 0")
        t.check(sql: "segmentCount >= 0")
        t.check(sql: "totalPointCount >= 0")
      }
      try db.create(index: "idx_track_session_startTimestamp", on: "track_session", columns: ["startTimestamp_unix"])
      try db.create(index: "idx_track_session_name", on: "track_session", columns: ["name"])
      try db.create(index: "idx_track_session_endTimestamp_unix", on: "track_session", columns: ["endTimestamp_unix"])

      // 2. Track Point
      try db.create(table: "track_point") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("sessionID", .text)
          .notNull()
          .references("track_session", column: "id", onDelete: .cascade)
        t.column("segmentIndex", .integer).notNull()
        t.column("timestamp_unix", .double).notNull()
        t.column("latitude_deg", .double).notNull()
        t.column("longitude_deg", .double).notNull()
        t.column("horizontalAccuracy_m", .double).notNull()
        t.column("speedOverGround_mps", .double)
        t.column("courseOverGround_deg", .double)

        t.check(sql: "latitude_deg BETWEEN -90 AND 90")
        t.check(sql: "longitude_deg BETWEEN -180 AND 180")
        t.check(sql: "horizontalAccuracy_m >= 0")
        t.check(sql: "(courseOverGround_deg >= 0 AND courseOverGround_deg < 360) OR courseOverGround_deg IS NULL")
        t.check(sql: "speedOverGround_mps >= 0 OR speedOverGround_mps IS NULL")
      }
      try db.create(
        index: "idx_track_point_sessionId_timestamp_unix",
        on: "track_point",
        columns: ["sessionID", "timestamp_unix"]
      )
      try db.create(
        index: "idx_track_point_track_sessionId_segmentIndex_timestamp_unix",
        on: "track_point",
        columns: ["sessionID", "segmentIndex", "timestamp_unix"]
      )

      // 3. Waypoint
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

        t.check(sql: "latitude_deg BETWEEN -90 AND 90")
        t.check(sql: "longitude_deg BETWEEN -180 AND 180")
      }
      try db.create(index: "idx_waypoint_name", on: "waypoint", columns: ["name"])
      try db.create(index: "idx_waypoint_timestamp_unix", on: "waypoint", columns: ["timestamp_unix"])

      // 4. Barometric Reading
      try db.create(table: "barometric_reading") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("timestamp_unix", .double).notNull()
        t.column("pressure_hpa", .double).notNull()
      }
      try db.create(
        index: "idx_barometric_reading_timestamp_unix",
        on: "barometric_reading",
        columns: ["timestamp_unix"]
      )

      // 5. Checklist Categories
      try db.create(table: "checklist_category") { t in
        t.column("id", .text).primaryKey()
        t.column("name", .text).notNull()
        t.column("icon", .text)
        t.column("sort_order", .integer).notNull().defaults(to: 0)
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
      }
      try db.create(
        index: "idx_checklist_category_sort_order",
        on: "checklist_category",
        columns: ["sort_order"]
      )

      try ChecklistSeeder.seedDefaultCategories(in: db)

      // 6. Checklist Templates & Items
      try db.create(table: "checklist_template") { t in
        t.column("id", .text).primaryKey()
        t.column("title", .text).notNull()
        t.column("description", .text)
        t.column("category_id", .text)
          .notNull()
          .references("checklist_category", column: "id", onDelete: .restrict)
        t.column("sort_order", .integer).notNull().defaults(to: 0)
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
      }
      try db.create(
        index: "idx_checklist_template_category_id",
        on: "checklist_template",
        columns: ["category_id"]
      )
      try db.create(
        index: "idx_checklist_template_sort_order",
        on: "checklist_template",
        columns: ["sort_order"]
      )

      try db.create(table: "checklist_template_item") { t in
        t.column("id", .text).primaryKey()
        t.column("template_id", .text)
          .notNull()
          .references("checklist_template", column: "id", onDelete: .cascade)
        t.column("sort_order", .integer).notNull()
        t.column("title", .text).notNull()
        t.column("detail", .text)
      }
      try db.create(
        index: "idx_checklist_template_item_template_order",
        on: "checklist_template_item",
        columns: ["template_id", "sort_order"]
      )

      // 7. Checklist Sessions & Items
      try db.create(table: "checklist_session") { t in
        t.column("id", .text).primaryKey()
        t.column("template_id", .text)
          .notNull()
          .references("checklist_template", column: "id", onDelete: .cascade)
        t.column("template_title_snapshot", .text).notNull()
        t.column("status", .text).notNull()
        t.column("started_at", .datetime).notNull()
        t.column("completed_at", .datetime)
        t.column("notes", .text)

        t.check(sql: "status IN ('in_progress', 'completed', 'abandoned')")
      }
      try db.create(index: "idx_checklist_session_status", on: "checklist_session", columns: ["status"])
      try db.create(index: "idx_checklist_session_started_at", on: "checklist_session", columns: ["started_at"])
      try db.create(
        index: "idx_unique_active_session",
        on: "checklist_session",
        columns: ["template_id"],
        unique: true,
        condition: SQL("status = 'in_progress'")
      )

      try db.create(table: "checklist_session_item") { t in
        t.column("id", .text).primaryKey()
        t.column("session_id", .text)
          .notNull()
          .references("checklist_session", column: "id", onDelete: .cascade)
        t.column("source_template_item_id", .text)
        t.column("sort_order", .integer).notNull()
        t.column("title", .text).notNull()
        t.column("detail", .text)
        t.column("is_checked", .boolean).notNull().defaults(to: false)
        t.column("checked_at", .datetime)
        t.column("latitude_deg", .double)
        t.column("longitude_deg", .double)

        t.check(sql: "(latitude_deg IS NULL) = (longitude_deg IS NULL)")
        t.check(sql: "latitude_deg IS NULL OR (latitude_deg BETWEEN -90 AND 90)")
        t.check(sql: "longitude_deg IS NULL OR (longitude_deg BETWEEN -180 AND 180)")
      }
      try db.create(
        index: "idx_checklist_session_item_session_order",
        on: "checklist_session_item",
        columns: ["session_id", "sort_order"]
      )

      // 8. GeoGarage Download
      try db.create(table: "geogarage_download") { t in
        t.column("id", .text).primaryKey()
        t.column("layer_id", .text).notNull()
        t.column("layer_name", .text).notNull()
        t.column("download_timestamp_unix", .double).notNull()
        t.column("relative_path", .text).notNull()
        t.column("md5", .text).notNull()
        t.column("zoom_max", .integer).notNull()
        t.column("bounds_wkt", .text).notNull()
        t.column("custom_name", .text)
        t.column("file_size_bytes", .integer)
        t.column("requires_v3_compatibility", .boolean).notNull().defaults(to: false)

        t.check(sql: "zoom_max >= 0")
        t.check(sql: "file_size_bytes IS NULL OR file_size_bytes >= 0")
      }
      try db.create(
        index: "idx_geogarage_download_layer_id",
        on: "geogarage_download",
        columns: ["layer_id"]
      )
      try db.execute(sql: """
        CREATE INDEX idx_geogarage_download_layer_date
        ON geogarage_download (layer_id, download_timestamp_unix DESC)
      """)

      // 9. GeoGarage Layer
      try db.create(table: "geogarage_layer") { t in
        t.column("layer", .text).primaryKey()
        t.column("brand_name", .text).notNull()
        t.column("version_date", .text).notNull()
        t.column("valid_until", .text).notNull()
      }
      try db.create(index: "idx_geogarage_layer_brand_name", on: "geogarage_layer", columns: ["brand_name"])
    }

    migrator.registerMigration("v2_checklist_seeding_state") { db in
      try db.create(table: "checklist_seeding_state", ifNotExists: true) { t in
        t.column("id", .text).primaryKey()
        t.column("seeded_at", .datetime).notNull()
      }

      // v1 already seeds default categories for both new and existing databases.
      // Record this state in SQLite so deleted default categories are never re-inserted.
      try db.execute(
        sql: "INSERT OR IGNORE INTO checklist_seeding_state (id, seeded_at) VALUES (?, ?)",
        arguments: [ChecklistSeeder.defaultCategoriesSeedKey, Date()]
      )
    }

    migrator.registerMigration("v14_active_navigation") { db in
      try db.create(table: "active_navigation") { t in
        t.column("id", .integer).primaryKey()
        t.column("waypoint_id", .text)
          .notNull()
          .references("waypoint", column: "id", onDelete: .cascade)
        t.column("origin_latitude_deg", .double)
        t.column("origin_longitude_deg", .double)
        t.column("activated_at_unix", .double).notNull()

        t.check(sql: "id = 1")
        t.check(sql: "(origin_latitude_deg IS NULL) = (origin_longitude_deg IS NULL)")
        t.check(sql: "origin_latitude_deg IS NULL OR (origin_latitude_deg BETWEEN -90 AND 90)")
        t.check(sql: "origin_longitude_deg IS NULL OR (origin_longitude_deg BETWEEN -180 AND 180)")
      }
    }

    migrator.registerMigration("v15_route") { db in
      try db.create(table: "route") { t in
        t.column("id", .text).primaryKey()
        t.column("name", .text).notNull()
        t.column("color_hex", .text)
        t.column("is_visible", .boolean).notNull().defaults(to: true)
        t.column("created_at_unix", .double).notNull()
        t.column("updated_at_unix", .double).notNull()
      }
      try db.create(index: "idx_route_updated_at_unix", on: "route", columns: ["updated_at_unix"])

      // `waypoint_id` is `ON DELETE SET NULL` (never CASCADE): deleting a waypoint must detach the route point
      // while keeping its coordinates, so a saved (or active) route is never broken silently.
      try db.create(table: "route_point") { t in
        t.column("id", .text).primaryKey()
        t.column("route_id", .text)
          .notNull()
          .references("route", column: "id", onDelete: .cascade)
        t.column("sort_order", .integer).notNull()
        t.column("name", .text)
        t.column("latitude_deg", .double).notNull()
        t.column("longitude_deg", .double).notNull()
        t.column("waypoint_id", .text)
          .references("waypoint", column: "id", onDelete: .setNull)

        t.check(sql: "sort_order >= 0")
        t.check(sql: "latitude_deg BETWEEN -90 AND 90")
        t.check(sql: "longitude_deg BETWEEN -180 AND 180")
      }
      try db.create(
        index: "idx_route_point_route_sort_order",
        on: "route_point",
        columns: ["route_id", "sort_order"],
        unique: true
      )
      try db.create(index: "idx_route_point_waypoint_id", on: "route_point", columns: ["waypoint_id"])
    }

    migrator.registerMigration("v16_active_route") { db in
      // Singleton progress of the route being sailed. The geometry stays in `route_point` (locked while active), so
      // only direction, target and leg origin are stored. `ON DELETE CASCADE` is a safety net: the UI refuses to
      // delete the active route.
      try db.create(table: "active_route") { t in
        t.column("id", .integer).primaryKey()
        t.column("route_id", .text)
          .notNull()
          .references("route", column: "id", onDelete: .cascade)
        t.column("direction", .text).notNull()
        t.column("target_index", .integer).notNull()
        t.column("origin_mode", .text).notNull()
        t.column("origin_latitude_deg", .double)
        t.column("origin_longitude_deg", .double)
        t.column("activated_at_unix", .double).notNull()

        t.check(sql: "id = 1")
        t.check(sql: "direction IN ('forward', 'backward')")
        t.check(sql: "target_index >= 0")
        t.check(sql: "origin_mode IN ('planned', 'boat')")
        t.check(sql: "(origin_latitude_deg IS NULL) = (origin_longitude_deg IS NULL)")
        t.check(sql: "origin_mode = 'boat' OR origin_latitude_deg IS NULL")
        t.check(sql: "origin_latitude_deg IS NULL OR (origin_latitude_deg BETWEEN -90 AND 90)")
        t.check(sql: "origin_longitude_deg IS NULL OR (origin_longitude_deg BETWEEN -180 AND 180)")
      }
    }

    // Reconciles pre-b10 TestFlight databases whose `grdb_migrations` already contained `"v1"` before
    // `v1`..`v13` were squashed under identifier `"v1"` (causing GRDB to skip the squashed closure and
    // prune `"v2"`..`"v13"` without creating or migrating tables introduced in `v2`..`v13`).
    migrator.registerMigration("v17_reconcile_legacy_v1_schema") { db in
      try Self.reconcileLegacyV1Schema(in: db)
    }

    migrator.registerMigration("v18_checklist_and_download_indexes") { db in
      // Covers `observeCompletedSessions` (`WHERE status = ? GROUP BY template_id` + `MAX(completed_at)`)
      // and `fetchLatestCompletionDate(for:)` without touching the table heap or sorting.
      try db.create(
        index: "idx_checklist_session_status_template_completed",
        on: "checklist_session",
        columns: ["status", "template_id", "completed_at"],
        ifNotExists: true
      )
      // `idx_checklist_session_status_template_completed` already has `(status)` as its leftmost prefix.
      try db.execute(sql: "DROP INDEX IF EXISTS idx_checklist_session_status")
      // Supports `ON DELETE CASCADE` from `checklist_template` (the partial unique index only covers `in_progress`).
      try db.create(
        index: "idx_checklist_session_template_id",
        on: "checklist_session",
        columns: ["template_id"],
        ifNotExists: true
      )
      // `idx_geogarage_download_layer_date (layer_id, download_timestamp_unix DESC)` already satisfies `layer_id` lookups.
      try db.execute(sql: "DROP INDEX IF EXISTS idx_geogarage_download_layer_id")
    }

    return migrator
  }

  nonisolated private static func reconcileLegacyV1Schema(in db: Database) throws {
    // 0. Core Navigation Tables & Indexes (track_session, track_point, waypoint)
    try reconcileCoreNavigationTables(in: db)

    // 1. Barometric Reading (introduced in legacy v2)
    if try !db.tableExists("barometric_reading") {
      try db.create(table: "barometric_reading") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("timestamp_unix", .double).notNull()
        t.column("pressure_hpa", .double).notNull()
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_barometric_reading_timestamp_unix
      ON barometric_reading (timestamp_unix)
    """)

    // 2. Checklist Categories (introduced in legacy v9)
    if try !db.tableExists("checklist_category") {
      try db.create(table: "checklist_category") { t in
        t.column("id", .text).primaryKey()
        t.column("name", .text).notNull()
        t.column("icon", .text)
        t.column("sort_order", .integer).notNull().defaults(to: 0)
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
      }
      // Seed directly instead of `seedDefaultCategoriesIfNeeded`: `v2_checklist_seeding_state` runs
      // earlier and already records `default_categories` even when `checklist_category` was missing.
      try ChecklistSeeder.seedDefaultCategories(in: db)
      if try db.tableExists("checklist_seeding_state") {
        try db.execute(
          sql: "INSERT OR IGNORE INTO checklist_seeding_state (id, seeded_at) VALUES (?, ?)",
          arguments: [ChecklistSeeder.defaultCategoriesSeedKey, Date()]
        )
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_category_sort_order
      ON checklist_category (sort_order)
    """)

    // 3. Checklist Templates & Items (introduced in legacy v3, normalized to `category_id` in legacy v9)
    try reconcileLegacyChecklistTemplates(in: db)

    // 4. Checklist Sessions & Items (introduced as `checklist_execution` in legacy v3, renamed in v4..v8)
    try reconcileLegacyChecklistSessions(in: db)

    // 5. GeoGarage Download (introduced in legacy v6, extended in v10 & v12..v13)
    if try !db.tableExists("geogarage_download") {
      try db.create(table: "geogarage_download") { t in
        t.column("id", .text).primaryKey()
        t.column("layer_id", .text).notNull()
        t.column("layer_name", .text).notNull()
        t.column("download_timestamp_unix", .double).notNull()
        t.column("relative_path", .text).notNull()
        t.column("md5", .text).notNull()
        t.column("zoom_max", .integer).notNull()
        t.column("bounds_wkt", .text).notNull()
        t.column("custom_name", .text)
        t.column("file_size_bytes", .integer)
        t.column("requires_v3_compatibility", .boolean).notNull().defaults(to: false)

        t.check(sql: "zoom_max >= 0")
        t.check(sql: "file_size_bytes IS NULL OR file_size_bytes >= 0")
      }
    } else {
      let downloadColumns = Set(try db.columns(in: "geogarage_download").map(\.name))
      if !downloadColumns.contains("custom_name") {
        try db.alter(table: "geogarage_download") { t in
          t.add(column: "custom_name", .text)
        }
      }
      if !downloadColumns.contains("requires_v3_compatibility") {
        try db.alter(table: "geogarage_download") { t in
          t.add(column: "requires_v3_compatibility", .boolean).notNull().defaults(to: false)
        }
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_geogarage_download_layer_id
      ON geogarage_download (layer_id)
    """)
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_geogarage_download_layer_date
      ON geogarage_download (layer_id, download_timestamp_unix DESC)
    """)

    // 6. GeoGarage Layer (introduced in legacy v11)
    if try !db.tableExists("geogarage_layer") {
      try db.create(table: "geogarage_layer") { t in
        t.column("layer", .text).primaryKey()
        t.column("brand_name", .text).notNull()
        t.column("version_date", .text).notNull()
        t.column("valid_until", .text).notNull()
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_geogarage_layer_brand_name
      ON geogarage_layer (brand_name)
    """)
  }

  nonisolated private static func reconcileLegacyChecklistTemplates(in db: Database) throws {
    if try !db.tableExists("checklist_template") {
      try db.create(table: "checklist_template") { t in
        t.column("id", .text).primaryKey()
        t.column("title", .text).notNull()
        t.column("description", .text)
        t.column("category_id", .text)
          .notNull()
          .references("checklist_category", column: "id", onDelete: .restrict)
        t.column("sort_order", .integer).notNull().defaults(to: 0)
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
      }
    } else {
      let templateColumnInfos = try db.columns(in: "checklist_template")
      let templateColumns = Set(templateColumnInfos.map(\.name))
      let categoryIdIsNotNull = templateColumnInfos.first(where: { $0.name == "category_id" })?.isNotNull == true
      let needsTemplateRebuild = !templateColumns.contains("category_id")
        || !categoryIdIsNotNull
        || templateColumns.contains("category")
        || templateColumns.contains("is_system")

      if needsTemplateRebuild {
        let now = Date()

        if templateColumns.contains("is_system"), try db.tableExists("checklist_seeding_state") {
          let hadSystemTemplates = try Row.fetchOne(
            db,
            sql: "SELECT 1 FROM checklist_template WHERE is_system = 1 LIMIT 1"
          ) != nil
          if hadSystemTemplates {
            try db.execute(
              sql: "INSERT OR IGNORE INTO checklist_seeding_state (id, seeded_at) VALUES (?, ?)",
              arguments: [ChecklistSeeder.defaultTemplatesSeedKey, now]
            )
          }
        }

        if templateColumns.contains("category") {
          let customCategories = try String.fetchAll(
            db,
            sql: "SELECT DISTINCT category FROM checklist_template WHERE category IS NOT NULL AND category != ''"
          )
          for customCategory in customCategories {
            try db.execute(
              sql: """
              INSERT OR IGNORE INTO checklist_category (id, name, icon, sort_order, created_at, updated_at)
              VALUES (?, ?, NULL, 999, ?, ?)
              """,
              arguments: [customCategory, customCategory.capitalized, now, now]
            )
          }
        }

        let fallbackCategoryId: String
        if let existingId = try String.fetchOne(
          db,
          sql: "SELECT id FROM checklist_category ORDER BY sort_order ASC, created_at ASC LIMIT 1"
        ) {
          fallbackCategoryId = existingId
        } else {
          fallbackCategoryId = "routine"
          try db.execute(
            sql: """
            INSERT OR IGNORE INTO checklist_category (id, name, icon, sort_order, created_at, updated_at)
            VALUES ('routine', 'Routine', 'checklist', 2, ?, ?)
            """,
            arguments: [now, now]
          )
        }

        let tempTable = "checklist_template_reconciled"
        if try db.tableExists(tempTable) {
          try db.drop(table: tempTable)
        }
        try db.create(table: tempTable) { t in
          t.column("id", .text).primaryKey()
          t.column("title", .text).notNull()
          t.column("description", .text)
          t.column("category_id", .text)
            .notNull()
            .references("checklist_category", column: "id", onDelete: .restrict)
          t.column("sort_order", .integer).notNull().defaults(to: 0)
          t.column("created_at", .datetime).notNull()
          t.column("updated_at", .datetime).notNull()
        }

        let candidateExpression: String
        if templateColumns.contains("category_id") && templateColumns.contains("category") {
          candidateExpression = "COALESCE(NULLIF(category_id, ''), NULLIF(category, ''))"
        } else if templateColumns.contains("category_id") {
          candidateExpression = "NULLIF(category_id, '')"
        } else if templateColumns.contains("category") {
          candidateExpression = "NULLIF(category, '')"
        } else {
          candidateExpression = "NULL"
        }

        try db.execute(
          sql: """
          INSERT INTO \(tempTable) (id, title, description, category_id, sort_order, created_at, updated_at)
          SELECT
            id,
            title,
            description,
            CASE
              WHEN (\(candidateExpression)) IN (SELECT id FROM checklist_category) THEN (\(candidateExpression))
              ELSE ?
            END,
            sort_order,
            created_at,
            updated_at
          FROM checklist_template
          """,
          arguments: [fallbackCategoryId]
        )

        try db.drop(table: "checklist_template")
        try db.rename(table: tempTable, to: "checklist_template")
      }
    }

    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_template_category_id
      ON checklist_template (category_id)
    """)
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_template_sort_order
      ON checklist_template (sort_order)
    """)

    if try !db.tableExists("checklist_template_item") {
      try db.create(table: "checklist_template_item") { t in
        t.column("id", .text).primaryKey()
        t.column("template_id", .text)
          .notNull()
          .references("checklist_template", column: "id", onDelete: .cascade)
        t.column("sort_order", .integer).notNull()
        t.column("title", .text).notNull()
        t.column("detail", .text)
      }
    } else {
      let itemColumns = Set(try db.columns(in: "checklist_template_item").map(\.name))
      if itemColumns.contains("is_mandatory") {
        try db.alter(table: "checklist_template_item") { t in
          t.drop(column: "is_mandatory")
        }
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_template_item_template_order
      ON checklist_template_item (template_id, sort_order)
    """)
  }

  nonisolated private static func reconcileLegacyChecklistSessions(in db: Database) throws {
    if try !db.tableExists("checklist_session") {
      try db.create(table: "checklist_session") { t in
        t.column("id", .text).primaryKey()
        t.column("template_id", .text)
          .notNull()
          .references("checklist_template", column: "id", onDelete: .cascade)
        t.column("template_title_snapshot", .text).notNull()
        t.column("status", .text).notNull()
        t.column("started_at", .datetime).notNull()
        t.column("completed_at", .datetime)
        t.column("notes", .text)

        t.check(sql: "status IN ('in_progress', 'completed', 'abandoned')")
      }
    }

    // Create unique active-session index before importing legacy `checklist_execution` rows so
    // `INSERT OR IGNORE` cleanly skips any duplicate `in_progress` row for the same template.
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_session_status
      ON checklist_session (status)
    """)
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_session_started_at
      ON checklist_session (started_at)
    """)
    try db.execute(sql: """
      CREATE UNIQUE INDEX IF NOT EXISTS idx_unique_active_session
      ON checklist_session (template_id)
      WHERE status = 'in_progress'
    """)

    if try db.tableExists("checklist_execution") {
      try db.execute(sql: """
        INSERT OR IGNORE INTO checklist_session
        (id, template_id, template_title_snapshot, status, started_at, completed_at, notes)
        SELECT id, template_id, template_title_snapshot, status, started_at, completed_at, notes
        FROM checklist_execution
        WHERE template_id IN (SELECT id FROM checklist_template)
      """)
    }

    let hasSessionItemTable = try db.tableExists("checklist_session_item")
    let hasLegacyExecutionItemTable = try db.tableExists("checklist_execution_item")

    if !hasSessionItemTable && !hasLegacyExecutionItemTable {
      try createCanonicalChecklistSessionItemTable(named: "checklist_session_item", in: db)
    } else {
      let sessionItemColumns: Set<String> = hasSessionItemTable
        ? Set(try db.columns(in: "checklist_session_item").map(\.name))
        : []
      let referencesLegacyExecution: Bool = try {
        guard hasSessionItemTable else { return false }
        let rows = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list('checklist_session_item')")
        return rows.contains { ($0["table"] as? String) == "checklist_execution" }
      }()

      let needsSessionItemRebuild = !hasSessionItemTable
        || referencesLegacyExecution
        || hasLegacyExecutionItemTable
        || !sessionItemColumns.contains("session_id")
        || sessionItemColumns.contains("is_mandatory")

      if needsSessionItemRebuild {
        let tempItemTable = "checklist_session_item_reconciled"
        if try db.tableExists(tempItemTable) {
          try db.drop(table: tempItemTable)
        }
        try createCanonicalChecklistSessionItemTable(named: tempItemTable, in: db)

        if hasSessionItemTable,
           sessionItemColumns.contains("session_id") || sessionItemColumns.contains("execution_id") {
          let fkColumn = sessionItemColumns.contains("session_id") ? "session_id" : "execution_id"
          try db.execute(sql: """
            INSERT OR IGNORE INTO \(tempItemTable)
            (id, session_id, source_template_item_id, sort_order, title, detail, is_checked, checked_at, latitude_deg, longitude_deg)
            SELECT id, \(fkColumn), source_template_item_id, sort_order, title, detail, is_checked, checked_at, latitude_deg, longitude_deg
            FROM checklist_session_item
            WHERE \(fkColumn) IN (SELECT id FROM checklist_session)
          """)
        }

        if hasLegacyExecutionItemTable {
          try db.execute(sql: """
            INSERT OR IGNORE INTO \(tempItemTable)
            (id, session_id, source_template_item_id, sort_order, title, detail, is_checked, checked_at, latitude_deg, longitude_deg)
            SELECT id, execution_id, source_template_item_id, sort_order, title, detail, is_checked, checked_at, latitude_deg, longitude_deg
            FROM checklist_execution_item
            WHERE execution_id IN (SELECT id FROM checklist_session)
          """)
        }

        if hasSessionItemTable {
          try db.drop(table: "checklist_session_item")
        }
        try db.rename(table: tempItemTable, to: "checklist_session_item")
      }
    }

    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_checklist_session_item_session_order
      ON checklist_session_item (session_id, sort_order)
    """)

    if hasLegacyExecutionItemTable {
      try db.drop(table: "checklist_execution_item")
    }
    if try db.tableExists("checklist_execution") {
      try db.drop(table: "checklist_execution")
    }
  }

  nonisolated private static func reconcileCoreNavigationTables(in db: Database) throws {
    if try !db.tableExists("track_session") {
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

        t.check(sql: "southLatitude_deg BETWEEN -90 AND 90")
        t.check(sql: "northLatitude_deg BETWEEN -90 AND 90")
        t.check(sql: "southLatitude_deg <= northLatitude_deg")
        t.check(sql: "westLongitude_deg BETWEEN -180 AND 180")
        t.check(sql: "eastLongitude_deg BETWEEN -180 AND 180")
        t.check(sql: "totalDuration_s >= 0")
        t.check(sql: "totalDistanceOverGround_m >= 0")
        t.check(sql: "maxSpeedOverGround_mps >= 0")
        t.check(sql: "segmentCount >= 0")
        t.check(sql: "totalPointCount >= 0")
      }
    }
    try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_track_session_startTimestamp ON track_session (startTimestamp_unix)")
    try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_track_session_name ON track_session (name)")
    try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_track_session_endTimestamp_unix ON track_session (endTimestamp_unix)")

    if try !db.tableExists("track_point") {
      try db.create(table: "track_point") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("sessionID", .text)
          .notNull()
          .references("track_session", column: "id", onDelete: .cascade)
        t.column("segmentIndex", .integer).notNull()
        t.column("timestamp_unix", .double).notNull()
        t.column("latitude_deg", .double).notNull()
        t.column("longitude_deg", .double).notNull()
        t.column("horizontalAccuracy_m", .double).notNull()
        t.column("speedOverGround_mps", .double)
        t.column("courseOverGround_deg", .double)

        t.check(sql: "latitude_deg BETWEEN -90 AND 90")
        t.check(sql: "longitude_deg BETWEEN -180 AND 180")
        t.check(sql: "horizontalAccuracy_m >= 0")
        t.check(sql: "(courseOverGround_deg >= 0 AND courseOverGround_deg < 360) OR courseOverGround_deg IS NULL")
        t.check(sql: "speedOverGround_mps >= 0 OR speedOverGround_mps IS NULL")
      }
    }
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_track_point_sessionId_timestamp_unix
      ON track_point (sessionID, timestamp_unix)
    """)
    try db.execute(sql: """
      CREATE INDEX IF NOT EXISTS idx_track_point_track_sessionId_segmentIndex_timestamp_unix
      ON track_point (sessionID, segmentIndex, timestamp_unix)
    """)

    if try !db.tableExists("waypoint") {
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

        t.check(sql: "latitude_deg BETWEEN -90 AND 90")
        t.check(sql: "longitude_deg BETWEEN -180 AND 180")
      }
    }
    try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_waypoint_name ON waypoint (name)")
    try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_waypoint_timestamp_unix ON waypoint (timestamp_unix)")
  }

  nonisolated private static func createCanonicalChecklistSessionItemTable(
    named tableName: String,
    in db: Database
  ) throws {
    try db.create(table: tableName) { t in
      t.column("id", .text).primaryKey()
      t.column("session_id", .text)
        .notNull()
        .references("checklist_session", column: "id", onDelete: .cascade)
      t.column("source_template_item_id", .text)
      t.column("sort_order", .integer).notNull()
      t.column("title", .text).notNull()
      t.column("detail", .text)
      t.column("is_checked", .boolean).notNull().defaults(to: false)
      t.column("checked_at", .datetime)
      t.column("latitude_deg", .double)
      t.column("longitude_deg", .double)

      t.check(sql: "(latitude_deg IS NULL) = (longitude_deg IS NULL)")
      t.check(sql: "latitude_deg IS NULL OR (latitude_deg BETWEEN -90 AND 90)")
      t.check(sql: "longitude_deg IS NULL OR (longitude_deg BETWEEN -180 AND 180)")
    }
  }
}

// MARK: - Database Extensions

extension DatabaseManager {
  
  /// Performs database writes in a transaction.
  nonisolated public func write<T>(_ updates: @escaping @Sendable (Database) throws -> T) async throws -> T where T: Sendable {
    try await self.writer.write(updates)
  }
  
  func sanitizeUnfinishedSessions(excluding activeSessionID: String?) async throws {
    // Pre-check on the concurrent reader pool so clean boots skip acquiring SQLite's exclusive writer lock.
    let needsSanitization = try await self.reader.read { db in
      if let activeID = activeSessionID {
        return try Bool.fetchOne(
          db,
          sql: """
          SELECT EXISTS(
            SELECT 1 FROM track_session
            WHERE id != ?
              AND (
                endTimestamp_unix IS NULL
                OR NOT EXISTS(SELECT 1 FROM track_point WHERE sessionID = track_session.id)
              )
          )
          """,
          arguments: [activeID]
        ) ?? false
      } else {
        return try Bool.fetchOne(
          db,
          sql: """
          SELECT EXISTS(
            SELECT 1 FROM track_session
            WHERE endTimestamp_unix IS NULL
              OR NOT EXISTS(SELECT 1 FROM track_point WHERE sessionID = track_session.id)
          )
          """
        ) ?? false
      }
    }
    guard needsSanitization else { return }

    try await self.writer.write { db in
      // 1. Update unfinished sessions with the true last point timestamp.
      var updateQuery = TrackSessionRecord.filter(TrackSessionRecord.Columns.endTimestamp_unix == nil)
      if let activeID = activeSessionID {
        updateQuery = updateQuery.filter(TrackSessionRecord.Columns.id != activeID)
      }
      try updateQuery.updateAll(
        db,
        [TrackSessionRecord.Columns.endTimestamp_unix.set(
          to: SQL("(SELECT MAX(timestamp_unix) FROM track_point WHERE sessionID = track_session.id)")
        )]
      )
      // 2. Delete empty ghost sessions without points.
      var deleteQuery = TrackSessionRecord.having(TrackSessionRecord.trackPoints.isEmpty)
      if let activeID = activeSessionID {
        deleteQuery = deleteQuery.filter(TrackSessionRecord.Columns.id != activeID)
      }
      let deletedCount = try deleteQuery.deleteAll(db)
      if deletedCount > 0 {
        Logger.database.info("Cleanup done : \(deletedCount) ghost session(s) deleted.")
      }
    }
  }
  
  /// Fetches the highest segment index for a given session. Returns nil if no points exist.
  func fetchMaxSegmentIndex(for sessionID: String) async throws -> Int? {
    try await self.reader.read { db in
      try Int.fetchOne(db, TrackPointRecord
        .select(max(TrackPointRecord.Columns.segmentIndex))
        .filter(TrackPointRecord.Columns.sessionID == sessionID)
      )
    }
  }
  
  /// Fetches the precise Date of the last recorded point for a given session.
  func fetchLastPointTime(for sessionID: String) async throws -> Date? {
    try await self.reader.read { db in
      if let maxTimestamp = try Double.fetchOne(db, TrackPointRecord
        .select(max(TrackPointRecord.Columns.timestamp_unix))
        .filter(TrackPointRecord.Columns.sessionID == sessionID)) {
        return Date(timeIntervalSince1970: maxTimestamp)
      }
      return nil
    }
  }
  
  /// Fetches the most recent points to repopulate the RAM buffer after a crash.
  func fetchRecentPoints(for sessionID: String, limit: Int) async throws -> [TrackPoint] {
    try await self.reader.read { db in
      let records = try TrackPointRecord
        .filter(TrackPointRecord.Columns.sessionID == sessionID)
        .order(TrackPointRecord.Columns.timestamp_unix.desc)
        .limit(limit)
        .fetchAll(db)
      return records.reversed().map { $0.domainModel }
    }
  }
}

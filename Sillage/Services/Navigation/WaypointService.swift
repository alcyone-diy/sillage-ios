//
//  WaypointService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-06-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import GRDB
import OSLog
import Observation

public enum WaypointError: LocalizedError, Equatable, Sendable {
  case notFound
  case activeGoToTarget
  case linkedToActiveRoute

  public var errorDescription: String? {
    switch self {
    case .notFound:
      return String(localized: "Waypoint not found in the database.")
    case .activeGoToTarget:
      return String(localized: "This waypoint is the active Go To target. Stop Go To first.")
    case .linkedToActiveRoute:
      return String(localized: "This waypoint belongs to the route being sailed and cannot be moved. Stop the navigation first.")
    }
  }
}

/// In-flight, unsaved edit of an existing waypoint, published by the detail editor so the chart
/// can preview it in real time without holding a reference to the editor's ViewModel.
public struct WaypointEditPreview: Equatable, Sendable {
  public let waypointID: String
  public let name: String
  public let coordinate: CLLocationCoordinate2D
  public let colorHex: String?
  public let isVisible: Bool

  public init(waypointID: String, name: String, coordinate: CLLocationCoordinate2D, colorHex: String?, isVisible: Bool) {
    self.waypointID = waypointID
    self.name = name
    self.coordinate = coordinate
    self.colorHex = colorHex
    self.isVisible = isVisible
  }
}

@MainActor
@Observable
public final class WaypointService {
  public private(set) var currentWaypoints: [Waypoint] = []
  public private(set) var draftWaypoint: Waypoint?
  public private(set) var editPreview: WaypointEditPreview?
  
  private let databaseManager: DatabaseManager
  private var observationTask: TaskCancellable?

  public init(databaseManager: DatabaseManager) {
    self.databaseManager = databaseManager
    startObservation()
  }

  private func startObservation() {
    let observation = ValueObservation.tracking { db in
      try WaypointRecord
        .order(WaypointRecord.Columns.timestamp_unix.desc)
        .fetchAll(db)
        .map { $0.toDomain() }
    }

    observationTask = TaskCancellable(Task { [weak self] in
      do {
        guard let dbReader = self?.databaseManager.reader else { return }
        for try await waypoints in observation.values(in: dbReader) {
          guard !Task.isCancelled else { break }
          self?.currentWaypoints = waypoints
        }
      } catch is CancellationError {
        return
      } catch {
        Logger.database.error("Waypoint observation failed: \(error, privacy: .public)")
      }
    })
  }

  public func fetchWaypoints() async throws -> [Waypoint] {
    try await databaseManager.reader.read { db in
      let records = try WaypointRecord
        .order(WaypointRecord.Columns.timestamp_unix.desc)
        .fetchAll(db)
      return records.map { $0.toDomain() }
    }
  }

  public func fetchWaypoint(id: String) async throws -> Waypoint? {
    try await databaseManager.reader.read { db in
      let record = try WaypointRecord.fetchOne(db, key: id)
      return record?.toDomain()
    }
  }

  /// Saves a waypoint.
  ///
  /// - Parameter detachingRoutePoints: `false` (default) makes the route points linked to this waypoint follow its new
  ///   position and name. `true` keeps them at their previous position and drops the link when the waypoint actually
  ///   moved (`coordinateChanged`); ignored on metadata-only saves so an unchanged coordinate never silently detaches
  ///   linked routes (including active routes).
  public func saveWaypoint(_ waypoint: Waypoint, detachingRoutePoints: Bool = false) async throws {
    _ = try await databaseManager.write { db in
      var coordinateChanged = false
      if let existing = try WaypointRecord.fetchOne(db, key: waypoint.id) {
        coordinateChanged =
          existing.latitude_deg != waypoint.coordinate.latitude
          || existing.longitude_deg != waypoint.coordinate.longitude
        let visibilityChanged = existing.isVisible != waypoint.isVisible

        // Enforce SAFETY_INVARIANTS.md §4 atomically inside the write transaction to avoid TOCTOU races with
        // ActiveNavigationService: metadata edits (name, color, description) remain allowed and preserve an existing
        // `isVisible == false` preference untouched.
        if try Self.isActiveGoToTarget(waypoint.id, in: db), coordinateChanged || visibilityChanged {
          throw WaypointError.activeGoToTarget
        }
        if coordinateChanged, try Self.isLinkedToActiveRoute(waypoint.id, in: db) {
          throw WaypointError.linkedToActiveRoute
        }
      }

      let record = WaypointRecord(domainModel: waypoint)
      try record.save(db)
      if detachingRoutePoints, coordinateChanged {
        // Position and name were copied into the route point, so only the link has to go.
        try db.execute(
          sql: "UPDATE route_point SET waypoint_id = NULL WHERE waypoint_id = ?",
          arguments: [waypoint.id]
        )
      } else {
        // Route points linked to this waypoint follow its position and name. Done in the same transaction so a
        // route never points at a stale position of a waypoint that was just corrected (e.g. a moved buoy).
        try db.execute(
          sql: "UPDATE route_point SET name = ?, latitude_deg = ?, longitude_deg = ? WHERE waypoint_id = ?",
          arguments: [waypoint.name, waypoint.coordinate.latitude, waypoint.coordinate.longitude, waypoint.id]
        )
        // Enforce SAFETY_INVARIANTS.md §4: propagating a move to inactive routes must never create a zero-length
        // or < 1 m leg between consecutive points. Throwing rolls back the entire transaction atomically.
        if coordinateChanged {
          let affectedRouteIDs = try String.fetchAll(
            db,
            sql: "SELECT DISTINCT route_id FROM route_point WHERE waypoint_id = ?",
            arguments: [waypoint.id]
          )
          for routeID in affectedRouteIDs {
            if let route = try RouteRecord.fetchDomainRoute(db, id: routeID) {
              try Route.validate(points: route.points)
            }
          }
        }
      }
      Logger.database.info("Successfully saved waypoint: \(waypoint.id, privacy: .public)")
    }
  }

  /// Next free default name ("Waypoint 1", "Waypoint 2", …), never reusing a number that already exists.
  /// Computed from the in-memory `currentWaypoints` cache so UI transitions (such as confirming a position picker)
  /// stay synchronous with no async frame gap.
  public func nextDefaultName() -> String {
    let baseName = String(localized: "Waypoint")
    var highest = 0
    for waypoint in currentWaypoints {
      guard waypoint.name.hasPrefix("\(baseName) "),
            let number = Int(waypoint.name.dropFirst(baseName.count + 1)) else { continue }
      highest = max(highest, number)
    }
    return "\(baseName) \(max(currentWaypoints.count, highest) + 1)"
  }

  public func fetchNextDefaultName() async throws -> String {
    let baseName = String(localized: "Waypoint")
    return try await databaseManager.reader.read { db in
      let count = try WaypointRecord.fetchCount(db)
      let records = try WaypointRecord.fetchAll(db, sql: "SELECT * FROM waypoint WHERE name LIKE ?", arguments: ["\(baseName) %"])
      
      var maxNum = 0
      for record in records {
        let remainder = record.name.dropFirst(baseName.count + 1)
        if let num = Int(String(remainder)) {
          maxNum = max(maxNum, num)
        }
      }
      
      let nextNum = max(count + 1, maxNum + 1)
      return "\(baseName) \(nextNum)"
    }
  }

  public func generateDefaultName() async -> String {
    do {
      return try await fetchNextDefaultName()
    } catch {
      return "\(String(localized: "Waypoint")) \(currentWaypoints.count + 1)"
    }
  }

  public func setWaypointVisibility(id: String, isVisible: Bool) async throws {
    let updated = try await databaseManager.write { db -> Bool in
      guard var record = try WaypointRecord.fetchOne(db, key: id) else { return false }
      if record.isVisible != isVisible {
        if try Self.isActiveGoToTarget(id, in: db) {
          throw WaypointError.activeGoToTarget
        }
        record.isVisible = isVisible
        try record.update(db)
      }
      return true
    }
    guard updated else { throw WaypointError.notFound }
    Logger.database.info("Updated visibility for waypoint \(id, privacy: .public) to \(isVisible, privacy: .public)")
  }

  public func deleteWaypoint(id: String) async throws {
    _ = try await databaseManager.write { db in
      if try Self.isActiveGoToTarget(id, in: db) {
        throw WaypointError.activeGoToTarget
      }
      let deleted = try WaypointRecord.deleteOne(db, key: id)
      if deleted {
        Logger.database.info("Successfully deleted waypoint: \(id, privacy: .public)")
      } else {
        Logger.database.warning("Waypoint not found for deletion: \(id, privacy: .public)")
      }
    }
  }

  nonisolated private static func isActiveGoToTarget(_ waypointID: String, in db: Database) throws -> Bool {
    try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)?.waypoint_id == waypointID
  }

  nonisolated private static func isLinkedToActiveRoute(_ waypointID: String, in db: Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: """
        SELECT EXISTS(
          SELECT 1
          FROM active_route ar
          JOIN route_point rp ON rp.route_id = ar.route_id
          WHERE ar.id = ? AND rp.waypoint_id = ?
        )
        """,
      arguments: [ActiveRouteRecord.singletonID, waypointID]
    ) ?? false
  }

  public func setDraftWaypoint(_ waypoint: Waypoint?) {
    draftWaypoint = waypoint
  }

  /// Publishes (or clears with `nil`) the in-flight edit preview of an existing waypoint.
  public func setEditPreview(_ preview: WaypointEditPreview?) {
    guard editPreview != preview else { return }
    editPreview = preview
  }

  /// Clears the preview only if it still belongs to the given waypoint, so a stale editor cannot wipe a newer one.
  public func clearEditPreview(for waypointID: String) {
    guard editPreview?.waypointID == waypointID else { return }
    editPreview = nil
  }
}

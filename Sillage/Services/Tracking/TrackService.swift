//
//  TrackService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import GRDB
import OSLog

/// A thread-safe service providing read and write operations for track sessions in the database.
public struct TrackService: Sendable {
  private let databaseManager: DatabaseManager
  
  public init(databaseManager: DatabaseManager) {
    self.databaseManager = databaseManager
  }
  
  /// Observes saved track sessions, ordered by start time descending, in real-time.
  /// - Returns: An AsyncStream emitting arrays of `TrackSession` whenever the database updates.
  public func observeTrackSessions() -> AsyncStream<[TrackSession]> {
    AsyncStream { continuation in
      let observation = ValueObservation.tracking { db in
        let records = try TrackSessionRecord
          .order(TrackSessionRecord.Columns.startTimestamp_unix.desc)
          .fetchAll(db)
        
        // The mapping is performed on the database queue,
        // protecting the MainActor from heavy computation if the list is long.
        return records.map { $0.toDomain() }
      }
      
      let task = Task.detached(priority: .userInitiated) {
        do {
          for try await sessions in observation.values(in: self.databaseManager.reader) {
            guard !Task.isCancelled else { break }
            continuation.yield(sessions)
          }
          continuation.finish()
        } catch {
          if !(error is CancellationError) {
            Logger.database.error("Track sessions observation failed: \(error, privacy: .public)")
          }
          continuation.finish()
        }
      }
      
      continuation.onTermination = { @Sendable _ in
        task.cancel()
      }
    }
  }
  
  /// Deletes a track session and its associated points (via cascade constraint) by id.
  /// - Parameter id: The unique identifier of the track session to delete.
  public func deleteSession(id: String) async throws {
    _ = try await databaseManager.write { db in
      let deleted = try TrackSessionRecord.deleteOne(db, key: id)
      if deleted {
        Logger.database.info("Successfully deleted track session: \(id, privacy: .public)")
      } else {
        Logger.database.warning("Track session not found for deletion: \(id, privacy: .public)")
      }
    }
  }
  
  /// Observes a single track session by its ID, reacting to database updates.
  /// - Parameter id: The ID of the session to observe.
  /// - Returns: An AsyncStream emitting `TrackSession?` whenever the session changes in the database.
  public func observeTrackSession(id: String) -> AsyncStream<TrackSession?> {
    AsyncStream { continuation in
      let observation = ValueObservation.tracking { db in
        try TrackSessionRecord.fetchOne(db, key: id)?.toDomain()
      }
      
      let task = Task.detached(priority: .userInitiated) {
        do {
          for try await session in observation.values(in: self.databaseManager.reader) {
            guard !Task.isCancelled else { break }
            continuation.yield(session)
          }
          continuation.finish()
        } catch {
          if !(error is CancellationError) {
            Logger.database.error("Track session observation failed: \(error, privacy: .public)")
          }
          continuation.finish()
        }
      }
      
      continuation.onTermination = { @Sendable _ in
        task.cancel()
      }
    }
  }
  
  /// Updates the name and description of a track session.
  /// - Parameters:
  ///   - id: The unique identifier of the track session.
  ///   - name: The new name (or nil).
  ///   - description: The new description (or nil).
  public func updateSession(
    id: String,
    name: String?,
    description: String?
  ) async throws {
    _ = try await databaseManager.write { db in
      let updatedCount = try TrackSessionRecord
        .filter(TrackSessionRecord.Columns.id == id)
        .updateAll(
          db,
          TrackSessionRecord.Columns.name.set(to: name),
          TrackSessionRecord.Columns.description.set(to: description)
        )
      if updatedCount > 0 {
        Logger.database.info("Successfully updated metadata for track session: \(id, privacy: .public)")
      } else {
        Logger.database.warning("Track session not found for metadata update: \(id, privacy: .public)")
      }
    }
  }
  
  /// Fetches all track points for a given session.
  /// - Parameter sessionID: The unique identifier of the track session.
  /// - Returns: An array of `TrackPoint`.
  public func fetchTrackPoints(for sessionID: String) async throws -> [TrackPoint] {
    try await databaseManager.reader.read { db in
      let records = try TrackPointRecord
        .filter(TrackPointRecord.Columns.sessionID == sessionID)
        .order(TrackPointRecord.Columns.timestamp_unix.asc)
        .fetchAll(db)
      return records.map { $0.domainModel }
    }
  }

  /// Streams track coordinates directly from SQLite and decimates them on the fly, avoiding
  /// materializing full `[TrackPoint]` arrays in RAM for multi-week offshore passages.
  /// Always retains the exact first and last coordinate of every segment.
  /// - Parameters:
  ///   - sessionID: The unique identifier of the track session.
  ///   - maxPointCount: Target maximum number of sampled points before stride decimation kicks in.
  /// - Returns: A `TrackGeometry` containing at least one valid segment (≥ 2 coordinates), or `nil`.
  public func fetchTrackGeometry(
    for sessionID: String,
    maxPointCount: Int = TrackGeometryBuilder.defaultMaxPointCount
  ) async throws -> TrackGeometry? {
    try await databaseManager.reader.read { db in
      let totalCount = try TrackPointRecord
        .filter(TrackPointRecord.Columns.sessionID == sessionID)
        .fetchCount(db)
      guard totalCount >= 2 else { return nil }

      // Read only the three geometric columns in composite-index order (sessionID, segmentIndex, timestamp_unix)
      // through a reusable GRDB Row cursor so peak memory stays bounded by maxPointCount (~160 KB).
      let request = TrackPointRecord
        .select(
          TrackPointRecord.Columns.segmentIndex,
          TrackPointRecord.Columns.latitude_deg,
          TrackPointRecord.Columns.longitude_deg
        )
        .filter(TrackPointRecord.Columns.sessionID == sessionID)
        .order(
          TrackPointRecord.Columns.segmentIndex.asc,
          TrackPointRecord.Columns.timestamp_unix.asc
        )
      let cursor = try Row.fetchCursor(db, request)

      var builder = TrackGeometryBuilder.StreamingBuilder(
        totalPointCount: totalCount,
        maxPointCount: maxPointCount
      )
      while let row = try cursor.next() {
        let segmentIndex: Int = row[0]
        let latitude: CLLocationDegrees = row[1]
        let longitude: CLLocationDegrees = row[2]
        builder.append(
          segmentIndex: segmentIndex,
          coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
      }
      return builder.finish()
    }
  }
  
  /// Exports a track session to a GPX file, providing an `AsyncThrowingStream<Double, Error>` for real-time progress.
  /// - Parameters:
  ///   - id: The unique identifier of the track session.
  ///   - url: The destination file URL.
  /// - Returns: An `AsyncThrowingStream<Double, Error>` emitting normalized progress (0.0 to 1.0).
  public func exportSession(id: String, to url: URL) -> AsyncThrowingStream<Double, Error> {
    AsyncThrowingStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        do {
          _ = try await self.databaseManager.reader.read { db in
            let sessionName = try TrackSessionRecord.fetchOne(db, key: id)?.name
            let totalCount = try TrackPointRecord
              .filter(TrackPointRecord.Columns.sessionID == id)
              .fetchCount(db)
            let request = TrackPointRecord
              .filter(TrackPointRecord.Columns.sessionID == id)
              .order(
                TrackPointRecord.Columns.segmentIndex.asc,
                TrackPointRecord.Columns.timestamp_unix.asc
              )
            let cursor = try request.fetchCursor(db)

            return try GPXExportService.export(
              sessionID: id,
              sessionName: sessionName,
              cursor: cursor,
              totalCount: totalCount,
              to: url,
              onProgress: { progress in
                continuation.yield(progress)
              }
            )
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }

      continuation.onTermination = { @Sendable _ in
        task.cancel()
      }
    }
  }
}

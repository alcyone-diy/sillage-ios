//
//  TrackPersistenceWriter.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import GRDB

/// A dedicated writer that handles high-frequency track point buffering and asynchronous database writes,
/// ensuring the Main Thread is never blocked during persistence operations.
public final class TrackPersistenceWriter: Sendable {
  private let databaseManager: DatabaseManager
  private enum Action: Sendable {
    case insertSession(TrackSessionRecord)
    case appendPoint(TrackPointRecord)
    case flush(telemetryUpdate: TrackTelemetryUpdate?, onCompletion: (@Sendable () -> Void)?)
    case finish(onCompletion: @Sendable () -> Void)
  }
  
  private let continuation: AsyncStream<Action>.Continuation
  private let persistenceTask: Task<Void, Never>
  
  public init(databaseManager: DatabaseManager) {
    self.databaseManager = databaseManager
    
    let (stream, continuation) = AsyncStream.makeStream(of: Action.self)
    self.continuation = continuation
    
    self.persistenceTask = Task.detached(priority: .userInitiated) { [databaseManager] in
      var buffer: [TrackPointRecord] = []
      
      for await action in stream {
        do {
          switch action {
          case .insertSession(let session):
            try await databaseManager.writer.write { db in
              try session.insert(db)
            }
            
          case .appendPoint(let point):
            buffer.append(point)
            
          case .flush(let telemetryUpdate, let onCompletion):
            defer { onCompletion?() }
            if !buffer.isEmpty || telemetryUpdate != nil {
              let batch = buffer
              // Taken out of the buffer before writing: a batch that keeps failing (one bad point) must not be
              // retried on every flush and block every later point.
              buffer.removeAll()
              await Self.write(batch, telemetryUpdate: telemetryUpdate, using: databaseManager)
            }
            
          case .finish(let onCompletion):
            defer { onCompletion() }
            if !buffer.isEmpty {
              let batch = buffer
              buffer.removeAll()
              await Self.write(batch, telemetryUpdate: nil, using: databaseManager)
            }
          }
        } catch {
          Logger.database.error("TrackPersistenceWriter failed to execute database action: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }
  
  deinit {
    continuation.finish()
  }

  /// Writes `batch` and `telemetryUpdate` in one transaction (atomic, single fsync) on the nominal path.
  /// If that fails, falls back to one write per point then a separate telemetry write, so only the offending
  /// points are lost instead of the whole batch.
  private static func write(
    _ batch: [TrackPointRecord],
    telemetryUpdate: TrackTelemetryUpdate?,
    using databaseManager: DatabaseManager
  ) async {
    guard !batch.isEmpty || telemetryUpdate != nil else { return }
    do {
      try await databaseManager.writer.write { db in
        try batch.forEach { try $0.insert(db) }
        if let telemetryUpdate {
          try apply(telemetryUpdate, in: db)
        }
      }
      return
    } catch {
      if batch.isEmpty {
        Logger.database.error("TrackPersistenceWriter telemetry-only write failed, retrying once: \(error.localizedDescription, privacy: .public)")
      } else {
        Logger.database.error("TrackPersistenceWriter batch of \(batch.count, privacy: .public) points failed, retrying one by one: \(error.localizedDescription, privacy: .public)")
      }
    }

    var droppedCount = 0
    for point in batch {
      do {
        try await databaseManager.writer.write { db in
          try point.insert(db)
        }
      } catch {
        droppedCount += 1
      }
    }
    if droppedCount > 0 {
      Logger.database.error("TrackPersistenceWriter dropped \(droppedCount, privacy: .public) unwritable track points.")
    }

    if let telemetryUpdate {
      do {
        try await databaseManager.writer.write { db in
          try apply(telemetryUpdate, in: db)
        }
      } catch {
        Logger.database.error("TrackPersistenceWriter failed to update session telemetry: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private static func apply(_ update: TrackTelemetryUpdate, in db: Database) throws {
    try TrackSessionRecord
      .filter(TrackSessionRecord.Columns.id == update.id)
      .updateAll(db, [
        TrackSessionRecord.Columns.endTimestamp_unix.set(to: update.endTimestamp_unix),
        TrackSessionRecord.Columns.totalDuration_s.set(to: update.totalDuration_s),
        TrackSessionRecord.Columns.totalDistanceOverGround_m.set(to: update.totalDistanceOverGround_m),
        TrackSessionRecord.Columns.southLatitude_deg.set(to: update.southLatitude_deg),
        TrackSessionRecord.Columns.northLatitude_deg.set(to: update.northLatitude_deg),
        TrackSessionRecord.Columns.westLongitude_deg.set(to: update.westLongitude_deg),
        TrackSessionRecord.Columns.eastLongitude_deg.set(to: update.eastLongitude_deg),
        TrackSessionRecord.Columns.maxSpeedOverGround_mps.set(to: update.maxSpeedOverGround_mps),
        TrackSessionRecord.Columns.segmentCount.set(to: update.segmentCount),
        TrackSessionRecord.Columns.totalPointCount.set(to: update.totalPointCount)
      ])
  }
  
  public func insertSession(_ session: TrackSessionRecord) {
    continuation.yield(.insertSession(session))
  }
  
  public func appendPoint(_ point: TrackPointRecord) {
    continuation.yield(.appendPoint(point))
  }
  
  /// Asynchronously waits for the buffer to be flushed to the database.
  public func flush(telemetryUpdate: TrackTelemetryUpdate?) async {
    await withCheckedContinuation { checkedContinuation in
      let result = continuation.yield(.flush(telemetryUpdate: telemetryUpdate, onCompletion: {
        checkedContinuation.resume()
      }))
      
      switch result {
      case .enqueued:
        break // The background task will call onCompletion
      case .dropped, .terminated:
        checkedContinuation.resume()
      @unknown default:
        checkedContinuation.resume()
      }
    }
  }
  
  /// Fire-and-forget flush.
  public func flushAsync(telemetryUpdate: TrackTelemetryUpdate?) {
    continuation.yield(.flush(telemetryUpdate: telemetryUpdate, onCompletion: nil))
  }
  
  public func finish() async {
    await withCheckedContinuation { checkedContinuation in
      let result = continuation.yield(.finish(onCompletion: {
        checkedContinuation.resume()
      }))
      
      switch result {
      case .enqueued:
        break // The background task will call onCompletion
      case .dropped, .terminated:
        checkedContinuation.resume()
      @unknown default:
        checkedContinuation.resume()
      }
    }
    continuation.finish()
    _ = await persistenceTask.value
  }
}

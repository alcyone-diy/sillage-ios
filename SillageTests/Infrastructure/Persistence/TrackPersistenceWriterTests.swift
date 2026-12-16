//
//  TrackPersistenceWriterTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import GRDB
import CoreLocation
@testable import Sillage

@Suite("Track Persistence Writer Tests")
struct TrackPersistenceWriterTests {

  private func makePoint(id: Int64?, sessionID: String, offset: TimeInterval) -> TrackPointRecord {
    TrackPointRecord(
      id: id,
      sessionID: sessionID,
      timestamp: Date(timeIntervalSince1970: 1_000_000 + offset),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0 + offset * 0.0001),
      horizontalAccuracy: Measurement(value: 5, unit: .meters)
    )
  }

  private func makeUpdate(sessionID: String, pointCount: Int) -> TrackTelemetryUpdate {
    TrackTelemetryUpdate(
      id: sessionID,
      endTimestamp_unix: 1_000_100,
      totalDuration_s: 100,
      totalDistanceOverGround_m: 50,
      southLatitude_deg: 45.0,
      northLatitude_deg: 45.0,
      westLongitude_deg: -1.0,
      eastLongitude_deg: -0.99,
      maxSpeedOverGround_mps: 2,
      segmentCount: 1,
      totalPointCount: pointCount
    )
  }

  @Test("A poison point loses only itself and does not block later flushes")
  func poisonPointDoesNotBlockLaterFlushes() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let sessionID = "session-poison"
    let writer = TrackPersistenceWriter(databaseManager: dbManager)

    writer.insertSession(TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 1_000_000)))
    writer.appendPoint(makePoint(id: 1, sessionID: sessionID, offset: 0))
    await writer.flush(telemetryUpdate: nil)

    // Duplicated primary key: the combined transaction fails and falls back to per-point writes.
    writer.appendPoint(makePoint(id: nil, sessionID: sessionID, offset: 1))
    writer.appendPoint(makePoint(id: 1, sessionID: sessionID, offset: 2))
    writer.appendPoint(makePoint(id: nil, sessionID: sessionID, offset: 3))
    await writer.flush(telemetryUpdate: makeUpdate(sessionID: sessionID, pointCount: 3))

    // A later flush must not retry the poison batch.
    writer.appendPoint(makePoint(id: nil, sessionID: sessionID, offset: 4))
    await writer.flush(telemetryUpdate: nil)

    let (pointCount, storedTotal) = try await dbManager.reader.read { db in
      (
        try TrackPointRecord.filter(Column("sessionID") == sessionID).fetchCount(db),
        try TrackSessionRecord.fetchOne(db, key: sessionID)?.totalPointCount
      )
    }
    #expect(pointCount == 4)
    #expect(storedTotal == 3)
  }

  @Test("Nominal flush writes points and telemetry")
  func nominalFlushWritesPointsAndTelemetry() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let sessionID = "session-nominal"
    let writer = TrackPersistenceWriter(databaseManager: dbManager)

    writer.insertSession(TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 1_000_000)))
    writer.appendPoint(makePoint(id: nil, sessionID: sessionID, offset: 0))
    writer.appendPoint(makePoint(id: nil, sessionID: sessionID, offset: 1))
    await writer.flush(telemetryUpdate: makeUpdate(sessionID: sessionID, pointCount: 2))

    let (pointCount, storedTotal) = try await dbManager.reader.read { db in
      (
        try TrackPointRecord.filter(Column("sessionID") == sessionID).fetchCount(db),
        try TrackSessionRecord.fetchOne(db, key: sessionID)?.totalPointCount
      )
    }
    #expect(pointCount == 2)
    #expect(storedTotal == 2)
  }
}

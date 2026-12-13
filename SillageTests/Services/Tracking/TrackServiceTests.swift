//
//  TrackServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import CoreLocation
import Foundation
import GRDB
@testable import Sillage

@MainActor
@Suite("Track Service and ViewModel Deletion Tests")
struct TrackServiceTests {
  
  // MARK: - Mocks
  
  class MockBackgroundLocationToken: BackgroundLocationToken {
    func invalidate() {}
  }
  
  @MainActor
  class MockPositioningService: PositioningService, Sendable {
    let (locationUpdates, locationContinuation) = AsyncStream.makeStream(of: PositioningState.self)
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 5, unit: .meters))
    let (authorizationStatusStream, authContinuation) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
    
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .notDetermined
    
    var lastKnownLocation: NavigationFix?
    func requestAuthorization() {}
    private final class MockLocationUpdateToken: LocationUpdateToken {
      func invalidate() {}
    }
    func requestLocationUpdates() -> any LocationUpdateToken {
      return MockLocationUpdateToken()
    }
    func requestBackgroundLocation() -> any BackgroundLocationToken {
      return MockBackgroundLocationToken()
    }
    
    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {}
    func removeDistanceFilter(for identifier: String) {}
    
    func emit(fix: NavigationFix) {
      locationContinuation.yield(.active(fix))
    }
  }

  
  // MARK: - Helpers
  
  func makeDatabaseManager() throws -> DatabaseManager {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let uniqueDBURL = tempDir.appendingPathComponent("test_db_\(UUID().uuidString).sqlite")
    return try DatabaseManager(url: uniqueDBURL)
  }
  
  // MARK: - Tests
  
  @Test("Delete session deletes session and cascadingly deletes its points")
  func testDeleteSessionCascades() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    
    let sessionID = "session-to-delete"
    let session = TrackSessionRecord(id: sessionID, startTime: Date())
    
    let point = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: Date(),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
    
    try await dbManager.write { db in
      try session.insert(db)
      try point.insert(db)
    }
    
    // Verify they exist
    let sessionExistsBefore = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: sessionID)
    }
    let totalPointCountBefore = try await dbManager.reader.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_point WHERE sessionID = ?", arguments: [sessionID]) ?? 0
    }
    #expect(sessionExistsBefore)
    #expect(totalPointCountBefore == 1)
    
    // Perform deletion
    try await trackService.deleteSession(id: sessionID)
    
    // Verify they are deleted
    let sessionExistsAfter = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: sessionID)
    }
    let totalPointCountAfter = try await dbManager.reader.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_point WHERE sessionID = ?", arguments: [sessionID]) ?? 0
    }
    #expect(!sessionExistsAfter)
    #expect(totalPointCountAfter == 0)
  }
  
  @Test("Delete non-existent session does not throw")
  func testDeleteNonExistentSession() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    
    // Should not throw
    try await trackService.deleteSession(id: "non-existent-id")
  }
  
  @Test("ViewModel delete session succeeds when session is not active")
  @MainActor
  func testViewModelDeleteSessionSucceeds() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let recordingService = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    let sessionID = "session-to-delete-vm"
    let session = TrackSessionRecord(id: sessionID, startTime: Date())
    try await dbManager.write { db in
      try session.insert(db)
    }
    
    let viewModel = TrackDetailViewModel(
      sessionID: sessionID,
      trackService: trackService,
      trackRecordingService: recordingService
    )
    
    // Deletion should succeed because recordingService is idle (no active recording)
    do {
      try await viewModel.deleteSession()
    } catch {
      Issue.record("Expected deleteSession to succeed, but threw error: \(error)")
    }
    
    // Verify it is gone
    let sessionExists = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: sessionID)
    }
    #expect(!sessionExists)
  }
  
  @Test("ViewModel delete session throws error when session is active")
  @MainActor
  func testViewModelDeleteSessionFailsForActive() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let recordingService = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    // Start recording so we have an active session
    recordingService.startRecording()
    // Emit a fix to transition state to .recording and generate sessionID
    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockPositioning.emit(fix: fix)
    
    // Wait for the state to update to recording
    try await waitUntil { recordingService.state == .recording }
    
    #expect(recordingService.state == .recording)
    guard let activeSessionID = mockPreferences.activeTrackSessionID else {
      Issue.record("Active session ID was not generated")
      return
    }
    
    // Flush recording state to database so it exists before the VM deletes it
    await recordingService.emergencyFlushAsync()
    
    let viewModel = TrackDetailViewModel(
      sessionID: activeSessionID,
      trackService: trackService,
      trackRecordingService: recordingService
    )
    
    // Try to delete the active session
    do {
      try await viewModel.deleteSession()
      Issue.record("Expected deleteSession to throw an error for active session")
    } catch let error as TrackDeletionError {
      #expect(error == .activeSession)
    } catch {
      Issue.record("Expected TrackDeletionError.activeSession, but got \(error)")
    }
    
    // Verify it is NOT deleted from DB (should still exist)
    let sessionExists = try await dbManager.reader.read { db in
      try TrackSessionRecord.exists(db, key: activeSessionID)
    }
    #expect(sessionExists)
  }
  
  @Test("updateSession modifies metadata without overwriting background telemetry updates (Partial Update)")
  func testUpdateSessionPreventsLostUpdate() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    
    let sessionID = "session-lost-update-test"
    
    // 1. Initial session creation (e.g., at the start of the track)
    let session = TrackSessionRecord(
      id: sessionID,
      startTime: Date()
    )
    
    try await dbManager.write { db in
      try session.insert(db)
      // Simulating a starting value for distance (e.g., 10 nautical miles)
      // Using a raw query to simulate the initial state on the SQLite side.
      try db.execute(sql: "UPDATE track_session SET totalDistanceOverGround_m = 18520 WHERE id = ?", arguments: [sessionID])
    }
    
    // 2. BACKGROUND GPS SIMULATION:
    // TrackRecordingService updates the distance in the database (e.g., changes to 15 nautical miles)
    try await dbManager.write { db in
      try db.execute(sql: "UPDATE track_session SET totalDistanceOverGround_m = 27780 WHERE id = ?", arguments: [sessionID])
    }
    
    // 3. UI ACTION:
    // The user renames the track while the boat is sailing.
    try await trackService.updateSession(id: sessionID, name: "Crossing to Re", description: "Good weather")
    
    // 4. VERIFICATION: The source of truth audit
    let updatedSession = try await dbManager.reader.read { db in
      try TrackSessionRecord.fetchOne(db, key: sessionID)
    }
    
    // Ensure metadata has been successfully updated
    #expect(updatedSession?.name == "Crossing to Re")
    #expect(updatedSession?.description == "Good weather")
    
    // CRITICAL: Ensure the GPS telemetry from step 2 was NOT overwritten
    // by the UI action in step 3. The distance must be 27780, not 18520.
    // (Adjust the distance verification according to your TrackSessionRecord implementation)
    let currentDistance = try #require(updatedSession).totalDistanceOverGround_m // Example property name
    #expect(currentDistance == 27780.0)
  }
  
  @Test("exportSession stream emits progress updates and generates valid GPX file")
  func testExportSessionStreamEmitsProgressAndCreatesGPX() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session-export-stream-test"
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "Stream Export Test"

    try await dbManager.write { [session] db in
      try session.insert(db)
      // Insert 1200 points to trigger intermediate throttled progress updates (every 500 points)
      for i in 0..<1200 {
        let point = TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date().addingTimeInterval(Double(i)),
          segmentIndex: 0,
          coordinate: CLLocationCoordinate2D(latitude: 46.15 + Double(i) * 0.0001, longitude: -1.15 + Double(i) * 0.0001),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        )
        try point.insert(db)
      }
    }

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test_export_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    var progressUpdates: [Double] = []
    for try await progress in trackService.exportSession(id: sessionID, to: tempURL) {
      progressUpdates.append(progress)
    }

    #expect(!progressUpdates.isEmpty)
    #expect(progressUpdates.last == 1.0)
    #expect(FileManager.default.fileExists(atPath: tempURL.path))

    let content = try String(contentsOf: tempURL, encoding: .utf8)
    #expect(content.contains("<gpx version=\"1.1\""))
    #expect(content.contains("<name>Stream Export Test</name>"))
    #expect(content.contains("<trkpt lat=\"46.150000\" lon=\"-1.150000\">"))
  }

  @Test("exportSession splits multiple segments into separate trkseg tags and escapes sessionID")
  func testExportSessionMultipleSegmentsAndEscapedSessionID() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session<&>\"'1"
    let session = TrackSessionRecord(id: sessionID, startTime: Date())

    try await dbManager.write { [session] db in
      try session.insert(db)
      let p1 = TrackPointRecord(
        id: nil,
        sessionID: sessionID,
        timestamp: Date(timeIntervalSince1970: 1000),
        segmentIndex: 0,
        coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
      )
      let p2 = TrackPointRecord(
        id: nil,
        sessionID: sessionID,
        timestamp: Date(timeIntervalSince1970: 2000),
        segmentIndex: 1,
        coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.16),
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
      )
      try p1.insert(db)
      try p2.insert(db)
    }

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test_export_segments_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    for try await _ in trackService.exportSession(id: sessionID, to: tempURL) {}

    let content = try String(contentsOf: tempURL, encoding: .utf8)
    #expect(content.contains("<desc>Session ID: session&lt;&amp;&gt;&quot;&apos;1</desc>"))
    #expect(content.contains("</trkseg>\n          <trkseg>"))
  }

  @Test("exportSession cancellation stops export and cleans up temporary file")
  func testExportSessionCancellationCleansUpFileAndThrows() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session-export-cancel-test"
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "Cancel Export Test"

    try await dbManager.write { [session] db in
      try session.insert(db)
      for i in 0..<3000 {
        let point = TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date().addingTimeInterval(Double(i)),
          segmentIndex: 0,
          coordinate: CLLocationCoordinate2D(latitude: 46.0 + Double(i) * 0.0001, longitude: -1.0),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        )
        try point.insert(db)
      }
    }

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test_cancel_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let exportTask = Task {
      for try await _ in trackService.exportSession(id: sessionID, to: tempURL) {
        // Cancel as soon as we start receiving progress
        throw CancellationError()
      }
    }

    do {
      try await exportTask.value
      Issue.record("Expected cancellation error")
    } catch is CancellationError {
      // Expected
    }

    // Wait for background task cleanup to complete
    try await waitUntil { !FileManager.default.fileExists(atPath: tempURL.path) }

    // Verify temporary file was deleted
    #expect(!FileManager.default.fileExists(atPath: tempURL.path))
  }

  @Test("TrackDetailViewModel startExport completes and sets shareItem")
  @MainActor
  func testViewModelStartExportCompletesAndSetsShareItem() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let recordingService = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )

    let sessionID = "session-vm-export-test"
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "VM Export Test"

    try await dbManager.write { [session] db in
      try session.insert(db)
      for i in 0..<100 {
        let point = TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date().addingTimeInterval(Double(i)),
          segmentIndex: 0,
          coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        )
        try point.insert(db)
      }
    }

    let viewModel = TrackDetailViewModel(
      sessionID: sessionID,
      trackService: trackService,
      trackRecordingService: recordingService
    )

    viewModel.startExport()
    #expect(viewModel.isExporting)

    try await waitUntil { !viewModel.isExporting && viewModel.shareItem != nil }

    #expect(viewModel.exportProgress == 1.0)
    #expect(viewModel.shareItem != nil)
    if let fileURL = viewModel.shareItem?.fileURL {
      #expect(FileManager.default.fileExists(atPath: fileURL.path))
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  @Test("TrackDetailViewModel cancelExport immediately aborts export")
  @MainActor
  func testViewModelCancelExportAbortsExport() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let recordingService = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )

    let sessionID = "session-vm-cancel-test"
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "VM Cancel Test"

    try await dbManager.write { [session] db in
      try session.insert(db)
      for i in 0..<3000 {
        let point = TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date().addingTimeInterval(Double(i)),
          segmentIndex: 0,
          coordinate: CLLocationCoordinate2D(latitude: 46.0 + Double(i) * 0.0001, longitude: -1.0),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        )
        try point.insert(db)
      }
    }

    let viewModel = TrackDetailViewModel(
      sessionID: sessionID,
      trackService: trackService,
      trackRecordingService: recordingService
    )

    viewModel.startExport()
    #expect(viewModel.isExporting)

    viewModel.cancelExport()
    #expect(!viewModel.isExporting)
    #expect(viewModel.shareItem == nil)
  }

  @Test("observeTrackSessions emits initial and updated sessions as AsyncStream")
  func testObserveTrackSessionsStream() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session-stream-observe-test"
    let session = TrackSessionRecord(id: sessionID, startTime: Date())

    let stream = trackService.observeTrackSessions()
    var iterator = stream.makeAsyncIterator()

    // 1. Initial emission should be empty
    let initial = await iterator.next()
    #expect(initial?.isEmpty == true)

    // 2. Insert session
    try await dbManager.write { db in
      try session.insert(db)
    }

    // 3. Next emission should contain the inserted session
    let updated = await iterator.next()
    #expect(updated?.count == 1)
    #expect(updated?.first?.id == sessionID)
  }

  @Test("observeTrackSession emits session updates as AsyncStream")
  func testObserveTrackSessionStream() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session-single-stream-test"
    var initialRecord = TrackSessionRecord(id: sessionID, startTime: Date())
    initialRecord.name = "First Name"
    let sessionToInsert = initialRecord

    let stream = trackService.observeTrackSession(id: sessionID)
    var iterator = stream.makeAsyncIterator()

    // 1. Initial emission when non-existent should be nil
    let initial = await iterator.next()
    #expect(initial == nil || initial! == nil)

    // 2. Insert session
    try await dbManager.write { db in
      try sessionToInsert.insert(db)
    }

    // 3. Next emission should contain the session with name
    let inserted = await iterator.next()
    #expect(inserted??.name == "First Name")

    // 4. Update session
    try await trackService.updateSession(id: sessionID, name: "Second Name", description: nil)

    // 5. Next emission should reflect updated name
    let modified = await iterator.next()
    #expect(modified??.name == "Second Name")
  }
}


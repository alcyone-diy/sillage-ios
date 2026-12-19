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

  /// Seeds a session with `pointCount` track points for export tests.
  private func seedExportSession(_ dbManager: DatabaseManager, sessionID: String, pointCount: Int) async throws {
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "Export \(sessionID)"
    try await dbManager.write { [session] db in
      try session.insert(db)
      for i in 0..<pointCount {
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
  }

  @Test("exportSession abandoned by its consumer never leaves a truncated GPX file")
  func testExportSessionCancellationNeverLeavesTruncatedFile() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "session-export-cancel-test"
    try await seedExportSession(dbManager, sessionID: sessionID, pointCount: 3_000)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test_cancel_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let stream = trackService.exportSession(id: sessionID, to: tempURL)
    let exportTask = Task.detached {
      for try await _ in stream {
        // Abandon the export as soon as progress starts.
        throw CancellationError()
      }
    }
    await #expect(throws: CancellationError.self) { try await exportTask.value }

    // Why not "the file is deleted": the export runs on its own database executor and may legitimately finish
    // before the consumer's cancellation reaches it (it did under parallel test load). The safety property that
    // holds in every interleaving is that no truncated GPX is left behind: deleted, or complete.
    try await waitUntil { Self.isAbsentOrCompleteGPX(at: tempURL) }
    #expect(Self.isAbsentOrCompleteGPX(at: tempURL))
  }

  @Test("GPX export cancelled mid-way deletes its partial file and throws CancellationError")
  func testGPXExportCancelledMidWayDeletesPartialFile() async throws {
    let dbManager = try makeDatabaseManager()
    let sessionID = "session-export-midway-cancel"
    try await seedExportSession(dbManager, sessionID: sessionID, pointCount: 3_000)
    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test_midway_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    // Run in a dedicated task: cancelling the test's own task would make Swift Testing skip the test.
    let exportTask = Task {
      try await dbManager.reader.read { db in
        let cursor = try TrackPointRecord
          .filter(TrackPointRecord.Columns.sessionID == sessionID)
          .order(TrackPointRecord.Columns.timestamp_unix.asc)
          .fetchCursor(db)
        return try GPXExportService.export(
          sessionID: sessionID,
          sessionName: nil,
          cursor: cursor,
          totalCount: 3_000,
          to: tempURL,
          // Deterministic mid-way cancellation: the first progress report cancels the running task, so the
          // next loop iteration must abort after part of the file has been written.
          onProgress: { _ in withUnsafeCurrentTask { $0?.cancel() } }
        )
      }
    }
    await #expect(throws: CancellationError.self) { _ = try await exportTask.value }
    #expect(!FileManager.default.fileExists(atPath: tempURL.path))
  }

  /// `true` when no file exists at `url`, or when it holds a complete GPX document.
  private static func isAbsentOrCompleteGPX(at url: URL) -> Bool {
    guard FileManager.default.fileExists(atPath: url.path) else { return true }
    guard let content = try? String(contentsOf: url, encoding: .utf8) else { return false }
    return content.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</gpx>")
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

  /// Builds a `TrackDetailViewModel` over a session seeded with `pointCount` track points.
  private func makeExportViewModel(sessionID: String, pointCount: Int) async throws -> TrackDetailViewModel {
    let dbManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let recordingService = TrackRecordingService(
      positioningService: MockPositioningService(),
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    var session = TrackSessionRecord(id: sessionID, startTime: Date())
    session.name = "Export \(sessionID)"
    try await dbManager.write { [session] db in
      try session.insert(db)
      for i in 0..<pointCount {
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
    return TrackDetailViewModel(
      sessionID: sessionID,
      trackService: TrackService(databaseManager: dbManager),
      trackRecordingService: recordingService
    )
  }

  @Test("A cancelled export waking up late never overwrites the state of the export started after it")
  func testSupersededExportDoesNotOverwriteNewExport() async throws {
    // Enough points that the second export is normally still streaming when the first task ends.
    let viewModel = try await makeExportViewModel(sessionID: "session-vm-export-race", pointCount: 5_000)

    viewModel.startExport()
    let supersededTask = try #require(viewModel.exportTask)
    viewModel.cancelExport()
    viewModel.startExport()
    let currentTask = try #require(viewModel.exportTask)

    // Whatever the interleaving, the superseded task's cleanup must leave the new export untouched:
    // - if it ends first, the new export is still running, or has fully completed. A cancelled export must
    //   never publish its own (empty) file as a share item while the new export is mid-way.
    _ = await supersededTask.result
    #expect(viewModel.isExporting || (viewModel.shareItem != nil && viewModel.exportProgress == 1.0))
    // - if it ends last, it must not reset the completed export's progress.
    _ = await currentTask.result
    #expect(!viewModel.isExporting)
    #expect(viewModel.exportProgress == 1.0)
    #expect(viewModel.exportError == nil)
    let shareItem = try #require(viewModel.shareItem)
    #expect(FileManager.default.fileExists(atPath: shareItem.fileURL.path))
    try? FileManager.default.removeItem(at: shareItem.fileURL)
  }

  @Test("Releasing the ViewModel during an export frees it and cancels the export")
  func testReleasingViewModelDuringExportCancelsIt() async throws {
    // Enough points that the export is still streaming when the ViewModel is released. On a heavily loaded
    // machine the export may finish first: the test then passes without exercising the retention path,
    // but it can never fail on correct code.
    var viewModel: TrackDetailViewModel? = try await makeExportViewModel(
      sessionID: "session-vm-export-release",
      pointCount: 5_000
    )
    weak let weakViewModel = viewModel
    viewModel?.startExport()
    let exportTask = try #require(viewModel?.exportTask)
    try await waitUntil { (viewModel?.exportProgress ?? 0) > 0 }

    // Captured before release so a finished export under load does not leak its file in tmp/.
    let finishedFileURL = viewModel?.shareItem?.fileURL
    viewModel = nil

    #expect(weakViewModel == nil, "The export task must not retain the ViewModel while streaming")
    _ = await exportTask.result
    if let finishedFileURL {
      try? FileManager.default.removeItem(at: finishedFileURL)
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

  // MARK: - Streaming Track Geometry & GPX Export Parity

  @Test("fetchTrackGeometry returns nil for empty, single-point, and isolated single-point-segment tracks")
  func testFetchTrackGeometryReturnsNilForDegenerateTracks() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)

    let emptyID = "geometry-empty"
    let singleID = "geometry-single"
    let isolatedID = "geometry-isolated"

    try await dbManager.write { db in
      try TrackSessionRecord(id: emptyID, startTime: Date()).insert(db)
      try TrackSessionRecord(id: singleID, startTime: Date()).insert(db)
      try TrackSessionRecord(id: isolatedID, startTime: Date()).insert(db)

      try TrackPointRecord(
        id: nil,
        sessionID: singleID,
        timestamp: Date(timeIntervalSince1970: 1_000),
        segmentIndex: 0,
        coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: -1.1),
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
      ).insert(db)

      for seg in 0..<3 {
        try TrackPointRecord(
          id: nil,
          sessionID: isolatedID,
          timestamp: Date(timeIntervalSince1970: Double(1_000 + seg * 10)),
          segmentIndex: seg,
          coordinate: CLLocationCoordinate2D(latitude: 46.1 + Double(seg) * 0.1, longitude: -1.1),
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
      }
    }

    #expect(try await trackService.fetchTrackGeometry(for: emptyID) == nil)
    #expect(try await trackService.fetchTrackGeometry(for: singleID) == nil)
    #expect(try await trackService.fetchTrackGeometry(for: isolatedID) == nil)
  }

  @Test("fetchTrackGeometry streams and decimates multi-segment tracks while always preserving first and last point of every segment")
  func testFetchTrackGeometryPreservesFirstAndLastOfEverySegmentUnderDecimation() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "geometry-decimated-multiseg"

    // 4 segments total (103 points, maxPointCount = 10 -> stride = 10):
    // - Segment 0: 35 points (indices 0...34 -> end index 34 not divisible by 10)
    // - Segment 1: 1 isolated point (index 35 -> must be discarded without polluting bounds/antimeridian)
    // - Segment 2: 2 points (indices 36...37 -> neither divisible by 10, must still retain both endpoints)
    // - Segment 3: 65 points (indices 38...102 -> start 38 and end 102 not divisible by 10)
    let seg0Coords = (0..<35).map { i in
      CLLocationCoordinate2D(latitude: 46.0 + Double(i) * 0.001, longitude: -1.5 + Double(i) * 0.001)
    }
    let isolatedCoord = CLLocationCoordinate2D(latitude: -40.0, longitude: 179.0)
    let seg2Coords = [
      CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20),
      CLLocationCoordinate2D(latitude: 46.21, longitude: -1.19)
    ]
    let seg3Coords = (0..<65).map { i in
      CLLocationCoordinate2D(latitude: 46.30 + Double(i) * 0.001, longitude: -1.10 + Double(i) * 0.001)
    }

    try await dbManager.write { db in
      try TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 1_000)).insert(db)
      var t: TimeInterval = 1_000
      for coord in seg0Coords {
        try TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: t),
          segmentIndex: 0,
          coordinate: coord,
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
        t += 1
      }
      try TrackPointRecord(
        id: nil,
        sessionID: sessionID,
        timestamp: Date(timeIntervalSince1970: t),
        segmentIndex: 1,
        coordinate: isolatedCoord,
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
      ).insert(db)
      t += 1
      for coord in seg2Coords {
        try TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: t),
          segmentIndex: 2,
          coordinate: coord,
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
        t += 1
      }
      for coord in seg3Coords {
        try TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: t),
          segmentIndex: 3,
          coordinate: coord,
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
        t += 1
      }
    }

    let geometry = try #require(
      try await trackService.fetchTrackGeometry(for: sessionID, maxPointCount: 10)
    )

    // Segment 1 (isolated 1-point outlier) must be dropped, leaving segments 0, 2, 3.
    #expect(geometry.segments.count == 3)

    // Segment 0: indices 0, 10, 20, 30, 34 -> 5 points, exact first and last preserved.
    #expect(geometry.segments[0].count == 5)
    #expect(geometry.segments[0].first == seg0Coords.first)
    #expect(geometry.segments[0].last == seg0Coords.last)

    // Segment 2: indices 36, 37 -> both preserved even though stride = 10.
    #expect(geometry.segments[1] == seg2Coords)

    // Segment 3: indices 38, 40, 50, 60, 70, 80, 90, 100, 102 -> 9 points, exact first and last preserved.
    #expect(geometry.segments[2].count == 9)
    #expect(geometry.segments[2].first == seg3Coords.first)
    #expect(geometry.segments[2].last == seg3Coords.last)

    // Bounds must match the retained segments only (not polluted by isolated outlier at -40, 179).
    let bounds = try #require(geometry.bounds)
    #expect(bounds.southWest == seg0Coords.first)
    #expect(bounds.northEast == seg3Coords.last)
  }

  @Test("fetchTrackGeometry avoids duplicate segment endpoints when stride lands on segment end")
  func testFetchTrackGeometryNoDuplicateEndpointsWhenAlignedWithStride() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "geometry-stride-aligned"

    // 20 points total, maxPointCount = 4 -> stride = 5.
    // Segment 0: indices 0...10 (11 points -> 0, 5, 10: last index 10 is already on stride).
    // Segment 1: indices 11...19 (9 points -> 11, 15, 19).
    let sourceCoords = (0..<20).map { i in
      CLLocationCoordinate2D(latitude: 46.0 + Double(i) * 0.01, longitude: -1.0)
    }
    try await dbManager.write { db in
      try TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 1_000)).insert(db)
      for (i, coord) in sourceCoords.enumerated() {
        let segmentIndex = i <= 10 ? 0 : 1
        try TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: Double(1_000 + i)),
          segmentIndex: segmentIndex,
          coordinate: coord,
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
      }
    }

    let geometry = try #require(
      try await trackService.fetchTrackGeometry(for: sessionID, maxPointCount: 4)
    )

    #expect(geometry.segments.count == 2)
    #expect(geometry.segments[0] == [sourceCoords[0], sourceCoords[5], sourceCoords[10]])
    #expect(geometry.segments[1] == [sourceCoords[11], sourceCoords[15], sourceCoords[19]])
  }

  @Test("fetchTrackGeometry matches TrackGeometryBuilder.build when undecimated and handles anti-meridian")
  func testFetchTrackGeometryParityAndAntimeridian() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "geometry-antimeridian"

    try await dbManager.write { db in
      try TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: 1_000)).insert(db)
      let coords = [
        CLLocationCoordinate2D(latitude: -17.5, longitude: 179.0),
        CLLocationCoordinate2D(latitude: -17.8, longitude: 179.8),
        CLLocationCoordinate2D(latitude: -18.0, longitude: -179.5)
      ]
      for (idx, coord) in coords.enumerated() {
        try TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: Double(1_000 + idx * 10)),
          segmentIndex: 0,
          coordinate: coord,
          horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
        ).insert(db)
      }
    }

    let streamed = try await trackService.fetchTrackGeometry(for: sessionID)
    let fullPoints = try await trackService.fetchTrackPoints(for: sessionID)
    let built = TrackGeometryBuilder.build(from: fullPoints)

    #expect(streamed == built)
    #expect(streamed?.bounds == nil)
  }

  @Test("GPXExportService raw-column streaming produces byte-for-byte identical output to Measurement-based formatting across multiple buffer flushes")
  func testGPXExportServiceExactByteParityAcrossFlushes() async throws {
    let dbManager = try makeDatabaseManager()
    let trackService = TrackService(databaseManager: dbManager)
    let sessionID = "gpx-parity<&>1"
    let sessionName = "Passage \"Re\" & 'Oleron'"
    let baseTimestamp: Double = 1_700_000_000

    // 1,050 points across 2 segments exercises two 500-point buffer flushes + trailing flush,
    // plus every optional combination of SOG and COG and exact .xx5 knot rounding boundaries.
    let halfWayKnotBoundaries: [Double] = [0.005, 1.005, 5.125, 10.005, 12.345, 19.995]
    var records: [TrackPointRecord] = []
    records.reserveCapacity(1_050)
    for i in 0..<1_050 {
      let segmentIndex = i < 525 ? 0 : 1
      let sog: Measurement<UnitSpeed>?
      if i < halfWayKnotBoundaries.count {
        sog = Measurement(value: halfWayKnotBoundaries[i], unit: .knots).converted(to: .metersPerSecond)
      } else if i % 4 == 0 || i % 4 == 1 {
        sog = Measurement(value: Double(i % 25) * 0.43, unit: .metersPerSecond)
      } else {
        sog = nil
      }
      let cog: Measurement<UnitAngle>? = (i % 4 == 0 || i % 4 == 2)
        ? Measurement(value: Double((i * 17) % 360), unit: .degrees)
        : nil
      records.append(
        TrackPointRecord(
          id: nil,
          sessionID: sessionID,
          timestamp: Date(timeIntervalSince1970: baseTimestamp + Double(i)),
          segmentIndex: segmentIndex,
          coordinate: CLLocationCoordinate2D(
            latitude: 46.150000 + Double(i) * 0.000013,
            longitude: -1.150000 - Double(i) * 0.000017
          ),
          horizontalAccuracy: Measurement(value: 3.2 + Double(i % 7) * 0.5, unit: .meters),
          speedOverGround: sog,
          courseOverGround: cog
        )
      )
    }

    var session = TrackSessionRecord(id: sessionID, startTime: Date(timeIntervalSince1970: baseTimestamp))
    session.name = sessionName

    try await dbManager.write { [session, records] db in
      try session.insert(db)
      for record in records {
        try record.insert(db)
      }
    }

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("test_gpx_parity_\(UUID().uuidString).gpx")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    for try await _ in trackService.exportSession(id: sessionID, to: tempURL) {}
    let actualContent = try String(contentsOf: tempURL, encoding: .utf8)

    // Build expected reference GPX using TrackPoint domainModel + Measurement.converted(to:).
    let enUSLocale = Locale(identifier: "en_US")
    let isoFormatter = ISO8601DateFormatter()
    var expected = """
    <?xml version="1.0" encoding="UTF-8"?>
    <gpx version="1.1" creator="\(AppConstants.appName)" xmlns="http://www.topografix.com/GPX/1/1" xmlns:sillage="\(AppConstants.appURLString)/gpx">
      <trk>
        <name>\(sessionName.xmlEscaped)</name>
        <desc>Session ID: \(sessionID.xmlEscaped)</desc>
        <trkseg>
    """
    var activeSegment: Int?
    for record in records {
      let point = record.domainModel
      if let current = activeSegment, point.segmentIndex != current {
        expected += "\n          </trkseg>\n          <trkseg>"
      }
      activeSegment = point.segmentIndex
      let lat = String(format: "%.6f", locale: enUSLocale, point.coordinate.latitude)
      let lon = String(format: "%.6f", locale: enUSLocale, point.coordinate.longitude)
      let time = isoFormatter.string(from: point.timestamp)
      let acc = String(format: "%.1f", locale: enUSLocale, point.horizontalAccuracy.converted(to: .meters).value)
      expected += "\n      <trkpt lat=\"\(lat)\" lon=\"\(lon)\">"
      expected += "\n        <time>\(time)</time>"
      expected += "\n        <extensions>"
      expected += "\n          <sillage:accuracy unit=\"meter\">\(acc)</sillage:accuracy>"
      if let sog = point.speedOverGround {
        let sogStr = String(format: "%.2f", locale: enUSLocale, sog.converted(to: .knots).value)
        expected += "\n          <sillage:sog unit=\"knot\">\(sogStr)</sillage:sog>"
      }
      if let cog = point.courseOverGround {
        let cogStr = String(format: "%.1f", locale: enUSLocale, cog.converted(to: .degrees).value)
        expected += "\n          <sillage:cog unit=\"degree\">\(cogStr)</sillage:cog>"
      }
      expected += "\n        </extensions>"
      expected += "\n      </trkpt>"
    }
    expected += """

        </trkseg>
      </trk>
    </gpx>
    """

    #expect(actualContent == expected)
  }
}


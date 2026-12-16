//
//  TrackRecordingServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-24.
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
@Suite("Track Recording Service Tests")
struct TrackRecordingServiceTests {
  
  // MARK: - Mocks
  
  class MockBackgroundLocationToken: BackgroundLocationToken {
    let onInvalidate: (() -> Void)?
    init(onInvalidate: (() -> Void)? = nil) {
      self.onInvalidate = onInvalidate
    }
    func invalidate() {
      onInvalidate?()
    }
  }

  @MainActor
  class MockPositioningService: PositioningService, Sendable {
    let (locationUpdates, locationContinuation) = AsyncStream.makeStream(of: PositioningState.self)
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 5, unit: .meters))
    let (authorizationStatusStream, authContinuation) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
    
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .notDetermined
    
    var lastKnownLocation: NavigationFix?

    var requestAuthorizationCallCount = 0
    func requestAuthorization() {
      requestAuthorizationCallCount += 1
    }

    private final class MockLocationUpdateToken: LocationUpdateToken {
      let onInvalidate: () -> Void
      init(onInvalidate: @escaping () -> Void) {
        self.onInvalidate = onInvalidate
      }
      func invalidate() {
        onInvalidate()
      }
    }
    
    var requestLocationUpdatesCallCount = 0
    var locationUpdateTokenInvalidatedCount = 0
    func requestLocationUpdates() -> any LocationUpdateToken {
      requestLocationUpdatesCallCount += 1
      return MockLocationUpdateToken { [weak self] in
        self?.locationUpdateTokenInvalidatedCount += 1
      }
    }
    
    var requestedDistanceFilters: [String: PositioningDistanceFilter] = [:]
    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {
      requestedDistanceFilters[identifier] = filter
    }
    func removeDistanceFilter(for identifier: String) {
      requestedDistanceFilters.removeValue(forKey: identifier)
    }
    
    var requestBackgroundLocationCallCount = 0
    var backgroundLocationTokenInvalidatedCount = 0
    var lastToken: MockBackgroundLocationToken?
    func requestBackgroundLocation() -> any BackgroundLocationToken {
      requestBackgroundLocationCallCount += 1
      let token = MockBackgroundLocationToken { [weak self] in
        self?.backgroundLocationTokenInvalidatedCount += 1
      }
      lastToken = token
      return token
    }
    
    func emit(fix: NavigationFix) {
      locationContinuation.yield(.active(fix))
    }
    
    func emitDegraded(fix: NavigationFix) {
      locationContinuation.yield(.degraded(fix))
    }
    
    func emitLost(error: Error) {
      locationContinuation.yield(.lost(error))
    }
  }

  // MARK: - Helpers
  
  func makeDatabaseManager() throws -> DatabaseManager {
    return try DatabaseManager.inMemory()
  }
  
  func createNavigationFix(
    latitude: CLLocationDegrees,
    longitude: CLLocationDegrees,
    speed: Double = 5,
    accuracy: Double = 5,
    timestamp: Date = Date()
  ) -> NavigationFix {
    return NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      horizontalAccuracy: Measurement(value: accuracy, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: speed, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  // MARK: - Tests


  @Test("Initial state is idle")
  @MainActor
  func testInitialState() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    #expect(service.state == .idle)
    #expect(service.trackPoints.isEmpty)
    #expect(service.telemetry.startTime == nil)
  }
  
  @Test("Start recording changes state to waitingForFix and requests background token")
  @MainActor
  func testStartRecording() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    
    #expect(service.state == .waitingForFix)
    #expect(mockPositioning.requestBackgroundLocationCallCount == 1)
    #expect(mockPreferences.activeTrackSessionID == nil) // No fix yet, so no ID saved
  }
  
  @Test("Receiving good fix transitions to recording state")
  @MainActor
  func testTransitionToRecordingOnFix() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    #expect(service.state == .waitingForFix)
    
    // Emit an active fix
    let activeFix = createNavigationFix(latitude: 45.0, longitude: -1.0)
    mockPositioning.emit(fix: activeFix)
    
    try await waitUntil { service.state == .recording && service.trackPoints.count == 1 }
    
    #expect(service.state == .recording)
    #expect(service.trackPoints.count == 1)
    #expect(mockPreferences.activeTrackSessionID != nil)
    #expect(service.telemetry.startTime == activeFix.timestamp)
    
    // Emit a degraded fix
    let degradedFix = createNavigationFix(latitude: 45.1, longitude: -1.1, accuracy: 50)
    mockPositioning.emitDegraded(fix: degradedFix)
    
    try await waitUntil { service.trackPoints.count == 2 }
    
    #expect(service.trackPoints.count == 2)
    let lastPoint = try #require(service.trackPoints.last)
    #expect(lastPoint.coordinate.latitude == 45.1)
    #expect(lastPoint.horizontalAccuracy.value == 50)
  }
  
  @Test("Poor accuracy fix is ignored")
  @MainActor
  func testPoorAccuracyFixIgnored() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    
    // Emit a poor fix
    let poorFix = createNavigationFix(latitude: 45.0, longitude: -1.0, accuracy: 100) // Assuming max horizontal accuracy < 100
    mockPositioning.emit(fix: poorFix)
    try await waitFor { service.state == .waitingForFix }
    
    #expect(service.state == .waitingForFix)
    #expect(service.trackPoints.isEmpty)
  }
  
  @Test("Pause recording")
  @MainActor
  func testPauseRecording() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    mockPositioning.emit(fix: createNavigationFix(latitude: 45.0, longitude: -1.0))
    try await waitUntil { service.state == .recording }
    
    #expect(service.state == .recording)
    
    service.pauseRecording()
    #expect(service.state == .paused)
  }
  
  @Test("Resume recording")
  @MainActor
  func testResumeRecording() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    mockPositioning.emit(fix: createNavigationFix(latitude: 45.0, longitude: -1.0))
    try await waitUntil { service.state == .recording }
    
    service.pauseRecording()
    #expect(service.state == .paused)
    
    let initialTokenCount = mockPositioning.requestBackgroundLocationCallCount
    
    service.resumeRecording()
    #expect(service.state == .waitingForFix)
    #expect(mockPositioning.requestBackgroundLocationCallCount == initialTokenCount + 1)
    // Unfiltered until the first fix so a stationary vessel still gets one (the return to 5 m on the first fix is
    // covered by `testTrackRecording_RestoresDistanceFilter_OnFirstFix`).
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == .unfiltered)
  }
  
  @Test("Stop recording without fix")
  @MainActor
  func testStopRecordingWithoutFix() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    #expect(service.state == .waitingForFix)
    
    do {
      _ = try await service.stopRecording()
      Issue.record("Expected abortedNoFix error to be thrown")
    } catch TrackRecordingService.TrackRecordingError.abortedNoFix {
      // Expected behavior
    } catch {
      Issue.record("Unexpected error thrown: \(error)")
    }
    #expect(service.state == .idle)
    #expect(service.trackPoints.isEmpty)
  }
  
  @Test("Stop recording with fix")
  @MainActor
  func testStopRecordingWithFix() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    mockPositioning.emit(fix: createNavigationFix(latitude: 45.0, longitude: -1.0))
    try await waitUntil { service.state == .recording }
    
    #expect(service.state == .recording)
    
    do {
      let sessionID = try await service.stopRecording()
      #expect(!sessionID.isEmpty)
    } catch {
      Issue.record("Expected successful stop but got error: \(error)")
    }
    
    #expect(service.state == .idle)
    #expect(service.trackPoints.isEmpty)
    #expect(mockPreferences.activeTrackSessionID == nil)
  }
  @Test("Coordinate precision is maintained as Double")
  @MainActor
  func testCoordinatePrecision() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    
    // A coordinate that would lose precision if cast to Float
    let highPrecisionLat: CLLocationDegrees = 45.12345678912345
    let highPrecisionLon: CLLocationDegrees = -1.98765432198765
    
    let fix = createNavigationFix(latitude: highPrecisionLat, longitude: highPrecisionLon)
    mockPositioning.emit(fix: fix)
    
    try await waitUntil { service.state == .recording && !service.trackPoints.isEmpty }
    
    let trackPoint = try #require(service.trackPoints.first)
    
    // Validate that the underlying Measurement value matches exactly the Double precision
    #expect(trackPoint.coordinate.latitude == highPrecisionLat)
    #expect(trackPoint.coordinate.longitude == highPrecisionLon)
  }
  
  @Test("Signal lost creates a new segment")
  @MainActor
  func testSignalLostCreatesNewSegment() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    
    service.startRecording()
    
    // Emit an active fix (segment 0)
    let fix1 = createNavigationFix(latitude: 45.0, longitude: -1.0)
    mockPositioning.emit(fix: fix1)
    
    try await waitUntil { service.state == .recording && service.trackPoints.count == 1 }
    
    // Verify first segment is 0
    #expect(service.trackPoints.last?.segmentIndex == 0)
    
    // Emit lost state
    struct DummyError: Error {}
    mockPositioning.emitLost(error: DummyError())
    
    try await waitUntil { service.state == .waitingForFix }
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == .unfiltered)
    
    // Emit another active fix
    let fix2 = createNavigationFix(latitude: 45.1, longitude: -1.1)
    mockPositioning.emit(fix: fix2)
    
    try await waitUntil { service.state == .recording && service.trackPoints.count == 2 }
    
    // Verify second segment is 1 (incremented)
    let lastPoint2 = try #require(service.trackPoints.last)
    #expect(lastPoint2.segmentIndex == 1)
    
    // The total distance should NOT include the artificial straight line between fix1 and fix2.
    // Because the segment was broken, distance should be 0.
    #expect(service.telemetry.totalDistanceOverGround?.value == 0)
  }

  // MARK: - Token and Filter Tests
  
  @Test("TrackRecording acquires UpdateToken and requests no distance filter while acquiring the first fix")
  func testTrackRecording_AcquiresUpdateToken_And_ForcesZeroFilter() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let mockMessages = MessageService()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: mockMessages
    )
    
    // Action
    service.startRecording()
    
    // Assertions
    #expect(mockPositioning.requestLocationUpdatesCallCount == 1)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == PositioningDistanceFilter.unfiltered)
  }
  
  @Test("TrackRecording restores distance filter to 5m on first valid fix")
  func testTrackRecording_RestoresDistanceFilter_OnFirstFix() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let mockMessages = MessageService()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: mockMessages
    )
    
    service.startRecording()
    #expect(service.state == .waitingForFix)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == PositioningDistanceFilter.unfiltered)
    
    // Action: Inject a valid fix
    let validFix = createNavigationFix(latitude: 45.0, longitude: -1.0)
    mockPositioning.emit(fix: validFix)
    
    // Wait for the async task to process the fix
    try await waitUntil { service.state == .recording }
    
    // Assertions
    #expect(service.state == .recording)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == .distance(Measurement(value: 5, unit: .meters)))
  }
  
  @Test("A stationary 1 Hz stream (unfiltered, e.g. anchor armed in parallel) does not saturate the track")
  func testTrackRecording_StationaryOneHzStream_DoesNotSaturateTrack() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()

    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )
    service.startRecording()

    let start = Date()
    mockPositioning.emit(fix: createNavigationFix(latitude: 45.0, longitude: -1.0, speed: 0, timestamp: start))
    try await waitUntil { service.trackPoints.count == 1 }

    // 30 identical-position fixes, one per second.
    for second in 1...30 {
      mockPositioning.emit(fix: createNavigationFix(
        latitude: 45.0,
        longitude: -1.0,
        speed: 0,
        timestamp: start.addingTimeInterval(Double(second))
      ))
    }

    // A 31st fix moved by ~22 m passes the distance filter. Fixes are processed in order, so once it is recorded
    // the 30 stationary ones before it were necessarily consumed and rejected (no timing assumption).
    mockPositioning.emit(fix: createNavigationFix(
      latitude: 45.0002,
      longitude: -1.0,
      speed: 0,
      timestamp: start.addingTimeInterval(31)
    ))
    try await waitUntil { service.trackPoints.count == 2 }

    // `TrackFilters` (min distance / min interval) discarded the stationary fixes before persistence.
    #expect(service.trackPoints.count == 2)
    #expect(service.state == .recording)
  }

  @Test("TrackRecording releases tokens on stop")
  func testTrackRecording_ReleasesTokens_OnStop() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let mockMessages = MessageService()
    
    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: mockMessages
    )
    
    service.startRecording()
    
    // Get into recording state
    let validFix = createNavigationFix(latitude: 45.0, longitude: -1.0)
    mockPositioning.emit(fix: validFix)
    try await waitUntil { service.state == .recording }
    
    // Action
    _ = try await service.stopRecording()
    
    // Assertions
    #expect(mockPositioning.locationUpdateTokenInvalidatedCount == 1)
    #expect(mockPositioning.backgroundLocationTokenInvalidatedCount == 1)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == nil)
  }

  @Test("TrackRecording recovery acquires both LocationUpdateToken and BackgroundLocationToken and releases both on stop")
  func testTrackRecording_RecoverRecording_AcquiresAndReleasesBothTokens() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()
    let mockMessages = MessageService()

    let sessionID = UUID().uuidString
    let startTime = Date().addingTimeInterval(-60)
    let sessionRecord = TrackSessionRecord(id: sessionID, startTime: startTime)
    let pointRecord = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: startTime,
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )

    try await databaseManager.writer.write { db in
      try sessionRecord.insert(db)
      try pointRecord.insert(db)
    }
    mockPreferences.saveActiveTrackSessionID(sessionID)

    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: mockMessages
    )

    await service.attemptRecoveryIfNeeded()

    #expect(service.state == .waitingForFix)
    #expect(mockPositioning.requestLocationUpdatesCallCount == 1)
    #expect(mockPositioning.requestBackgroundLocationCallCount == 1)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == .unfiltered)

    let resumedFix = createNavigationFix(latitude: 45.001, longitude: -1.001, timestamp: Date())
    mockPositioning.emit(fix: resumedFix)
    try await waitUntil { service.state == .recording }

    _ = try await service.stopRecording()

    #expect(mockPositioning.locationUpdateTokenInvalidatedCount == 1)
    #expect(mockPositioning.backgroundLocationTokenInvalidatedCount == 1)
    #expect(mockPositioning.requestedDistanceFilters["TrackRecording"] == nil)
  }

  @Test("Stop recording while paused finalizes session instead of throwing abortedNoFix")
  func testStopRecordingWhilePausedFinalizesSession() async throws {
    let dbManager = try makeDatabaseManager()
    let mockPositioning = MockPositioningService()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()

    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: dbManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )

    service.startRecording()
    let fixTime = Date(timeIntervalSince1970: 2000)
    mockPositioning.emit(fix: createNavigationFix(latitude: 45.0, longitude: -1.0, timestamp: fixTime))
    try await waitUntil { service.state == .recording }

    service.pauseRecording()
    #expect(service.state == .paused)

    await service.emergencyFlushAsync()
    let activeID = try #require(mockPreferences.activeTrackSessionID)
    let activeSessionWhilePaused = try await dbManager.reader.read { db in
      try TrackSessionRecord.fetchOne(db, key: activeID)?.toDomain()
    }
    #expect(activeSessionWhilePaused?.endTime == nil)

    let finalizedSessionID = try await service.stopRecording()
    #expect(!finalizedSessionID.isEmpty)
    #expect(service.state == .idle)
    #expect(mockPreferences.activeTrackSessionID == nil)

    let persistedSession = try await dbManager.reader.read { db in
      try TrackSessionRecord.fetchOne(db, key: finalizedSessionID)?.toDomain()
    }
    #expect(persistedSession?.endTime == fixTime)
  }

  @Test("Stop recording immediately after recovery before new fix finalizes session")
  func testStopRecordingImmediatelyAfterRecoveryFinalizesSession() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()

    let sessionID = UUID().uuidString
    let startTime = Date().addingTimeInterval(-120)
    let pointTime = Date().addingTimeInterval(-60)
    let sessionRecord = TrackSessionRecord(id: sessionID, startTime: startTime)
    let pointRecord = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: pointTime,
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )

    try await databaseManager.writer.write { db in
      try sessionRecord.insert(db)
      try pointRecord.insert(db)
    }
    mockPreferences.saveActiveTrackSessionID(sessionID)

    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )

    await service.attemptRecoveryIfNeeded()
    #expect(service.state == .waitingForFix)

    let finalizedID = try await service.stopRecording()
    #expect(finalizedID == sessionID)
    #expect(service.state == .idle)
    #expect(mockPreferences.activeTrackSessionID == nil)

    let persistedSession = try await databaseManager.reader.read { db in
      try TrackSessionRecord.fetchOne(db, key: sessionID)?.toDomain()
    }
    #expect(persistedSession?.endTime != nil)
  }

  @Test("Stop recording after recovering an empty session without points throws abortedNoFix and clears activeTrackSessionID")
  func testStopRecordingAfterRecoveringEmptySessionThrowsAbortedNoFixAndClearsActiveSessionID() async throws {
    let mockPositioning = MockPositioningService()
    let databaseManager = try makeDatabaseManager()
    let mockPreferences = MockPreferencesService()
    mockPreferences.clearAll()

    let sessionID = UUID().uuidString
    let startTime = Date().addingTimeInterval(-60)
    let sessionRecord = TrackSessionRecord(id: sessionID, startTime: startTime)

    try await databaseManager.writer.write { db in
      try sessionRecord.insert(db)
    }
    mockPreferences.saveActiveTrackSessionID(sessionID)

    let service = TrackRecordingService(
      positioningService: mockPositioning,
      databaseManager: databaseManager,
      preferencesService: mockPreferences,
      messageService: MessageService()
    )

    await service.attemptRecoveryIfNeeded()
    #expect(service.state == .waitingForFix)
    #expect(service.telemetry.lastRecordedTimestamp == nil)

    do {
      _ = try await service.stopRecording()
      Issue.record("Expected abortedNoFix error to be thrown for empty recovered session")
    } catch TrackRecordingService.TrackRecordingError.abortedNoFix {
      // Expected
    }

    #expect(service.state == .idle)
    #expect(service.telemetry.state == .stopped)
    #expect(mockPreferences.activeTrackSessionID == nil)
  }
}

//
//  SavedTrackDisplayViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import GRDB
import XCTest
@testable import Sillage

@MainActor
final class SavedTrackDisplayViewModelTests: XCTestCase {

  private struct Fixture {
    let dbManager: DatabaseManager
    let trackService: TrackService
    let trackRecordingService: TrackRecordingService
    let positioningService: MockPositioningService
    let preferencesService: MockPreferencesService
    let viewModel: SavedTrackDisplayViewModel
  }

  private func makeFixture(autoStart: Bool = true) throws -> Fixture {
    let dbManager = try DatabaseManager.inMemory()
    let trackService = TrackService(databaseManager: dbManager)
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: dbManager,
      preferencesService: preferencesService,
      messageService: MessageService()
    )
    let viewModel = SavedTrackDisplayViewModel(
      trackService: trackService,
      trackRecordingService: trackRecordingService,
      preferencesService: preferencesService
    )
    if autoStart {
      viewModel.start()
    }
    return Fixture(
      dbManager: dbManager,
      trackService: trackService,
      trackRecordingService: trackRecordingService,
      positioningService: positioningService,
      preferencesService: preferencesService,
      viewModel: viewModel
    )
  }

  private func insertSession(
    id: String,
    coordinates: [CLLocationCoordinate2D],
    in dbManager: DatabaseManager
  ) async throws {
    let startTime = Date()
    let session = TrackSessionRecord(id: id, startTime: startTime)
    let pointRecords = coordinates.enumerated().map { index, coordinate in
      TrackPointRecord(
        id: nil,
        sessionID: id,
        timestamp: startTime.addingTimeInterval(Double(index) * 10),
        segmentIndex: 0,
        coordinate: coordinate,
        horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
      )
    }

    try await dbManager.write { db in
      try session.insert(db)
      for record in pointRecords {
        try record.insert(db)
      }
    }
  }

  private func recordAndFinalizeSession(using fixture: Fixture) async throws -> String {
    let service = fixture.trackRecordingService
    service.startRecording()
    try await waitFor { fixture.positioningService.isSubscribed }

    let start = Date()
    for (index, offset) in [0.0, 0.001, 0.002].enumerated() {
      fixture.positioningService.yieldLocation(.active(NavigationFix(
        coordinate: CLLocationCoordinate2D(latitude: 45.0 + offset, longitude: -1.0 + offset),
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: Measurement(value: 5, unit: .metersPerSecond),
        speedOverGroundAccuracy: nil,
        timestamp: start.addingTimeInterval(Double(index) * 10)
      )))
      try await Task.sleep(for: .milliseconds(30))
    }
    try await waitFor { service.state == .recording }

    return try await service.stopRecording()
  }

  // MARK: - Loading & Bounds

  func testLoadAndDisplaySavedTrackPopulatesStatePersistsIDAndReturnsBounds() async throws {
    let fixture = try makeFixture()
    let sessionID = "session-normal"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.5),
        CLLocationCoordinate2D(latitude: 45.5, longitude: -1.0)
      ],
      in: fixture.dbManager
    )

    let framing = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)

    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, sessionID)
    XCTAssertEqual(fixture.preferencesService.displayedTrackSessionID, sessionID)
    XCTAssertEqual(fixture.viewModel.savedTrackVisualState?.segments.count, 1)
    XCTAssertEqual(fixture.viewModel.savedTrackVisualState?.segments.first?.count, 2)

    guard case .bounds(let resolvedBounds) = framing else {
      XCTFail("Expected .bounds framing target for normal track")
      return
    }
    XCTAssertEqual(resolvedBounds.southWest.latitude, 45.0, accuracy: 1e-6)
    XCTAssertEqual(resolvedBounds.southWest.longitude, -1.5, accuracy: 1e-6)
    XCTAssertEqual(resolvedBounds.northEast.latitude, 45.5, accuracy: 1e-6)
    XCTAssertEqual(resolvedBounds.northEast.longitude, -1.0, accuracy: 1e-6)
  }

  func testLoadAndDisplayAntimeridianTrackDisplaysSegmentsAndReturnsCenterTarget() async throws {
    let fixture = try makeFixture()
    let sessionID = "session-antimeridian"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: -17.5, longitude: 179.9),
        CLLocationCoordinate2D(latitude: -17.6, longitude: -179.9)
      ],
      in: fixture.dbManager
    )

    let framing = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)

    guard case .center(let coordinate) = framing else {
      XCTFail("Expected .center framing target for anti-meridian crossing track")
      return
    }
    XCTAssertEqual(coordinate.latitude, -17.5, accuracy: 1e-6)
    XCTAssertEqual(coordinate.longitude, 179.9, accuracy: 1e-6)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, sessionID)
  }

  func testLoadEmptyTrackClearsPreviouslyDisplayedTrackAndReturnsNil() async throws {
    let fixture = try makeFixture()
    let validID = "session-valid"
    let emptyID = "session-empty"

    try await insertSession(
      id: validID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 46.0, longitude: -1.1),
        CLLocationCoordinate2D(latitude: 46.1, longitude: -1.2)
      ],
      in: fixture.dbManager
    )
    try await insertSession(id: emptyID, coordinates: [], in: fixture.dbManager)

    let initialFraming = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: validID)
    XCTAssertNotNil(initialFraming)

    let framing = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: emptyID)

    XCTAssertNil(framing)
    XCTAssertNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertNil(fixture.viewModel.displayedTrackSessionID)
    XCTAssertNil(fixture.preferencesService.displayedTrackSessionID)
  }

  func testLoadSinglePointTrackClearsPreviouslyDisplayedTrackAndReturnsNil() async throws {
    let fixture = try makeFixture()
    let validID = "session-valid"
    let singlePointID = "session-single"

    try await insertSession(
      id: validID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 46.0, longitude: -1.1),
        CLLocationCoordinate2D(latitude: 46.1, longitude: -1.2)
      ],
      in: fixture.dbManager
    )
    try await insertSession(
      id: singlePointID,
      coordinates: [CLLocationCoordinate2D(latitude: 46.2, longitude: -1.3)],
      in: fixture.dbManager
    )

    let initialFraming = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: validID)
    XCTAssertNotNil(initialFraming)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, validID)

    let framing = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: singlePointID)

    XCTAssertNil(framing)
    XCTAssertNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertNil(fixture.viewModel.displayedTrackSessionID)
    XCTAssertNil(fixture.preferencesService.displayedTrackSessionID)
  }

  func testClearSavedTrackResetsStateAndPersistedPreference() async throws {
    let fixture = try makeFixture()
    let sessionID = "session-to-clear"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1)
      ],
      in: fixture.dbManager
    )

    try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, sessionID)

    fixture.viewModel.clearSavedTrack()

    XCTAssertNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertNil(fixture.viewModel.displayedTrackSessionID)
    XCTAssertNil(fixture.preferencesService.displayedTrackSessionID)
  }

  // MARK: - Deletion Observation

  func testDeletingDisplayedTrackClearsFromChart() async throws {
    let fixture = try makeFixture()
    let sessionID = "session-to-delete-and-clear"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1)
      ],
      in: fixture.dbManager
    )

    try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)
    XCTAssertNotNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, sessionID)

    try await fixture.trackService.deleteSession(id: sessionID)

    try await waitFor { fixture.viewModel.savedTrackVisualState == nil }

    XCTAssertNil(fixture.viewModel.savedTrackVisualState, "Saved track visual state must be cleared after session deletion")
    XCTAssertNil(fixture.viewModel.displayedTrackSessionID, "Displayed track session ID must be nil after deletion")
    XCTAssertNil(fixture.preferencesService.displayedTrackSessionID)
  }

  func testDeletingNonDisplayedTrackDoesNotClearCurrentTrack() async throws {
    let fixture = try makeFixture()
    let session1ID = "session-1"
    let session2ID = "session-2"

    try await insertSession(
      id: session1ID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1)
      ],
      in: fixture.dbManager
    )
    try await insertSession(
      id: session2ID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 46.0, longitude: -2.0),
        CLLocationCoordinate2D(latitude: 46.1, longitude: -2.1)
      ],
      in: fixture.dbManager
    )

    try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: session1ID)
    XCTAssertNotNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, session1ID)

    try await fixture.trackService.deleteSession(id: session2ID)
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertNotNil(fixture.viewModel.savedTrackVisualState, "Current track should still be displayed")
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, session1ID, "Current track session ID should remain unchanged")
  }

  // MARK: - Lifecycle (Pure Init, Finalized Stream, Stop/Start, Deallocation)

  func testInitIsPureAndDoesNotObserveFinalizedSessionsBeforeStart() async throws {
    let fixture = try makeFixture(autoStart: false)

    _ = try await recordAndFinalizeSession(using: fixture)
    try await Task.sleep(for: .milliseconds(150))

    XCTAssertNil(
      fixture.viewModel.displayedTrackSessionID,
      "init must not subscribe to finalizedSessionsStream before start()"
    )
    XCTAssertNil(fixture.viewModel.savedTrackVisualState)
  }

  func testLoadWhileStoppedDoesNotStartDeletionObservationUntilStarted() async throws {
    let fixture = try makeFixture(autoStart: false)
    let sessionID = "session-loaded-before-start"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1)
      ],
      in: fixture.dbManager
    )

    let framing = try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)
    XCTAssertNotNil(framing)
    XCTAssertEqual(fixture.viewModel.displayedTrackSessionID, sessionID)

    try await fixture.trackService.deleteSession(id: sessionID)
    try await Task.sleep(for: .milliseconds(150))

    XCTAssertEqual(
      fixture.viewModel.displayedTrackSessionID,
      sessionID,
      "A stopped ViewModel must not start a deletion observation task on load"
    )

    // Starting later attaches the deletion observer, which immediately sees the missing session and clears state.
    fixture.viewModel.start()
    try await waitFor { fixture.viewModel.displayedTrackSessionID == nil }
    XCTAssertNil(fixture.viewModel.savedTrackVisualState)
  }

  func testDisplaysTrackFinalizedAfterStart() async throws {
    let fixture = try makeFixture(autoStart: true)

    let sessionID = try await recordAndFinalizeSession(using: fixture)
    try await waitFor { fixture.viewModel.displayedTrackSessionID == sessionID }

    XCTAssertNotNil(fixture.viewModel.savedTrackVisualState)
    XCTAssertEqual(fixture.preferencesService.displayedTrackSessionID, sessionID)
  }

  func testStopCancelsObservationsAndRestartResumesCleanly() async throws {
    let fixture = try makeFixture(autoStart: true)

    let displayedID = "session-persisted-across-restart"
    try await insertSession(
      id: displayedID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.2, longitude: -1.2)
      ],
      in: fixture.dbManager
    )
    try await fixture.viewModel.loadAndDisplaySavedTrack(sessionID: displayedID)

    // Stopping cancels both finalized-session and deletion observations.
    fixture.viewModel.stop()

    _ = try await recordAndFinalizeSession(using: fixture)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(
      fixture.viewModel.displayedTrackSessionID,
      displayedID,
      "A stopped ViewModel must ignore newly finalized track sessions"
    )

    // Restarting (idempotently) re-subscribes to deletion for the currently displayed track.
    fixture.viewModel.start()
    fixture.viewModel.start()

    try await fixture.trackService.deleteSession(id: displayedID)
    try await waitFor { fixture.viewModel.displayedTrackSessionID == nil }
    XCTAssertNil(fixture.viewModel.savedTrackVisualState)

    // And newly finalized tracks are auto-displayed again.
    let nextSessionID = try await recordAndFinalizeSession(using: fixture)
    try await waitFor { fixture.viewModel.displayedTrackSessionID == nextSessionID }
  }

  func testDeallocatesCleanlyWhileStreamsRemainOpen() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let trackService = TrackService(databaseManager: dbManager)
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: dbManager,
      preferencesService: preferencesService,
      messageService: MessageService()
    )

    let sessionID = "session-dealloc"
    try await insertSession(
      id: sessionID,
      coordinates: [
        CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
        CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1)
      ],
      in: dbManager
    )

    weak var weakViewModel: SavedTrackDisplayViewModel?
    do {
      let viewModel = SavedTrackDisplayViewModel(
        trackService: trackService,
        trackRecordingService: trackRecordingService,
        preferencesService: preferencesService
      )
      weakViewModel = viewModel
      viewModel.start()
      try await viewModel.loadAndDisplaySavedTrack(sessionID: sessionID)
      XCTAssertEqual(viewModel.displayedTrackSessionID, sessionID)
    }

    // Both `finalizedSessionsStream` and `observeTrackSession` stay alive on the retained services;
    // TaskCancellable + `[weak self]` must allow deterministic deallocation without calling `stop()`.
    try await waitFor { weakViewModel == nil }
    XCTAssertNil(weakViewModel)
  }
}

//
//  AnchorStateStoreTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-15.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
@testable import Sillage

final class AnchorStateStoreTests: XCTestCase {

  private var tempDir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    try super.tearDownWithError()
  }

  func testSaveSession_persistsLatestStateInStrictFIFOOrder() async throws {
    let store = await AnchorStateStore.load(directoryURL: tempDir)
    let coord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)

    // Rapidly enqueue state transitions across 50 cycles ending in .inactive
    for index in 0..<50 {
      let radius = Measurement(value: Double(25 + index), unit: UnitLength.meters)
      let watch = AnchorWatch(coordinate: coord, radius: radius)
      store.saveSession(AnchorSessionData(activeWatch: watch, status: .dropped))
      store.saveSession(AnchorSessionData(activeWatch: watch, status: .armed))
      store.saveSession(AnchorSessionData(activeWatch: watch, status: .alarm(reason: .gpsSignalLost)))
    }
    let finalSession = AnchorSessionData(activeWatch: nil, status: .inactive)
    store.saveSession(finalSession)

    await store.flush()

    // Reload from disk with a fresh store instance
    let reloaded = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(reloaded.loadSession(), finalSession)
  }

  func testSaveSession_persistsAndRestoresWatchAndAccuracy() async throws {
    let store = await AnchorStateStore.load(directoryURL: tempDir)
    let watch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 48.123, longitude: -4.456),
      radius: Measurement(value: 45, unit: .meters),
      initialAccuracy: Measurement(value: 19, unit: .meters)
    )
    let session = AnchorSessionData(activeWatch: watch, status: .armed)

    store.saveSession(session)
    await store.flush()

    let reloaded = await AnchorStateStore.load(directoryURL: tempDir)
    let restored = reloaded.loadSession()
    XCTAssertEqual(restored.status, .armed)
    XCTAssertEqual(restored.activeWatch?.coordinate?.latitude, 48.123)
    XCTAssertEqual(restored.activeWatch?.coordinate?.longitude, -4.456)
    XCTAssertEqual(restored.activeWatch?.radius, Measurement(value: 45, unit: .meters))
    XCTAssertEqual(restored.activeWatch?.initialAccuracy, Measurement(value: 19, unit: .meters))
  }

  func testLoadAsync_preloadsPersistedSessionAndContinuesPersisting() async throws {
    let initialStore = await AnchorStateStore.load(directoryURL: tempDir)
    let watch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.159, longitude: -1.151),
      radius: Measurement(value: 60, unit: .meters),
      initialAccuracy: Measurement(value: 8, unit: .meters)
    )
    let initialSession = AnchorSessionData(
      activeWatch: watch,
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 75, unit: .meters),
          radius: Measurement(value: 60, unit: .meters)
        )
      )
    )
    initialStore.saveSession(initialSession)
    await initialStore.flush()

    let preloadedStore = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(preloadedStore.loadSession(), initialSession)

    let cleared = AnchorSessionData(activeWatch: nil, status: .inactive)
    preloadedStore.saveSession(cleared)
    await preloadedStore.flush()

    let reloaded = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(reloaded.loadSession(), cleared)
  }

  func testLoadAsync_migratesLegacyDraggingSessionWithTriggerReason() async throws {
    let watch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.159, longitude: -1.151),
      radius: Measurement(value: 60, unit: .meters),
      initialAccuracy: Measurement(value: 8, unit: .meters)
    )
    let expectedReason = AnchorAlarmReason.poorAccuracy(
      accuracy: Measurement(value: 80, unit: .meters),
      requiredAccuracy: Measurement(value: 30, unit: .meters)
    )
    let watchJSON = try String(decoding: JSONEncoder().encode(watch), as: UTF8.self)
    let reasonJSON = try String(decoding: JSONEncoder().encode(expectedReason), as: UTF8.self)
    let legacyJSON = """
    {"activeWatch":\(watchJSON),"status":"dragging","triggerReason":\(reasonJSON)}
    """

    let fileURL = tempDir.appendingPathComponent("anchor_session.json")
    try Data(legacyJSON.utf8).write(to: fileURL, options: .atomic)

    let store = await AnchorStateStore.load(directoryURL: tempDir)
    let restored = store.loadSession()
    XCTAssertEqual(restored.status, .alarm(reason: expectedReason))
    XCTAssertEqual(restored.activeWatch?.radius, Measurement(value: 60, unit: .meters))
  }

  func testLoadAsync_legacyDraggingWithCorruptedOrMissingTriggerReason_failsSafeIntoAlarm() async throws {
    let watch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 46.159, longitude: -1.151),
      radius: Measurement(value: 55, unit: .meters),
      initialAccuracy: Measurement(value: 6, unit: .meters)
    )
    let watchJSON = try String(decoding: JSONEncoder().encode(watch), as: UTF8.self)
    let fileURL = tempDir.appendingPathComponent("anchor_session.json")

    // 1. Corrupted legacy `triggerReason` with an active watch must fail safe to `.alarm(.distanceExceeded)`, never `.inactive`.
    let corruptedReasonJSON = """
    {"activeWatch":\(watchJSON),"status":"dragging","triggerReason":{"unknownFutureReason":{}}}
    """
    try Data(corruptedReasonJSON.utf8).write(to: fileURL, options: .atomic)

    let storeWithWatch = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(
      storeWithWatch.loadSession().status,
      .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 55, unit: .meters),
          radius: Measurement(value: 55, unit: .meters)
        )
      )
    )

    // 2. Missing legacy `triggerReason` without an active watch must fail safe to `.alarm(.gpsSignalLost)`.
    let watchlessLegacyJSON = #"{"status":"dragging"}"#
    try Data(watchlessLegacyJSON.utf8).write(to: fileURL, options: .atomic)

    let storeWithoutWatch = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(storeWithoutWatch.loadSession().status, .alarm(reason: .gpsSignalLost))
  }

  func testLoadAsync_returnsInactiveWhenNoPersistedFileExists() async {
    let store = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(store.loadSession(), AnchorSessionData(activeWatch: nil, status: .inactive))
  }

  func testLoadAsync_fallsBackToInactiveWhenPersistedFileIsCorrupted() async throws {
    let fileURL = tempDir.appendingPathComponent("anchor_session.json")
    try Data("{corrupted-json".utf8).write(to: fileURL, options: .atomic)

    let store = await AnchorStateStore.load(directoryURL: tempDir)
    XCTAssertEqual(store.loadSession(), AnchorSessionData(activeWatch: nil, status: .inactive))
  }
}

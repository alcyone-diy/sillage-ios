//
//  AppViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-10-24.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

@MainActor
final class AppViewModelTests: XCTestCase {

  func testGloveModeUpdatesPreferencesAndThemes() {
    let prefs = MockPreferencesService()
    prefs.gloveModeEnabled = false
    let viewModel = AppViewModel(preferencesService: prefs)

    XCTAssertFalse(viewModel.isGloveModeEnabled)
    XCTAssertFalse(viewModel.marineTheme.isGloveMode)
    XCTAssertEqual(viewModel.marineUIStyle, .standard)

    viewModel.isGloveModeEnabled = true
    XCTAssertTrue(prefs.gloveModeEnabled)
    XCTAssertTrue(viewModel.marineTheme.isGloveMode)
    XCTAssertEqual(viewModel.marineUIStyle, .gloveMode)
  }

  func testNotificationSetsPendingIntentWhenReady() {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    viewModel.handleNotification(identifier: NotificationIntent.anchorDragging.rawValue)
    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorDragging)
  }

  func testNotificationDeferredUntilReady() {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = false

    viewModel.handleNotification(identifier: NotificationIntent.anchorDragging.rawValue)
    XCTAssertNil(viewModel.pendingNotificationIntent)

    viewModel.isReady = true
    viewModel.processDeferredIntent()

    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorDragging)
  }

  func testSilenceActionNotificationDoesNotSetPendingIntent() {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    viewModel.handleNotification(identifier: NotificationIntent.anchorActionSilence.rawValue)
    XCTAssertNil(viewModel.pendingNotificationIntent)
  }

  func testSilenceActionExecutesImmediatelyWithoutDeferringWhenNotReady() {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = false

    viewModel.handleNotification(identifier: NotificationIntent.anchorActionSilence.rawValue)
    XCTAssertNil(viewModel.pendingNotificationIntent)

    viewModel.isReady = true
    viewModel.processDeferredIntent()
    XCTAssertNil(viewModel.pendingNotificationIntent, "Silence action must execute immediately in background and never queue as a deferred UI intent")
  }

  func testOtherNotificationSetsPendingIntent() {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    viewModel.handleNotification(identifier: NotificationIntent.barometerDrop.rawValue)
    XCTAssertEqual(viewModel.pendingNotificationIntent, .barometerDrop)
  }

  func testAnchorDeepLinkSetsPendingIntentWhenReady() async throws {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    let releaseURL = try XCTUnwrap(URL(string: "sillage://anchor"))
    await viewModel.processIncomingURL(releaseURL)

    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorWatch)
    XCTAssertFalse(viewModel.showImportError)
    XCTAssertNil(viewModel.importError)

    viewModel.pendingNotificationIntent = nil
    let debugURL = try XCTUnwrap(URL(string: "sillage-debug://anchor?source=live_activity"))
    await viewModel.processIncomingURL(debugURL)

    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorWatch)
    XCTAssertFalse(viewModel.showImportError)
    XCTAssertNil(viewModel.importError)
  }

  func testAnchorDeepLinkDeferredUntilReady() async throws {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = false

    let url = try XCTUnwrap(URL(string: "sillage://anchor"))
    await viewModel.processIncomingURL(url)

    XCTAssertNil(viewModel.pendingNotificationIntent)
    XCTAssertFalse(viewModel.showImportError)
    XCTAssertNil(viewModel.importError)

    viewModel.isReady = true
    viewModel.processDeferredIntent()

    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorWatch)
  }

  func testAnchorDeepLinkHandledSynchronouslyViaHandleIncomingURL() throws {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    let url = try XCTUnwrap(URL(string: "sillage-debug://anchor"))
    viewModel.handleIncomingURL(url)

    XCTAssertEqual(viewModel.pendingNotificationIntent, .anchorWatch)
    XCTAssertFalse(viewModel.showImportError)
    XCTAssertNil(viewModel.importError)
  }

  func testUnrecognizedSillageSchemeURLDoesNotTriggerChartImportError() async throws {
    let viewModel = AppViewModel(preferencesService: MockPreferencesService())
    viewModel.isReady = true

    let url = try XCTUnwrap(URL(string: "sillage://unknown"))
    await viewModel.processIncomingURL(url)

    XCTAssertNil(viewModel.pendingNotificationIntent)
    XCTAssertFalse(viewModel.showImportError)
    XCTAssertNil(viewModel.importError)
  }
}

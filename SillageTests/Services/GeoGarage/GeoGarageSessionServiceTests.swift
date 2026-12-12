//
//  GeoGarageSessionServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@Suite("GeoGarageSessionService Tests")
struct GeoGarageSessionServiceTests {

  private actor CountingKeychainManager: KeychainManaging {
    private var tokens: [String: String] = [:]
    private var errorToThrow: KeychainError?
    private(set) var retrieveCallCount: Int = 0

    init(initialAccessToken: String? = nil, errorToThrow: KeychainError? = nil) {
      if let initialAccessToken {
        tokens[GeoGarageKeychainKeys.accessToken] = initialAccessToken
      }
      self.errorToThrow = errorToThrow
    }

    func save(token: String, for account: String) async throws(KeychainError) {
      if let errorToThrow { throw errorToThrow }
      tokens[account] = token
    }

    func retrieveToken(for account: String) async throws(KeychainError) -> String? {
      retrieveCallCount += 1
      if let errorToThrow { throw errorToThrow }
      return tokens[account]
    }

    func deleteToken(for account: String) async throws(KeychainError) {
      if let errorToThrow { throw errorToThrow }
      tokens.removeValue(forKey: account)
    }

    func migrateAccessibilityIfNeeded(for accounts: [String]) async throws(KeychainError) {
      if let errorToThrow { throw errorToThrow }
    }
  }

  @Test("Initializer is strictly pure: zero Keychain IPC and zero silent fetch Tasks before start()")
  @MainActor
  func testPureInitDoesNotReadKeychainOrSpawnSilentFetchBeforeStart() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    authService.availableLayers = [
      GeoGarageLayer(layer: "z", brandName: "Zulu", versionDate: "2026-01-01", validUntil: "2028-01-01"),
      GeoGarageLayer(layer: "a", brandName: "Alpha", versionDate: "2026-01-01", validUntil: "2028-01-01")
    ]
    let keychain = CountingKeychainManager(initialAccessToken: "valid_access_token")
    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Stale Auth Error", detail: "Old error", severity: .error, category: .geoGarage))

    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: keychain,
      configuration: config
    )

    // Before `start()`: zero Keychain calls, no silent fetch task, stale messages untouched
    #expect(await keychain.retrieveCallCount == 0)
    #expect(sut.silentFetchTask == nil)
    #expect(messageService.messages.count == 1)
    #expect(sut.availableLayers.map(\.brandName) == ["Alpha", "Zulu"])

    sut.start()
    defer { sut.stop() }

    if let task = sut.silentFetchTask?.task {
      _ = await task.value
    }

    #expect(await keychain.retrieveCallCount == 1)
    #expect(messageService.messages.isEmpty)
  }

  @Test("handleLoginSuccess enforces all 5 marine chart preservation invariants without ChartViewModel")
  @MainActor
  func testHandleLoginSuccessSafetyInvariants() {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    let messageService = MessageService()

    // A reference box: a `@MainActor` closure is implicitly `Sendable` and cannot capture a mutable local.
    let isNavOrRecordingActive = NavigationActivityFlag()
    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: MockKeychainManager(),
      configuration: config,
      isNavigationOrRecordingActive: { isNavOrRecordingActive.isActive }
    )

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2028-01-01"),
      GeoGarageLayer(layer: "ukho", brandName: "UKHO Admiralty", versionDate: "2026-01-01", validUntil: "2028-01-01")
    ]

    // 1. Reauthentication preserves passive OpenSeaMap
    catalog.selectChartSource(.openSeaMap)
    sut.handleLoginSuccess(context: .reauthentication, availableLayers: layers)
    #expect(catalog.currentChartSource == .openSeaMap)

    // 2. Active GoTo or track recording preserves OpenSeaMap even on initialSetup
    isNavOrRecordingActive.isActive = true
    sut.handleLoginSuccess(context: .initialSetup, availableLayers: layers)
    #expect(catalog.currentChartSource == .openSeaMap)
    isNavOrRecordingActive.isActive = false

    // 3. Local MBTiles chart is never overwritten on initialSetup
    let localURL = URL(fileURLWithPath: "/tmp/Charts/belle_ile.mbtiles")
    catalog.selectChartSource(.localMBTiles(url: localURL))
    sut.handleLoginSuccess(context: .initialSetup, availableLayers: layers)
    #expect(catalog.currentChartSource == .localMBTiles(url: localURL))

    // 4. Existing GeoGarage selection is preserved on initialSetup
    let ukhoSource = ChartSource.remoteGeoGarage(clientID: "test_client_id", layerID: "ukho")
    catalog.selectChartSource(ukhoSource)
    sut.handleLoginSuccess(context: .initialSetup, availableLayers: layers)
    #expect(catalog.currentChartSource == ukhoSource)

    // 5. Passive OpenSeaMap with idle navigation switches to first available layer on initialSetup
    catalog.selectChartSource(.openSeaMap)
    sut.handleLoginSuccess(context: .initialSetup, availableLayers: layers)
    #expect(catalog.currentChartSource == .remoteGeoGarage(clientID: "test_client_id", layerID: "shom"))
  }

  @Test("logout clears GeoGarage and offlineCharts messages, switches remote GeoGarage to OpenSeaMap, and preserves local MBTiles")
  @MainActor
  func testLogoutBehaviorAcrossChartSourcesAndMessageCategories() async {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = true
    authService.availableLayers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2028-01-01")
    ]
    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    let messageService = MessageService()

    messageService.post(AppMessage(title: "Geo Error", detail: "Expired", severity: .error, category: .geoGarage))
    messageService.post(AppMessage(title: "Secret Missing", detail: "Offline disabled", severity: .warning, category: .offlineCharts))
    messageService.post(AppMessage(title: "Gale Warning", detail: "Force 8", severity: .warning, category: .weather))

    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: MockKeychainManager(),
      configuration: config
    )
    sut.start()
    defer { sut.stop() }

    catalog.selectChartSource(.remoteGeoGarage(clientID: "test_client_id", layerID: "shom"))
    await sut.logout()

    #expect(catalog.currentChartSource == .openSeaMap)
    #expect(sut.availableLayers.isEmpty)
    #expect(sut.isAuthenticated == false)
    #expect(messageService.messages.map(\.category) == [.weather])

    // When a local MBTiles chart is active during logout, it must NOT be reset to OpenSeaMap
    let localURL = URL(fileURLWithPath: "/tmp/Charts/raz_de_sein.mbtiles")
    catalog.selectChartSource(.localMBTiles(url: localURL))
    await sut.logout()
    #expect(catalog.currentChartSource == .localMBTiles(url: localURL))
  }

  @Test("Protected-data lock (BFU) suppresses false sign-in warning when remote GeoGarage chart is active")
  @MainActor
  func testDeferredProtectedDataSuppressesUnauthenticatedWarning() {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = false
    authService.isDeferredForProtectedData = true

    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    catalog.selectChartSource(.remoteGeoGarage(clientID: "test_client_id", layerID: "shom"))

    let messageService = MessageService()
    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: MockKeychainManager(),
      configuration: config
    )
    sut.start()
    defer { sut.stop() }

    #expect(messageService.messages.isEmpty)

    // Once protected data is unlocked and still unauthenticated, warning appears
    authService.isDeferredForProtectedData = false
    sut.updateUnauthenticatedGeoGarageWarning()
    #expect(messageService.messages.count == 1)
    #expect(messageService.messages.first?.id == GeoGarageSessionService.unauthenticatedGeoGarageChartMessageID)
  }

  @Test("silentlyFetchLayers ignores CancellationError and URLError.cancelled without posting GeoGarage Auth Error")
  @MainActor
  func testSilentFetchCancellationDoesNotPostErrorMessage() async {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    let keychain = CountingKeychainManager(initialAccessToken: "valid_access_token")
    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    let messageService = MessageService()

    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: keychain,
      configuration: config
    )
    defer { sut.stop() }

    // 1. Swift CancellationError
    authService.rawFetchSettingsErrorToThrow = CancellationError()
    sut.silentlyFetchLayers()
    if let task = sut.silentFetchTask?.task {
      _ = await task.value
    }
    #expect(messageService.messages.isEmpty)

    // 2. Foundation URLError(.cancelled)
    authService.rawFetchSettingsErrorToThrow = URLError(.cancelled)
    sut.silentlyFetchLayers()
    if let task = sut.silentFetchTask?.task {
      _ = await task.value
    }
    #expect(messageService.messages.isEmpty)

    // 3. Sanity check: genuine tokenExpired error still posts the GeoGarage Auth Error banner
    authService.rawFetchSettingsErrorToThrow = nil
    authService.shouldFailFetchAccountSettings = true
    sut.silentlyFetchLayers()
    if let task = sut.silentFetchTask?.task {
      _ = await task.value
    }
    #expect(messageService.messages.count == 1)
    #expect(messageService.messages.first?.category == .geoGarage)
    #expect(messageService.messages.first?.severity == .error)
  }

  @Test("stop() followed by start() invalidates previous observation generation without duplicating observation loops")
  @MainActor
  func testStopAndRestartObservationGenerationSafety() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = true
    let config = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(preferencesService: prefs, configuration: config)
    let messageService = MessageService()

    let sut = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: MockKeychainManager(),
      configuration: config
    )

    // Rapid stop/start cycle before any observed property has fired `onChange`
    sut.start()
    sut.stop()
    sut.start()
    defer { sut.stop() }

    catalog.selectChartSource(.remoteGeoGarage(clientID: "test_client_id", layerID: "shom"))
    authService.isGeoGarageAuthenticated = false

    try await waitUntil { messageService.messages.count == 1 }
    #expect(messageService.messages.count == 1)

    // After stop(), mutations must no longer trigger warning updates from stale observation callbacks
    sut.stop()
    messageService.clear(category: .geoGarage)
    authService.availableLayers = [
      GeoGarageLayer(layer: "ukho", brandName: "UKHO", versionDate: "2026-01-01", validUntil: "2028-01-01")
    ]
    try await Task.sleep(for: .milliseconds(30))
    #expect(messageService.messages.isEmpty)
    #expect(sut.availableLayers.isEmpty)
  }
}

/// Mutable flag read by the `isNavigationOrRecordingActive` closure under test.
@MainActor
private final class NavigationActivityFlag {
  var isActive = false
}

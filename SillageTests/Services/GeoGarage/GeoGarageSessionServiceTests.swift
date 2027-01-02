//
//  GeoGarageSessionServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Security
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

  // MARK: - Helpers

  @MainActor
  private func makeStartedSession(
    preferencesService: PreferencesServiceProtocol? = nil,
    authService: GeoGarageAuthServiceProtocol = MockGeoGarageAuthService(),
    messageService: MessageService? = MessageService(),
    keychainManager: any KeychainManaging = MockKeychainManager(),
    isNavigationOrRecordingActive: @escaping @MainActor () -> Bool = { false },
    configuration: AppConfiguration = AppConfiguration(geoGarageClientID: "test_client_id")
  ) -> (catalogService: ChartCatalogService, sessionService: GeoGarageSessionService) {
    let prefs: PreferencesServiceProtocol
    if let preferencesService {
      prefs = preferencesService
    } else {
      let mock = MockPreferencesService()
      mock.clearAll()
      prefs = mock
    }
    let catalogService = ChartCatalogService(preferencesService: prefs, configuration: configuration)
    let sessionService = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalogService,
      messageService: messageService,
      keychainManager: keychainManager,
      configuration: configuration,
      isNavigationOrRecordingActive: isNavigationOrRecordingActive
    )
    sessionService.start()
    return (catalogService, sessionService)
  }

  // MARK: - Silent Auth & Message Clearing

  @Test("Silent auth failure posts a dismissable GeoGarage error message")
  @MainActor
  func silentAuthFailurePostsDismissableMessage() async throws {
    let authService = MockGeoGarageAuthService()
    authService.shouldFailFetchAccountSettings = true
    let messageService = MessageService()
    let keychain = MockKeychainManager()
    try await keychain.save(token: "dummy_token", for: GeoGarageKeychainKeys.accessToken)

    let (_, sessionService) = makeStartedSession(
      authService: authService,
      messageService: messageService,
      keychainManager: keychain
    )
    defer { sessionService.stop() }

    let task = try #require(sessionService.silentFetchTask?.task)
    _ = await task.value

    #expect(keychain.retrieveCallCount == 1)
    #expect(messageService.messages.count == 1)
    let firstMessage = try #require(messageService.messages.first)
    #expect(firstMessage.category == .geoGarage)
    #expect(firstMessage.isDismissable)
  }

  @Test("Silent auth network failure stays silent in offline mode")
  @MainActor
  func silentAuthNetworkFailureIgnoresMessage() async throws {
    let authService = MockGeoGarageAuthService()
    authService.shouldFailWithNetworkError = true
    let messageService = MessageService()
    let keychain = MockKeychainManager()
    try await keychain.save(token: "dummy_token", for: GeoGarageKeychainKeys.accessToken)

    let (_, sessionService) = makeStartedSession(
      authService: authService,
      messageService: messageService,
      keychainManager: keychain
    )
    defer { sessionService.stop() }

    let task = try #require(sessionService.silentFetchTask?.task)
    _ = await task.value

    #expect(keychain.retrieveCallCount == 1)
    #expect(messageService.messages.isEmpty)
  }

  @Test("Silent auth Keychain error returns cleanly without posting an auth failure message")
  @MainActor
  func silentAuthKeychainErrorDoesNotCrashOrPostFailure() async throws {
    let authService = MockGeoGarageAuthService()
    authService.shouldFailFetchAccountSettings = true
    let messageService = MessageService()
    let keychain = MockKeychainManager()
    keychain.setStubbedError(.unexpectedStatus(errSecAuthFailed))

    let (_, sessionService) = makeStartedSession(
      authService: authService,
      messageService: messageService,
      keychainManager: keychain
    )
    defer { sessionService.stop() }

    let task = try #require(sessionService.silentFetchTask?.task)
    _ = await task.value

    #expect(keychain.retrieveCallCount == 1)
    #expect(messageService.messages.isEmpty)
  }

  @Test("Silent auth success clears only GeoGarage messages while preserving other categories")
  @MainActor
  func silentAuthSuccessClearsOnlyGeoGarageMessages() async throws {
    let authService = MockGeoGarageAuthService()
    authService.shouldFailFetchAccountSettings = false
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error", detail: "Invalid token", severity: .error, category: .geoGarage))
    messageService.post(AppMessage(title: "Network Error", detail: "Disconnected", severity: .error, category: .network))
    messageService.post(AppMessage(title: "Weather Alert", detail: "Squall", severity: .warning, category: .weather))

    let keychain = MockKeychainManager()
    try await keychain.save(token: "valid_token", for: GeoGarageKeychainKeys.accessToken)

    let (_, sessionService) = makeStartedSession(
      authService: authService,
      messageService: messageService,
      keychainManager: keychain
    )
    defer { sessionService.stop() }

    let task = try #require(sessionService.silentFetchTask?.task)
    _ = await task.value

    #expect(keychain.retrieveCallCount == 1)
    let remainingCategories = Set(messageService.messages.map(\.category))
    #expect(messageService.messages.count == 2)
    #expect(remainingCategories == [.network, .weather])
  }

  @Test("Observed GeoGarage layers stay sorted alphabetically by brand name")
  @MainActor
  func availableLayersSortedAlphabeticallyByBrandName() async throws {
    let authService = MockGeoGarageAuthService()
    let (_, sessionService) = makeStartedSession(authService: authService)
    defer { sessionService.stop() }

    authService.availableLayers = [
      GeoGarageLayer(layer: "z", brandName: "Zulu Charts", versionDate: "2026-01-01", validUntil: "2030-01-01"),
      GeoGarageLayer(layer: "a", brandName: "Alpha Charts", versionDate: "2026-01-01", validUntil: "2030-01-01"),
      GeoGarageLayer(layer: "m", brandName: "Mike Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    ]
    try await waitUntil { sessionService.availableLayers.count == 3 }

    #expect(sessionService.availableLayers.map(\.brandName) == ["Alpha Charts", "Mike Charts", "Zulu Charts"])
  }

  @Test("clearGeoGarageMessages clears only GeoGarage messages across populated, empty, and nil-service cases")
  @MainActor
  func clearGeoGarageMessagesBehavior() async throws {
    let authService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error 1", detail: "Invalid token", severity: .error, category: .geoGarage))
    messageService.post(AppMessage(title: "Network Error", detail: "Offline", severity: .warning, category: .network))
    messageService.post(AppMessage(title: "Weather Alert", detail: "Gale Warning", severity: .warning, category: .weather))
    messageService.post(AppMessage(title: "Auth Error 2", detail: "Expired subscription", severity: .error, category: .geoGarage))

    let (_, sessionService) = makeStartedSession(authService: authService, messageService: messageService)
    defer { sessionService.stop() }

    // With empty layers, still clears only .geoGarage messages
    sessionService.clearGeoGarageMessages()
    #expect(sessionService.availableLayers.isEmpty)
    #expect(Set(messageService.messages.map(\.category)) == [.network, .weather])

    // With populated layers and another .geoGarage message
    messageService.post(AppMessage(title: "Auth Error 3", detail: "Retry", severity: .error, category: .geoGarage))
    authService.availableLayers = [
      GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    ]
    try await waitUntil { sessionService.availableLayers.count == 1 }
    sessionService.clearGeoGarageMessages()
    #expect(Set(messageService.messages.map(\.category)) == [.network, .weather])

    // With nil MessageService, clearing does not crash
    let nilMsgAuth = MockGeoGarageAuthService()
    let (_, nilMsgSession) = makeStartedSession(authService: nilMsgAuth, messageService: nil)
    defer { nilMsgSession.stop() }
    nilMsgSession.clearGeoGarageMessages()
    nilMsgAuth.availableLayers = [
      GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    ]
    try await waitUntil { nilMsgSession.availableLayers.count == 1 }
    nilMsgSession.clearGeoGarageMessages()
    #expect(nilMsgSession.availableLayers.count == 1)
  }

  // MARK: - Active Layer, Login Safety & Offline Access

  @Test("isLayerActive matches only the active GeoGarage layer identifier")
  @MainActor
  func isGeoGarageLayerActive() {
    let (catalogService, sessionService) = makeStartedSession()
    defer { sessionService.stop() }

    catalogService.selectChartSource(.openSeaMap)
    #expect(!sessionService.isLayerActive("shom"))
    #expect(catalogService.currentGeoGarageLayerID == nil)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    #expect(catalogService.currentGeoGarageLayerID == "shom")
    #expect(sessionService.isLayerActive("shom"))
    #expect(!sessionService.isLayerActive("ukho"))
    #expect(!sessionService.isLayerActive(""))
  }

  @Test("Initial login preserves current chart when ActiveNavigationService has an active Go To destination")
  @MainActor
  func initialLoginPreservesChartWhenGoToIsActive() async throws {
    let positioningService = MockPositioningService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: RouteService(databaseManager: db),
      instrumentDampingService: instrumentDampingService
    )
    let waypoint = Waypoint(
      id: "active_wp_id",
      name: "Active Target",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    )
    try await waypointService.saveWaypoint(waypoint)
    try await activeNavigationService.setDestination(waypointID: waypoint.id)

    let (catalogService, sessionService) = makeStartedSession(
      isNavigationOrRecordingActive: { activeNavigationService.isActive }
    )
    defer { sessionService.stop() }

    catalogService.selectChartSource(.openSeaMap)
    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]
    sessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    #expect(catalogService.currentChartSource == .openSeaMap)
  }

  @Test("Saved GeoGarage chart source is restored when unauthenticated so offline packages stay accessible")
  @MainActor
  func loadSavedChartSourceWhenGeoGarageRestoredEvenIfUnauthenticated() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = false

    let (catalogService, sessionService) = makeStartedSession(
      preferencesService: preferencesService,
      authService: authService
    )
    defer { sessionService.stop() }

    #expect(catalogService.currentChartSource == .remoteGeoGarage(clientID: "test_client_id", layerID: "shom"))
  }

  @Test("Losing authentication while viewing a GeoGarage chart preserves the active chart source for offline tiles")
  @MainActor
  func authStateLossPreservesActiveGeoGarageChartSource() async throws {
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = true
    let messageService = MessageService()

    let (catalogService, sessionService) = makeStartedSession(
      authService: authService,
      messageService: messageService
    )
    defer { sessionService.stop() }

    let expectedSource = ChartSource.remoteGeoGarage(clientID: "test_client", layerID: "shom")
    catalogService.selectChartSource(expectedSource)
    #expect(catalogService.currentChartSource == expectedSource)

    authService.isGeoGarageAuthenticated = false
    try await waitUntil { messageService.messages.count == 1 }

    #expect(catalogService.currentChartSource == expectedSource)
  }

  @Test("isOfflineAreaEnabled and warning reason enforce authentication precedence over chart source")
  @MainActor
  func isOfflineAreaEnabledMatrix() {
    let authService = MockGeoGarageAuthService()
    let (catalogService, sessionService) = makeStartedSession(authService: authService)
    defer { sessionService.stop() }

    // Authenticated + GeoGarage active -> enabled
    authService.isGeoGarageAuthenticated = true
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    #expect(sessionService.isOfflineAreaEnabled)
    #expect(!sessionService.showOfflineAreaWarning)
    #expect(sessionService.offlineAreaWarningReason == nil)

    // Unauthenticated + GeoGarage active -> disabled (.unauthenticated)
    authService.isGeoGarageAuthenticated = false
    #expect(!sessionService.isOfflineAreaEnabled)
    #expect(sessionService.showOfflineAreaWarning)
    #expect(sessionService.offlineAreaWarningReason == .unauthenticated)

    // Authenticated + non-GeoGarage active -> disabled (.nonGeoGarageChartActive)
    authService.isGeoGarageAuthenticated = true
    catalogService.selectChartSource(.openSeaMap)
    #expect(!sessionService.isOfflineAreaEnabled)
    #expect(sessionService.showOfflineAreaWarning)
    #expect(sessionService.offlineAreaWarningReason == .nonGeoGarageChartActive)

    // Unauthenticated + non-GeoGarage active -> .unauthenticated takes precedence
    authService.isGeoGarageAuthenticated = false
    #expect(!sessionService.isOfflineAreaEnabled)
    #expect(sessionService.showOfflineAreaWarning)
    #expect(sessionService.offlineAreaWarningReason == .unauthenticated)
  }

  // MARK: - Unauthenticated GeoGarage Chart Warning Banner

  @Test("Switching to GeoGarage while unauthenticated posts a dismissable sign-in warning with settings intent")
  @MainActor
  func switchToGeoGarageUnauthenticatedPostsSignInWarning() async throws {
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeStartedSession(authService: authService, messageService: messageService)
    defer { sessionService.stop() }

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitUntil { messageService.messages.count == 1 }

    let message = try #require(messageService.messages.first)
    #expect(message.id == GeoGarageSessionService.unauthenticatedGeoGarageChartMessageID)
    #expect(message.category == .geoGarage)
    #expect(message.severity == .warning)
    #expect(message.intent == .openSettings(target: .geoGarage))
    #expect(message.isDismissable)
  }

  @Test("Switching to GeoGarage while authenticated does not post the sign-in warning")
  @MainActor
  func switchToGeoGarageAuthenticatedDoesNotPostWarning() async throws {
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = true
    let messageService = MessageService()
    let (catalogService, sessionService) = makeStartedSession(authService: authService, messageService: messageService)
    defer { sessionService.stop() }

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await Task.sleep(for: .milliseconds(30))

    #expect(messageService.messages.isEmpty)
  }

  @Test("Switching away from GeoGarage clears the unauthenticated sign-in warning")
  @MainActor
  func switchAwayFromGeoGarageClearsSignInWarning() async throws {
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeStartedSession(authService: authService, messageService: messageService)
    defer { sessionService.stop() }

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitUntil { messageService.messages.count == 1 }

    catalogService.selectChartSource(.openSeaMap)
    try await waitUntil { messageService.messages.isEmpty }
    #expect(messageService.messages.isEmpty)
  }

  @Test("Auth transitions post and clear the unauthenticated GeoGarage chart warning without duplicating")
  @MainActor
  func authTransitionsManageSignInWarningWithoutDuplicating() async throws {
    let authService = MockGeoGarageAuthService()
    authService.isGeoGarageAuthenticated = true
    let messageService = MessageService()
    let (catalogService, sessionService) = makeStartedSession(authService: authService, messageService: messageService)
    defer { sessionService.stop() }

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    #expect(messageService.messages.isEmpty)

    // Session loss -> warning posted
    authService.isGeoGarageAuthenticated = false
    try await waitUntil { messageService.messages.count == 1 }
    #expect(messageService.messages.first?.id == GeoGarageSessionService.unauthenticatedGeoGarageChartMessageID)

    // Redundant update must not duplicate or re-insert the warning
    sessionService.updateUnauthenticatedGeoGarageWarning()
    #expect(messageService.messages.count == 1)

    // Sign-in -> warning cleared
    authService.isGeoGarageAuthenticated = true
    try await waitUntil { messageService.messages.isEmpty }
    #expect(messageService.messages.isEmpty)
  }
}

/// Mutable flag read by the `isNavigationOrRecordingActive` closure under test.
@MainActor
private final class NavigationActivityFlag {
  var isActive = false
}

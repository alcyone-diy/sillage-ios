//
//  GeoGarageAuthServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-11.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import os
@testable import Sillage

/// Log of the requests seen by `MockURLProtocol` (the handler runs off the MainActor).
private final class RequestLog: @unchecked Sendable {
  private let lock = OSAllocatedUnfairLock(initialState: [URLRequest]())
  func append(_ request: URLRequest) { lock.withLock { $0.append(request) } }
  var requests: [URLRequest] { lock.withLock { $0 } }
}

@MainActor
final class GeoGarageAuthServiceTests: XCTestCase {

  private let tokenJSON = #"{"access_token":"new-access","token_type":"Bearer","expires_in":86400,"refresh_token":"new-refresh","scope":"write read"}"#
  private let settingsJSON = #"{"customer_id":"cus_42","layers":[{"layer":"shom","brand_name":"SHOM","version_date":"2026-01-01","valid_until":"2027-01-01"}]}"#

  private var session: URLSession!
  private var service: GeoGarageAuthService!
  private var presenter: MockGeoGarageAuthorizationPresenter!
  private var preferencesService: PreferencesService!
  private var dbManager: DatabaseManager!
  private var layerRepository: GeoGarageLayerRepository!
  private var mockKeychain: MockKeychainManager!
  private var isolatedDefaults: IsolatedUserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    MockURLProtocol.reset()
    session = MockURLProtocol.makeMockSession()
    mockKeychain = MockKeychainManager()
    dbManager = try DatabaseManager.inMemory()
    isolatedDefaults = IsolatedUserDefaults(prefix: "test-auth")
    preferencesService = PreferencesService(defaults: isolatedDefaults.defaults)
    preferencesService.clearAll()
    layerRepository = GeoGarageLayerRepository(databaseManager: dbManager)
    service = GeoGarageAuthService(
      preferencesService: preferencesService,
      layerRepository: layerRepository,
      keychainManager: mockKeychain,
      session: session,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    presenter = MockGeoGarageAuthorizationPresenter()
  }

  override func tearDown() async throws {
    preferencesService?.clearAll()
    isolatedDefaults?.tearDown()
    isolatedDefaults = nil
    MockURLProtocol.reset()
    service = nil
    session = nil
    layerRepository = nil
    dbManager = nil
    presenter = nil
    preferencesService = nil
    mockKeychain = nil
    try await super.tearDown()
  }

  // MARK: - Helpers

  nonisolated private static func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
    let url = request.url ?? URL(fileURLWithPath: "/")
    return HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
  }

  /// x-www-form-urlencoded body of an intercepted request. URLSession only hands the body to a
  /// URLProtocol as a stream (`httpBodyStream`), never in `httpBody`.
  nonisolated private static func formBody(of request: URLRequest) -> [String: String] {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        guard read > 0 else { break }
        data.append(buffer, count: read)
      }
    }
    guard let body = String(data: data, encoding: .utf8) else { return [:] }
    var result: [String: String] = [:]
    for pair in body.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { continue }
      result[parts[0].removingPercentEncoding ?? parts[0]] = parts[1].removingPercentEncoding ?? parts[1]
    }
    return result
  }

  /// Single handler: /o/token/ returns tokens, /api/account/settings requires "Bearer new-access".
  /// `rejectedStatus` is the code returned for a stale Bearer: the real portal answers 403, 401 is
  /// covered as well.
  private func installPortalHandler(
    tokenStatus: Int = 200,
    tokenBody: String? = nil,
    rejectedStatus: Int = 401,
    log: RequestLog
  ) {
    let tokenJSON = self.tokenJSON
    let settingsJSON = self.settingsJSON
    MockURLProtocol.setHandler { request in
      log.append(request)
      switch request.url?.path {
      case "/o/token":  // URL.path drops the trailing "/"
        return (Self.response(request, status: tokenStatus), Data((tokenBody ?? tokenJSON).utf8))
      case "/api/account/settings":
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer new-access" {
          return (Self.response(request, status: 200), Data(settingsJSON.utf8))
        }
        return (Self.response(request, status: rejectedStatus), Data())
      default:
        return (Self.response(request, status: 404), Data())
      }
    }
  }

  // MARK: - authenticate(presenter:)

  func testAuthenticateExchangesCodeWithPKCEAndStoresTokens() async throws {
    let log = RequestLog()
    installPortalHandler(log: log)

    let tokens = try await service.authenticate(presenter: presenter)

    XCTAssertEqual(tokens.access_token, "new-access")
    XCTAssertEqual(presenter.lastCallbackHost, "alcyone-sillage.com")
    XCTAssertEqual(presenter.lastCallbackPath, "/oauth2/callback")
    let authorizeURL = try XCTUnwrap(presenter.lastAuthorizeURL)
    XCTAssertEqual(authorizeURL.path, "/o/authorize")  // URL.path drops the trailing "/"
    let authorizeQuery = Dictionary(uniqueKeysWithValues: (URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(authorizeQuery["code_challenge_method"], "S256")
    XCTAssertEqual(authorizeQuery["redirect_uri"], "https://alcyone-sillage.com/oauth2/callback")

    let tokenRequest = try XCTUnwrap(log.requests.first { $0.url?.path == "/o/token" })
    XCTAssertEqual(tokenRequest.httpMethod, "POST")
    let body = Self.formBody(of: tokenRequest)
    XCTAssertEqual(body["grant_type"], "authorization_code")
    XCTAssertEqual(body["code"], "code-123")
    XCTAssertEqual(body["redirect_uri"], "https://alcyone-sillage.com/oauth2/callback")
    XCTAssertEqual(body["client_id"], "test_client_id")
    let verifier = try XCTUnwrap(body["code_verifier"])
    XCTAssertEqual(GeoGaragePKCE.codeChallenge(for: verifier), authorizeQuery["code_challenge"], "the code_verifier sent must match the authorization code_challenge")

    let storedAccess = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    let storedRefresh = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.refreshToken)
    XCTAssertEqual(storedAccess, "new-access")
    XCTAssertEqual(storedRefresh, "new-refresh")
    XCTAssertTrue(service.isGeoGarageAuthenticated)
    XCTAssertNil(service.authError)
  }

  func testAuthenticateReportsAccessDeniedWithoutCallingTokenEndpoint() async throws {
    let log = RequestLog()
    installPortalHandler(log: log)
    presenter.behaviour = .returnQuery("error=access_denied")

    do {
      _ = try await service.authenticate(presenter: presenter)
      XCTFail("expected accessDenied")
    } catch AuthError.accessDenied {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertTrue(log.requests.isEmpty)
    XCTAssertFalse(service.isGeoGarageAuthenticated)
    let storedAccess = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    XCTAssertNil(storedAccess)
  }

  func testAuthenticateRejectsCallbackWithWrongState() async throws {
    let log = RequestLog()
    installPortalHandler(log: log)
    presenter.behaviour = .returnRawCallback(try XCTUnwrap(URL(string: "https://alcyone-sillage.com/oauth2/callback?code=stolen&state=forged")))

    do {
      _ = try await service.authenticate(presenter: presenter)
      XCTFail("expected invalidResponse")
    } catch AuthError.invalidResponse {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertTrue(log.requests.isEmpty, "a code with a wrong state must never be exchanged")
  }

  func testAuthenticateLetsCancellationThroughWithoutError() async throws {
    presenter.behaviour = .throwError(AuthError.cancelled)

    do {
      _ = try await service.authenticate(presenter: presenter)
      XCTFail("expected cancelled")
    } catch AuthError.cancelled {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNil(service.authError, "a cancellation is not an error to display")
    XCTAssertFalse(service.isGeoGarageAuthenticated)
  }

  func testAuthenticateTreatsTaskCancellationAsCancelled() async throws {
    let log = RequestLog()
    installPortalHandler(log: log)
    presenter.behaviour = .throwError(CancellationError())

    do {
      _ = try await service.authenticate(presenter: presenter)
      XCTFail("expected cancelled")
    } catch AuthError.cancelled {
      // expected: cancelling the sign-in task is not an authorization failure
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNil(service.authError, "a task cancellation is not an error to display")
    XCTAssertTrue(log.requests.isEmpty, "nothing to exchange after a cancellation")
    XCTAssertFalse(service.isGeoGarageAuthenticated)
  }

  func testAuthenticateMapsInvalidGrantToAuthorizationFailed() async throws {
    let log = RequestLog()
    installPortalHandler(tokenStatus: 400, tokenBody: #"{"error": "invalid_grant"}"#, log: log)

    do {
      _ = try await service.authenticate(presenter: presenter)
      XCTFail("expected authorizationFailed")
    } catch AuthError.authorizationFailed {
      // expected: code expired (60 s) or already used
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNotNil(service.authError)
    XCTAssertFalse(service.isGeoGarageAuthenticated)
  }

  // MARK: - refreshTokens()

  func testRefreshTokensRotatesAndStoresTheNewPair() async throws {
    try await mockKeychain.save(token: "old-access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(log: log)

    let tokens = try await service.refreshTokens()

    XCTAssertEqual(tokens.refresh_token, "new-refresh")
    let tokenRequest = try XCTUnwrap(log.requests.first)
    let body = Self.formBody(of: tokenRequest)
    XCTAssertEqual(body["grant_type"], "refresh_token")
    XCTAssertEqual(body["refresh_token"], "old-refresh")
    XCTAssertEqual(body["client_id"], "test_client_id")
    XCTAssertNil(body["client_secret"], "public client: never a secret")
    let storedAccess = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    let storedRefresh = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.refreshToken)
    XCTAssertEqual(storedAccess, "new-access")
    XCTAssertEqual(storedRefresh, "new-refresh")
  }

  func testRefreshTokensWithInvalidGrantThrowsTokenExpired() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(tokenStatus: 400, tokenBody: #"{"error": "invalid_grant"}"#, log: log)

    do {
      _ = try await service.refreshTokens()
      XCTFail("expected tokenExpired")
    } catch AuthError.tokenExpired {
      // expected: refresh token rotated, revoked or purged
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNotNil(service.authError)
  }

  func testRefreshTokensPublishesAuthErrorForInvalidClient() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(tokenStatus: 400, tokenBody: #"{"error": "invalid_client"}"#, log: log)

    do {
      _ = try await service.refreshTokens()
      XCTFail("expected apiError")
    } catch AuthError.apiError(let description) {
      XCTAssertEqual(description, "invalid_client")
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNotNil(service.authError, "a refresh failure other than invalid_grant must be published too")
  }

  func testRefreshTokensKeepsAuthErrorNilWhenOffline() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    MockURLProtocol.setErrorHandler { request in
      guard request.url?.path == "/o/token" else { return nil }
      return URLError(.notConnectedToInternet)
    }

    do {
      _ = try await service.refreshTokens()
      XCTFail("expected networkError")
    } catch AuthError.networkError {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertNil(service.authError, "a transient network failure must not mark the session as broken")
  }

  func testRefreshTokensWithoutStoredRefreshTokenThrowsTokenExpired() async throws {
    let log = RequestLog()
    installPortalHandler(log: log)

    do {
      _ = try await service.refreshTokens()
      XCTFail("expected tokenExpired")
    } catch AuthError.tokenExpired {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertTrue(log.requests.isEmpty)
  }

  func testConcurrentRefreshesShareASingleRequest() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(log: log)

    let authService = try XCTUnwrap(service)
    async let first = authService.refreshTokens()
    async let second = authService.refreshTokens()
    let (a, b) = try await (first, second)

    XCTAssertEqual(a.refresh_token, b.refresh_token)
    XCTAssertEqual(log.requests.filter { $0.url?.path == "/o/token" }.count, 1, "rotation forbids two refreshes with the same token")
  }

  func testSequentialRefreshesIssueTwoRequests() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(log: log)

    _ = try await service.refreshTokens()
    _ = try await service.refreshTokens()

    let tokenRequests = log.requests.filter { $0.url?.path == "/o/token" }
    XCTAssertEqual(tokenRequests.count, 2, "refreshTask must be released after each refresh")
    let second = try XCTUnwrap(tokenRequests.dropFirst().first)
    XCTAssertEqual(Self.formBody(of: second)["refresh_token"], "new-refresh", "the second refresh replays the token returned by the first (rotation)")
  }

  // MARK: - fetchAccountSettings(accessToken:) and 401/403

  func testFetchAccountSettingsRefreshesOnceOn401ThenRetries() async throws {
    try await mockKeychain.save(token: "old-access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(log: log)

    let settings = try await service.fetchAccountSettings(accessToken: "old-access")

    XCTAssertEqual(settings.customerID, "cus_42")
    XCTAssertEqual(settings.layers.map(\.layer), ["shom"])
    let paths = log.requests.map { $0.url?.path ?? "" }
    XCTAssertEqual(paths, ["/api/account/settings", "/o/token", "/api/account/settings"])
    XCTAssertEqual(log.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer new-access")
    XCTAssertNil(service.authError)
  }

  func testFetchAccountSettingsThrowsTokenExpiredWhenRefreshFails() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(tokenStatus: 400, tokenBody: #"{"error": "invalid_grant"}"#, log: log)

    do {
      _ = try await service.fetchAccountSettings(accessToken: "old-access")
      XCTFail("expected tokenExpired")
    } catch AuthError.tokenExpired {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    let paths = log.requests.map { $0.url?.path ?? "" }
    XCTAssertEqual(paths, ["/api/account/settings", "/o/token"], "a single refresh attempt, no loop")
  }

  /// The portal answers 403 (not 401) to a stale Bearer: without this case the silent refresh never
  /// fired and the user had to sign in again every day.
  func testFetchAccountSettingsRefreshesOnceOn403ThenRetries() async throws {
    try await mockKeychain.save(token: "old-access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(rejectedStatus: 403, log: log)

    let settings = try await service.fetchAccountSettings(accessToken: "old-access")

    XCTAssertEqual(settings.customerID, "cus_42")
    XCTAssertEqual(settings.layers.map(\.layer), ["shom"])
    let paths = log.requests.map { $0.url?.path ?? "" }
    XCTAssertEqual(paths, ["/api/account/settings", "/o/token", "/api/account/settings"])
    XCTAssertEqual(log.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer new-access")
    XCTAssertNil(service.authError)
  }

  func testFetchAccountSettingsThrowsTokenExpiredWhenRefreshFailsAfterA403() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    installPortalHandler(tokenStatus: 400, tokenBody: #"{"error": "invalid_grant"}"#, rejectedStatus: 403, log: log)

    do {
      _ = try await service.fetchAccountSettings(accessToken: "old-access")
      XCTFail("expected tokenExpired")
    } catch AuthError.tokenExpired {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    let paths = log.requests.map { $0.url?.path ?? "" }
    XCTAssertEqual(paths, ["/api/account/settings", "/o/token"], "a single refresh attempt, no loop")
  }

  // MARK: - Logout

  /// A refresh started right before "Log Out" could complete after it, rewrite the tokens in the
  /// Keychain and turn `isGeoGarageAuthenticated` back on.
  func testLogoutCancelsAnInFlightRefresh() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let log = RequestLog()
    let tokenJSON = self.tokenJSON
    // The /o/token/ response only arrives after the logout: the handler sleeps on the
    // `MockURLProtocol` thread (never on the MainActor), so the request is really in flight.
    MockURLProtocol.setHandler { request in
      log.append(request)
      if request.url?.path == "/o/token" {
        Thread.sleep(forTimeInterval: 1.0)
        return (Self.response(request, status: 200), Data(tokenJSON.utf8))
      }
      return (Self.response(request, status: 404), Data())
    }

    let refresh = Task { try await self.service.refreshTokens() }
    for _ in 0..<200 {
      if log.requests.contains(where: { $0.url?.path == "/o/token" }) { break }
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(log.requests.contains { $0.url?.path == "/o/token" }, "the refresh must have been sent before the logout")

    await service.logout()

    do {
      _ = try await refresh.value
      XCTFail("expected cancelled: the logout cancels the refresh")
    } catch AuthError.cancelled {
      // expected
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    let access = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    let storedRefresh = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.refreshToken)
    XCTAssertNil(access, "a cancelled refresh must not rewrite the tokens after the logout")
    XCTAssertNil(storedRefresh)
    XCTAssertFalse(service.isGeoGarageAuthenticated)
  }

  func testLogoutRemovesPackageSecret() async throws {
    try await mockKeychain.save(token: "access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "s3cret", for: GeoGaragePartnerSecretService.keychainAccount)

    await service.logout()

    let secret = try await mockKeychain.retrieveToken(for: GeoGaragePartnerSecretService.keychainAccount)
    XCTAssertNil(secret, "the decryption secret goes away with the session")
    let access = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    XCTAssertNil(access)
  }

  func testURLs() {
    XCTAssertEqual(service.discoverURL, URL(string: "https://geogarage.com/"))
    XCTAssertEqual(service.accountManagementURL, URL(string: "https://accounts.geogarage.com/"))
    XCTAssertEqual(service.createAccountURL, URL(string: "https://accounts.geogarage.com/"))
  }

  @MainActor
  func testBootstrapWithoutTokenLoadsCachedLayersForOfflineUse() async throws {
    preferencesService.geoGarageCustomerID = "cus_123"
    let testLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([testLayer])

    await service.bootstrap()

    XCTAssertFalse(service.isGeoGarageAuthenticated)
    XCTAssertEqual(preferencesService.geoGarageCustomerID, "cus_123", "customerID must be preserved for offline package decryption")
    XCTAssertEqual(service.availableLayers.count, 1, "availableLayers must retain cached layers for offline charts")
    XCTAssertEqual(service.availableLayers.first?.layer, "shom")
  }

  @MainActor
  func testBootstrapWithTokenLoadsCachedLayers() async throws {
    try await mockKeychain.save(token: "valid-access", for: GeoGarageKeychainKeys.accessToken)
    let testLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([testLayer])

    await service.bootstrap()

    XCTAssertTrue(service.isGeoGarageAuthenticated)
    XCTAssertEqual(service.availableLayers.count, 1)
    XCTAssertEqual(service.availableLayers.first?.layer, "shom")
  }

  @MainActor
  func testAvailableLayersReturnsCachedLayersEvenWhenOffline() async throws {
    let testLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([testLayer])
    _ = await layerRepository.loadCachedLayers()

    service.isGeoGarageAuthenticated = false
    XCTAssertEqual(service.availableLayers.count, 1, "availableLayers must remain accessible offline to enable layer selection")
  }

  @MainActor
  func testLogoutClearsCustomerIDAndCache() async throws {
    preferencesService.geoGarageCustomerID = "cus_456"
    try await mockKeychain.save(token: "valid-access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "cus_456", for: GeoGarageKeychainKeys.customerID)
    let testLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([testLayer])

    await service.logout()

    XCTAssertNil(preferencesService.geoGarageCustomerID)
    let storedCust = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.customerID)
    XCTAssertNil(storedCust, "customerID must be removed from Keychain on logout")
    XCTAssertFalse(service.isGeoGarageAuthenticated)
    XCTAssertTrue(service.availableLayers.isEmpty)
  }

  @MainActor
  func testFetchAccountSettings_cancelledTask_throwsCancelledInsteadOfReturningCache() async throws {
    let cachedLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([cachedLayer])
    _ = await layerRepository.loadCachedLayers()

    let settingsJSON = self.settingsJSON
    MockURLProtocol.setHandler { request in
      (Self.response(request, status: 200), Data(settingsJSON.utf8))
    }

    let task = Task { @MainActor in
      try await service.fetchAccountSettings(accessToken: "valid-access")
    }
    task.cancel()

    do {
      _ = try await task.value
      XCTFail("Expected AuthError.cancelled")
    } catch let error as AuthError {
      guard case .cancelled = error else {
        return XCTFail("Expected AuthError.cancelled, got \(error)")
      }
    }
  }

  @MainActor
  func testRefreshTokens_concurrentLogout_leavesLoggedOutAndClearsKeychain() async throws {
    try await mockKeychain.save(token: "old-access", for: GeoGarageKeychainKeys.accessToken)
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    service.isGeoGarageAuthenticated = true

    let tokenJSON = self.tokenJSON
    let requestStarted = expectation(description: "Token refresh request reached URLProtocol")
    let responseGate = DispatchSemaphore(value: 0)
    defer {
      responseGate.signal()
    }
    MockURLProtocol.setHandler { request in
      requestStarted.fulfill()
      _ = responseGate.wait(timeout: .now() + 5.0)
      return (Self.response(request, status: 200), Data(tokenJSON.utf8))
    }

    let refreshTask = Task { @MainActor in
      try await service.refreshTokens()
    }

    await fulfillment(of: [requestStarted], timeout: 2.0)
    await service.logout()
    responseGate.signal()

    do {
      _ = try await refreshTask.value
      XCTFail("Expected AuthError.cancelled after concurrent logout")
    } catch let error as AuthError {
      guard case .cancelled = error else {
        return XCTFail("Expected AuthError.cancelled, got \(error)")
      }
    }

    XCTAssertFalse(service.isGeoGarageAuthenticated)
    let storedAccess = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.accessToken)
    let storedRefresh = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.refreshToken)
    XCTAssertNil(storedAccess)
    XCTAssertNil(storedRefresh)
  }

  @MainActor
  func testRefreshTokens_whenKeychainSaveFails_propagatesKeychainError() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    service.isGeoGarageAuthenticated = false

    let tokenJSON = self.tokenJSON
    let keychain = mockKeychain
    MockURLProtocol.setHandler { request in
      keychain?.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))
      return (Self.response(request, status: 200), Data(tokenJSON.utf8))
    }

    do {
      _ = try await service.refreshTokens()
      XCTFail("Expected KeychainError.unexpectedStatus to propagate")
    } catch let error as KeychainError {
      XCTAssertEqual(error, .unexpectedStatus(errSecInteractionNotAllowed))
    }

    XCTAssertFalse(service.isGeoGarageAuthenticated)
  }

  func testAuthenticate_whenClientIDMissing_throwsNotConfiguredWithoutOpeningBrowser() async {
    let unconfiguredService = GeoGarageAuthService(
      preferencesService: preferencesService,
      layerRepository: layerRepository,
      keychainManager: mockKeychain,
      session: session,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )
    XCTAssertFalse(unconfiguredService.isGeoGarageConfigured)

    do {
      _ = try await unconfiguredService.authenticate(presenter: presenter)
      XCTFail("Expected AuthError.notConfigured")
    } catch let error as AuthError {
      guard case .notConfigured = error else {
        return XCTFail("Expected AuthError.notConfigured, got \(error)")
      }
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
    XCTAssertNil(presenter.lastAuthorizeURL)
  }

  func testRefreshTokens_whenClientIDMissing_throwsNotConfigured() async throws {
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    let unconfiguredService = GeoGarageAuthService(
      preferencesService: preferencesService,
      layerRepository: layerRepository,
      keychainManager: mockKeychain,
      session: session,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    do {
      _ = try await unconfiguredService.refreshTokens()
      XCTFail("Expected AuthError.notConfigured")
    } catch let error as AuthError {
      guard case .notConfigured = error else {
        return XCTFail("Expected AuthError.notConfigured, got \(error)")
      }
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  func testBootstrap_whenClientIDMissing_remainsUnauthenticatedEvenWithStoredToken() async throws {
    try await mockKeychain.save(token: "stored-access", for: GeoGarageKeychainKeys.accessToken)
    let unconfiguredService = GeoGarageAuthService(
      preferencesService: preferencesService,
      layerRepository: layerRepository,
      keychainManager: mockKeychain,
      session: session,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    await unconfiguredService.bootstrap()

    XCTAssertFalse(unconfiguredService.isGeoGarageConfigured)
    XCTAssertFalse(unconfiguredService.isGeoGarageAuthenticated)
  }

  @MainActor
  func testBootstrap_whenKeychainInteractionNotAllowed_preservesAuthStateAndMarksDeferred() async throws {
    service.isGeoGarageAuthenticated = true
    let cachedLayer = GeoGarageLayer(layer: "shom", brandName: "SHOM", versionDate: "2026-01-01", validUntil: "2027-01-01")
    await layerRepository.saveLayers([cachedLayer])
    mockKeychain.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))

    await service.bootstrap()

    XCTAssertTrue(service.isGeoGarageAuthenticated, "Keychain lock (BFU) must not falsely sign out an authenticated session")
    XCTAssertTrue(service.isDeferredForProtectedData)
    XCTAssertEqual(service.availableLayers.map(\.layer), ["shom"], "Cached SQLite layers must still load when Keychain is locked")

    // Once unlocked with no token in Keychain (`nil`), auth resets cleanly to `false` and clears deferred flag
    mockKeychain.setStubbedError(nil)
    await service.bootstrap()

    XCTAssertFalse(service.isGeoGarageAuthenticated)
    XCTAssertFalse(service.isDeferredForProtectedData)
  }

  @MainActor
  func testBootstrap_whenPermanentNonBFUKeychainErrorOccurs_clearsAuthWithoutDeferring() async throws {
    service.isGeoGarageAuthenticated = true
    mockKeychain.setStubbedError(.decodingFailed)

    await service.bootstrap()

    XCTAssertFalse(service.isGeoGarageAuthenticated, "Permanent non-BFU Keychain error must not preserve stale authenticated state")
    XCTAssertFalse(service.isDeferredForProtectedData, "Permanent non-BFU Keychain error must not leave isDeferredForProtectedData = true")
  }

  @MainActor
  func testRefreshTokens_clearsDeferredProtectedDataFlagOnSuccess() async throws {
    mockKeychain.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))
    await service.bootstrap()
    XCTAssertTrue(service.isDeferredForProtectedData)

    mockKeychain.setStubbedError(nil)
    try await mockKeychain.save(token: "old-refresh", for: GeoGarageKeychainKeys.refreshToken)
    installPortalHandler(log: RequestLog())

    _ = try await service.refreshTokens()

    XCTAssertTrue(service.isGeoGarageAuthenticated)
    XCTAssertFalse(service.isDeferredForProtectedData)
  }
}


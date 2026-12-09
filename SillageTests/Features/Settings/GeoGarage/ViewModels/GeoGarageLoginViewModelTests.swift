//
//  GeoGarageLoginViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SwiftUI
@testable import Sillage

@MainActor
final class GeoGarageLoginViewModelTests: XCTestCase {

  private func makeSessionServices(
    authService: MockGeoGarageAuthService,
    messageService: MessageService
  ) -> (catalog: ChartCatalogService, session: GeoGarageSessionService) {
    let preferencesService = MockPreferencesService()
    let configuration = AppConfiguration(geoGarageClientID: "test_client_id")
    let catalog = ChartCatalogService(
      preferencesService: preferencesService,
      configuration: configuration
    )
    let session = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalog,
      messageService: messageService,
      keychainManager: MockKeychainManager(),
      configuration: configuration
    )
    session.start()
    return (catalog, session)
  }

  @MainActor
  private final class MockDownloadRepo: GeoGarageDownloadRepositoryProtocol {
    var downloads: [OfflineChartDownload] = []
    func load() async {}
    func save(_ download: OfflineChartDownload) async throws { downloads.append(download) }
    func delete(id: UUID) async throws { downloads.removeAll { $0.id == id } }
    func lastDownloadDate(for layerID: String) -> Date? { nil }
    func fetchLastDownloadDate(for layerID: String) async throws -> Date? { nil }
  }

  func testAuthenticationFailureSetsErrorMessage() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailAuthenticate = true
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertNotNil(viewModel.errorMessage, "An error message should be set on auth failure")
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertFalse(viewModel.isLoading)
  }

  func testLoginHandsThePresenterToTheAuthService() async {
    let mockAuthService = MockGeoGarageAuthService()
    let presenter = MockGeoGarageAuthorizationPresenter()
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: presenter)

    XCTAssertTrue((mockAuthService.lastPresenter as? MockGeoGarageAuthorizationPresenter) === presenter)
    XCTAssertTrue(viewModel.isAuthorizationReady)
  }

  func testSuccessfulLoginClearsGeoGarageMessages() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error", detail: "Invalid credentials", severity: .error, category: .geoGarage))
    XCTAssertEqual(messageService.messages.count, 1)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertTrue(viewModel.isAuthorizationReady)
    XCTAssertNil(viewModel.errorMessage)
    XCTAssertEqual(messageService.messages.count, 0, "Successful login should clear .geoGarage messages in MessageService")
  }

  func testSuccessfulLoginClearsOnlyGeoGarageMessagesWhenMultipleCategoriesExist() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error 1", detail: "Invalid password", severity: .error, category: .geoGarage))
    messageService.post(AppMessage(title: "Network Offline", detail: "No Wi-Fi/Cellular", severity: .warning, category: .network))
    messageService.post(AppMessage(title: "Weather Alert", detail: "Gale force 8", severity: .warning, category: .weather))
    messageService.post(AppMessage(title: "Auth Error 2", detail: "Account expired", severity: .error, category: .geoGarage))
    XCTAssertEqual(messageService.messages.count, 4)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertTrue(viewModel.isAuthorizationReady)
    XCTAssertEqual(messageService.messages.count, 2, "Successful login should clear ONLY .geoGarage messages")
    let remainingCategories = Set(messageService.messages.map { $0.category })
    XCTAssertTrue(remainingCategories.contains(.network))
    XCTAssertTrue(remainingCategories.contains(.weather))
    XCTAssertFalse(remainingCategories.contains(.geoGarage))
  }

  func testSuccessfulLoginSucceeds() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertTrue(viewModel.isAuthorizationReady)
    XCTAssertNil(viewModel.errorMessage)
  }

  func testCancelledSignInLeavesNoErrorAndIsNotReady() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.authErrorToThrow = .cancelled
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertNil(viewModel.errorMessage, "Closing the GeoGarage page is not an error")
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertFalse(viewModel.isLoading)
  }

  func testAccessDeniedSetsSpecificErrorMessage() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.authErrorToThrow = .accessDenied
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertEqual(viewModel.errorMessage, AuthError.accessDenied.localizedDescription)
  }

  func testSettingsFailureAfterSignInSetsErrorMessage() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailFetchAccountSettings = true
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertEqual(viewModel.errorMessage, AuthError.tokenExpired.localizedDescription)
  }

  func testViewStateReflectsAuthenticationAndErrors() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    let mockKeychain = MockKeychainManager()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: mockKeychain
    )

    XCTAssertNil(viewModel.isAuthenticated)
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .checking)

    await viewModel.refreshAuthenticationStatus()
    XCTAssertEqual(viewModel.isAuthenticated, false)
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .unauthenticated(error: nil))

    viewModel.errorMessage = "boom"
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .unauthenticated(error: "boom"))

    viewModel.errorMessage = nil
    try await mockKeychain.save(token: "tok", for: GeoGarageKeychainKeys.accessToken)
    await viewModel.refreshAuthenticationStatus()
    XCTAssertEqual(viewModel.isAuthenticated, true)
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .authenticated)

    mockAuthService.authError = AuthError.tokenExpired
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .authenticationError(error: AuthError.tokenExpired.localizedDescription))
  }

  func testRefreshAuthenticationStatusHandlesKeychainError() async {
    let mockAuthService = MockGeoGarageAuthService()
    let mockKeychain = MockKeychainManager()
    mockKeychain.setStubbedError(.unexpectedStatus(errSecAuthFailed))
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: mockKeychain
    )

    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .checking)

    await viewModel.refreshAuthenticationStatus()

    XCTAssertEqual(viewModel.isAuthenticated, false)
    XCTAssertEqual(viewModel.viewState(authService: mockAuthService), .unauthenticated(error: nil))
  }

  func testLoginAndLogoutUpdateIsAuthenticatedState() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    XCTAssertNil(viewModel.isAuthenticated)
    await viewModel.refreshAuthenticationStatus()
    XCTAssertEqual(viewModel.isAuthenticated, false)

    let loginResult = await viewModel.login(
      authService: mockAuthService,
      messageService: messageService,
      presenter: MockGeoGarageAuthorizationPresenter()
    )
    XCTAssertTrue(loginResult)
    XCTAssertEqual(viewModel.isAuthenticated, true)

    await viewModel.performLogout(
      sessionService: sessionService,
      messageService: messageService
    )
    XCTAssertEqual(viewModel.isAuthenticated, false)
  }

  func testLogoutClearsGeoGarageMessagesAndDelegatesToSessionService() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error", detail: "Invalid credentials", severity: .error, category: .geoGarage))
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )
    viewModel.availableLayers = [GeoGarageLayer(layer: "l1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")]
    viewModel.isAuthorizationReady = true
    mockAuthService.availableLayers = viewModel.availableLayers
    sessionService.clearGeoGarageMessages()

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertTrue(viewModel.availableLayers.isEmpty)
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertTrue(sessionService.availableLayers.isEmpty)
    XCTAssertEqual(messageService.messages.count, 0)
  }

  func testLogoutClearsGeoGarageMessagesAndAuthServiceState() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(title: "Auth Error", detail: "Invalid credentials", severity: .error, category: .geoGarage))
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )
    viewModel.availableLayers = [GeoGarageLayer(layer: "l1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")]
    viewModel.isAuthorizationReady = true

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertTrue(viewModel.availableLayers.isEmpty)
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertFalse(mockAuthService.isGeoGarageAuthenticated)
    XCTAssertEqual(messageService.messages.count, 0)
  }

  // MARK: - Package decryption secret

  func testSecretFailureAfterSignInPostsWarningButStaysReady() async {
    let mockAuthService = MockGeoGarageAuthService()
    let secretService = MockGeoGaragePartnerSecretService()
    secretService.errorToThrow = .noProfile
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: secretService,
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertTrue(viewModel.isAuthorizationReady, "a missing secret does not block the sign-in")
    XCTAssertNil(viewModel.errorMessage)
    XCTAssertEqual(messageService.messages.count, 1)
    XCTAssertEqual(
      messageService.messages.first?.category,
      .offlineCharts,
      "dedicated category: clearing .geoGarage on every auth success would erase the warning before the user sees it"
    )
    XCTAssertEqual(messageService.messages.first?.severity, .warning)
  }

  /// `GeoGarageSessionService.handleLoginSuccess` calls `clearGeoGarageMessages()` after a sign-in,
  /// and the silent layer fetch does the same on every success: the offline warning must survive both.
  func testOfflineChartsWarningSurvivesAuthSuccessClear() async {
    let mockAuthService = MockGeoGarageAuthService()
    let secretService = MockGeoGaragePartnerSecretService()
    secretService.errorToThrow = .noProfile
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: secretService,
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())
    XCTAssertEqual(messageService.messages.count, 1)

    sessionService.clearGeoGarageMessages()

    XCTAssertEqual(messageService.messages.count, 1, "the offline warning must not go away with the authentication messages")
    XCTAssertEqual(messageService.messages.first?.category, .offlineCharts)
  }

  func testLogoutClearsOfflineChartsWarning() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    messageService.post(AppMessage(
      title: "Offline Charts Unavailable",
      detail: "GeoGarage did not provide the decryption secret.",
      severity: .warning,
      category: .offlineCharts
    ))
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertTrue(
      messageService.messages.isEmpty,
      "signed out, no secret is expected anymore: the offline warning must go away"
    )
  }

  // MARK: - Double tap on "Sign in"

  func testSecondLoginWhileLoadingIsIgnored() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.holdsAuthenticate = true
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    let first = Task { @MainActor in
      await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())
    }
    var spins = 0
    while mockAuthService.authenticateCallCount == 0 && spins < 1000 {
      await Task.yield()
      spins += 1
    }
    XCTAssertEqual(mockAuthService.authenticateCallCount, 1, "the first sign-in must be in flight")
    XCTAssertTrue(viewModel.isLoading, "isLoading must be set before the first suspension point")

    // Second tap while the authorization page is still open.
    let second = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())
    XCTAssertFalse(second, "the second tap is ignored")
    mockAuthService.releaseAuthenticate()
    let firstResult = await first.value

    XCTAssertTrue(firstResult)
    XCTAssertEqual(mockAuthService.authenticateCallCount, 1, "a double tap must open a single authorization page")
    XCTAssertFalse(viewModel.isLoading)
  }

  /// Sheet dismissed during /partners/me/: the cancellation must not become an "unknown error".
  func testSecretCancellationDuringSignInStaysSilent() async {
    let mockAuthService = MockGeoGarageAuthService()
    let secretService = MockGeoGaragePartnerSecretService()
    secretService.errorToThrow = .cancelled
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: secretService,
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertNil(viewModel.errorMessage, "a cancellation is not an error to display")
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertTrue(messageService.messages.isEmpty)
  }

  func testSecretIsRefreshedWithTheFreshAccessToken() async {
    let mockAuthService = MockGeoGarageAuthService()
    let secretService = MockGeoGaragePartnerSecretService()
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: secretService,
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    _ = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertEqual(secretService.receivedAccessTokens, ["mock_access"])
  }

  // MARK: - Login context

  func testContextInjectionPreservedImmutably() {
    let setupVM = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      context: .initialSetup,
      keychainManager: MockKeychainManager()
    )
    XCTAssertEqual(setupVM.context, .initialSetup)

    let reauthVM = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      context: .reauthentication,
      keychainManager: MockKeychainManager()
    )
    XCTAssertEqual(reauthVM.context, .reauthentication)
  }

  func testAsyncLoginReturnsSuccessAndDecouplesChartViewModel() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      context: .initialSetup,
      keychainManager: MockKeychainManager()
    )

    let success = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    if success {
      sessionService.handleLoginSuccess(
        context: viewModel.context,
        availableLayers: viewModel.availableLayers
      )
    }

    XCTAssertTrue(success)
    XCTAssertTrue(viewModel.isAuthorizationReady)
    XCTAssertNil(viewModel.errorMessage)
  }

  func testFailedLoginReturnsFalse() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailAuthenticate = true
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    let success = await viewModel.login(authService: mockAuthService, messageService: messageService, presenter: MockGeoGarageAuthorizationPresenter())

    XCTAssertFalse(success)
  }

  func testURLs() {
    let mockAuthService = MockGeoGarageAuthService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.discoverURL(authService: mockAuthService), URL(string: "https://geogarage.com/"))
    XCTAssertEqual(viewModel.accountManagementURL(authService: mockAuthService), URL(string: "https://accounts.geogarage.com/"))
    XCTAssertEqual(viewModel.createAccountURL(authService: mockAuthService), URL(string: "https://accounts.geogarage.com/"))
  }

  func testLogoutDoesNotPolluteStandardUserDefaults() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (catalogService, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test", layerID: "shom"))
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    let beforeValue = UserDefaults.standard.string(forKey: "chartSource")
    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)
    let afterValue = UserDefaults.standard.string(forKey: "chartSource")

    XCTAssertEqual(catalogService.currentChartSource, .openSeaMap)
    XCTAssertEqual(beforeValue, afterValue, "Running performLogout in tests must not mutate UserDefaults.standard")
  }

  func testLogoutDeletesPhysicalMBTilesFilesAndRecords() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)

    let testFileName = "test_logout_\(UUID().uuidString).mbtiles"
    let relativePath = "Charts/\(testFileName)"
    let mockDownloadRepo = MockDownloadRepo()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: relativePath,
      md5: "abc",
      zoomMax: 12,
      boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))"
    )
    mockDownloadRepo.downloads = [download]

    guard let fileURL = download.resolvedFileURL() else {
      XCTFail("resolvedFileURL should not be nil")
      return
    }

    try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "dummy mbtiles content".write(to: fileURL, atomically: true, encoding: .utf8)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: mockDownloadRepo,
      keychainManager: MockKeychainManager()
    )

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "Physical file must be deleted upon logout")
    XCTAssertTrue(mockDownloadRepo.downloads.isEmpty, "Download repository records must be cleaned up upon logout")
  }

  func testLogoutCleansUpDatabaseRecordEvenIfFileAlreadyMissing() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)

    let mockDownloadRepo = MockDownloadRepo()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/non_existent_file_\(UUID().uuidString).mbtiles",
      md5: "abc",
      zoomMax: 12,
      boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))"
    )
    mockDownloadRepo.downloads = [download]

    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: mockDownloadRepo,
      keychainManager: MockKeychainManager()
    )

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertTrue(mockDownloadRepo.downloads.isEmpty, "Missing file on disk must not prevent database record cleanup")
  }

  // MARK: - Offline Charts Confirmation

  func testHasOfflineChartsWhenEmpty() {
    let mockOfflineMapManager = MockOfflineMapManager()
    let mockDownloadRepo = MockDownloadRepo()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: mockOfflineMapManager,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: mockDownloadRepo,
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.offlineChartsCount, 0)
    XCTAssertFalse(viewModel.hasOfflineCharts)
  }

  func testHasOfflineChartsWithCaasDownloads() {
    let mockOfflineMapManager = MockOfflineMapManager()
    let mockDownloadRepo = MockDownloadRepo()
    mockDownloadRepo.downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "SHOM",
        downloadDate: Date(),
        relativePath: "Charts/test.mbtiles",
        md5: "abc",
        zoomMax: 12,
        boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))"
      )
    ]
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: mockOfflineMapManager,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: mockDownloadRepo,
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.offlineChartsCount, 1)
    XCTAssertTrue(viewModel.hasOfflineCharts)
  }

  func testHasOfflineChartsWithLegacyPacks() {
    let mockOfflineMapManager = MockOfflineMapManager()
    mockOfflineMapManager.downloadedRegions = [
      OfflineRegionInfo(
        id: "pack-1",
        name: "Test Region",
        sizeInBytes: 1024,
        isComplete: true,
        progress: 1.0,
        expectedResources: 10,
        completedResources: 10,
        estimatedTimeRemaining: nil
      )
    ]
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: mockOfflineMapManager,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.offlineChartsCount, 1)
    XCTAssertTrue(viewModel.hasOfflineCharts)
  }

  func testOfflineChartsCountCombined() {
    let mockOfflineMapManager = MockOfflineMapManager()
    mockOfflineMapManager.downloadedRegions = [
      OfflineRegionInfo(
        id: "pack-1",
        name: "Test Region",
        sizeInBytes: 1024,
        isComplete: true,
        progress: 1.0,
        expectedResources: 10,
        completedResources: 10,
        estimatedTimeRemaining: nil
      )
    ]
    let mockDownloadRepo = MockDownloadRepo()
    mockDownloadRepo.downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "SHOM",
        downloadDate: Date(),
        relativePath: "Charts/test.mbtiles",
        md5: "abc",
        zoomMax: 12,
        boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))"
      )
    ]
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: mockOfflineMapManager,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: mockDownloadRepo,
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.offlineChartsCount, 2)
    XCTAssertTrue(viewModel.hasOfflineCharts)
  }

  func testOfflineChartsCountWhenRepositoryIsNil() {
    let mockOfflineMapManager = MockOfflineMapManager()
    mockOfflineMapManager.downloadedRegions = [
      OfflineRegionInfo(
        id: "pack-1",
        name: "Test Region",
        sizeInBytes: 1024,
        isComplete: true,
        progress: 1.0,
        expectedResources: 10,
        completedResources: 10,
        estimatedTimeRemaining: nil
      )
    ]
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: mockOfflineMapManager,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: nil,
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(viewModel.offlineChartsCount, 1)
    XCTAssertTrue(viewModel.hasOfflineCharts)
  }

  func testLogoutWhenRepositoryIsNilSucceeds() async {
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let (_, sessionService) = makeSessionServices(authService: mockAuthService, messageService: messageService)

    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: nil,
      keychainManager: MockKeychainManager()
    )
    viewModel.availableLayers = [GeoGarageLayer(layer: "l1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")]
    viewModel.isAuthorizationReady = true

    await viewModel.performLogout(sessionService: sessionService, messageService: messageService)

    XCTAssertTrue(viewModel.availableLayers.isEmpty)
    XCTAssertFalse(viewModel.isAuthorizationReady)
  }

  // MARK: - Swift Concurrency CancellationError

  func testAuthenticateCancellationErrorLeavesNoErrorAndResetsLoading() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.rawAuthenticateErrorToThrow = CancellationError()
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    let result = await viewModel.login(
      authService: mockAuthService,
      messageService: messageService,
      presenter: MockGeoGarageAuthorizationPresenter()
    )

    XCTAssertFalse(result)
    XCTAssertNil(viewModel.errorMessage, "CancellationError must not surface an Unknown error in the UI")
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertFalse(viewModel.isLoading, "isLoading must be reset via defer on cancellation")
    XCTAssertTrue(messageService.messages.isEmpty)
  }

  func testSecretRefreshCancellationErrorLeavesNoErrorAndNoOfflineWarning() async {
    let mockAuthService = MockGeoGarageAuthService()
    let secretService = MockGeoGaragePartnerSecretService()
    secretService.rawErrorToThrow = CancellationError()
    let messageService = MessageService()
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: secretService,
      downloadRepository: MockDownloadRepo(),
      keychainManager: MockKeychainManager()
    )

    let result = await viewModel.login(
      authService: mockAuthService,
      messageService: messageService,
      presenter: MockGeoGarageAuthorizationPresenter()
    )

    XCTAssertFalse(result)
    XCTAssertNil(viewModel.errorMessage, "CancellationError during secret refresh must exit silently")
    XCTAssertFalse(viewModel.isAuthorizationReady)
    XCTAssertFalse(viewModel.isLoading, "isLoading must be reset via defer on cancellation")
    XCTAssertTrue(messageService.messages.isEmpty, "CancellationError during secret refresh must not post an offline charts warning")
  }

  private actor SuspendingKeychainManager: KeychainManaging {
    private var token: String?
    private var errorToThrow: KeychainError?
    private var holdNextRetrieve = false
    private var retrieveWaiter: CheckedContinuation<Void, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private(set) var retrieveCallCount = 0

    init(initialToken: String? = nil) {
      self.token = initialToken
    }

    func configureNextRetrieve(hold: Bool, token: String? = nil, error: KeychainError? = nil) {
      self.holdNextRetrieve = hold
      self.token = token
      self.errorToThrow = error
    }

    func waitUntilRetrieveEntered() async {
      if retrieveWaiter != nil { return }
      await withCheckedContinuation { continuation in
        enteredWaiter = continuation
      }
    }

    func resumeRetrieve() {
      let waiter = retrieveWaiter
      retrieveWaiter = nil
      waiter?.resume()
    }

    func save(token: String, for account: String) async throws(KeychainError) {
      self.token = token
    }

    func retrieveToken(for account: String) async throws(KeychainError) -> String? {
      retrieveCallCount += 1
      if holdNextRetrieve {
        holdNextRetrieve = false
        await withCheckedContinuation { continuation in
          retrieveWaiter = continuation
          let entered = enteredWaiter
          enteredWaiter = nil
          entered?.resume()
        }
      }
      if let errorToThrow {
        throw errorToThrow
      }
      return token
    }

    func deleteToken(for account: String) async throws(KeychainError) {
      token = nil
    }

    func migrateAccessibilityIfNeeded(for accounts: [String]) async throws(KeychainError) {
      if let errorToThrow {
        throw errorToThrow
      }
    }
  }

  func testRefreshAuthenticationStatusPreCancelledDoesNotQueryKeychainOrInvalidateInFlightRefresh() async {
    let keychain = SuspendingKeychainManager(initialToken: "valid-token")
    await keychain.configureNextRetrieve(hold: true, token: "valid-token")
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: keychain
    )

    // Start a legitimate refresh and wait until it is suspended inside Keychain.
    let inFlightRefresh = Task { @MainActor in
      await viewModel.refreshAuthenticationStatus()
    }
    await keychain.waitUntilRetrieveEntered()

    // Launch a pre-cancelled refresh while the legitimate one is in flight.
    let preCancelledTask = Task { @MainActor in
      await viewModel.refreshAuthenticationStatus()
    }
    preCancelledTask.cancel()
    await preCancelledTask.value

    let callsDuringInFlight = await keychain.retrieveCallCount
    XCTAssertEqual(callsDuringInFlight, 1, "A pre-cancelled refresh must return before reading Keychain")

    // Completing the legitimate refresh must still update `isAuthenticated` (its generation must
    // not have been invalidated by the pre-cancelled task).
    await keychain.resumeRetrieve()
    await inFlightRefresh.value

    XCTAssertEqual(viewModel.isAuthenticated, true)
  }

  func testRefreshAuthenticationStatusInFlightCancellationPreservesIsAuthenticated() async {
    let keychain = SuspendingKeychainManager(initialToken: "valid-token")
    let viewModel = GeoGarageLoginViewModel(
      offlineMapManager: MockOfflineMapManager(),
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      downloadRepository: MockDownloadRepo(),
      keychainManager: keychain
    )

    await viewModel.refreshAuthenticationStatus()
    XCTAssertEqual(viewModel.isAuthenticated, true)

    // Suspend the next Keychain read and make it fail with a KeychainError upon resumption.
    await keychain.configureNextRetrieve(hold: true, error: .unexpectedStatus(errSecAuthFailed))
    let inFlightTask = Task { @MainActor in
      await viewModel.refreshAuthenticationStatus()
    }
    await keychain.waitUntilRetrieveEntered()

    // Cancel while the Keychain call is in flight, then let it resume and throw.
    inFlightTask.cancel()
    await keychain.resumeRetrieve()
    await inFlightTask.value

    XCTAssertEqual(viewModel.isAuthenticated, true, "An in-flight cancelled refresh must not overwrite isAuthenticated")
  }
}

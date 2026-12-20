//
//  OfflineSelectionViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-01.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
import Observation
@testable import Sillage

@MainActor
final class OfflineSelectionViewModelTests: XCTestCase {

  private var mockKeychain: MockKeychainManager!

  override func setUp() async throws {
    try await super.setUp()
    mockKeychain = MockKeychainManager()
    try await mockKeychain.save(token: "token123", for: GeoGarageKeychainKeys.accessToken)
  }

  override func tearDown() async throws {
    mockKeychain = nil
    try await super.tearDown()
  }

  // MARK: - Mocks

  private final class MockChartDownloader: GeoGarageChartDownloaderProtocol, @unchecked Sendable {
    var shouldThrowError: Error?
    var deletedIDs: [UUID] = []
    var downloadedRecord: OfflineChartDownload?

    func download(
      packageID: UUID,
      downloadURL: URL,
      expectedMD5: String,
      layerID: String,
      layerName: String,
      boundsWKT: String,
      zoomMax: Int?,
      accessToken: String,
      localID: UUID? = nil,
      progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws(CaasError) -> OfflineChartDownload {
      let appliedZoomMax = zoomMax ?? AppConstants.Cartography.Zoom.defaultOfflineZoomMax
      if let error = shouldThrowError {
        if let caas = error as? CaasError {
          throw caas
        }
        throw CaasError.requestFailed(statusCode: 500)
      }

      if let downloadedRecord {
        return downloadedRecord
      }

      let recordID = localID ?? packageID
      return OfflineChartDownload(
        id: recordID,
        layerID: layerID,
        layerName: layerName,
        downloadDate: Date(),
        relativePath: "Charts/\(recordID.uuidString.lowercased()).mbtiles",
        md5: expectedMD5,
        zoomMax: appliedZoomMax,
        boundsWKT: boundsWKT
      )
    }

    var deleteError: CaasError?

    func deleteLocalChart(id: UUID) async throws(CaasError) {
      if let deleteError {
        throw deleteError
      }
      deletedIDs.append(id)
    }
  }

  private final class MockPackageService: GeoGaragePackageServiceProtocol, @unchecked Sendable {
    var packageIDToReturn = UUID()
    var statusSequence: [PackageStatusResponse] = []
    var shouldThrowOnRequest: Error?

    func requestPackage(
      _ request: PackageRequest,
      accessToken: String
    ) async throws(CaasError) -> UUID {
      if let error = shouldThrowOnRequest {
        if let caas = error as? CaasError {
          throw caas
        }
        throw CaasError.requestFailed(statusCode: 500)
      }
      return packageIDToReturn
    }

    func fetchStatus(packageID: UUID, accessToken: String) async throws(CaasError) -> PackageStatusResponse {
      PackageStatusResponse(
        uuid: packageID,
        state: .success,
        tileNumbers: 100,
        tilesPerSec: 20,
        monitor: "100/100",
        eta: nil,
        url: "https://caas.geogarage.com/downloads/\(packageID.uuidString.lowercased())/chart.mbtiles",
        md5: "d41d8cd98f00b204e9800998ecf8427e",
        size: 1024 * 1024,
        error: nil
      )
    }

    func deletePackage(packageID: UUID, accessToken: String) async throws(CaasError) {}

    func pollUntilComplete(
      packageID: UUID,
      accessToken: String,
      initialInterval: Duration,
      maxInterval: Duration,
      backoffMultiplier: Double,
      timeout: Duration
    ) async -> AsyncThrowingStream<PackageStatusResponse, Error> {
      let statuses = statusSequence.isEmpty ? [
        PackageStatusResponse(
          uuid: packageID,
          state: .progress,
          tileNumbers: 100,
          tilesPerSec: 10,
          monitor: "50/100",
          eta: nil,
          url: nil,
          md5: nil,
          size: nil,
          error: nil
        ),
        PackageStatusResponse(
          uuid: packageID,
          state: .success,
          tileNumbers: 100,
          tilesPerSec: 20,
          monitor: "100/100",
          eta: nil,
          url: "https://caas.geogarage.com/downloads/\(packageID.uuidString.lowercased())/chart.mbtiles",
          md5: "d41d8cd98f00b204e9800998ecf8427e",
          size: 1024 * 1024,
          error: nil
        )
      ] : statusSequence

      return AsyncThrowingStream { continuation in
        let task = Task {
          for status in statuses {
            if Task.isCancelled {
              continuation.finish(throwing: CancellationError())
              return
            }
            continuation.yield(status)
            do {
              try await Task.sleep(nanoseconds: 10_000_000)
            } catch {
              continuation.finish(throwing: CancellationError())
              return
            }
          }
          continuation.finish()
        }
        continuation.onTermination = { _ in
          task.cancel()
        }
      }
    }
  }

  @MainActor
  private final class MockDownloadRepository: GeoGarageDownloadRepositoryProtocol, @unchecked Sendable {
    var downloads: [OfflineChartDownload] = []
    func load() async {}
    func save(_ download: OfflineChartDownload) async throws {
      if let index = downloads.firstIndex(where: { $0.id == download.id }) {
        downloads[index] = download
      } else {
        downloads.append(download)
      }
    }
    func delete(id: UUID) async throws {
      downloads.removeAll { $0.id == id }
    }
    func lastDownloadDate(for layerID: String) -> Date? { nil }
    func fetchLastDownloadDate(for layerID: String) async throws -> Date? { nil }
  }

  @MainActor
  private final class MockNetworkMonitorService: NetworkMonitorServiceProtocol, @unchecked Sendable {
    var isConnected: Bool = true
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    func setConnected(_ connected: Bool) {
      self.isConnected = connected
      for cont in continuations.values {
        cont.yield(connected)
      }
    }

    func connectionStream() -> AsyncStream<Bool> {
      let id = UUID()
      return AsyncStream { [weak self] continuation in
        guard let self = self else {
          continuation.finish()
          return
        }
        continuation.yield(self.isConnected)
        self.continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
          Task { @MainActor [weak self] in
            self?.continuations.removeValue(forKey: id)
          }
        }
      }
    }
  }

  private final class MockDiskSpaceProvider: DiskSpaceProviderProtocol, @unchecked Sendable {
    var availableBytes: Double = 10_000_000_000 // 10 GB default (sufficient space)

    func availableDiskSpace() -> Measurement<UnitInformationStorage>? {
      Measurement(value: availableBytes, unit: .bytes)
    }
  }

  // MARK: - Helpers

  @MainActor
  private func makeSUT(
    downloader: MockChartDownloader? = nil,
    packageService: MockPackageService? = nil,
    downloadRepository: MockDownloadRepository? = nil,
    networkMonitor: MockNetworkMonitorService? = nil,
    authService: MockGeoGarageAuthService? = nil,
    customDownloadService: GeoGarageDownloadServiceProtocol? = nil,
    diskSpaceProvider: MockDiskSpaceProvider? = nil,
    setupVisibleBounds: Bool = true,
    authenticated: Bool = true,
    messageService: MessageService? = nil,
    offlineMapManager: OfflineMapManagerProtocol? = nil,
    chartCatalogService: ChartCatalogService? = nil
  ) -> (
    sut: OfflineSelectionViewModel,
    downloadService: GeoGarageDownloadServiceProtocol,
    downloader: MockChartDownloader,
    packageService: MockPackageService,
    chartVM: ChartViewModel,
    downloadRepo: MockDownloadRepository,
    networkMonitor: MockNetworkMonitorService,
    prefs: MockPreferencesService
  ) {
    let downloader = downloader ?? MockChartDownloader()
    let packageService = packageService ?? MockPackageService()
    let downloadRepository = downloadRepository ?? MockDownloadRepository()
    let networkMonitor = networkMonitor ?? MockNetworkMonitorService()
    let diskSpaceProvider = diskSpaceProvider ?? MockDiskSpaceProvider()
    let messageService = messageService ?? MessageService()
    let preferences = MockPreferencesService()
    preferences.clearAll()
    if authenticated {
      preferences.geoGarageCustomerID = "cust123"
    } else {
      preferences.geoGarageCustomerID = nil
    }

    let authService = authService ?? MockGeoGarageAuthService()
    let posService = MockPositioningService()
    let dampService = InstrumentDampingService(positioningService: posService)
    let permService = PermissionService(positioningService: posService, notificationService: LocalNotificationService())
    let bgMonService = DefaultBackgroundMonitoringService(positioningService: posService)
    let anchorService = AnchorService(
      positioningService: posService,
      preferencesService: preferences,
      notificationService: LocalNotificationService(),
      permissionService: permService,
      backgroundMonitoringService: bgMonService,
      stateStore: MockAnchorStateStore()
    )
    let catalogService = chartCatalogService ?? ChartCatalogService(
      preferencesService: preferences,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let chartVM = ChartViewModel(
      instrumentDampingService: dampService,
      preferencesService: preferences,
      anchorService: anchorService,
      waypointService: nil,
      chartCatalogService: catalogService
    )

    if setupVisibleBounds {
      chartVM.currentVisibleBounds = GeographicBoundingBox(
        southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
        northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
      )
    }

    let keychain = mockKeychain ?? MockKeychainManager()
    let sessionService = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalogService,
      messageService: messageService,
      keychainManager: keychain,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    sessionService.start()

    let downloadService: GeoGarageDownloadServiceProtocol = customDownloadService ?? GeoGarageDownloadService(
      packageService: packageService,
      downloader: downloader,
      downloadRepository: downloadRepository,
      preferencesService: preferences,
      networkMonitor: networkMonitor,
      diskSpaceProvider: diskSpaceProvider,
      messageService: messageService,
      keychainManager: keychain
    )

    let sut = OfflineSelectionViewModel(
      downloadService: downloadService,
      downloadRepository: downloadRepository,
      preferencesService: preferences,
      chartCamera: chartVM,
      chartCatalogService: catalogService,
      geoGarageSessionService: sessionService,
      offlineMapManager: offlineMapManager ?? MockOfflineMapManager(),
      downloader: downloader,
      keychainManager: keychain
    )
    sut.selectedLayerID = "shom"

    return (sut, downloadService, downloader, packageService, chartVM, downloadRepository, networkMonitor, preferences)
  }

  // MARK: - Selection State Tests

  func testStartDownloadResetsSelectionStateSynchronously() {
    let (viewModel, _, _, _, _, _, _, _) = makeSUT()

    viewModel.isSelectionModeActive = true
    viewModel.zoomMax = 12
    let bounds = GeographicBoundingBox(southWest: .init(latitude: 44, longitude: 0), northEast: .init(latitude: 45, longitude: 1))
    viewModel.updateBoundingBox(bounds)
    viewModel.updateCropRect(CGRect(x: 0, y: 0, width: 100, height: 100))

    viewModel.startDownload(chartSource: nil)

    XCTAssertFalse(viewModel.isSelectionModeActive, "isSelectionModeActive should be false immediately after startDownload")
    XCTAssertNil(viewModel.selectedBounds, "selectedBounds should be reset")
    XCTAssertNil(viewModel.cropRect, "cropRect should be reset")
    XCTAssertEqual(viewModel.zoomMax, 12, "zoomMax should be preserved during async download initiation to preserve UI state in case of failure")
  }

  func testInitialState_isIdle() {
    let (sut, _, _, _, _, _, _, _) = makeSUT()
    XCTAssertEqual(sut.downloadPhase, .idle)
    XCTAssertFalse(sut.isDownloading)
    XCTAssertEqual(sut.zoomMax, AppConstants.Cartography.Zoom.defaultOfflineZoomMax)
  }

  func testStartDownload_withoutVisibleBounds_setsFailedState() {
    let (sut, _, _, _, chartVM, _, _, _) = makeSUT(setupVisibleBounds: false)
    chartVM.currentVisibleBounds = nil

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    if case .failed(let error) = sut.downloadPhase {
      XCTAssertFalse(error.isEmpty)
      XCTAssertTrue(error.contains("viewport") || error.contains("zoom") || error.contains("Pan"))
    } else {
      XCTFail("Expected .failed state when visible bounds are missing, got \(sut.downloadPhase)")
    }
    XCTAssertFalse(sut.isDownloading)
  }

  /// The package request carries the user's token: without one in the Keychain, the download
  /// service must never be called.
  func testStartDownload_withoutAccessToken_failsWithoutCallingTheDownloadService() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)
    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)

    sut.startDownload(chartSource: nil)

    for _ in 0..<100 {
      if mockDownloadService.failDownloadCalled { break }
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(mockDownloadService.failDownloadCalled, "without a token the download must fail immediately")
    XCTAssertTrue(mockDownloadService.lastFailDownloadIsAuthError, "without a token the failure must be marked as an authentication error")
    XCTAssertFalse(mockDownloadService.startDownloadCalled, "no package must be requested")

    // `setUp` assumes a token is present: put it back for the following tests.
    try await mockKeychain.save(token: "token123", for: GeoGarageKeychainKeys.accessToken)
  }

  func testStartDownload_openSeaMapSource_routesToOpenSeaMapDownload() {
    let mockOfflineManager = MockOfflineMapManager()
    let catalogPrefs = MockPreferencesService()
    catalogPrefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: catalogPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let (sut, _, _, _, _, _, _, _) = makeSUT(
      authenticated: false,
      offlineMapManager: mockOfflineManager,
      chartCatalogService: catalogService
    )
    sut.selectedLayerID = ""
    catalogService.selectChartSource(.openSeaMap)

    sut.startDownload(chartSource: .openSeaMap)

    XCTAssertTrue(mockOfflineManager.downloadOpenSeaMapRegionCalled)
    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.selectedBounds)
  }

  func testStartDownload_unauthenticated_setsFailedState() {
    let (sut, _, _, _, _, _, _, _) = makeSUT(authenticated: false)

    sut.startDownload(chartSource: nil)

    if case .failed(let error) = sut.downloadPhase {
      XCTAssertEqual(error, String(localized: "User is not authenticated with GeoGarage. Please login first."))
    } else {
      XCTFail("Expected .failed state when customer ID is missing, got \(sut.downloadPhase)")
    }
    XCTAssertFalse(sut.isDownloading)
  }

  func testStartDownload_unauthenticated_postsAppMessage() {
    let messageService = MessageService()
    let (sut, _, _, _, _, _, _, _) = makeSUT(authenticated: false, messageService: messageService)

    sut.startDownload(chartSource: nil)

    XCTAssertEqual(messageService.messages.count, 1)
    let message = messageService.messages.first
    XCTAssertEqual(message?.category, .offlineCharts)
    XCTAssertEqual(message?.severity, .error)
    XCTAssertEqual(message?.intent, .openSettings(target: .geoGarage))
  }

  func testStartDownload_withoutAccessToken_postsAppMessage() async throws {
    let messageService = MessageService()
    let (sut, _, _, _, _, _, _, _) = makeSUT(authenticated: true, messageService: messageService)
    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)

    sut.startDownload(chartSource: nil)

    for _ in 0..<100 {
      if !messageService.messages.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(messageService.messages.count, 1)
    let message = messageService.messages.first
    XCTAssertEqual(message?.category, .offlineCharts)
    XCTAssertEqual(message?.severity, .error)
    XCTAssertEqual(message?.intent, .openSettings(target: .geoGarage))

    try await mockKeychain.save(token: "token123", for: GeoGarageKeychainKeys.accessToken)
  }

  func testStartDownload_whenKeychainFails_failsWithoutAuthError() async {
    let mockDownloadService = MockGeoGarageDownloadService()
    let messageService = MessageService()
    let (sut, _, _, _, _, _, _, _) = makeSUT(
      customDownloadService: mockDownloadService,
      authenticated: true,
      messageService: messageService
    )
    mockKeychain.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))
    defer { mockKeychain.setStubbedError(nil) }

    sut.startDownload(chartSource: nil)

    for _ in 0..<100 {
      if mockDownloadService.failDownloadCalled { break }
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(mockDownloadService.failDownloadCalled)
    XCTAssertFalse(mockDownloadService.lastFailDownloadIsAuthError, "Keychain error must not be reported as an authentication error")
    XCTAssertFalse(mockDownloadService.startDownloadCalled)
  }

  func testStartDownload_withoutAvailableOrSelectedLayer_setsFailedState() {
    let catalogPrefs = MockPreferencesService()
    catalogPrefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: catalogPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let (sut, _, _, _, _, _, _, _) = makeSUT(authenticated: true, chartCatalogService: catalogService)
    sut.selectedLayerID = ""
    catalogService.clearActiveChartSource()

    // Without chart source and without available layers, startDownload(accessToken:customerID:) must fail
    sut.startDownload(accessToken: "token123", customerID: "cust123")

    if case .failed(let error) = sut.downloadPhase {
      XCTAssertEqual(error, String(localized: "No chart layer available for download. Please select a valid layer."))
    } else {
      XCTFail("Expected .failed state when no layer is available or selected, got \(sut.downloadPhase)")
    }
    XCTAssertFalse(sut.isDownloading)
  }

  func testStartDownload_offline_persistsPendingStateAndEntersWaitingForNetwork() async throws {
    let networkMonitor = MockNetworkMonitorService()
    networkMonitor.isConnected = false

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(networkMonitor: networkMonitor)

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<100 {
      if case .waitingForNetwork = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .waitingForNetwork = sut.downloadPhase {
      XCTAssertTrue(sut.isDownloading)
    } else {
      XCTFail("Expected .waitingForNetwork state, got \(sut.downloadPhase)")
    }

    XCTAssertFalse(prefs.pendingCAASDownloads.isEmpty, "Pending download must be persisted synchronously before network check")
    XCTAssertNil(prefs.pendingCAASDownloads.first?.packageID, "PackageID must be nil when queued offline")
  }

  func testStartDownload_offline_autoResumesWhenNetworkReconnects() async throws {
    let networkMonitor = MockNetworkMonitorService()
    networkMonitor.isConnected = false

    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let mockRecord = OfflineChartDownload(
      id: downloadID,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/\(downloadID.uuidString.lowercased()).mbtiles",
      md5: "d41d8cd98f00b204e9800998ecf8427e",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))"
    )
    downloader.downloadedRecord = mockRecord

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(
      downloader: downloader,
      packageService: packageService,
      networkMonitor: networkMonitor
    )

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<100 {
      if case .waitingForNetwork = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(sut.downloadPhase, .waitingForNetwork(message: String(localized: "Waiting for network connection…")))
    XCTAssertFalse(prefs.pendingCAASDownloads.isEmpty)

    // Reconnect network
    networkMonitor.setConnected(true)

    // Wait for the pipeline to finish
    for _ in 0..<150 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(sut.downloadPhase, .completed(mockRecord))
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared after completion")
  }

  func testStartDownload_transitionsThroughPhasesToCompleted_andPersistsPendingState() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let mockRecord = OfflineChartDownload(
      id: downloadID,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/\(downloadID.uuidString.lowercased()).mbtiles",
      md5: "d41d8cd98f00b204e9800998ecf8427e",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))"
    )
    downloader.downloadedRecord = mockRecord

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(downloader: downloader, packageService: packageService)

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    // Wait for the pipeline tasks to complete
    for _ in 0..<100 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000) // 10ms
    }

    XCTAssertEqual(sut.downloadPhase, .completed(mockRecord))
    XCTAssertFalse(sut.isDownloading)
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared after completion")
  }

  func testStartDownload_whenFatalErrorOccurs_setsFailedState_andClearsPendingState() async throws {
    let packageService = MockPackageService()
    packageService.shouldThrowOnRequest = CaasError.requestFailed(statusCode: 500)

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(packageService: packageService)

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<100 {
      if case .failed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .failed = sut.downloadPhase {
      XCTAssertFalse(sut.isDownloading)
    } else {
      XCTFail("Expected .failed state, got \(sut.downloadPhase)")
    }
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared on fatal server error")
  }

  func testStartDownload_whenConnectivityErrorOccurs_entersWaitingState_andRetainsPendingState() async throws {
    let packageService = MockPackageService()
    packageService.shouldThrowOnRequest = CaasError.connectivityUnavailable(underlying: "La connexion réseau a été perdue.")

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(packageService: packageService)

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<100 {
      if case .waitingForNetwork = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .waitingForNetwork = sut.downloadPhase {
      XCTAssertTrue(sut.isDownloading)
    } else {
      XCTFail("Expected .waitingForNetwork state, got \(sut.downloadPhase)")
    }
    XCTAssertFalse(prefs.pendingCAASDownloads.isEmpty, "Pending download must be retained on connectivity error")
  }

  func testCancelDownload_cancelsTask_setsCancelledState_andClearsPendingState() async throws {
    let (sut, _, _, _, _, _, _, prefs) = makeSUT()

    sut.startDownload(accessToken: "token123", customerID: "cust123")
    for _ in 0..<50 {
      if sut.isDownloading { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertTrue(sut.isDownloading)

    sut.cancelDownload()

    XCTAssertEqual(sut.downloadPhase, .cancelled)
    XCTAssertFalse(sut.isDownloading)
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared on cancel")
  }

  func testResumePendingDownloadIfNeeded_resumesUnfinishedDownloadWithPackageID() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(downloader: downloader, packageService: packageService)

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    prefs.pendingCAASDownloads = [pending]

    await sut.resumePendingDownloadIfNeeded()

    // Wait for the pipeline tasks to complete
    for _ in 0..<100 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .completed(let record) = sut.downloadPhase {
      XCTAssertEqual(record.id, downloadID)
    } else {
      XCTFail("Expected completed state, got \(sut.downloadPhase)")
    }
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty)
  }

  func testResumePendingDownloadIfNeeded_resumesUnfinishedDownloadWithoutPackageID() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(downloader: downloader, packageService: packageService)

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    prefs.pendingCAASDownloads = [pending]

    await sut.resumePendingDownloadIfNeeded()

    // Wait for the pipeline tasks to complete
    for _ in 0..<100 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .completed(let record) = sut.downloadPhase {
      XCTAssertEqual(record.id, downloadID)
    } else {
      XCTFail("Expected completed state, got \(sut.downloadPhase)")
    }
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty)
  }

  func testResumePendingDownloadIfNeeded_skipsIfAlreadyCompletedInRepository() async throws {
    let downloadID = UUID()
    let downloadRepo = MockDownloadRepository()
    let existingRecord = OfflineChartDownload(
      id: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/\(downloadID.uuidString.lowercased()).mbtiles",
      md5: "d41d8cd98f00b204e9800998ecf8427e",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))"
    )
    downloadRepo.downloads = [existingRecord]

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(downloadRepository: downloadRepo)

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    prefs.pendingCAASDownloads = [pending]

    await sut.resumePendingDownloadIfNeeded()

    // Should immediately clear pending without downloading again
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty)
    XCTAssertEqual(sut.downloadPhase, .idle)
  }

  func testDownloadedCharts_andTotalDownloadedSize() {
    let downloadRepo = MockDownloadRepository()
    let download1 = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Brest",
      downloadDate: Date(),
      relativePath: "Charts/brest.mbtiles",
      md5: "hash1",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 1000, unit: .bytes)
    )
    let download2 = OfflineChartDownload(
      id: UUID(),
      layerID: "ukho",
      layerName: "UKHO Solent",
      downloadDate: Date(),
      relativePath: "Charts/solent.mbtiles",
      md5: "hash2",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 2500, unit: .bytes)
    )
    downloadRepo.downloads = [download1, download2]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)

    XCTAssertEqual(sut.downloadedCharts.count, 2)
    XCTAssertEqual(sut.downloadedCharts[0].layerName, "SHOM Brest")
    XCTAssertEqual(sut.downloadedCharts[1].layerName, "UKHO Solent")
    XCTAssertEqual(sut.totalDownloadedSize, Measurement(value: 3500, unit: .bytes))
  }

  func testGroupedDownloadedCharts_areSortedAlphabeticallyByTitle() {
    let downloadRepo = MockDownloadRepository()
    let now = Date()

    let ukho = OfflineChartDownload(
      id: UUID(),
      layerID: "ukho",
      layerName: "UKHO",
      downloadDate: now.addingTimeInterval(-100),
      relativePath: "Charts/ukho.mbtiles",
      md5: "hash_ukho",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 1000, unit: .bytes)
    )
    let shomRecent = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: now,
      relativePath: "Charts/shom2.mbtiles",
      md5: "hash_shom2",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 2000, unit: .bytes)
    )
    let shomOld = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: now.addingTimeInterval(-200),
      relativePath: "Charts/shom1.mbtiles",
      md5: "hash_shom1",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 1500, unit: .bytes)
    )
    let bsh = OfflineChartDownload(
      id: UUID(),
      layerID: "bsh",
      layerName: "BSH Germany",
      downloadDate: now.addingTimeInterval(-50),
      relativePath: "Charts/bsh.mbtiles",
      md5: "hash_bsh",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)",
      fileSize: Measurement(value: 3000, unit: .bytes)
    )

    downloadRepo.downloads = [ukho, shomRecent, shomOld, bsh]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)
    let groups = sut.groupedDownloadedCharts

    // Should have 3 groups: BSH Germany, SHOM, UKHO (alphabetical order)
    XCTAssertEqual(groups.count, 3)
    XCTAssertEqual(groups.map(\.title), ["BSH Germany", "SHOM", "UKHO"])

    // SHOM group should have 2 downloads sorted chronologically descending
    let shomGroup = groups.first(where: { $0.layerID == "shom" })
    XCTAssertNotNil(shomGroup)
    XCTAssertEqual(shomGroup?.downloads.count, 2)
    XCTAssertEqual(shomGroup?.downloads.first?.id, shomRecent.id)
    XCTAssertEqual(shomGroup?.downloads.last?.id, shomOld.id)
  }

  func testGroupedDownloadedCharts_usesAvailableLayerBrandNameForSorting() {
    let now = Date()
    let downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "ukho",
        layerName: "UKHO",
        downloadDate: now,
        relativePath: "Charts/ukho.mbtiles",
        md5: "hash1",
        zoomMax: 14,
        boundsWKT: "POLYGON(...)"
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "SHOM",
        downloadDate: now,
        relativePath: "Charts/shom.mbtiles",
        md5: "hash2",
        zoomMax: 14,
        boundsWKT: "POLYGON(...)"
      )
    ]

    let availableLayers = [
      GeoGarageLayer(layer: "ukho", brandName: "Admiralty (UKHO)", versionDate: "2026", validUntil: "2027"),
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026", validUntil: "2027")
    ]

    let groups = OfflineChartTypeGroup.group(downloads, availableLayers: availableLayers)

    XCTAssertEqual(groups.count, 2)
    // "Admiralty (UKHO)" comes before "SHOM France" alphabetically
    XCTAssertEqual(groups[0].title, "Admiralty (UKHO)")
    XCTAssertEqual(groups[1].title, "SHOM France")
  }

  func testDeleteDownload_withDownloader_callsDownloader() async throws {
    let downloader = MockChartDownloader()
    let downloadRepo = MockDownloadRepository()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Test Chart",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5hash",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    downloadRepo.downloads = [download]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloader: downloader, downloadRepository: downloadRepo)

    try await sut.deleteDownload(download)

    XCTAssertEqual(downloader.deletedIDs.count, 1)
    XCTAssertEqual(downloader.deletedIDs.first, download.id)
  }

  func testDeleteDownload_withoutDownloader_fallsBackToDownloadService() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadRepo = MockDownloadRepository()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "Fallback Chart",
      downloadDate: Date(),
      relativePath: "Charts/fallback.mbtiles",
      md5: "md5hash",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    downloadRepo.downloads = [download]

    let (_, _, _, _, chartVM, _, _, prefs) = makeSUT(
      downloadRepository: downloadRepo,
      customDownloadService: mockDownloadService
    )

    // Construct SUT explicitly without downloader
    let catalogService = ChartCatalogService(
      preferencesService: prefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let sessionService = GeoGarageSessionService(
      authService: MockGeoGarageAuthService(),
      chartCatalogService: catalogService,
      messageService: nil,
      keychainManager: MockKeychainManager(),
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let sutWithoutDownloader = OfflineSelectionViewModel(
      downloadService: mockDownloadService,
      downloadRepository: downloadRepo,
      preferencesService: prefs,
      chartCamera: chartVM,
      chartCatalogService: catalogService,
      geoGarageSessionService: sessionService,
      offlineMapManager: MockOfflineMapManager(),
      downloader: nil,
      keychainManager: MockKeychainManager()
    )

    try await sutWithoutDownloader.deleteDownload(download)

    XCTAssertEqual(mockDownloadService.deletedDownloads.count, 1)
    XCTAssertEqual(mockDownloadService.deletedDownloads.first?.id, download.id)
  }

  // MARK: - Download Progress Tests

  func testDownloadState_acrossVariousPhases() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)

    func waitForPhase(_ target: GeoGarageDownloadPhaseState) async throws {
      mockDownloadService.downloadPhase = target
      for _ in 0..<50 {
        if sut.downloadPhase == target { return }
        try await Task.sleep(nanoseconds: 5_000_000)
      }
    }

    // 1. Idle
    try await waitForPhase(.idle)
    XCTAssertFalse(sut.isDownloading)

    // 2. Requesting
    try await waitForPhase(.requesting)
    XCTAssertTrue(sut.isDownloading)

    // 3. Waiting for network
    try await waitForPhase(.waitingForNetwork(message: "Offline"))
    XCTAssertTrue(sut.isDownloading)

    // 4. Generating (determinate)
    try await waitForPhase(.generating(progress: 0.65, message: "Progress: 65%"))
    XCTAssertTrue(sut.isDownloading)

    // 5. Generating (indeterminate)
    try await waitForPhase(.generating(progress: nil, message: "Generating..."))
    XCTAssertTrue(sut.isDownloading)

    // 6. Downloading (determinate)
    try await waitForPhase(.downloading(receivedBytes: 250, totalBytes: 1000))
    XCTAssertTrue(sut.isDownloading)

    // 7. Completed
    let dummyRecord = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "abc",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    try await waitForPhase(.completed(dummyRecord))
    XCTAssertFalse(sut.isDownloading)

    // 8. Cancelled
    try await waitForPhase(.cancelled)
    XCTAssertFalse(sut.isDownloading)

    // 9. Failed
    try await waitForPhase(.failed(errorMessage: "Failed"))
    XCTAssertFalse(sut.isDownloading)
  }

  // MARK: - All Chart Items & Grouping Tests

  func testAllChartItems_whenIdle_containsOnlyDownloadedCharts() {
    let downloadRepo = MockDownloadRepository()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    downloadRepo.downloads = [download]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)

    XCTAssertEqual(sut.allChartItems.count, 1)
    if case .downloaded(let d) = sut.allChartItems.first {
      XCTAssertEqual(d.id, download.id)
    } else {
      XCTFail("Expected .downloaded item")
    }
  }

  func testAllChartItems_whenDownloading_includesInProgressItemWithStableID() {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadID = UUID()
    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: nil,
      layerID: "ukho",
      layerName: "UKHO Solent",
      boundsWKT: "POLYGON(...)",
      zoomMax: 12,
      createdAt: Date()
    )
    let active = ActiveCAASDownload(item: pending, phase: .generating(progress: 0.5, message: "50/100"))
    mockDownloadService.activeDownloads = [active]
    mockDownloadService.downloadPhase = .generating(progress: 0.5, message: "50/100")

    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)

    XCTAssertEqual(sut.allChartItems.count, 1)
    guard let firstItem = sut.allChartItems.first else {
      XCTFail("Expected an item")
      return
    }

    XCTAssertEqual(firstItem.id, downloadID, "Item ID must match pending download ID for stable SwiftUI identity")
    XCTAssertEqual(firstItem.layerID, "ukho")
    XCTAssertEqual(firstItem.layerName, "UKHO Solent")

    if case .inProgress(let itemPending, let phase) = firstItem {
      XCTAssertEqual(itemPending.id, downloadID)
      XCTAssertEqual(phase, .generating(progress: 0.5, message: "50/100"))
    } else {
      XCTFail("Expected .inProgress item")
    }

    // Verify it groups into UKHO section
    let groups = sut.groupedCharts
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.layerID, "ukho")
    XCTAssertEqual(groups.first?.items.count, 1)
  }

  func testAllChartItems_whenWaitingForNetwork_includesPendingItemInCorrectLayerSection() {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadID = UUID()
    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM Brest",
      boundsWKT: "POLYGON(...)",
      zoomMax: 14,
      createdAt: Date()
    )
    let active = ActiveCAASDownload(item: pending, phase: .waitingForNetwork(message: "Waiting for network connection…"))
    mockDownloadService.activeDownloads = [active]
    mockDownloadService.downloadPhase = .waitingForNetwork(message: "Waiting for network connection…")

    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)

    XCTAssertEqual(sut.allChartItems.count, 1)
    let groups = sut.groupedCharts
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.layerID, "shom")
    XCTAssertEqual(groups.first?.items.first?.id, downloadID)
  }

  func testDeleteItem_whenDownloaded_deletesFromRepository() async throws {
    let downloader = MockChartDownloader()
    let downloadRepo = MockDownloadRepository()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    downloadRepo.downloads = [download]

    let (sut, _, _, _, _, _, _, _) = makeSUT(
      downloader: downloader,
      downloadRepository: downloadRepo
    )

    let item = OfflineChartItem.downloaded(download)
    try await sut.deleteItem(item)

    XCTAssertEqual(downloader.deletedIDs.count, 1)
    XCTAssertEqual(downloader.deletedIDs.first, download.id)
  }

  func testDeleteItem_whenInProgress_cancelsDownload() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadID = UUID()
    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM",
      boundsWKT: "POLYGON(...)",
      zoomMax: 14,
      createdAt: Date()
    )
    let active = ActiveCAASDownload(item: pending, phase: .generating(progress: 0.2, message: "20/100"))
    mockDownloadService.activeDownloads = [active]
    mockDownloadService.downloadPhase = .generating(progress: 0.2, message: "20/100")

    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)

    let item = OfflineChartItem.inProgress(pending, phase: mockDownloadService.downloadPhase)
    try await sut.deleteItem(item)

    XCTAssertTrue(mockDownloadService.cancelDownloadCalled)
    XCTAssertEqual(mockDownloadService.cancelledDownloadIDs, [downloadID])
  }

  func testGroupedCharts_groupsBothDownloadedAndInProgressByLayer_sortedChronologically() {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadRepo = MockDownloadRepository()
    let now = Date()

    let oldDownloadedSHOM = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Old",
      downloadDate: now.addingTimeInterval(-500),
      relativePath: "Charts/shom_old.mbtiles",
      md5: "md5_1",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    downloadRepo.downloads = [oldDownloadedSHOM]

    let inProgressSHOM = PendingCAASDownload(
      id: UUID(),
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM InProgress",
      boundsWKT: "POLYGON(...)",
      zoomMax: 14,
      createdAt: now
    )
    let active = ActiveCAASDownload(item: inProgressSHOM, phase: .downloading(receivedBytes: 100, totalBytes: 500))
    mockDownloadService.activeDownloads = [active]
    mockDownloadService.downloadPhase = .downloading(receivedBytes: 100, totalBytes: 500)

    let (sut, _, _, _, _, _, _, _) = makeSUT(
      downloadRepository: downloadRepo,
      customDownloadService: mockDownloadService
    )

    let groups = sut.groupedCharts
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.layerID, "shom")
    XCTAssertEqual(groups.first?.items.count, 2)

    // Most recent item (inProgressSHOM with createdAt == now) should come first
    XCTAssertEqual(groups.first?.items[0].id, inProgressSHOM.id)
    XCTAssertEqual(groups.first?.items[1].id, oldDownloadedSHOM.id)
  }

  // MARK: - Queueing & Concurrency Limit Tests

  func testQueueLimit_maxTwoConcurrentActiveDownloads_thirdQueued() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    packageService.statusSequence = [
      PackageStatusResponse(
        uuid: UUID(),
        state: .progress,
        tileNumbers: 100,
        tilesPerSec: 10,
        monitor: "10/100",
        eta: nil,
        url: nil,
        md5: nil,
        size: nil,
        error: nil
      )
    ]

    let (sut, downloadService, _, _, _, _, _, prefs) = makeSUT(
      downloader: downloader,
      packageService: packageService
    )

    // Start 3 downloads in rapid succession
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<50 {
      if downloadService.activeDownloads.count == 3 { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(prefs.pendingCAASDownloads.count, 3)
    XCTAssertEqual(downloadService.activeDownloads.count, 3)

    // Check that at most 2 are actively executing and the 3rd is queued
    let queuedCount = downloadService.activeDownloads.filter { if case .queued = $0.phase { return true }; return false }.count
    let activeCount = downloadService.activeDownloads.filter {
      switch $0.phase {
      case .requesting, .generating, .downloading, .waitingForNetwork:
        return true
      default:
        return false
      }
    }.count

    XCTAssertEqual(activeCount, 2, "Exactly 2 downloads must be actively running")
    XCTAssertEqual(queuedCount, 1, "The 3rd download must be queued")
  }

  func testQueuePromotion_whenActiveDownloadCompletes_queuedItemStarts() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()

    let (sut, downloadService, _, _, _, _, _, prefs) = makeSUT(
      downloader: downloader,
      packageService: packageService
    )

    // Start 3 downloads
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")

    // Wait until all downloads complete through the queue
    for _ in 0..<200 {
      if downloadService.activeDownloads.isEmpty { break }
      try await Task.sleep(nanoseconds: 15_000_000)
    }

    XCTAssertTrue(downloadService.activeDownloads.isEmpty, "All downloads including queued items must eventually complete")
    XCTAssertTrue(prefs.pendingCAASDownloads.isEmpty, "Pending list must be empty when all complete")
  }

  func testCancelSpecificDownload_doesNotAffectOtherDownloads() async throws {
    let downloader = MockChartDownloader()
    let packageService = MockPackageService()
    packageService.statusSequence = [
      PackageStatusResponse(
        uuid: UUID(),
        state: .progress,
        tileNumbers: 100,
        tilesPerSec: 10,
        monitor: "10/100",
        eta: nil,
        url: nil,
        md5: nil,
        size: nil,
        error: nil
      )
    ]

    let (sut, downloadService, _, _, _, _, _, prefs) = makeSUT(
      downloader: downloader,
      packageService: packageService
    )

    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<50 {
      if downloadService.activeDownloads.count == 3 { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    guard downloadService.activeDownloads.count == 3 else {
      XCTFail("Expected 3 downloads")
      return
    }

    let firstID = downloadService.activeDownloads[0].id
    let secondID = downloadService.activeDownloads[1].id

    // Cancel first download only
    sut.cancelDownload(id: firstID)

    XCTAssertFalse(downloadService.activeDownloads.contains(where: { $0.id == firstID }))
    XCTAssertTrue(downloadService.activeDownloads.contains(where: { $0.id == secondID }))
    XCTAssertFalse(prefs.pendingCAASDownloads.contains(where: { $0.id == firstID }))
  }

  func testViewModel_reactivelyObservesDownloadState() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    mockDownloadService.downloadPhase = .idle

    let (sut, _, _, _, _, _, _, _) = makeSUT(customDownloadService: mockDownloadService)

    XCTAssertEqual(sut.downloadPhase, .idle)
    XCTAssertFalse(sut.isDownloading)

    // Simulate service emitting new phase
    mockDownloadService.downloadPhase = .generating(progress: 0.42, message: "42/100")

    XCTAssertEqual(sut.downloadPhase, .generating(progress: 0.42, message: "42/100"))
    XCTAssertTrue(sut.isDownloading)

    // Simulate phase completing
    let record = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON(...)"
    )
    mockDownloadService.downloadPhase = .completed(record)

    XCTAssertEqual(sut.downloadPhase, .completed(record))
    XCTAssertFalse(sut.isDownloading)
  }

  // MARK: - Offline Mask Integration Tests

  func testOfflineMask_whenSelectionModeActive_triggersBackgroundComputation() async throws {
    let downloadRepo = MockDownloadRepository()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))"
    )
    downloadRepo.downloads = [download]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)
    sut.selectedLayerID = "shom"

    // Activate selection mode
    sut.isSelectionModeActive = true

    // Wait for detached mask computation Task to complete
    try await waitFor {
      sut.offlineMaskVisualState != nil
    }

    let maskState = sut.offlineMaskVisualState
    XCTAssertNotNil(maskState)
    XCTAssertTrue(maskState?.isActive == true)
    XCTAssertEqual(maskState?.savedOfflinePolygons.count, 1)

    // Deactivate selection mode
    sut.isSelectionModeActive = false
    XCTAssertNil(sut.offlineMaskVisualState)
  }

  func testOfflineMask_whenSelectedLayerChanges_refreshesMatchingDownloadsOnly() async throws {
    let downloadRepo = MockDownloadRepository()
    let shomDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "md5_shom",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))"
    )
    let ukhoDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "ukho",
      layerName: "UKHO Admiralty",
      downloadDate: Date(),
      relativePath: "Charts/ukho.mbtiles",
      md5: "md5_ukho",
      zoomMax: 14,
      boundsWKT: "POLYGON((-1.0 50.0, 0.0 50.0, 0.0 51.0, -1.0 51.0, -1.0 50.0))"
    )
    downloadRepo.downloads = [shomDownload, ukhoDownload]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)
    sut.isSelectionModeActive = true
    sut.selectedLayerID = "ukho"

    // Wait for detached mask computation Task to complete
    try await waitFor {
      sut.offlineMaskVisualState?.savedOfflinePolygons.count == 1
    }

    let maskState = sut.offlineMaskVisualState
    XCTAssertNotNil(maskState)
    XCTAssertTrue(maskState?.isActive == true)
    // Only 1 polygon corresponding to UKHO saved packages, not SHOM
    XCTAssertEqual(maskState?.savedOfflinePolygons.count, 1)
    let firstCoord = maskState?.savedOfflinePolygons.first?.first
    XCTAssertEqual(firstCoord?.latitude ?? 0.0, 50.0, accuracy: 1e-4)
  }

  func testOfflineMask_whenBoundingBoxUpdated_punchesUnDimmedHoleForSelectionArea() async throws {
    let (sut, _, _, _, _, _, _, _) = makeSUT()
    sut.isSelectionModeActive = true
    sut.selectedLayerID = "shom"

    let selectionBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      northEast: CLLocationCoordinate2D(latitude: 46.0, longitude: 0.0)
    )
    sut.updateBoundingBox(selectionBounds)

    // Wait for detached mask computation Task to complete
    try await waitFor {
      sut.offlineMaskVisualState?.maskHoles.isEmpty == false
    }

    let maskState = sut.offlineMaskVisualState
    XCTAssertNotNil(maskState)
    XCTAssertTrue(maskState?.isActive == true)
    // The selection area itself is punched as a hole in maskHoles (so it is NEVER dimmed)
    XCTAssertEqual(maskState?.maskHoles.count, 1)
    let firstCoord = maskState?.maskHoles.first?.first
    XCTAssertEqual(firstCoord?.latitude ?? 0.0, 45.0, accuracy: 1e-4)
    XCTAssertEqual(firstCoord?.longitude ?? 0.0, -1.0, accuracy: 1e-4)
  }

  func testUpdateOfflineMaskState_FiltersDownloadsStrictlyBySelectedLayer() async throws {
    let downloadRepo = MockDownloadRepository()
    let shomDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "hash_shom",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )
    downloadRepo.downloads = [shomDownload]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)

    // 1. When UKHO is selected, SHOM downloads should NOT be shown in UKHO offline mask
    sut.selectedLayerID = "ukho"
    sut.isSelectionModeActive = true

    try await waitFor {
      sut.offlineMaskVisualState != nil
    }

    XCTAssertEqual(sut.offlineMaskVisualState?.savedOfflinePolygons.count, 0, "UKHO selection must not include SHOM saved offline polygons")

    // 2. When SHOM is selected by layer ID, SHOM downloads MUST be included in offline mask
    sut.selectedLayerID = "shom"

    try await waitFor {
      sut.offlineMaskVisualState?.savedOfflinePolygons.count == 1
    }

    XCTAssertEqual(sut.offlineMaskVisualState?.savedOfflinePolygons.count, 1, "SHOM layer ID selection must include SHOM saved offline polygons")

    // Reset mask before testing brand-name matching so step 3 cannot pass on stale step 2 state
    sut.isSelectionModeActive = false
    XCTAssertNil(sut.offlineMaskVisualState)

    // 3. When SHOM is selected by brand name ("SHOM France"), SHOM downloads MUST also be included
    sut.selectedLayerID = "SHOM France"
    sut.isSelectionModeActive = true

    try await waitFor {
      sut.offlineMaskVisualState?.savedOfflinePolygons.count == 1
    }

    XCTAssertEqual(sut.offlineMaskVisualState?.savedOfflinePolygons.count, 1, "SHOM brand name selection must include SHOM saved offline polygons")
  }

  func testUpdateOfflineMaskState_GeneratesValidatedRegionLabels() async throws {
    let downloadRepo = MockDownloadRepository()

    let downloadWithCustom = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom1.mbtiles",
      md5: "hash_1",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Bretagne Sud"
    )

    let downloadWithFallback = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Atlantique",
      downloadDate: Date(),
      relativePath: "Charts/shom2.mbtiles",
      md5: "hash_2",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))",
      customName: nil
    )

    let downloadWithEmptyName = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "   ",
      downloadDate: Date(),
      relativePath: "Charts/shom3.mbtiles",
      md5: "hash_3",
      zoomMax: 14,
      boundsWKT: "POLYGON((-1.0 46.0, 0.0 46.0, 0.0 47.0, -1.0 47.0, -1.0 46.0))",
      customName: "  "
    )
    downloadRepo.downloads = [downloadWithCustom, downloadWithFallback, downloadWithEmptyName]

    let (sut, _, _, _, _, _, _, _) = makeSUT(downloadRepository: downloadRepo)
    sut.selectedLayerID = "shom"
    sut.isSelectionModeActive = true

    try await waitFor {
      sut.offlineMaskVisualState?.regionLabels.count == 2
    }

    let labels = sut.offlineMaskVisualState?.regionLabels ?? []
    XCTAssertEqual(labels.count, 2, "Must generate exactly 2 labels, discarding the download with empty/whitespace name")

    guard let customLabel = labels.first(where: { $0.id == downloadWithCustom.id.uuidString }) else {
      XCTFail("Missing custom label")
      return
    }
    XCTAssertEqual(customLabel.name, "Bretagne Sud")
    XCTAssertEqual(customLabel.coordinate.latitude, 48.5, accuracy: 0.001)
    XCTAssertEqual(customLabel.coordinate.longitude, -4.5, accuracy: 0.001)

    guard let fallbackLabel = labels.first(where: { $0.id == downloadWithFallback.id.uuidString }) else {
      XCTFail("Missing fallback label")
      return
    }
    XCTAssertEqual(fallbackLabel.name, "SHOM Atlantique")
    XCTAssertEqual(fallbackLabel.coordinate.latitude, 47.5, accuracy: 0.001)
    XCTAssertEqual(fallbackLabel.coordinate.longitude, -2.5, accuracy: 0.001)

    // Zero bounds are ignored before projection runs
    var projectionCallCount = 0
    sut.updateOfflineRegionScreenPositions(
      projection: { _ in
        projectionCallCount += 1
        return .zero
      },
      bounds: .zero
    )
    XCTAssertEqual(projectionCallCount, 0)
    XCTAssertTrue(sut.offlineRegionScreenLabels.isEmpty)

    // Test screen positions projection
    let screenBounds = CGRect(x: 0, y: 0, width: 400, height: 800)
    sut.updateOfflineRegionScreenPositions(
      projection: { coord in
        // Simple linear mock projection for testing
        CGPoint(x: (coord.longitude + 10.0) * 20.0, y: (50.0 - coord.latitude) * 40.0)
      },
      bounds: screenBounds
    )

    XCTAssertEqual(sut.offlineRegionScreenLabels.count, 2)
    let screenLabel1 = sut.offlineRegionScreenLabels.first { $0.id == downloadWithCustom.id.uuidString }
    XCTAssertNotNil(screenLabel1)
    XCTAssertEqual(screenLabel1?.name, "Bretagne Sud")
    XCTAssertTrue(screenLabel1?.isVisible ?? false)

    // Identical screen projection does not trigger redundant @Observable invalidation
    @MainActor final class ObservationFlag { var triggered = false }
    let flag = ObservationFlag()
    withObservationTracking {
      _ = sut.offlineRegionScreenLabels
    } onChange: {
      Task { @MainActor in
        flag.triggered = true
      }
    }
    sut.updateOfflineRegionScreenPositions(
      projection: { coord in
        CGPoint(x: (coord.longitude + 10.0) * 20.0, y: (50.0 - coord.latitude) * 40.0)
      },
      bounds: screenBounds
    )
    await Task.yield()
    XCTAssertFalse(flag.triggered, "Identical screen label projection must not invalidate @Observable observers")

    // When selection mode is deactivated, labels are cleared
    sut.isSelectionModeActive = false
    XCTAssertTrue(sut.offlineRegionScreenLabels.isEmpty)
  }

  func testOfflineChartItem_GeographicBounds() {
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )
    let downloadedItem = OfflineChartItem.downloaded(download)
    XCTAssertEqual(downloadedItem.boundsWKT, download.boundsWKT)
    XCTAssertNotNil(downloadedItem.geographicBounds)
    XCTAssertEqual(downloadedItem.geographicBounds?.southWest.latitude ?? 0, 48.0, accuracy: 1e-4)
    XCTAssertEqual(downloadedItem.geographicBounds?.northEast.latitude ?? 0, 49.0, accuracy: 1e-4)

    let pending = PendingCAASDownload(
      id: UUID(),
      packageID: UUID(),
      layerID: "ukho",
      layerName: "UKHO Admiralty",
      boundsWKT: "POLYGON((-6.0 50.0, -5.0 50.0, -5.0 51.0, -6.0 51.0, -6.0 50.0))",
      zoomMax: 14,
      createdAt: Date()
    )
    let inProgressItem = OfflineChartItem.inProgress(pending, phase: .downloading(receivedBytes: 50, totalBytes: 100))
    XCTAssertEqual(inProgressItem.boundsWKT, pending.boundsWKT)
    XCTAssertNotNil(inProgressItem.geographicBounds)
    XCTAssertEqual(inProgressItem.geographicBounds?.southWest.latitude ?? 0, 50.0, accuracy: 1e-4)
    XCTAssertEqual(inProgressItem.geographicBounds?.northEast.latitude ?? 0, 51.0, accuracy: 1e-4)

    let invalidPending = PendingCAASDownload(
      id: UUID(),
      packageID: UUID(),
      layerID: "noaa",
      layerName: "NOAA",
      boundsWKT: "",
      zoomMax: 14,
      createdAt: Date()
    )
    let invalidItem = OfflineChartItem.inProgress(invalidPending, phase: .queued)
    XCTAssertTrue(invalidItem.boundsWKT.isEmpty)
    XCTAssertNil(invalidItem.geographicBounds)
  }

  // MARK: - Zone Modification Tests

  func testStartModifyingZone_activatesSelectionMode_andConfiguresProperties() {
    let (sut, _, _, _, chartVM, _, _, _) = makeSUT()

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 15,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "My Rade de Brest"
    )

    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.chartToModify)

    sut.startModifyingZone(
      for: download,
      customName: "Updated Brest",
      padding: MarineTheme.standard.offlineSelectionEdgeInsets
    )

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertEqual(sut.chartToModify?.id, download.id)
    XCTAssertEqual(sut.selectedLayerID, "shom")
    XCTAssertEqual(sut.zoomMax, 15)
    XCTAssertEqual(sut.pendingCustomName, "Updated Brest")
    XCTAssertEqual(sut.initialBounds, download.geographicBounds)
    XCTAssertEqual(sut.selectedBounds, download.geographicBounds)
    XCTAssertFalse(sut.availableDownloadedChartsForMask.contains(where: { $0.id == download.id }), "Modifying chart must be excluded from mask downloads")
    XCTAssertEqual(chartVM.trackingMode, .free)

    sut.consumeInitialBounds()
    XCTAssertNil(sut.initialBounds)
  }

  func testResetSelection_clearsModifyingZoneState() {
    let (sut, _, _, _, _, _, _, _) = makeSUT()

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Old Name"
    )

    sut.startModifyingZone(for: download, padding: MarineTheme.standard.offlineSelectionEdgeInsets)
    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertNotNil(sut.chartToModify)
    XCTAssertNotNil(sut.pendingCustomName)
    XCTAssertNotNil(sut.initialBounds)

    sut.resetSelection()
    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.chartToModify)
    XCTAssertNil(sut.pendingCustomName)
    XCTAssertNil(sut.initialBounds)
    XCTAssertEqual(sut.zoomMax, AppConstants.Cartography.Zoom.defaultOfflineZoomMax)
  }

  func testStartDownload_whenModifyingZone_withSufficientSpace_retainsOldChartDuringDownload_andDeletesUponCompletion() async throws {
    let mockDownloader = MockChartDownloader()
    let mockRepo = MockDownloadRepository()
    let mockDisk = MockDiskSpaceProvider()
    mockDisk.availableBytes = 10_000_000_000 // 10 GB: plenty of space
    let chartID = UUID()

    let oldDownload = OfflineChartDownload(
      id: chartID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Zone Brest"
    )
    mockRepo.downloads = [oldDownload]

    let (sut, _, _, _, _, _, _, _) = makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )

    sut.startModifyingZone(
      for: oldDownload,
      customName: "Zone Brest Modifiée",
      padding: MarineTheme.standard.offlineSelectionEdgeInsets
    )

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.chartToModify)
    XCTAssertNil(sut.pendingCustomName)

    // With sufficient disk space, the old chart must NOT be deleted upfront
    // It remains available for tile rendering during the download session
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertFalse(mockDownloader.deletedIDs.contains(chartID), "Old chart must be kept during download when space is sufficient")

    // Wait for the full download pipeline to complete
    for _ in 0..<100 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .completed = sut.downloadPhase {
      XCTAssertTrue(mockDownloader.deletedIDs.contains(chartID), "Old chart must be deleted once replacement download succeeds")
    } else {
      XCTFail("Expected .completed state, got \(sut.downloadPhase)")
    }
  }

  func testStartDownload_whenModifyingZone_withConstrainedSpace_failsSafelyWithoutDeletingOldChart() async throws {
    let mockDownloader = MockChartDownloader()
    let mockRepo = MockDownloadRepository()
    let mockDisk = MockDiskSpaceProvider()
    mockDisk.availableBytes = 50_000_000 // 50 MB: constrained (below 300MB buffer)
    let chartID = UUID()

    let oldDownload = OfflineChartDownload(
      id: chartID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Zone Brest"
    )
    mockRepo.downloads = [oldDownload]

    let (sut, _, _, _, _, _, _, _) = makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )

    sut.startModifyingZone(
      for: oldDownload,
      customName: "Zone Brest Modifiée",
      padding: MarineTheme.standard.offlineSelectionEdgeInsets
    )

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    // With constrained disk space, the download must fail safely and never purge the existing local chart
    for _ in 0..<50 {
      if case .failed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    if case .failed(let message) = sut.downloadPhase {
      XCTAssertFalse(message.isEmpty)
    } else {
      XCTFail("Expected downloadPhase to be .failed when disk space is constrained, but got \(sut.downloadPhase)")
    }

    XCTAssertFalse(mockDownloader.deletedIDs.contains(chartID), "Existing valid chart must never be deleted when disk space is constrained")
    XCTAssertFalse(sut.isDownloading)
  }

  func testStartDownload_whenModifyingZone_andDownloadFails_retainsOldChart() async throws {
    let mockDownloader = MockChartDownloader()
    let mockPackageService = MockPackageService()
    mockPackageService.shouldThrowOnRequest = CaasError.requestFailed(statusCode: 500)
    let mockRepo = MockDownloadRepository()
    let mockDisk = MockDiskSpaceProvider()
    mockDisk.availableBytes = 10_000_000_000 // 10 GB (sufficient)
    let chartID = UUID()

    let oldDownload = OfflineChartDownload(
      id: chartID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Zone Brest"
    )
    mockRepo.downloads = [oldDownload]

    let (sut, _, _, _, _, _, _, _) = makeSUT(
      downloader: mockDownloader,
      packageService: mockPackageService,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )

    sut.startModifyingZone(
      for: oldDownload,
      customName: "Zone Brest Modifiée",
      padding: MarineTheme.standard.offlineSelectionEdgeInsets
    )

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<50 {
      if case .failed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    // Failed download must NOT delete the retained previous chart package
    XCTAssertFalse(mockDownloader.deletedIDs.contains(chartID), "Failed download must not delete the retained chart")
  }

  func testResumePendingDownload_whenStorageConstrainedOnResume_preservesRetainedChartAndFailsSafely() async throws {
    let mockDownloader = MockChartDownloader()
    let mockRepo = MockDownloadRepository()
    let mockDisk = MockDiskSpaceProvider()
    mockDisk.availableBytes = 50_000_000 // 50 MB: constrained on resume
    let oldChartID = UUID()
    let pendingID = UUID()

    let oldDownload = OfflineChartDownload(
      id: oldChartID,
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )
    mockRepo.downloads = [oldDownload]

    let (sut, _, _, _, _, _, _, prefs) = makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )

    let pending = PendingCAASDownload(
      id: pendingID,
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      zoomMax: 14,
      createdAt: Date(),
      replacesChartID: oldChartID
    )
    prefs.pendingCAASDownloads = [pending]

    // Resume when disk space has become constrained while app was closed
    await sut.resumePendingDownloadIfNeeded()

    for _ in 0..<50 {
      if case .failed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertFalse(mockDownloader.deletedIDs.contains(oldChartID), "When resuming under constrained disk space, retained old chart must never be purged")
    if case .failed(let message) = sut.downloadPhase {
      XCTAssertFalse(message.isEmpty)
    } else {
      XCTFail("Expected downloadPhase to be .failed on constrained resume, got \(sut.downloadPhase)")
    }
  }

  func testStartNewSelection_withoutExplicitBounds_leavesSelectedBoundsNilForMapToInitialize() {
    let (sut, _, _, _, _, _, _, _) = makeSUT(setupVisibleBounds: true)

    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.selectedBounds)

    sut.startNewSelection()

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertNil(sut.selectedBounds, "selectedBounds remains nil when no defaultSelectionBoundsProvider is registered")
    XCTAssertNil(sut.estimatedArea)
    XCTAssertFalse(sut.isValidSize)
  }

  func testStartNewSelection_withDefaultSelectionBoundsProvider_initializesBoundsSynchronously() {
    let (sut, _, _, _, _, _, _, _) = makeSUT(setupVisibleBounds: true)
    let projected = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.10, longitude: -1.25),
      northEast: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.10)
    )
    sut.defaultSelectionBoundsProvider = { projected }

    sut.startNewSelection()

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertEqual(sut.selectedBounds, projected)
  }

  func testStartNewSelection_withExplicitBounds_setsProvidedBounds() {
    let (sut, _, _, _, _, _, _, _) = makeSUT(setupVisibleBounds: true)
    let explicit = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 43.0, longitude: 5.0),
      northEast: CLLocationCoordinate2D(latitude: 44.0, longitude: 6.0)
    )

    sut.startNewSelection(initialBounds: explicit)

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertEqual(sut.selectedBounds, explicit)
  }

  func testStartNewSelection_resetsZoomMaxToDefault() {
    let (sut, _, _, _, _, _, _, _) = makeSUT(setupVisibleBounds: true)
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 12,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )

    sut.startModifyingZone(for: download, padding: MarineTheme.standard.offlineSelectionEdgeInsets)
    XCTAssertEqual(sut.zoomMax, 12)

    sut.startNewSelection()
    XCTAssertEqual(sut.zoomMax, AppConstants.Cartography.Zoom.defaultOfflineZoomMax)
  }

  func testStartDownload_withWhitespaceOnlySelectedLayerID_fallsBackToActiveGeoGarageChartSource() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let catalogPrefs = MockPreferencesService()
    catalogPrefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: catalogPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let (sut, _, _, _, _, _, _, _) = makeSUT(
      customDownloadService: mockDownloadService,
      setupVisibleBounds: true,
      chartCatalogService: catalogService
    )
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "ukho"))
    sut.selectedLayerID = "   \n "
    sut.isSelectionModeActive = true
    sut.isValidSize = true

    let started = sut.startDownload()

    XCTAssertTrue(started)
    try await waitFor { mockDownloadService.startDownloadCalled }
    XCTAssertEqual(mockDownloadService.lastLayerID, "ukho")
  }

  func testOfflineSelectionViewModel_usesMinimalChartCameraControllingProtocol() {
    @MainActor
    final class SpyChartCamera: ChartCameraControlling {
      var currentVisibleBounds: GeographicBoundingBox?
      var hudBottomEdge: CGFloat?
      var fittedBounds: [(bounds: GeographicBoundingBox, padding: UIEdgeInsets?, animated: Bool)] = []
      var dismissTransientToolsCallCount = 0
      var offlineSelectionActiveHistory: [Bool] = []
      var cameraEventOrder: [String] = []

      func fitBounds(_ bounds: GeographicBoundingBox, padding: UIEdgeInsets?, animated: Bool) {
        fittedBounds.append((bounds, padding, animated))
        cameraEventOrder.append("fitBounds")
      }

      func dismissTransientTools() {
        dismissTransientToolsCallCount += 1
      }

      func setOfflineSelectionActive(_ isActive: Bool) {
        offlineSelectionActiveHistory.append(isActive)
        cameraEventOrder.append("setOfflineSelectionActive(\(isActive))")
      }
    }

    let spyCamera = SpyChartCamera()
    let expectedViewport = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.0, longitude: -2.0),
      northEast: CLLocationCoordinate2D(latitude: 47.0, longitude: -1.0)
    )
    spyCamera.currentVisibleBounds = expectedViewport
    spyCamera.hudBottomEdge = 132.0

    let prefs = MockPreferencesService()
    prefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: prefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let sessionService = GeoGarageSessionService(
      authService: MockGeoGarageAuthService(),
      chartCatalogService: catalogService,
      messageService: nil,
      keychainManager: MockKeychainManager(),
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let sut = OfflineSelectionViewModel(
      downloadService: MockGeoGarageDownloadService(),
      downloadRepository: MockDownloadRepository(),
      preferencesService: prefs,
      chartCamera: spyCamera,
      chartCatalogService: catalogService,
      geoGarageSessionService: sessionService,
      keychainManager: MockKeychainManager()
    )

    XCTAssertEqual(sut.currentViewportBounds, expectedViewport)
    XCTAssertEqual(sut.hudBottomEdge, 132.0)

    sut.startNewSelection(initialBounds: expectedViewport)
    XCTAssertEqual(spyCamera.dismissTransientToolsCallCount, 1)
    sut.resetSelection()

    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/test.mbtiles",
      md5: "md5",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )
    let padding = UIEdgeInsets(top: 10, left: 20, bottom: 30, right: 40)
    sut.startModifyingZone(for: download, padding: padding)

    XCTAssertEqual(spyCamera.dismissTransientToolsCallCount, 2)
    XCTAssertEqual(spyCamera.offlineSelectionActiveHistory, [true, false, true])
    XCTAssertEqual(
      spyCamera.cameraEventOrder,
      [
        "setOfflineSelectionActive(true)",
        "setOfflineSelectionActive(false)",
        "setOfflineSelectionActive(true)",
        "fitBounds"
      ],
      "startModifyingZone must activate offline selection before emitting fitBounds so camera framing runs North-Up"
    )
    XCTAssertEqual(spyCamera.fittedBounds.count, 1)
    XCTAssertEqual(spyCamera.fittedBounds.first?.bounds, download.geographicBounds)
    XCTAssertEqual(spyCamera.fittedBounds.first?.padding, padding)
    XCTAssertEqual(spyCamera.fittedBounds.first?.animated, false)
  }

  func testOfflineSelectionEntry_preemptsChartCalloutAndMeasureTool() {
    let positioningService = MockPositioningService()
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: prefs,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let catalogService = ChartCatalogService(
      preferencesService: prefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let chartViewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: prefs,
      anchorService: anchorService,
      chartCatalogService: catalogService
    )
    let sessionService = GeoGarageSessionService(
      authService: MockGeoGarageAuthService(),
      chartCatalogService: catalogService,
      messageService: nil,
      keychainManager: MockKeychainManager(),
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let sut = OfflineSelectionViewModel(
      downloadService: MockGeoGarageDownloadService(),
      downloadRepository: MockDownloadRepository(),
      preferencesService: prefs,
      chartCamera: chartViewModel,
      chartCatalogService: catalogService,
      geoGarageSessionService: sessionService,
      keychainManager: MockKeychainManager()
    )

    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.5, longitude: -3.5),
      northEast: CLLocationCoordinate2D(latitude: 47.5, longitude: -2.5)
    )

    // 1. Entering offline selection dismisses an open callout so it does not reappear on exit.
    chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    XCTAssertTrue(chartViewModel.calloutViewModel.isCalloutVisible)

    sut.startNewSelection(initialBounds: bounds)
    XCTAssertFalse(chartViewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(chartViewModel.interactionState(isOfflineSelectionActive: sut.isSelectionModeActive), .selectingOfflineRegion)

    sut.resetSelection()
    XCTAssertFalse(chartViewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(chartViewModel.interactionState(isOfflineSelectionActive: sut.isSelectionModeActive), .browsing)

    // 2. Entering offline selection stops an active measure tool so it does not reappear on exit.
    chartViewModel.startMeasuring(from: coord)
    XCTAssertTrue(chartViewModel.measureToolViewModel.isActive)

    sut.startNewSelection(initialBounds: bounds)
    XCTAssertFalse(chartViewModel.measureToolViewModel.isActive)
    XCTAssertEqual(chartViewModel.interactionState(isOfflineSelectionActive: sut.isSelectionModeActive), .selectingOfflineRegion)

    sut.resetSelection()
    XCTAssertFalse(chartViewModel.measureToolViewModel.isActive)
    XCTAssertEqual(chartViewModel.interactionState(isOfflineSelectionActive: sut.isSelectionModeActive), .browsing)
    XCTAssertEqual(chartViewModel.interactionState, .browsing)

    // 3. Entering offline selection from Course Up forces `.free` without overwriting `savedTrackingMode`,
    //    and syncs `chartViewModel.interactionState` directly.
    prefs.savedTrackingMode = .courseUp
    chartViewModel.trackingMode = .courseUp
    sut.startNewSelection(initialBounds: bounds)
    XCTAssertEqual(chartViewModel.interactionState, .selectingOfflineRegion)
    XCTAssertEqual(chartViewModel.trackingMode, .free)
    XCTAssertEqual(prefs.savedTrackingMode, .courseUp)

    sut.resetSelection()
    XCTAssertEqual(chartViewModel.interactionState, .browsing)
  }
}




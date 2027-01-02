//
//  OfflineSelectionViewModelTestSupport.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Synchronization
@testable import Sillage

enum OfflineSelectionViewModelTestSupport {

  // MARK: - Mocks

  final class MockChartDownloader: GeoGarageChartDownloaderProtocol, Sendable {
    private struct State: Sendable {
      var shouldThrowError: (any Error)?
      var deletedIDs: [UUID] = []
      var downloadedRecord: OfflineChartDownload?
      var deleteError: CaasError?
      var onDownload: (@Sendable () async -> Void)?
    }

    private let state = Mutex(State())

    var shouldThrowError: (any Error)? {
      get { state.withLock { $0.shouldThrowError } }
      set { state.withLock { $0.shouldThrowError = newValue } }
    }

    var deletedIDs: [UUID] {
      get { state.withLock { $0.deletedIDs } }
      set { state.withLock { $0.deletedIDs = newValue } }
    }

    var downloadedRecord: OfflineChartDownload? {
      get { state.withLock { $0.downloadedRecord } }
      set { state.withLock { $0.downloadedRecord = newValue } }
    }

    var deleteError: CaasError? {
      get { state.withLock { $0.deleteError } }
      set { state.withLock { $0.deleteError = newValue } }
    }

    var onDownload: (@Sendable () async -> Void)? {
      get { state.withLock { $0.onDownload } }
      set { state.withLock { $0.onDownload = newValue } }
    }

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
      let (error, presetRecord, downloadHook) = state.withLock {
        ($0.shouldThrowError, $0.downloadedRecord, $0.onDownload)
      }
      if let downloadHook {
        await downloadHook()
      }
      if let error {
        if let caas = error as? CaasError {
          throw caas
        }
        throw CaasError.requestFailed(statusCode: 500)
      }

      if let presetRecord {
        return presetRecord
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

    func deleteLocalChart(id: UUID) async throws(CaasError) {
      let error: CaasError? = state.withLock { state in
        if let deleteError = state.deleteError {
          return deleteError
        }
        state.deletedIDs.append(id)
        return nil
      }
      if let error {
        throw error
      }
    }
  }

  final class MockPackageService: GeoGaragePackageServiceProtocol, Sendable {
    private struct State: Sendable {
      var packageIDToReturn = UUID()
      var statusSequence: [PackageStatusResponse] = []
      var shouldThrowOnRequest: (any Error)?
    }

    private let state = Mutex(State())

    var packageIDToReturn: UUID {
      get { state.withLock { $0.packageIDToReturn } }
      set { state.withLock { $0.packageIDToReturn = newValue } }
    }

    var statusSequence: [PackageStatusResponse] {
      get { state.withLock { $0.statusSequence } }
      set { state.withLock { $0.statusSequence = newValue } }
    }

    var shouldThrowOnRequest: (any Error)? {
      get { state.withLock { $0.shouldThrowOnRequest } }
      set { state.withLock { $0.shouldThrowOnRequest = newValue } }
    }

    func requestPackage(
      _ request: PackageRequest,
      accessToken: String
    ) async throws(CaasError) -> UUID {
      let (error, packageID) = state.withLock { ($0.shouldThrowOnRequest, $0.packageIDToReturn) }
      if let error {
        if let caas = error as? CaasError {
          throw caas
        }
        throw CaasError.requestFailed(statusCode: 500)
      }
      return packageID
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
      let configuredSequence = state.withLock { $0.statusSequence }
      let statuses = configuredSequence.isEmpty ? [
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
      ] : configuredSequence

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
  final class MockDownloadRepository: GeoGarageDownloadRepositoryProtocol {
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
  final class MockNetworkMonitorService: NetworkMonitorServiceProtocol {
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

  final class MockDiskSpaceProvider: DiskSpaceProviderProtocol, Sendable {
    private let availableBytesLock = Mutex<Double>(10_000_000_000) // 10 GB default (sufficient space)

    var availableBytes: Double {
      get { availableBytesLock.withLock { $0 } }
      set { availableBytesLock.withLock { $0 = newValue } }
    }

    func availableDiskSpace() -> Measurement<UnitInformationStorage>? {
      Measurement(value: availableBytes, unit: .bytes)
    }
  }

  // MARK: - SUT Factory

  @MainActor
  struct Context {
    let sut: OfflineSelectionViewModel
    let downloadService: GeoGarageDownloadServiceProtocol
    let downloader: MockChartDownloader
    let packageService: MockPackageService
    let chartVM: ChartViewModel
    let downloadRepo: MockDownloadRepository
    let networkMonitor: MockNetworkMonitorService
    let prefs: MockPreferencesService
    let keychain: MockKeychainManager
  }

  @MainActor
  static func makeSUT(
    downloader: MockChartDownloader? = nil,
    includeDownloaderInViewModel: Bool = true,
    packageService: MockPackageService? = nil,
    downloadRepository: MockDownloadRepository? = nil,
    networkMonitor: MockNetworkMonitorService? = nil,
    authService: MockGeoGarageAuthService? = nil,
    customDownloadService: GeoGarageDownloadServiceProtocol? = nil,
    diskSpaceProvider: MockDiskSpaceProvider? = nil,
    setupVisibleBounds: Bool = true,
    authenticated: Bool = true,
    accessToken: String? = "token123",
    keychain: MockKeychainManager? = nil,
    messageService: MessageService? = nil,
    offlineMapManager: OfflineMapManagerProtocol? = nil,
    chartCatalogService: ChartCatalogService? = nil,
    selectedLayerID: String = "shom",
    startSession: Bool = true
  ) -> Context {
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
    let bgMonService = DefaultBackgroundMonitoringService(positioningService: posService)
    let anchorService = AnchorService(
      positioningService: posService,
      preferencesService: preferences,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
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

    let resolvedKeychain = keychain ?? MockKeychainManager(
      initialTokens: accessToken.map { [GeoGarageKeychainKeys.accessToken: $0] } ?? [:]
    )
    let sessionService = GeoGarageSessionService(
      authService: authService,
      chartCatalogService: catalogService,
      messageService: messageService,
      keychainManager: resolvedKeychain,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    if startSession {
      sessionService.start()
    }

    let downloadService: GeoGarageDownloadServiceProtocol = customDownloadService ?? GeoGarageDownloadService(
      packageService: packageService,
      downloader: downloader,
      downloadRepository: downloadRepository,
      preferencesService: preferences,
      networkMonitor: networkMonitor,
      diskSpaceProvider: diskSpaceProvider,
      messageService: messageService,
      keychainManager: resolvedKeychain
    )

    let sut = OfflineSelectionViewModel(
      downloadService: downloadService,
      downloadRepository: downloadRepository,
      preferencesService: preferences,
      chartCamera: chartVM,
      chartCatalogService: catalogService,
      geoGarageSessionService: sessionService,
      offlineMapManager: offlineMapManager ?? MockOfflineMapManager(),
      downloader: includeDownloaderInViewModel ? downloader : nil,
      keychainManager: resolvedKeychain
    )
    sut.selectedLayerID = selectedLayerID

    return Context(
      sut: sut,
      downloadService: downloadService,
      downloader: downloader,
      packageService: packageService,
      chartVM: chartVM,
      downloadRepo: downloadRepository,
      networkMonitor: networkMonitor,
      prefs: preferences,
      keychain: resolvedKeychain
    )
  }
}

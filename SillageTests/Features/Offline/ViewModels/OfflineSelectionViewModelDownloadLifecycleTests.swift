//
//  OfflineSelectionViewModelDownloadLifecycleTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

@MainActor
final class OfflineSelectionViewModelDownloadLifecycleTests: XCTestCase {

  // MARK: - Offline Handling & Pipeline Lifecycle Tests

  func testStartDownload_offline_persistsPendingStateAndEntersWaitingForNetwork() async throws {
    let networkMonitor = OfflineSelectionViewModelTestSupport.MockNetworkMonitorService()
    networkMonitor.isConnected = false

    let context = OfflineSelectionViewModelTestSupport.makeSUT(networkMonitor: networkMonitor)
    let sut = context.sut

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

    XCTAssertFalse(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be persisted synchronously before network check")
    XCTAssertNil(context.prefs.pendingCAASDownloads.first?.packageID, "PackageID must be nil when queued offline")
  }

  func testStartDownload_offline_autoResumesWhenNetworkReconnects() async throws {
    let networkMonitor = OfflineSelectionViewModelTestSupport.MockNetworkMonitorService()
    networkMonitor.isConnected = false

    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: downloader,
      packageService: packageService,
      networkMonitor: networkMonitor
    )
    let sut = context.sut

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<100 {
      if case .waitingForNetwork = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(sut.downloadPhase, .waitingForNetwork(message: String(localized: "Waiting for network connection…")))
    XCTAssertFalse(context.prefs.pendingCAASDownloads.isEmpty)

    // Reconnect network
    networkMonitor.setConnected(true)

    // Wait for the pipeline to finish
    for _ in 0..<150 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(sut.downloadPhase, .completed(mockRecord))
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared after completion")
  }

  func testStartDownload_transitionsThroughPhasesToCompleted_andPersistsPendingState() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloader: downloader, packageService: packageService)
    let sut = context.sut

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    // Wait for the pipeline tasks to complete
    for _ in 0..<100 {
      if case .completed = sut.downloadPhase { break }
      try await Task.sleep(nanoseconds: 10_000_000) // 10ms
    }

    XCTAssertEqual(sut.downloadPhase, .completed(mockRecord))
    XCTAssertFalse(sut.isDownloading)
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared after completion")
  }

  func testStartDownload_whenFatalErrorOccurs_setsFailedState_andClearsPendingState() async throws {
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
    packageService.shouldThrowOnRequest = CaasError.requestFailed(statusCode: 500)

    let context = OfflineSelectionViewModelTestSupport.makeSUT(packageService: packageService)
    let sut = context.sut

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
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared on fatal server error")
  }

  func testStartDownload_whenConnectivityErrorOccurs_entersWaitingState_andRetainsPendingState() async throws {
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
    packageService.shouldThrowOnRequest = CaasError.connectivityUnavailable(underlying: "La connexion réseau a été perdue.")

    let context = OfflineSelectionViewModelTestSupport.makeSUT(packageService: packageService)
    let sut = context.sut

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
    XCTAssertFalse(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be retained on connectivity error")
  }

  func testCancelDownload_cancelsTask_setsCancelledState_andClearsPendingState() async throws {
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    let sut = context.sut

    sut.startDownload(accessToken: "token123", customerID: "cust123")
    for _ in 0..<50 {
      if sut.isDownloading { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertTrue(sut.isDownloading)

    sut.cancelDownload()

    XCTAssertEqual(sut.downloadPhase, .cancelled)
    XCTAssertFalse(sut.isDownloading)
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty, "Pending download must be cleared on cancel")
  }

  // MARK: - Pending Download Resume Tests

  func testResumePendingDownloadIfNeeded_resumesUnfinishedDownloadWithPackageID() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloader: downloader, packageService: packageService)
    let sut = context.sut

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    context.prefs.pendingCAASDownloads = [pending]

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
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty)
  }

  func testResumePendingDownloadIfNeeded_resumesUnfinishedDownloadWithoutPackageID() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
    let downloadID = UUID()
    packageService.packageIDToReturn = downloadID

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloader: downloader, packageService: packageService)
    let sut = context.sut

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    context.prefs.pendingCAASDownloads = [pending]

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
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty)
  }

  func testResumePendingDownloadIfNeeded_skipsIfAlreadyCompletedInRepository() async throws {
    let downloadID = UUID()
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)

    let pending = PendingCAASDownload(
      id: downloadID,
      packageID: downloadID,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-3 47, -2 47, -2 48, -3 48, -3 47))",
      zoomMax: 14,
      createdAt: Date()
    )
    context.prefs.pendingCAASDownloads = [pending]

    await context.sut.resumePendingDownloadIfNeeded()

    // Should immediately clear pending without downloading again
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty)
    XCTAssertEqual(context.sut.downloadPhase, .idle)
  }

  // MARK: - Download Progress & Observation Tests

  func testDownloadState_acrossVariousPhases() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let context = OfflineSelectionViewModelTestSupport.makeSUT(customDownloadService: mockDownloadService)
    let sut = context.sut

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

  func testViewModel_reactivelyObservesDownloadState() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    mockDownloadService.downloadPhase = .idle

    let context = OfflineSelectionViewModelTestSupport.makeSUT(customDownloadService: mockDownloadService)
    let sut = context.sut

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

  // MARK: - Queueing & Concurrency Limit Tests

  func testQueueLimit_maxTwoConcurrentActiveDownloads_thirdQueued() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: downloader,
      packageService: packageService
    )
    let sut = context.sut
    let downloadService = context.downloadService

    // Start 3 downloads in rapid succession
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")
    sut.startDownload(accessToken: "token123", customerID: "cust123")

    for _ in 0..<50 {
      if downloadService.activeDownloads.count == 3 { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    XCTAssertEqual(context.prefs.pendingCAASDownloads.count, 3)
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
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: downloader,
      packageService: packageService
    )
    let sut = context.sut
    let downloadService = context.downloadService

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
    XCTAssertTrue(context.prefs.pendingCAASDownloads.isEmpty, "Pending list must be empty when all complete")
  }

  func testCancelSpecificDownload_doesNotAffectOtherDownloads() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let packageService = OfflineSelectionViewModelTestSupport.MockPackageService()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: downloader,
      packageService: packageService
    )
    let sut = context.sut
    let downloadService = context.downloadService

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
    XCTAssertFalse(context.prefs.pendingCAASDownloads.contains(where: { $0.id == firstID }))
  }
}

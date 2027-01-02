//
//  OfflineSelectionViewModelZoneModificationTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Synchronization
import XCTest
@testable import Sillage

@MainActor
final class OfflineSelectionViewModelZoneModificationTests: XCTestCase {

  // MARK: - Zone Modification & Local Chart Retention Tests

  func testStartModifyingZone_activatesSelectionMode_andConfiguresProperties() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    let sut = context.sut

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
    XCTAssertEqual(context.chartVM.trackingMode, .free)

    sut.consumeInitialBounds()
    XCTAssertNil(sut.initialBounds)
  }

  func testResetSelection_clearsModifyingZoneState() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    let sut = context.sut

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
    let mockDownloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let mockRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
    let mockDisk = OfflineSelectionViewModelTestSupport.MockDiskSpaceProvider()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )
    let sut = context.sut

    sut.startModifyingZone(
      for: oldDownload,
      customName: "Zone Brest Modifiée",
      padding: MarineTheme.standard.offlineSelectionEdgeInsets
    )

    let downloadStarted = Mutex(false)
    let (releaseDownloadStream, releaseDownloadContinuation) = AsyncStream<Void>.makeStream()
    mockDownloader.onDownload = {
      downloadStarted.withLock { $0 = true }
      for await _ in releaseDownloadStream { break }
    }
    defer { releaseDownloadContinuation.finish() }

    sut.startDownload(accessToken: "token123", customerID: "cust123")

    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.chartToModify)
    XCTAssertNil(sut.pendingCustomName)

    // Wait deterministically until the replacement archive download is in flight:
    // with sufficient disk space, the old chart must remain available during the transfer.
    try await waitFor { downloadStarted.withLock { $0 } }
    XCTAssertFalse(mockDownloader.deletedIDs.contains(chartID), "Old chart must be kept during download when space is sufficient")

    // Release the in-flight download and wait for completion
    releaseDownloadContinuation.yield()
    releaseDownloadContinuation.finish()

    try await waitFor {
      if case .completed = sut.downloadPhase { return true }
      return false
    }

    if case .completed = sut.downloadPhase {
      XCTAssertTrue(mockDownloader.deletedIDs.contains(chartID), "Old chart must be deleted once replacement download succeeds")
    } else {
      XCTFail("Expected .completed state, got \(sut.downloadPhase)")
    }
  }

  func testStartDownload_whenModifyingZone_withConstrainedSpace_failsSafelyWithoutDeletingOldChart() async throws {
    let mockDownloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let mockRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
    let mockDisk = OfflineSelectionViewModelTestSupport.MockDiskSpaceProvider()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )
    let sut = context.sut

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
    let mockDownloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let mockPackageService = OfflineSelectionViewModelTestSupport.MockPackageService()
    mockPackageService.shouldThrowOnRequest = CaasError.requestFailed(statusCode: 500)
    let mockRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
    let mockDisk = OfflineSelectionViewModelTestSupport.MockDiskSpaceProvider()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: mockDownloader,
      packageService: mockPackageService,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )
    let sut = context.sut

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
    let mockDownloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let mockRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
    let mockDisk = OfflineSelectionViewModelTestSupport.MockDiskSpaceProvider()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: mockDownloader,
      downloadRepository: mockRepo,
      diskSpaceProvider: mockDisk
    )
    let sut = context.sut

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
    context.prefs.pendingCAASDownloads = [pending]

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
}

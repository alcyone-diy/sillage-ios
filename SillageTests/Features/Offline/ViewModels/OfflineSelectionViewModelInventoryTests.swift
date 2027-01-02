//
//  OfflineSelectionViewModelInventoryTests.swift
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
final class OfflineSelectionViewModelInventoryTests: XCTestCase {

  // MARK: - Downloaded Charts & Grouping Tests

  func testDownloadedCharts_andTotalDownloadedSize() {
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)

    XCTAssertEqual(context.sut.downloadedCharts.count, 2)
    XCTAssertEqual(context.sut.downloadedCharts[0].layerName, "SHOM Brest")
    XCTAssertEqual(context.sut.downloadedCharts[1].layerName, "UKHO Solent")
    XCTAssertEqual(context.sut.totalDownloadedSize, Measurement(value: 3500, unit: .bytes))
  }

  func testGroupedDownloadedCharts_areSortedAlphabeticallyByTitle() {
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)
    let groups = context.sut.groupedDownloadedCharts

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

  // MARK: - All Chart Items & Unified Grouping Tests

  func testAllChartItems_whenIdle_containsOnlyDownloadedCharts() {
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)

    XCTAssertEqual(context.sut.allChartItems.count, 1)
    if case .downloaded(let d) = context.sut.allChartItems.first {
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(customDownloadService: mockDownloadService)

    XCTAssertEqual(context.sut.allChartItems.count, 1)
    guard let firstItem = context.sut.allChartItems.first else {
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
    let groups = context.sut.groupedCharts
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(customDownloadService: mockDownloadService)

    XCTAssertEqual(context.sut.allChartItems.count, 1)
    let groups = context.sut.groupedCharts
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.layerID, "shom")
    XCTAssertEqual(groups.first?.items.first?.id, downloadID)
  }

  func testGroupedCharts_groupsBothDownloadedAndInProgressByLayer_sortedChronologically() {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloadRepository: downloadRepo,
      customDownloadService: mockDownloadService
    )

    let groups = context.sut.groupedCharts
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups.first?.layerID, "shom")
    XCTAssertEqual(groups.first?.items.count, 2)

    // Most recent item (inProgressSHOM with createdAt == now) should come first
    XCTAssertEqual(groups.first?.items[0].id, inProgressSHOM.id)
    XCTAssertEqual(groups.first?.items[1].id, oldDownloadedSHOM.id)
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

  // MARK: - Deletion Tests

  func testDeleteDownload_withDownloader_callsDownloader() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloader: downloader, downloadRepository: downloadRepo)

    try await context.sut.deleteDownload(download)

    XCTAssertEqual(downloader.deletedIDs.count, 1)
    XCTAssertEqual(downloader.deletedIDs.first, download.id)
  }

  func testDeleteDownload_withoutDownloader_fallsBackToDownloadService() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      includeDownloaderInViewModel: false,
      downloadRepository: downloadRepo,
      customDownloadService: mockDownloadService
    )

    try await context.sut.deleteDownload(download)

    XCTAssertEqual(mockDownloadService.deletedDownloads.count, 1)
    XCTAssertEqual(mockDownloadService.deletedDownloads.first?.id, download.id)
  }

  func testDeleteItem_whenDownloaded_deletesFromRepository() async throws {
    let downloader = OfflineSelectionViewModelTestSupport.MockChartDownloader()
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      downloader: downloader,
      downloadRepository: downloadRepo
    )

    let item = OfflineChartItem.downloaded(download)
    try await context.sut.deleteItem(item)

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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(customDownloadService: mockDownloadService)

    let item = OfflineChartItem.inProgress(pending, phase: mockDownloadService.downloadPhase)
    try await context.sut.deleteItem(item)

    XCTAssertTrue(mockDownloadService.cancelDownloadCalled)
    XCTAssertEqual(mockDownloadService.cancelledDownloadIDs, [downloadID])
  }
}

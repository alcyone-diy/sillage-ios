//
//  OfflineSelectionViewModelMaskTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Observation
import XCTest
@testable import Sillage

@MainActor
final class OfflineSelectionViewModelMaskTests: XCTestCase {

  // MARK: - Offline Mask Integration Tests

  func testOfflineMask_whenSelectionModeActive_triggersBackgroundComputation() async throws {
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)
    let sut = context.sut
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
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)
    let sut = context.sut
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
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    let sut = context.sut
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
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()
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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)
    let sut = context.sut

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
    let downloadRepo = OfflineSelectionViewModelTestSupport.MockDownloadRepository()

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

    let context = OfflineSelectionViewModelTestSupport.makeSUT(downloadRepository: downloadRepo)
    let sut = context.sut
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
}

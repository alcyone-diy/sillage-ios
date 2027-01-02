//
//  OfflineSelectionViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-01.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Security
import UIKit
import XCTest
@testable import Sillage

@MainActor
final class OfflineSelectionViewModelTests: XCTestCase {

  // MARK: - Selection State Tests

  func testStartDownloadResetsSelectionStateSynchronously() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    let viewModel = context.sut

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
    let context = OfflineSelectionViewModelTestSupport.makeSUT()
    XCTAssertEqual(context.sut.downloadPhase, .idle)
    XCTAssertFalse(context.sut.isDownloading)
    XCTAssertEqual(context.sut.zoomMax, AppConstants.Cartography.Zoom.defaultOfflineZoomMax)
  }

  func testStartNewSelection_withoutExplicitBounds_leavesSelectedBoundsNilForMapToInitialize() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT(setupVisibleBounds: true)
    let sut = context.sut

    XCTAssertFalse(sut.isSelectionModeActive)
    XCTAssertNil(sut.selectedBounds)

    sut.startNewSelection()

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertNil(sut.selectedBounds, "selectedBounds remains nil when no defaultSelectionBoundsProvider is registered")
    XCTAssertNil(sut.estimatedArea)
    XCTAssertFalse(sut.isValidSize)
  }

  func testStartNewSelection_withDefaultSelectionBoundsProvider_initializesBoundsSynchronously() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT(setupVisibleBounds: true)
    let sut = context.sut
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
    let context = OfflineSelectionViewModelTestSupport.makeSUT(setupVisibleBounds: true)
    let sut = context.sut
    let explicit = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 43.0, longitude: 5.0),
      northEast: CLLocationCoordinate2D(latitude: 44.0, longitude: 6.0)
    )

    sut.startNewSelection(initialBounds: explicit)

    XCTAssertTrue(sut.isSelectionModeActive)
    XCTAssertEqual(sut.selectedBounds, explicit)
  }

  func testStartNewSelection_resetsZoomMaxToDefault() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT(setupVisibleBounds: true)
    let sut = context.sut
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

  // MARK: - Download Validation & Source Routing Tests

  func testStartDownload_withoutVisibleBounds_setsFailedState() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT(setupVisibleBounds: false)
    context.chartVM.currentVisibleBounds = nil

    context.sut.startDownload(accessToken: "token123", customerID: "cust123")

    if case .failed(let error) = context.sut.downloadPhase {
      XCTAssertFalse(error.isEmpty)
      XCTAssertTrue(error.contains("viewport") || error.contains("zoom") || error.contains("Pan"))
    } else {
      XCTFail("Expected .failed state when visible bounds are missing, got \(context.sut.downloadPhase)")
    }
    XCTAssertFalse(context.sut.isDownloading)
  }

  /// The package request carries the user's token: without one in the Keychain, the download
  /// service must never be called.
  func testStartDownload_withoutAccessToken_failsWithoutCallingTheDownloadService() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      customDownloadService: mockDownloadService,
      accessToken: nil
    )

    context.sut.startDownload(chartSource: nil)

    for _ in 0..<100 {
      if mockDownloadService.failDownloadCalled { break }
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(mockDownloadService.failDownloadCalled, "without a token the download must fail immediately")
    XCTAssertTrue(mockDownloadService.lastFailDownloadIsAuthError, "without a token the failure must be marked as an authentication error")
    XCTAssertFalse(mockDownloadService.startDownloadCalled, "no package must be requested")
  }

  func testStartDownload_openSeaMapSource_routesToOpenSeaMapDownload() {
    let mockOfflineManager = MockOfflineMapManager()
    let catalogPrefs = MockPreferencesService()
    catalogPrefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: catalogPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      authenticated: false,
      offlineMapManager: mockOfflineManager,
      chartCatalogService: catalogService,
      selectedLayerID: ""
    )
    catalogService.selectChartSource(.openSeaMap)

    context.sut.startDownload(chartSource: .openSeaMap)

    XCTAssertTrue(mockOfflineManager.downloadOpenSeaMapRegionCalled)
    XCTAssertFalse(context.sut.isSelectionModeActive)
    XCTAssertNil(context.sut.selectedBounds)
  }

  func testStartDownload_unauthenticated_setsFailedState() {
    let context = OfflineSelectionViewModelTestSupport.makeSUT(authenticated: false)

    context.sut.startDownload(chartSource: nil)

    if case .failed(let error) = context.sut.downloadPhase {
      XCTAssertEqual(error, String(localized: "User is not authenticated with GeoGarage. Please login first."))
    } else {
      XCTFail("Expected .failed state when customer ID is missing, got \(context.sut.downloadPhase)")
    }
    XCTAssertFalse(context.sut.isDownloading)
  }

  func testStartDownload_unauthenticated_postsAppMessage() {
    let messageService = MessageService()
    let context = OfflineSelectionViewModelTestSupport.makeSUT(authenticated: false, messageService: messageService)

    context.sut.startDownload(chartSource: nil)

    XCTAssertEqual(messageService.messages.count, 1)
    let message = messageService.messages.first
    XCTAssertEqual(message?.category, .offlineCharts)
    XCTAssertEqual(message?.severity, .error)
    XCTAssertEqual(message?.intent, .openSettings(target: .geoGarage))
  }

  func testStartDownload_withoutAccessToken_postsAppMessage() async throws {
    let messageService = MessageService()
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      authenticated: true,
      accessToken: nil,
      messageService: messageService
    )

    context.sut.startDownload(chartSource: nil)

    for _ in 0..<100 {
      if !messageService.messages.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(messageService.messages.count, 1)
    let message = messageService.messages.first
    XCTAssertEqual(message?.category, .offlineCharts)
    XCTAssertEqual(message?.severity, .error)
    XCTAssertEqual(message?.intent, .openSettings(target: .geoGarage))
  }

  func testStartDownload_whenKeychainFails_failsWithoutAuthError() async {
    let mockDownloadService = MockGeoGarageDownloadService()
    let messageService = MessageService()
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      customDownloadService: mockDownloadService,
      authenticated: true,
      messageService: messageService
    )
    context.keychain.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))

    context.sut.startDownload(chartSource: nil)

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
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      authenticated: true,
      chartCatalogService: catalogService,
      selectedLayerID: ""
    )
    catalogService.clearActiveChartSource()

    // Without chart source and without available layers, startDownload(accessToken:customerID:) must fail
    context.sut.startDownload(accessToken: "token123", customerID: "cust123")

    if case .failed(let error) = context.sut.downloadPhase {
      XCTAssertEqual(error, String(localized: "No chart layer available for download. Please select a valid layer."))
    } else {
      XCTFail("Expected .failed state when no layer is available or selected, got \(context.sut.downloadPhase)")
    }
    XCTAssertFalse(context.sut.isDownloading)
  }

  func testStartDownload_withWhitespaceOnlySelectedLayerID_fallsBackToActiveGeoGarageChartSource() async throws {
    let mockDownloadService = MockGeoGarageDownloadService()
    let catalogPrefs = MockPreferencesService()
    catalogPrefs.clearAll()
    let catalogService = ChartCatalogService(
      preferencesService: catalogPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      customDownloadService: mockDownloadService,
      setupVisibleBounds: true,
      chartCatalogService: catalogService
    )
    let sut = context.sut
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "ukho"))
    sut.selectedLayerID = "   \n "
    sut.isSelectionModeActive = true
    sut.isValidSize = true

    let started = sut.startDownload()

    XCTAssertTrue(started)
    try await waitFor { mockDownloadService.startDownloadCalled }
    XCTAssertEqual(mockDownloadService.lastLayerID, "ukho")
  }

  // MARK: - Chart Camera & Tool Preemption Tests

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
      downloadRepository: OfflineSelectionViewModelTestSupport.MockDownloadRepository(),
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
    let context = OfflineSelectionViewModelTestSupport.makeSUT(
      customDownloadService: MockGeoGarageDownloadService(),
      setupVisibleBounds: false,
      authenticated: false,
      selectedLayerID: "",
      startSession: false
    )
    let chartViewModel = context.chartVM
    let prefs = context.prefs
    let sut = context.sut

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

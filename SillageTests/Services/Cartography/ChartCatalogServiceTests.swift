//
//  ChartCatalogServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("ChartCatalogService Tests")
struct ChartCatalogServiceTests {

  private actor MockChartStorageService: ChartStorageServiceProtocol {
    var resolvedURLsByName: [String: URL] = [:]
    var metadataByURL: [URL: MBTilesMetadata] = [:]
    var importResultURL: URL?
    var importError: Error?

    private(set) var resolveCallCount: Int = 0
    private(set) var extractMetadataCallCount: Int = 0
    private(set) var importCallCount: Int = 0

    private let stream: AsyncStream<[MBTileFile]>
    private let continuation: AsyncStream<[MBTileFile]>.Continuation

    init() {
      let (stream, continuation) = AsyncStream.makeStream(of: [MBTileFile].self)
      self.stream = stream
      self.continuation = continuation
    }

    func setResolvedURL(_ url: URL?, for name: String) {
      resolvedURLsByName[name] = url
    }

    func setMetadata(_ metadata: MBTilesMetadata, for url: URL) {
      metadataByURL[url] = metadata
    }

    func configureImport(resultURL: URL? = nil, error: Error? = nil) {
      self.importResultURL = resultURL
      self.importError = error
    }

    func emitFiles(_ files: [MBTileFile]) {
      continuation.yield(files)
    }

    nonisolated func observeMBTilesDirectory() -> AsyncStream<[MBTileFile]> {
      stream
    }

    func discoverMBTiles() async throws -> [MBTileFile] {
      []
    }

    func resolveSavedMBTilesURL(named fileName: String) async -> URL? {
      resolveCallCount += 1
      return resolvedURLsByName[fileName]
    }

    func extractMetadata(from url: URL) async -> MBTilesMetadata {
      extractMetadataCallCount += 1
      return metadataByURL[url] ?? MBTilesMetadata()
    }

    func importChart(from sourceURL: URL) async throws -> URL {
      importCallCount += 1
      if let importError {
        throw importError
      }
      return importResultURL ?? sourceURL
    }
  }

  @Test("Initializer is strictly pure: zero disk resolution or SQLite metadata extraction before start()")
  @MainActor
  func testPureInitDefersLocalMBTilesValidationToStart() async {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    prefs.savedChartSource = "brest_harbor"

    let storage = MockChartStorageService()
    let expectedURL = URL(fileURLWithPath: "/tmp/Charts/brest_harbor.mbtiles")
    await storage.setResolvedURL(expectedURL, for: "brest_harbor")
    await storage.setMetadata(
      MBTilesMetadata(
        center: CLLocationCoordinate2D(latitude: 48.35, longitude: -4.48),
        defaultZoom: 13.0,
        bounds: MBTilesBounds(minLon: -4.6, minLat: 48.2, maxLon: -4.3, maxLat: 48.4),
        minZoom: 8.0,
        maxZoom: 16.0
      ),
      for: expectedURL
    )

    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    // Before `start()`: zero storage calls, source pending async validation
    #expect(await storage.resolveCallCount == 0)
    #expect(await storage.extractMetadataCallCount == 0)
    #expect(sut.currentChartSource == nil)

    await sut.start()
    defer { sut.stop() }

    #expect(await storage.resolveCallCount == 1)
    #expect(await storage.extractMetadataCallCount == 1)
    #expect(sut.currentChartSource == .localMBTiles(url: expectedURL))
    #expect(sut.minZoom == 8.0)
    #expect(sut.maxZoom == 16.0)
    #expect(sut.chartBounds == MBTilesBounds(minLon: -4.6, minLat: 48.2, maxLon: -4.3, maxLat: 48.4))
    #expect(sut.latestCameraDefaults?.defaultZoom == 13.0)
    #expect(sut.latestCameraDefaults?.defaultCenter == CLLocationCoordinate2D(latitude: 48.35, longitude: -4.48))
    #expect(sut.isOpenSeaMapOverlayEnabled == false)
  }

  @Test("start() falls back cleanly to OpenSeaMap when saved MBTiles is missing or encrypted")
  @MainActor
  func testStartFallsBackToOpenSeaMapWhenSavedMBTilesInvalid() async {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    prefs.savedChartSource = "corrupted_or_encrypted_chart"

    let storage = MockChartStorageService()
    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    await sut.start()
    defer { sut.stop() }

    #expect(sut.currentChartSource == .openSeaMap)
    #expect(prefs.savedChartSource == "openSeaMap")
    #expect(sut.isOpenSeaMapOverlayEnabled == true)
  }

  @Test("importOfflineChart copies archive, extracts metadata asynchronously, and activates chart")
  @MainActor
  func testImportOfflineChartSuccessAndErrorPropagation() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let storage = MockChartStorageService()
    let sourceURL = URL(fileURLWithPath: "/tmp/incoming/quiberon.mbtiles")
    let importedURL = URL(fileURLWithPath: "/tmp/Charts/quiberon.mbtiles")
    await storage.configureImport(resultURL: importedURL)
    await storage.setMetadata(
      MBTilesMetadata(
        center: CLLocationCoordinate2D(latitude: 47.48, longitude: -3.12),
        defaultZoom: 12.0,
        minZoom: 9.0,
        maxZoom: 15.0
      ),
      for: importedURL
    )

    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    let resultURL = try await sut.importOfflineChart(from: sourceURL)
    #expect(resultURL == importedURL)
    #expect(sut.currentChartSource == .localMBTiles(url: importedURL))
    #expect(prefs.savedChartSource == "quiberon")
    #expect(sut.minZoom == 9.0)
    #expect(sut.maxZoom == 15.0)
    #expect(sut.isOpenSeaMapOverlayEnabled == false)

    // Verify error propagation without mutating active chart source
    enum ImportTestError: Error { case diskFull }
    await storage.configureImport(error: ImportTestError.diskFull)
    await #expect(throws: ImportTestError.self) {
      try await sut.importOfflineChart(from: URL(fileURLWithPath: "/tmp/incoming/broken.mbtiles"))
    }
    #expect(sut.currentChartSource == .localMBTiles(url: importedURL))
  }

  @Test("localOfflineCharts observes directory stream and sorts alphabetically by filename")
  @MainActor
  func testLocalOfflineChartsSortedFromDirectoryStream() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let storage = MockChartStorageService()
    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    await sut.start()
    defer { sut.stop() }

    await storage.emitFiles([
      MBTileFile(filename: "zulu.mbtiles", fileURL: URL(fileURLWithPath: "/tmp/zulu.mbtiles"), fileSize: nil),
      MBTileFile(filename: "alpha_2.mbtiles", fileURL: URL(fileURLWithPath: "/tmp/alpha_2.mbtiles"), fileSize: nil),
      MBTileFile(filename: "alpha_10.mbtiles", fileURL: URL(fileURLWithPath: "/tmp/alpha_10.mbtiles"), fileSize: nil)
    ])

    try await waitUntil { sut.localOfflineCharts.count == 3 }
    #expect(sut.localOfflineCharts.map(\.filename) == ["alpha_2.mbtiles", "alpha_10.mbtiles", "zulu.mbtiles"])
  }

  @Test("highlightOfflineRegion emits framing request and reconciles compatibility across chart switches")
  @MainActor
  func testHighlightOfflineRegionStreamAndReconciliation() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let storage = MockChartStorageService()
    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    sut.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))

    final class HighlightCollector {
      var regions: [HighlightedOfflineRegion] = []
    }
    let collector = HighlightCollector()
    let stream = sut.highlightRequestsStream
    let task = Task { @MainActor in
      for await region in stream {
        collector.regions.append(region)
      }
    }
    defer { task.cancel() }

    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.5),
      northEast: CLLocationCoordinate2D(latitude: 47.8, longitude: -2.8)
    )
    let id = UUID()
    sut.highlightOfflineRegion(id: id, name: "Golfe du Morbihan", bounds: bounds, layerID: "FR_SHOM_RASTER")

    try await waitUntil { collector.regions.count == 1 }
    #expect(sut.highlightedOfflineRegion?.id == id)
    #expect(collector.regions.first?.bounds == bounds)

    // Case-insensitive match retains highlight
    sut.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    #expect(sut.highlightedOfflineRegion?.id == id)

    // Switching to another GeoGarage layer clears highlight
    sut.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "uk_ukho_raster"))
    #expect(sut.highlightedOfflineRegion == nil)
  }

  @Test("Switching from a bounded MBTiles chart to an unbounded MBTiles chart resets bounds and zoom limits to nil")
  @MainActor
  func testSwitchingBetweenLocalMBTilesResetsNilBoundsAndZooms() async throws {
    let prefs = MockPreferencesService()
    prefs.clearAll()
    let storage = MockChartStorageService()

    let boundedURL = URL(fileURLWithPath: "/tmp/Charts/bounded_harbor.mbtiles")
    let unboundedURL = URL(fileURLWithPath: "/tmp/Charts/unbounded_coastal.mbtiles")

    await storage.setMetadata(
      MBTilesMetadata(
        center: CLLocationCoordinate2D(latitude: 48.38, longitude: -4.49),
        defaultZoom: 14.0,
        bounds: MBTilesBounds(minLon: -4.6, minLat: 48.2, maxLon: -4.3, maxLat: 48.5),
        minZoom: 10.0,
        maxZoom: 17.0
      ),
      for: boundedURL
    )
    // Second archive intentionally omits bounds, minZoom, and maxZoom in its metadata table
    await storage.setMetadata(
      MBTilesMetadata(center: nil, defaultZoom: nil, bounds: nil, minZoom: nil, maxZoom: nil),
      for: unboundedURL
    )

    let sut = ChartCatalogService(
      preferencesService: prefs,
      chartStorageService: storage,
      configuration: AppConfiguration(geoGarageClientID: "test_client")
    )

    // 1. Activate bounded MBTiles and wait for async metadata extraction
    sut.selectChartSource(.localMBTiles(url: boundedURL))
    try await waitUntil { sut.chartBounds != nil }
    #expect(sut.chartBounds == MBTilesBounds(minLon: -4.6, minLat: 48.2, maxLon: -4.3, maxLat: 48.5))
    #expect(sut.minZoom == 10.0)
    #expect(sut.maxZoom == 17.0)

    // 2. Switch to unbounded MBTiles: synchronous state must immediately reset to nil (no transitional leak)
    sut.selectChartSource(.localMBTiles(url: unboundedURL))
    #expect(sut.chartBounds == nil)
    #expect(sut.minZoom == nil)
    #expect(sut.maxZoom == nil)

    // 3. Wait for second extractMetadata call to complete on @MainActor and confirm nil values are preserved (no stale inheritance)
    try await waitUntil { sut.latestCameraDefaults?.source == .localMBTiles(url: unboundedURL) }
    #expect(await storage.extractMetadataCallCount == 2)
    #expect(sut.currentChartSource == .localMBTiles(url: unboundedURL))
    #expect(sut.chartBounds == nil)
    #expect(sut.minZoom == nil)
    #expect(sut.maxZoom == nil)
  }

  // MARK: - Chart Source Switching & Seamarks Overlay

  @MainActor
  private func makeCatalogService(
    preferencesService: MockPreferencesService = MockPreferencesService(),
    chartStorageService: any ChartStorageServiceProtocol = MockChartStorageService(),
    geoGarageClientID: String? = "test_client_id"
  ) -> ChartCatalogService {
    ChartCatalogService(
      preferencesService: preferencesService,
      chartStorageService: chartStorageService,
      configuration: AppConfiguration(geoGarageClientID: geoGarageClientID)
    )
  }

  private static let quiberonBounds = GeographicBoundingBox(
    southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
    northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
  )

  @Test("Switching to OpenSeaMap automatically enables the seamarks overlay")
  @MainActor
  func switchChartSourceToOpenSeaMapEnablesSeamarksOverlay() {
    let preferencesService = MockPreferencesService()
    let catalogService = makeCatalogService(preferencesService: preferencesService)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))
    #expect(!catalogService.isOpenSeaMapOverlayEnabled)

    catalogService.selectChartSource(.openSeaMap)

    #expect(catalogService.isOpenSeaMapOverlayEnabled)
    #expect(preferencesService.isOpenSeaMapOverlayEnabled)
  }

  @Test("Switching to GeoGarage automatically disables the OpenSeaMap seamarks overlay")
  @MainActor
  func switchChartSourceToGeoGarageDisablesSeamarksOverlay() {
    let preferencesService = MockPreferencesService()
    let catalogService = makeCatalogService(preferencesService: preferencesService)

    catalogService.selectChartSource(.openSeaMap)
    #expect(catalogService.isOpenSeaMapOverlayEnabled)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))

    #expect(!catalogService.isOpenSeaMapOverlayEnabled)
    #expect(!preferencesService.isOpenSeaMapOverlayEnabled)
  }

  @Test("Missing GEOGARAGE_CLIENT_ID falls back to OpenSeaMap when restoring a saved GeoGarage source")
  @MainActor
  func loadSavedChartSourceWhenGeoGarageUnconfiguredFallsBackToOpenSeaMap() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let catalogService = makeCatalogService(
      preferencesService: preferencesService,
      geoGarageClientID: nil
    )

    #expect(catalogService.currentChartSource == .openSeaMap)
  }

  // MARK: - Highlighted Offline Region Reconciliation

  @Test("Switching to OpenSeaMap clears an active GeoGarage offline region highlight")
  @MainActor
  func highlightClearedWhenSwitchingToOpenSeaMap() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")

    #expect(catalogService.highlightedOfflineRegion?.id == chartID)
    #expect(catalogService.highlightedOfflineRegion?.layerID == "fr_shom_raster")

    catalogService.selectChartSource(.openSeaMap)
    #expect(catalogService.highlightedOfflineRegion == nil)
  }

  @Test("Switching to another GeoGarage layer clears an active offline region highlight")
  @MainActor
  func highlightClearedWhenSwitchingToAnotherGeoGarageLayer() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")
    #expect(catalogService.highlightedOfflineRegion != nil)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "uk_ukho_raster"))
    #expect(catalogService.highlightedOfflineRegion == nil)
  }

  @Test("Switching to a local MBTiles chart clears an active GeoGarage offline region highlight")
  @MainActor
  func highlightClearedWhenSwitchingToLocalMBTiles() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")
    #expect(catalogService.highlightedOfflineRegion != nil)

    catalogService.selectChartSource(.localMBTiles(url: URL(fileURLWithPath: "/tmp/sample.mbtiles")))
    #expect(catalogService.highlightedOfflineRegion == nil)
  }

  @Test("Re-selecting the same GeoGarage layer retains the active offline region highlight")
  @MainActor
  func highlightRetainedWhenSourceUnchanged() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    #expect(catalogService.highlightedOfflineRegion?.id == chartID)
  }

  @Test("Layer matching for offline region highlight retention is case-insensitive")
  @MainActor
  func highlightRetainedWithCaseInsensitiveLayerID() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    #expect(catalogService.highlightedOfflineRegion?.id == chartID)
  }

  @Test("Re-selecting OpenSeaMap clears a GeoGarage-tagged offline region highlight")
  @MainActor
  func highlightWithGeoGarageLayerClearedWhenReselectingOpenSeaMap() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.openSeaMap)
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: Self.quiberonBounds, layerID: "fr_shom_raster")
    #expect(catalogService.highlightedOfflineRegion != nil)

    catalogService.selectChartSource(.openSeaMap)
    #expect(catalogService.highlightedOfflineRegion == nil)
  }

  @Test("Offline region highlight without a layerID stays on the same source and clears on another")
  @MainActor
  func highlightWithNilLayerIDRetainedOnSameSourceAndClearedOnSwitch() {
    let catalogService = makeCatalogService()
    catalogService.selectChartSource(.openSeaMap)
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Custom Region", bounds: Self.quiberonBounds, layerID: nil)
    #expect(catalogService.highlightedOfflineRegion?.id == chartID)

    catalogService.selectChartSource(.openSeaMap)
    #expect(catalogService.highlightedOfflineRegion?.id == chartID)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    #expect(catalogService.highlightedOfflineRegion == nil)
  }
}

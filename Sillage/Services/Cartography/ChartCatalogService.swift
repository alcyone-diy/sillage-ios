//
//  ChartCatalogService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import Observation
import OSLog

/// Default camera hint emitted when a chart source (or its asynchronous MBTiles metadata) is applied.
public struct ChartSourceCameraDefaults: Equatable, Sendable {
  public let source: ChartSource
  public let defaultZoom: Double
  public let defaultCenter: CLLocationCoordinate2D?

  nonisolated public init(source: ChartSource, defaultZoom: Double, defaultCenter: CLLocationCoordinate2D?) {
    self.source = source
    self.defaultZoom = defaultZoom
    self.defaultCenter = defaultCenter
  }
}

/// Domain orchestrator owning the active chart basemap selection (`ChartSource`), local `.mbtiles`
/// catalog discovery/import, and offline region highlight state.
///
/// Decoupled from MapLibre, UI ViewModels, and GeoGarage OAuth/Keychain orchestration.
@MainActor
@Observable
public final class ChartCatalogService {

  // MARK: - Observable State

  public private(set) var currentChartSource: ChartSource?
  public private(set) var chartBounds: MBTilesBounds?
  public private(set) var minZoom: Double?
  public private(set) var maxZoom: Double?
  public private(set) var latestCameraDefaults: ChartSourceCameraDefaults?

  public var isOpenSeaMapOverlayEnabled: Bool {
    didSet {
      preferencesService.isOpenSeaMapOverlayEnabled = isOpenSeaMapOverlayEnabled
    }
  }

  /// Locally stored unencrypted `.mbtiles` files sorted alphabetically by filename.
  public private(set) var localOfflineCharts: [MBTileFile] = []

  /// Offline chart package boundary currently highlighted for inspection on the chart.
  public private(set) var highlightedOfflineRegion: HighlightedOfflineRegion?

  /// Identifier of the active GeoGarage layer when a remote GeoGarage chart is selected.
  public var currentGeoGarageLayerID: String? {
    if case .remoteGeoGarage(_, let layerID) = currentChartSource {
      return layerID
    }
    return nil
  }

  // MARK: - Multicast Streams

  /// Emits whenever an explicit `highlightOfflineRegion(...)` command requests framing a region on the map.
  public var highlightRequestsStream: AsyncStream<HighlightedOfflineRegion> {
    let (stream, continuation) = AsyncStream.makeStream(of: HighlightedOfflineRegion.self)
    let id = UUID()
    highlightContinuations[id] = continuation

    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.highlightContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  /// Emits camera default hints whenever a chart source or its async MBTiles metadata is applied.
  public var cameraDefaultsStream: AsyncStream<ChartSourceCameraDefaults> {
    let (stream, continuation) = AsyncStream.makeStream(of: ChartSourceCameraDefaults.self)
    let id = UUID()
    cameraDefaultsContinuations[id] = continuation

    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.cameraDefaultsContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  // MARK: - Private Dependencies & Tasks

  private var preferencesService: PreferencesServiceProtocol
  private let chartStorageService: any ChartStorageServiceProtocol
  private let configuration: AppConfiguration

  @ObservationIgnored private var highlightContinuations: [UUID: AsyncStream<HighlightedOfflineRegion>.Continuation] = [:]
  @ObservationIgnored private var cameraDefaultsContinuations: [UUID: AsyncStream<ChartSourceCameraDefaults>.Continuation] = [:]
  @ObservationIgnored private var localChartsObservationTask: TaskCancellable?
  @ObservationIgnored private var metadataLoadTask: TaskCancellable?
  @ObservationIgnored private var metadataGeneration: UInt64 = 0
  @ObservationIgnored private var isStarted: Bool = false

  // MARK: - Pure Initializer

  /// Pure initializer: performs zero disk I/O, zero `FileHandle` reads, zero SQLite queries, and spawns zero `Task`s.
  /// Non-file chart sources (`remoteGeoGarage`, `openSeaMap`) are resolved purely in memory from preferences;
  /// saved local `.mbtiles` archives are validated and loaded asynchronously in `start()`.
  init(
    preferencesService: PreferencesServiceProtocol,
    chartStorageService: any ChartStorageServiceProtocol = ChartStorageService(),
    configuration: AppConfiguration
  ) {
    self.preferencesService = preferencesService
    self.chartStorageService = chartStorageService
    self.configuration = configuration
    self.isOpenSeaMapOverlayEnabled = preferencesService.isOpenSeaMapOverlayEnabled

    resolveInMemoryInitialSource()
  }

  // MARK: - Lifecycle

  /// Asynchronously validates any saved local `.mbtiles` chart off the `@MainActor`, extracts its metadata,
  /// and starts observing `Documents/Charts/` for file additions or removals.
  public func start() async {
    guard !isStarted else { return }
    isStarted = true

    if let savedFileName = pendingSavedMBTilesFileName() {
      if let validURL = await chartStorageService.resolveSavedMBTilesURL(named: savedFileName) {
        let metadata = await chartStorageService.extractMetadata(from: validURL)
        applyLocalMBTilesSource(url: validURL, metadata: metadata, persistPreference: true)
      } else {
        Logger.chart.warning("Saved MBTiles chart '\(savedFileName, privacy: .public)' is missing or unreadable. Falling back to OpenSeaMap.")
        selectChartSource(.openSeaMap)
      }
    }

    startObservingLocalCharts()
  }

  public func stop() {
    localChartsObservationTask?.cancel()
    localChartsObservationTask = nil
    metadataLoadTask?.cancel()
    metadataLoadTask = nil
    for continuation in highlightContinuations.values {
      continuation.finish()
    }
    highlightContinuations.removeAll()
    for continuation in cameraDefaultsContinuations.values {
      continuation.finish()
    }
    cameraDefaultsContinuations.removeAll()
    isStarted = false
  }

  // MARK: - Queries

  /// Returns whether `layerID` (or its brand name in `availableLayers`) matches the currently active GeoGarage layer.
  func isGeoGarageLayerActive(_ layerID: String, availableLayers: [GeoGarageLayer] = []) -> Bool {
    guard !layerID.isEmpty, let activeID = currentGeoGarageLayerID else { return false }
    if activeID.caseInsensitiveCompare(layerID) == .orderedSame {
      return true
    }
    if let activeLayer = availableLayers.first(where: { $0.layer.caseInsensitiveCompare(activeID) == .orderedSame }),
       activeLayer.brandName.caseInsensitiveCompare(layerID) == .orderedSame {
      return true
    }
    return false
  }

  // MARK: - Commands

  /// Switches the active chart source, persists user preferences, reconciles offline highlight compatibility,
  /// and loads `.mbtiles` metadata asynchronously off the `@MainActor` when applicable.
  public func selectChartSource(_ source: ChartSource) {
    reconcileOfflineHighlightForNewSource(source)

    metadataGeneration &+= 1
    let currentGen = metadataGeneration
    metadataLoadTask?.cancel()
    metadataLoadTask = nil

    self.currentChartSource = source

    switch source {
    case .localMBTiles(let url):
      let fileName = url.deletingPathExtension().lastPathComponent
      preferencesService.savedChartSource = fileName
      self.chartBounds = nil
      self.minZoom = nil
      self.maxZoom = nil
      self.isOpenSeaMapOverlayEnabled = false

      let storage = self.chartStorageService
      metadataLoadTask = TaskCancellable(Task { @MainActor [weak self] in
        let metadata = await storage.extractMetadata(from: url)
        guard !Task.isCancelled, let self, self.metadataGeneration == currentGen else { return }
        self.applyExtractedMetadata(metadata, for: source)
      })

    case .remoteGeoGarage(_, let layerID):
      preferencesService.savedChartSource = "remoteGeoGarage"
      preferencesService.savedGeoGarageLayerID = layerID
      self.chartBounds = nil
      self.minZoom = 0.0
      self.maxZoom = 20.0
      self.isOpenSeaMapOverlayEnabled = false
      emitCameraDefaults(ChartSourceCameraDefaults(source: source, defaultZoom: 10.0, defaultCenter: nil))

    case .openSeaMap:
      preferencesService.savedChartSource = "openSeaMap"
      self.chartBounds = nil
      self.minZoom = 0.0
      self.maxZoom = 18.0
      self.isOpenSeaMapOverlayEnabled = true
      emitCameraDefaults(ChartSourceCameraDefaults(source: source, defaultZoom: 10.0, defaultCenter: nil))
    }
  }

  /// Imports an external `.mbtiles` file asynchronously and activates it upon success.
  @discardableResult
  public func importOfflineChart(from url: URL) async throws -> URL {
    let importedURL = try await chartStorageService.importChart(from: url)
    let metadata = await chartStorageService.extractMetadata(from: importedURL)
    reconcileOfflineHighlightForNewSource(.localMBTiles(url: importedURL))
    applyLocalMBTilesSource(url: importedURL, metadata: metadata, persistPreference: true)
    return importedURL
  }

  /// Test/override helper allowing callers to clear `currentChartSource` to `nil`.
  func clearActiveChartSource() {
    metadataGeneration &+= 1
    metadataLoadTask?.cancel()
    metadataLoadTask = nil
    currentChartSource = nil
    chartBounds = nil
    minZoom = nil
    maxZoom = nil
  }

  // MARK: - Offline Region Highlight

  public func highlightOfflineRegion(
    id: UUID,
    name: String,
    bounds: GeographicBoundingBox,
    layerID: String?
  ) {
    let region = HighlightedOfflineRegion(id: id, name: name, bounds: bounds, layerID: layerID)
    self.highlightedOfflineRegion = region
    for continuation in highlightContinuations.values {
      continuation.yield(region)
    }
  }

  public func clearOfflineRegionHighlight() {
    self.highlightedOfflineRegion = nil
  }

  // MARK: - Private Helpers

  private func resolveInMemoryInitialSource() {
    let savedSource = preferencesService.savedChartSource

    if savedSource == "remoteGeoGarage", let savedLayerID = preferencesService.savedGeoGarageLayerID {
      if let clientID = configuration.geoGarageClientID {
        selectChartSource(.remoteGeoGarage(clientID: clientID, layerID: savedLayerID))
      } else {
        // Open-source or unconfigured build without GEOGARAGE_CLIENT_ID: fall back cleanly to OpenSeaMap.
        Logger.chart.warning("Saved GeoGarage chart source cannot be restored because GEOGARAGE_CLIENT_ID is not configured. Falling back to OpenSeaMap.")
        selectChartSource(.openSeaMap)
      }
    } else if let savedFileName = savedSource,
              savedFileName != "openSeaMap",
              savedFileName != "localCaasChart" {
      // Defer disk validation and SQLite metadata extraction to `start()` to keep `init` strictly pure.
      return
    } else {
      selectChartSource(.openSeaMap)
    }
  }

  private func pendingSavedMBTilesFileName() -> String? {
    guard currentChartSource == nil,
          let saved = preferencesService.savedChartSource,
          saved != "remoteGeoGarage",
          saved != "openSeaMap",
          saved != "localCaasChart" else {
      return nil
    }
    return saved
  }

  private func applyLocalMBTilesSource(url: URL, metadata: MBTilesMetadata, persistPreference: Bool) {
    metadataGeneration &+= 1
    metadataLoadTask?.cancel()
    metadataLoadTask = nil

    let source = ChartSource.localMBTiles(url: url)
    self.currentChartSource = source
    if persistPreference {
      preferencesService.savedChartSource = url.deletingPathExtension().lastPathComponent
    }
    self.isOpenSeaMapOverlayEnabled = false
    applyExtractedMetadata(metadata, for: source)
  }

  private func applyExtractedMetadata(_ metadata: MBTilesMetadata, for source: ChartSource) {
    // Nil over Defaults: assign optional metadata fields directly so an archive missing `bounds`
    // or zoom limits never inherits stale constraints from a previously loaded chart.
    self.chartBounds = metadata.bounds
    self.minZoom = metadata.minZoom
    self.maxZoom = metadata.maxZoom
    emitCameraDefaults(
      ChartSourceCameraDefaults(
        source: source,
        defaultZoom: metadata.defaultZoom ?? 10.0,
        defaultCenter: metadata.center
      )
    )
  }

  private func emitCameraDefaults(_ defaults: ChartSourceCameraDefaults) {
    self.latestCameraDefaults = defaults
    for continuation in cameraDefaultsContinuations.values {
      continuation.yield(defaults)
    }
  }

  private func reconcileOfflineHighlightForNewSource(_ newSource: ChartSource) {
    guard let highlighted = highlightedOfflineRegion else { return }

    let isMatchingSource: Bool
    if let highlightLayerID = highlighted.layerID {
      if case .remoteGeoGarage(_, let newLayerID) = newSource {
        isMatchingSource = highlightLayerID.caseInsensitiveCompare(newLayerID) == .orderedSame
      } else {
        isMatchingSource = false
      }
    } else {
      isMatchingSource = (newSource == currentChartSource)
    }

    if !isMatchingSource {
      clearOfflineRegionHighlight()
    }
  }

  private func startObservingLocalCharts() {
    let storageService = self.chartStorageService
    localChartsObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      let stream = storageService.observeMBTilesDirectory()
      for await files in stream {
        guard !Task.isCancelled, let self else { break }
        self.localOfflineCharts = files.sorted {
          $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
        }
      }
    })
  }
}

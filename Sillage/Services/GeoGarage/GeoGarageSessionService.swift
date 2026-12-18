//
//  GeoGarageSessionService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog

/// Domain orchestrator owning GeoGarage session state, sorted layer catalog, background account
/// synchronization, post-login chart preservation rules, logout cleanup, and transient auth warnings.
///
/// Decoupled from `ChartViewModel` / `ChartOverlayViewModel` and MapLibre so Settings, Login, and Offline Manager screens
/// operate directly against domain services.
@MainActor
@Observable
final class GeoGarageSessionService {

  static let unauthenticatedGeoGarageChartMessageID: UUID = {
    if let id = UUID(uuidString: "73B1516A-C648-4C9D-9F6F-E8D56A633F2E") {
      return id
    }
    return UUID()
  }()

  // MARK: - Durable Observable State

  /// Authorized GeoGarage layers sorted alphabetically by brand name.
  private(set) var availableLayers: [GeoGarageLayer] = []

  var isAuthenticated: Bool {
    authService.isGeoGarageAuthenticated
  }

  /// Returns the specific reason why offline GeoGarage chart operations are disabled, or `nil` when enabled.
  var offlineAreaWarningReason: OfflineAreaWarningReason? {
    if !isAuthenticated {
      return .unauthenticated
    }
    if case .remoteGeoGarage = chartCatalogService.currentChartSource {
      return nil
    }
    return .nonGeoGarageChartActive
  }

  var isOfflineAreaEnabled: Bool {
    offlineAreaWarningReason == nil
  }

  var showOfflineAreaWarning: Bool {
    offlineAreaWarningReason != nil
  }

  // MARK: - Dependencies & Tasks

  private let authService: GeoGarageAuthServiceProtocol
  private let chartCatalogService: ChartCatalogService
  private let messageService: MessageService?
  private let keychainManager: any KeychainManaging
  private let configuration: AppConfiguration
  @ObservationIgnored private let isNavigationOrRecordingActive: @MainActor () -> Bool

  private(set) var silentFetchTask: TaskCancellable?
  @ObservationIgnored private var isStarted: Bool = false
  @ObservationIgnored private var observationGeneration: UInt64 = 0

  // MARK: - Pure Initializer

  /// Pure initializer (zero Keychain reads, zero network calls, zero unstructured `Task`s).
  init(
    authService: GeoGarageAuthServiceProtocol,
    chartCatalogService: ChartCatalogService,
    messageService: MessageService?,
    keychainManager: any KeychainManaging,
    configuration: AppConfiguration,
    isNavigationOrRecordingActive: @escaping @MainActor () -> Bool = { false }
  ) {
    self.authService = authService
    self.chartCatalogService = chartCatalogService
    self.messageService = messageService
    self.keychainManager = keychainManager
    self.configuration = configuration
    self.isNavigationOrRecordingActive = isNavigationOrRecordingActive

    syncAvailableLayers()
  }

  // MARK: - Lifecycle

  func start() {
    guard !isStarted else { return }
    isStarted = true
    observationGeneration &+= 1
    let generation = observationGeneration

    syncAvailableLayers()
    updateUnauthenticatedGeoGarageWarning()
    observeAuthAndCatalogState(generation: generation)
    silentlyFetchLayers()
  }

  func stop() {
    observationGeneration &+= 1
    silentFetchTask?.cancel()
    silentFetchTask = nil
    isStarted = false
  }

  // MARK: - Queries

  func isLayerActive(_ layerID: String) -> Bool {
    chartCatalogService.isGeoGarageLayerActive(layerID, availableLayers: availableLayers)
  }

  // MARK: - Commands

  func clearGeoGarageMessages() {
    messageService?.clear(category: .geoGarage)
  }

  /// Refreshes GeoGarage account layers in the background when authenticated (e.g. after protected-data unlock).
  func refreshLayersIfAuthenticated() {
    guard isAuthenticated else { return }
    silentlyFetchLayers()
  }

  /// Handles post-login chart selection rules while strictly protecting active navigation, track recording,
  /// local `.mbtiles` charts, and existing GeoGarage selections.
  func handleLoginSuccess(
    context: GeoGarageLoginContext,
    availableLayers: [GeoGarageLayer]
  ) {
    clearGeoGarageMessages()
    syncAvailableLayers()
    updateUnauthenticatedGeoGarageWarning()

    guard context == .initialSetup else {
      Logger.network.info("GeoGarage reauthentication: preserving existing active chart source.")
      return
    }

    if isNavigationOrRecordingActive() {
      Logger.network.info("GeoGarage initial setup: active navigation or recording session in progress, preserving current chart.")
      return
    }

    switch chartCatalogService.currentChartSource {
    case .localMBTiles:
      Logger.network.info("GeoGarage initial setup: local MBTiles chart active, preserving current chart.")
    case .remoteGeoGarage:
      Logger.network.info("GeoGarage initial setup: GeoGarage chart already active, preserving current chart.")
    case .openSeaMap, .none:
      if let firstLayer = availableLayers.first, let clientID = configuration.geoGarageClientID {
        Logger.network.info("GeoGarage initial setup: switching to default layer \(firstLayer.layer, privacy: .public).")
        chartCatalogService.selectChartSource(.remoteGeoGarage(clientID: clientID, layerID: firstLayer.layer))
      }
    }
  }

  /// Cancels any background layer fetch, signs out of `authService`, clears transient GeoGarage/offline
  /// messages, and switches the active chart to OpenSeaMap if a remote GeoGarage layer was displayed.
  func logout() async {
    silentFetchTask?.cancel()
    silentFetchTask = nil
    await authService.logout()
    // Explicitly evict cached overzoom ancestors even if customerID was already nil
    // (in which case GeoGarageOfflineCoordinator does not observe a customerID change).
    TileProxyURLProtocol.clearAncestorImageCache()
    syncAvailableLayers()
    messageService?.clear(category: .geoGarage)
    messageService?.clear(category: .offlineCharts)

    if case .remoteGeoGarage = chartCatalogService.currentChartSource {
      chartCatalogService.selectChartSource(.openSeaMap)
    }
    updateUnauthenticatedGeoGarageWarning()
  }

  /// Evaluates whether the active chart is a remote GeoGarage layer while unauthenticated,
  /// posting or removing the transient sign-in warning without duplicating carousel entries.
  func updateUnauthenticatedGeoGarageWarning() {
    guard let messageService else { return }

    if case .remoteGeoGarage = chartCatalogService.currentChartSource,
       !isAuthenticated,
       !authService.isDeferredForProtectedData {
      if messageService.messages.contains(where: { $0.id == Self.unauthenticatedGeoGarageChartMessageID }) {
        return
      }
      let message = AppMessage(
        id: Self.unauthenticatedGeoGarageChartMessageID,
        title: LocalizedStringResource("GeoGarage Sign-In Required"),
        detail: .localized("Sign in to your GeoGarage account to display online marine charts, or switch to OpenSeaMap in Chart Preferences."),
        severity: .warning,
        category: .geoGarage,
        intent: .openSettings(target: .geoGarage),
        isDismissable: true
      )
      messageService.post(message)
    } else {
      messageService.removeMessage(id: Self.unauthenticatedGeoGarageChartMessageID)
    }
  }

  // MARK: - Private Observation & Silent Fetch

  private func syncAvailableLayers() {
    let sortedLayers = authService.availableLayers.sorted {
      $0.brandName.localizedStandardCompare($1.brandName) == .orderedAscending
    }
    #if DEBUG
    let layerIDsChanged = sortedLayers.map(\.layer) != availableLayers.map(\.layer)
    #endif
    availableLayers = sortedLayers
    #if DEBUG
    if layerIDsChanged, !sortedLayers.isEmpty {
      let summary = sortedLayers
        .map { "\($0.brandName)=\($0.layer)" }
        .joined(separator: ", ")
      Logger.chart.info("GeoGarage available layers (\(sortedLayers.count, privacy: .public)): \(summary, privacy: .public)")
    }
    #endif
  }

  private func observeAuthAndCatalogState(generation: UInt64) {
    let authService = self.authService
    let catalogService = self.chartCatalogService
    withObservationTracking {
      _ = authService.availableLayers
      _ = authService.isGeoGarageAuthenticated
      _ = authService.isDeferredForProtectedData
      _ = catalogService.currentChartSource
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        // `withObservationTracking` cannot be cancelled directly; gating by `observationGeneration`
        // prevents duplicate parallel loops if `stop()` then `start()` is called before `onChange` fires.
        guard let self, self.isStarted, self.observationGeneration == generation else { return }
        self.syncAvailableLayers()
        self.updateUnauthenticatedGeoGarageWarning()
        self.observeAuthAndCatalogState(generation: generation)
      }
    }
  }

  func silentlyFetchLayers() {
    silentFetchTask?.cancel()
    guard configuration.isGeoGarageConfigured else { return }

    silentFetchTask = TaskCancellable(Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled else { return }
      let resolvedAccessToken: String?
      do {
        resolvedAccessToken = try await self.keychainManager.retrieveValidToken(for: GeoGarageKeychainKeys.accessToken)
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        Logger.network.error("Failed to read GeoGarage access token from Keychain during silent layer fetch: \(error.localizedDescription, privacy: .public)")
        return
      }
      guard !Task.isCancelled else { return }
      guard let accessToken = resolvedAccessToken else {
        self.authService.authError = nil
        return
      }
      do {
        _ = try await self.authService.fetchAccountSettings(accessToken: accessToken)
        guard !Task.isCancelled else { return }
        self.syncAvailableLayers()
        self.clearGeoGarageMessages()
      } catch {
        self.handleSilentFetchError(error)
      }
    })
  }

  private func handleSilentFetchError(_ error: Error) {
    guard !Task.isCancelled, !(error is CancellationError) else { return }
    if let urlError = error as? URLError, urlError.code == .cancelled {
      return
    }
    if let authError = error as? AuthError {
      switch authError {
      case .networkError, .cancelled:
        return
      default:
        break
      }
    }

    Logger.network.error("Silent fetch of GeoGarage layers failed: \(error, privacy: .public)")

    let appMessage = AppMessage(
      title: LocalizedStringResource("GeoGarage Auth Error"),
      detail: .localized("Failed to load layers. Please verify your connection or settings."),
      severity: .error,
      category: .geoGarage,
      intent: .openSettings(target: .geoGarage)
    )
    messageService?.post(appMessage)
  }
}

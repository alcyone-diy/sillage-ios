//
//  AppContainerAssembler.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import UIKit

/// Phase 2 bootstrap: non-throwing service graph composition, parallel cold-launch hydration,
/// ViewModel initialization, and crash/download recovery producing `AppEnvironment.AppContainer`.
@MainActor
enum AppContainerAssembler {

  struct Context {
    let overrides: AppEnvironment.Overrides
    let configuration: AppConfiguration
    let keychainManager: any KeychainManaging
    let userDefaults: UserDefaults
    let offlineMapManager: OfflineMapManager
    let offlineChartsProgressMonitor: OfflineChartsProgressMonitor
    let geoGaragePartnerSecretService: any GeoGaragePartnerSecretServiceProtocol
    let magneticDeclinationService: MagneticDeclinationService
    let protectedDataCoordinator: ProtectedDataHydrationCoordinator
    let needsMetadataResolution: Bool
    let replaceGeoGarageCoordinator: @MainActor (GeoGarageOfflineCoordinator) -> Void
    let claimBackgroundSessionCompletion: @MainActor () -> (@MainActor () -> Void)?
    let registerActiveChartDownloader: @MainActor (GeoGarageChartDownloader) -> Void
  }

  struct AssemblyResult {
    let container: AppEnvironment.AppContainer
    let resolvedMetadata: AppMetadata?
    let geoGarageCoordinator: GeoGarageOfflineCoordinator
    let customerIDStatus: KeychainHydrationStatus
    let hasPendingCAASDownloads: Bool
  }

  private struct AssembledPresentationAndSessionLayer {
    let geoGarageSessionService: GeoGarageSessionService
    let appViewModel: AppViewModel
    let chartViewModel: ChartViewModel
    let chartOverlayViewModel: ChartOverlayViewModel
    let savedTrackDisplayViewModel: SavedTrackDisplayViewModel
    let activeTrackViewModel: ActiveTrackViewModel
    let barometerViewModel: BarometerViewModel
    let anchorViewModel: AnchorViewModel
    let activeRouteAlertViewModel: ActiveRouteAlertViewModel
    let offlineSelectionViewModel: OfflineSelectionViewModel
    let secondaryTelemetryViewModel: SecondaryTelemetryViewModel
    let checklistSessionService: ChecklistSessionService
  }

  /// Non-throwing Phase 2 assembly (compiler-enforced: no `try` outside local closures).
  static func assemble(
    context: Context,
    storage: AppStorageBootstrapper.BootstrappedStorage
  ) async -> AssemblyResult {
    // Critical order: register `TileProxyURLProtocol` before starting MapLibre offline storage or map views.
    AppBootstrapInfrastructure.configureMapLibreProtocol()
    context.offlineMapManager.start()

    let shouldResolveMetadata = context.needsMetadataResolution
    async let resolvedMetadata: AppMetadata? = shouldResolveMetadata
      ? AppMetadataProvider.resolve()
      : nil

    let messageService = MessageService()

    #if DEBUG
    let effectiveUserDefaults: UserDefaults = storage.screenshotScenario?.shotRequest != nil
      ? ScreenshotBootstrapper.makeEphemeralUserDefaults()
      : context.userDefaults
    #else
    let effectiveUserDefaults = context.userDefaults
    #endif

    let preferencesService = context.overrides.preferencesService ?? PreferencesService(
      defaults: effectiveUserDefaults,
      keychainManager: context.keychainManager
    )

    #if DEBUG
    if let shotRequest = storage.screenshotScenario?.shotRequest, context.overrides.preferencesService == nil {
      ScreenshotBootstrapper.applyPreferences(
        for: shotRequest,
        to: preferencesService,
        configuration: context.configuration
      )
    }
    let debugContext = AppServiceAssembler.DebugBootstrapContext(
      scenario: storage.screenshotScenario,
      developerSettingsService: DebugBootstrapper.makeDeveloperSettingsService(
        scenario: storage.screenshotScenario,
        userDefaults: effectiveUserDefaults
      )
    )
    #else
    let debugContext = AppServiceAssembler.DebugBootstrapContext()
    #endif

    let navServices = AppServiceAssembler.assembleNavigationAndSensorServices(
      overrides: context.overrides,
      databaseManager: storage.databaseManager,
      baroDatabaseManager: storage.baroDatabaseManager,
      preferencesService: preferencesService,
      messageService: messageService,
      debugContext: debugContext
    )

    let migrationStatus = await context.protectedDataCoordinator.migrateKeychainIfProtectedDataAvailable()
    // Assemble independent subsystems synchronously before parallel hydration so `activeChartDownloader`
    // is registered ahead of any suspension point (preserving background URLSession completion delivery).
    let protectedDataCoordinator = context.protectedDataCoordinator
    let geoGarage = AppServiceAssembler.assembleGeoGarageServices(
      overrides: context.overrides,
      databaseManager: storage.databaseManager,
      preferencesService: preferencesService,
      messageService: messageService,
      configuration: context.configuration,
      keychainManager: context.keychainManager,
      partnerSecretService: context.geoGaragePartnerSecretService,
      onProtectedDataHydrationRequired: { [weak protectedDataCoordinator] in
        protectedDataCoordinator?.markHydrationRequired()
      },
      replaceGeoGarageCoordinator: context.replaceGeoGarageCoordinator,
      claimBackgroundSessionCompletion: context.claimBackgroundSessionCompletion,
      registerActiveChartDownloader: context.registerActiveChartDownloader
    )
    let chartStorageService = ChartStorageService()
    let chartCatalogService = ChartCatalogService(
      preferencesService: preferencesService,
      chartStorageService: chartStorageService,
      configuration: context.configuration
    )

    // Extract Sendable / `@MainActor` references into local bindings before spawning `async let`
    // children so Swift 6 region isolation never attempts to send the enclosing assembly structs.
    let routeService = navServices.routeService
    let downloadRepository = geoGarage.downloadRepository
    let authService = geoGarage.authService
    let anchorStateStoreLoader = context.overrides.anchorStateStoreLoader
    #if DEBUG
    let screenshotScenario = debugContext.scenario
    #else
    let screenshotScenario: Never? = nil
    #endif

    // Parallelize strictly independent disk, Keychain, and SQLite loads to minimize cold-launch latency.
    async let anchorStateStore = AppServiceAssembler.loadAnchorStateStore(
      loaderOverride: anchorStateStoreLoader,
      screenshotScenario: screenshotScenario
    )
    async let routesStarted: Void = routeService.start()
    async let catalogStarted: Void = chartCatalogService.start()
    async let downloadsLoaded: Void = downloadRepository.load()
    async let authBootstrapped: Void = authService.bootstrap()
    async let customerIDStatus = preferencesService.loadGeoGarageCustomerID()

    let (resolvedAnchorStateStore, _, _, _, _, resolvedCustomerIDStatus) = await (
      anchorStateStore,
      routesStarted,
      catalogStarted,
      downloadsLoaded,
      authBootstrapped,
      customerIDStatus
    )

    context.protectedDataCoordinator.recordBootstrapHydrationState(
      migrationStatus: migrationStatus,
      isAuthDeferredForProtectedData: geoGarage.authService.isDeferredForProtectedData,
      customerIDStatus: resolvedCustomerIDStatus
    )
    geoGarage.coordinator.start()

    let anchorServices = AppServiceAssembler.assembleAnchorServices(
      overrides: context.overrides,
      navServices: navServices,
      preferencesService: preferencesService,
      stateStore: resolvedAnchorStateStore,
      debugContext: debugContext
    )

    let presentationLayer = await assemblePresentationAndSessionLayer(
      context: context,
      storage: storage,
      messageService: messageService,
      preferencesService: preferencesService,
      chartStorageService: chartStorageService,
      chartCatalogService: chartCatalogService,
      navServices: navServices,
      geoGarage: geoGarage,
      anchorServices: anchorServices,
      debugContext: debugContext
    )

    let hasPendingCAASDownloads = await performStartupRecovery(
      context: context,
      preferencesService: preferencesService,
      navServices: navServices,
      geoGarage: geoGarage,
      savedTrackDisplayViewModel: presentationLayer.savedTrackDisplayViewModel
    )

    let container = AppEnvironment.AppContainer(
      userDefaults: effectiveUserDefaults,
      messageService: messageService,
      preferencesService: preferencesService,
      positioningService: navServices.positioningService,
      trackRecordingService: navServices.trackRecordingService,
      trackService: navServices.trackService,
      waypointService: navServices.waypointService,
      routeService: navServices.routeService,
      activeNavigationService: navServices.activeNavigationService,
      instrumentDampingService: navServices.instrumentDampingService,
      chartCatalogService: chartCatalogService,
      geoGarageAuthService: geoGarage.authService,
      geoGarageSessionService: presentationLayer.geoGarageSessionService,
      geoGarageLayerRepository: geoGarage.layerRepository,
      geoGarageDownloadRepository: geoGarage.downloadRepository,
      geoGaragePackageService: geoGarage.packageService,
      geoGarageChartDownloader: geoGarage.chartDownloader,
      geoGarageDownloadService: geoGarage.downloadService,
      geoGarageOfflineTileProvider: geoGarage.offlineTileProvider,
      anchorService: anchorServices.anchorService,
      anchorAlertOrchestrator: anchorServices.anchorAlertOrchestrator,
      anchorLiveActivityController: anchorServices.anchorLiveActivityController,
      appViewModel: presentationLayer.appViewModel,
      chartViewModel: presentationLayer.chartViewModel,
      chartOverlayViewModel: presentationLayer.chartOverlayViewModel,
      savedTrackDisplayViewModel: presentationLayer.savedTrackDisplayViewModel,
      activeTrackViewModel: presentationLayer.activeTrackViewModel,
      barometerViewModel: presentationLayer.barometerViewModel,
      anchorViewModel: presentationLayer.anchorViewModel,
      activeRouteAlertViewModel: presentationLayer.activeRouteAlertViewModel,
      permissionService: navServices.permissionService,
      offlineSelectionViewModel: presentationLayer.offlineSelectionViewModel,
      networkMonitorService: geoGarage.networkMonitorService,
      notificationService: navServices.notificationService,
      secondaryTelemetryViewModel: presentationLayer.secondaryTelemetryViewModel,
      checklistCatalogService: storage.checklistCatalogService,
      checklistSessionService: presentationLayer.checklistSessionService
    )
    #if DEBUG
    .withDeveloperSettings(debugContext.developerSettingsService)
    .withScreenshotScenario(debugContext.scenario)
    #endif

    return AssemblyResult(
      container: container,
      resolvedMetadata: await resolvedMetadata,
      geoGarageCoordinator: geoGarage.coordinator,
      customerIDStatus: resolvedCustomerIDStatus,
      hasPendingCAASDownloads: hasPendingCAASDownloads
    )
  }

  // MARK: - Private Presentation, Session Layer & Startup Recovery

  private static func assemblePresentationAndSessionLayer(
    context: Context,
    storage: AppStorageBootstrapper.BootstrappedStorage,
    messageService: MessageService,
    preferencesService: PreferencesService,
    chartStorageService: ChartStorageService,
    chartCatalogService: ChartCatalogService,
    navServices: AppServiceAssembler.NavigationAndSensorServices,
    geoGarage: AppServiceAssembler.GeoGarageServices,
    anchorServices: AppServiceAssembler.AnchorServices,
    debugContext: AppServiceAssembler.DebugBootstrapContext
  ) async -> AssembledPresentationAndSessionLayer {
    let anchorViewModel = AnchorViewModel(anchorService: anchorServices.anchorService)
    let activeRouteAlertViewModel = ActiveRouteAlertViewModel(feedback: SystemRouteAlertFeedback())
    let appViewModel = AppViewModel(
      preferencesService: preferencesService,
      chartImportService: ChartImportService(chartStorageService: chartStorageService),
      magneticDeclinationService: context.magneticDeclinationService
    )

    navServices.instrumentDampingService.start()
    // Subscribed before the service starts so no passage or arrival can be missed, and owned by the app (not a view).
    activeRouteAlertViewModel.start(events: navServices.activeNavigationService.routeEvents)
    // After the routes are loaded: any persisted active route progress is validated against them.
    await navServices.activeNavigationService.start()

    let geoGarageSessionService = GeoGarageSessionService(
      authService: geoGarage.authService,
      chartCatalogService: chartCatalogService,
      messageService: messageService,
      keychainManager: context.keychainManager,
      configuration: context.configuration,
      isNavigationOrRecordingActive: { [weak trackRecordingService = navServices.trackRecordingService, weak activeNavigationService = navServices.activeNavigationService] in
        (trackRecordingService?.state ?? .idle) != .idle
          || activeNavigationService?.isActive == true
      }
    )
    geoGarageSessionService.start()

    let chartViewModel = ChartViewModel(
      instrumentDampingService: navServices.instrumentDampingService,
      preferencesService: preferencesService,
      chartCatalogService: chartCatalogService,
      anchorService: anchorServices.anchorService,
      waypointService: navServices.waypointService,
      activeNavigationService: navServices.activeNavigationService,
      magneticDeclinationService: context.magneticDeclinationService
    )
    let chartOverlayViewModel = ChartOverlayViewModel(
      instrumentDampingService: navServices.instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorServices.anchorService,
      waypointService: navServices.waypointService,
      routeService: navServices.routeService,
      routeBuilderViewModel: chartViewModel.routeBuilderViewModel,
      activeNavigationService: navServices.activeNavigationService
    )

    // Pre-pause before `start()` on headless background wake-ups so neither ViewModel performs a throwaway
    // hydration or subscribes to 1 Hz streams while no screen is visible; reconciled again at `.ready`.
    if !AppDelegate.isRunningUnitTests && UIApplication.shared.applicationState == .background {
      chartOverlayViewModel.pauseForBackground()
      chartViewModel.pauseForBackground()
    }
    // Streams/observations start here (never in `init`) so the ViewModels stay pure and testable.
    chartViewModel.start()
    chartOverlayViewModel.start()

    let savedTrackDisplayViewModel = SavedTrackDisplayViewModel(
      trackService: navServices.trackService,
      trackRecordingService: navServices.trackRecordingService,
      preferencesService: preferencesService
    )
    savedTrackDisplayViewModel.start()
    let activeTrackViewModel = ActiveTrackViewModel(
      trackRecordingService: navServices.trackRecordingService,
      permissionService: navServices.permissionService
    )
    let barometerViewModel = BarometerViewModel(
      service: navServices.barometricService,
      preferencesService: preferencesService
    )
    let offlineSelectionViewModel = OfflineSelectionViewModel(
      downloadService: geoGarage.downloadService,
      downloadRepository: geoGarage.downloadRepository,
      preferencesService: preferencesService,
      chartCamera: chartViewModel,
      chartCatalogService: chartCatalogService,
      geoGarageSessionService: geoGarageSessionService,
      offlineMapManager: context.offlineMapManager,
      downloader: geoGarage.chartDownloader,
      keychainManager: context.keychainManager
    )

    #if DEBUG
    let simulatedBattery = DebugBootstrapper.makeSimulatedBatteryService(scenario: debugContext.scenario)
    await DebugBootstrapper.refreshSimulatedBarometerIfNeeded(
      scenario: debugContext.scenario,
      barometerViewModel: barometerViewModel
    )
    #else
    let simulatedBattery: (any DeviceBatteryServiceProtocol)? = nil
    #endif

    let batteryService: any DeviceBatteryServiceProtocol = simulatedBattery ?? DeviceBatteryService()
    let checklistSessionService = ChecklistSessionService(databaseManager: storage.databaseManager)
    let secondaryTelemetryViewModel = SecondaryTelemetryViewModel(batteryService: batteryService)

    return AssembledPresentationAndSessionLayer(
      geoGarageSessionService: geoGarageSessionService,
      appViewModel: appViewModel,
      chartViewModel: chartViewModel,
      chartOverlayViewModel: chartOverlayViewModel,
      savedTrackDisplayViewModel: savedTrackDisplayViewModel,
      activeTrackViewModel: activeTrackViewModel,
      barometerViewModel: barometerViewModel,
      anchorViewModel: anchorViewModel,
      activeRouteAlertViewModel: activeRouteAlertViewModel,
      offlineSelectionViewModel: offlineSelectionViewModel,
      secondaryTelemetryViewModel: secondaryTelemetryViewModel,
      checklistSessionService: checklistSessionService
    )
  }

  private static func performStartupRecovery(
    context: Context,
    preferencesService: PreferencesService,
    navServices: AppServiceAssembler.NavigationAndSensorServices,
    geoGarage: AppServiceAssembler.GeoGarageServices,
    savedTrackDisplayViewModel: SavedTrackDisplayViewModel
  ) async -> Bool {
    await navServices.trackRecordingService.attemptRecoveryIfNeeded()
    let hasPendingCAASDownloads = !preferencesService.pendingCAASDownloads.isEmpty
    if hasPendingCAASDownloads {
      await geoGarage.downloadService.resumePendingDownloadIfNeeded()
    }

    if let displayedTrackID = preferencesService.displayedTrackSessionID {
      Task { @MainActor [weak savedTrackDisplayViewModel] in
        guard let savedTrackDisplayViewModel else { return }
        do {
          try await savedTrackDisplayViewModel.loadAndDisplaySavedTrack(sessionID: displayedTrackID)
        } catch {
          Logger.system.error("❌ Failed to reload previous active track: \(error.localizedDescription, privacy: .public)")
        }
      }
    }

    context.offlineChartsProgressMonitor.start(
      geoGarageProgressStream: geoGarage.downloadService.downloadProgressStream()
    )
    return hasPendingCAASDownloads
  }
}

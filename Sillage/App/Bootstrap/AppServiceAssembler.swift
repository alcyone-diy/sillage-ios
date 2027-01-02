//
//  AppServiceAssembler.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Pure domain service graph factories used during Phase 2 bootstrap.
/// Isolates subsystem wiring (Navigation & Sensors, GeoGarage Offline/CAAS, Anchor Watch)
/// from `AppEnvironment`'s lifecycle state machine.
@MainActor
enum AppServiceAssembler {

  struct DebugBootstrapContext {
    #if DEBUG
    let scenario: ScreenshotScenario?
    let developerSettingsService: DeveloperSettingsService
    #endif
  }

  struct NavigationAndSensorServices {
    let positioningService: any PositioningService
    let instrumentDampingService: InstrumentDampingService<ContinuousClock>
    let notificationService: LocalNotificationService
    let permissionService: PermissionService
    let barometricService: BarometricService
    let trackRecordingService: TrackRecordingService
    let trackService: TrackService
    let waypointService: WaypointService
    let routeService: RouteService
    let activeNavigationService: ActiveNavigationService
  }

  struct GeoGarageServices {
    let layerRepository: GeoGarageLayerRepository
    let authService: GeoGarageAuthService
    let downloadRepository: GeoGarageDownloadRepository
    let offlineTileProvider: GeoGarageOfflineTileProvider
    let coordinator: GeoGarageOfflineCoordinator
    let packageService: GeoGaragePackageService
    let chartDownloader: GeoGarageChartDownloader
    let networkMonitorService: NetworkMonitorService
    let downloadService: GeoGarageDownloadService
  }

  struct AnchorServices {
    let anchorService: AnchorService
    let anchorAlertOrchestrator: any AnchorAlertOrchestrating
    let anchorLiveActivityController: AnchorLiveActivityController
  }

  // MARK: - Navigation & Sensors

  static func assembleNavigationAndSensorServices(
    overrides: AppEnvironment.Overrides,
    databaseManager: DatabaseManager,
    baroDatabaseManager: DatabaseManager,
    preferencesService: PreferencesService,
    messageService: MessageService,
    debugContext: DebugBootstrapContext
  ) -> NavigationAndSensorServices {
    #if DEBUG
    let simulatedPositioning = DebugBootstrapper.makeSimulatedPositioningService(scenario: debugContext.scenario)
    let initialPausesAutomatically = debugContext.developerSettingsService.pausesLocationUpdatesAutomatically
    #else
    let simulatedPositioning: (any PositioningService)? = nil
    let initialPausesAutomatically = false
    #endif

    let positioningService: any PositioningService = overrides.positioningService
      ?? simulatedPositioning
      ?? CoreLocationPositioningService(
        initialAccuracyMode: preferencesService.gpsAccuracyMode,
        initialPausesLocationUpdatesAutomatically: initialPausesAutomatically
      )

    // Why: Release always uses native CoreLocation Doppler COG/SOG directly; the position-based
    // kinematics wrapper only exists in DEBUG for side-by-side sea trials.
    #if DEBUG
    let kinematicsService = VesselKinematicsService(positioningService: positioningService)
    let telemetryPositioningService: any PositioningService = kinematicsService
    #else
    let telemetryPositioningService: any PositioningService = positioningService
    #endif

    let instrumentDampingService = InstrumentDampingService(positioningService: telemetryPositioningService)

    #if DEBUG
    DebugBootstrapper.bindDeveloperSettings(
      debugContext.developerSettingsService,
      to: kinematicsService,
      dampingService: instrumentDampingService
    )
    #endif

    let barometricHistoryStore = BarometricHistoryStore(databaseManager: baroDatabaseManager)
    let notificationService = LocalNotificationService()
    let alarmAuthorizationProvider: any AlarmAuthorizationProviding
    if let overrideProvider = overrides.alarmAuthorizationProvider {
      alarmAuthorizationProvider = overrideProvider
    } else {
      #if DEBUG
      if debugContext.scenario?.shotRequest != nil {
        alarmAuthorizationProvider = NoOpAlarmAuthorizationProvider()
      } else {
        alarmAuthorizationProvider = SystemAlarmAuthorizationProvider()
      }
      #else
      alarmAuthorizationProvider = SystemAlarmAuthorizationProvider()
      #endif
    }
    let permissionService = PermissionService(
      positioningService: positioningService,
      notificationService: notificationService,
      alarmAuthorizationProvider: alarmAuthorizationProvider
    )

    #if DEBUG
    DebugBootstrapper.applySimulatedPermissions(
      scenario: debugContext.scenario,
      to: permissionService
    )
    let simulatedAltimeter = DebugBootstrapper.makeSimulatedAltimeterProvider(scenario: debugContext.scenario)
    #else
    let simulatedAltimeter: (any AltimeterProvider)? = nil
    #endif

    let altimeterProvider: any AltimeterProvider = simulatedAltimeter ?? CoreMotionAltimeterProvider()
    let barometricService = BarometricService(
      historyStore: barometricHistoryStore,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      altimeter: altimeterProvider
    )
    if permissionService.motionStatus == .authorized {
      barometricService.startUpdates()
    }

    let trackRecordingService = TrackRecordingService(
      positioningService: telemetryPositioningService,
      databaseManager: databaseManager,
      preferencesService: preferencesService,
      messageService: messageService
    )
    let trackService = TrackService(databaseManager: databaseManager)
    let waypointService = WaypointService(databaseManager: databaseManager)
    let routeService = RouteService(databaseManager: databaseManager)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: databaseManager,
      routeService: routeService,
      instrumentDampingService: instrumentDampingService
    )

    return NavigationAndSensorServices(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      notificationService: notificationService,
      permissionService: permissionService,
      barometricService: barometricService,
      trackRecordingService: trackRecordingService,
      trackService: trackService,
      waypointService: waypointService,
      routeService: routeService,
      activeNavigationService: activeNavigationService
    )
  }

  // MARK: - GeoGarage & Offline Charts

  static func assembleGeoGarageServices(
    overrides: AppEnvironment.Overrides,
    databaseManager: DatabaseManager,
    preferencesService: PreferencesService,
    messageService: MessageService,
    configuration: AppConfiguration,
    keychainManager: any KeychainManaging,
    partnerSecretService: any GeoGaragePartnerSecretServiceProtocol,
    onProtectedDataHydrationRequired: @escaping @MainActor () -> Void,
    replaceGeoGarageCoordinator: @MainActor (GeoGarageOfflineCoordinator) -> Void,
    claimBackgroundSessionCompletion: @MainActor () -> (@MainActor () -> Void)?,
    registerActiveChartDownloader: @MainActor (GeoGarageChartDownloader) -> Void
  ) -> GeoGarageServices {
    let authSession = overrides.authSession ?? .shared
    let tileProxyManager: any TileProxyManagerProtocol = overrides.tileProxyManager ?? TileProxyManager(
      keychainManager: keychainManager,
      configuration: configuration
    )

    let layerRepository = GeoGarageLayerRepository(databaseManager: databaseManager)
    let authService = GeoGarageAuthService(
      preferencesService: preferencesService,
      layerRepository: layerRepository,
      keychainManager: keychainManager,
      session: authSession,
      configuration: configuration
    )

    let downloadRepository = GeoGarageDownloadRepository(databaseManager: databaseManager)

    let offlineTileProvider = GeoGarageOfflineCoordinator.makeOfflineTileProvider(
      downloadRepository: downloadRepository
    )

    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: offlineTileProvider,
      preferencesService: preferencesService,
      partnerSecretService: partnerSecretService,
      keychainManager: keychainManager,
      onPackageSecretWarning: { [weak messageService] in
        guard let messageService else { return }
        Self.postPackageSecretWarning(on: messageService)
      },
      onOfflineReadersOpened: { [weak messageService] in
        messageService?.clear(category: .offlineCharts)
      },
      onProtectedDataHydrationRequired: onProtectedDataHydrationRequired
    )
    // Stop and replace any prior coordinator BEFORE configuring `TileProxyURLProtocol`,
    // because `GeoGarageOfflineCoordinator.stop()` resets static TileProxy registration.
    replaceGeoGarageCoordinator(coordinator)
    coordinator.configureTileProxy(tileProxyManager: tileProxyManager)

    let packageService = GeoGaragePackageService(session: authSession)
    let initialBackgroundCompletion = claimBackgroundSessionCompletion()
    let chartDownloader = GeoGarageChartDownloader(
      packageService: packageService,
      downloadRepository: downloadRepository,
      sessionConfiguration: overrides.chartDownloaderSessionConfiguration,
      initialBackgroundCompletionHandler: initialBackgroundCompletion
    )
    // Register synchronously before any suspension point so background URLSession callbacks
    // arriving during parallel hydration forward directly to the live downloader.
    registerActiveChartDownloader(chartDownloader)

    let networkMonitorService = NetworkMonitorService()
    let diskSpaceProvider = SystemDiskSpaceProvider()
    let downloadService = GeoGarageDownloadService(
      packageService: packageService,
      downloader: chartDownloader,
      downloadRepository: downloadRepository,
      preferencesService: preferencesService,
      networkMonitor: networkMonitorService,
      diskSpaceProvider: diskSpaceProvider,
      messageService: messageService,
      keychainManager: keychainManager
    )

    return GeoGarageServices(
      layerRepository: layerRepository,
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: offlineTileProvider,
      coordinator: coordinator,
      packageService: packageService,
      chartDownloader: chartDownloader,
      networkMonitorService: networkMonitorService,
      downloadService: downloadService
    )
  }

  private static func postPackageSecretWarning(on messageService: MessageService) {
    let appMessage = AppMessage(
      title: LocalizedStringResource("Offline Charts Unavailable"),
      detail: .localized("GeoGarage did not provide the decryption secret. Online charts work; offline downloads are disabled until the next sign-in."),
      severity: .warning,
      // `.offlineCharts`, not `.geoGarage`: the silent layer fetch purges `.geoGarage` on success
      // and would take this warning with it.
      category: .offlineCharts,
      intent: .openSettings(target: .geoGarage)
    )
    messageService.post(appMessage)
  }

  // MARK: - Anchor Watch & Live Activity

  #if DEBUG
  static func loadAnchorStateStore(
    loaderOverride: (@MainActor () async -> any AnchorStateStoreProtocol)?,
    screenshotScenario: ScreenshotScenario?
  ) async -> any AnchorStateStoreProtocol {
    if let loaderOverride {
      return await loaderOverride()
    }
    if let scenario = screenshotScenario, scenario.shotRequest != nil {
      return ScreenshotBootstrapper.makeIsolatedAnchorStateStore(for: scenario)
    }
    return await AnchorStateStore.load()
  }
  #else
  static func loadAnchorStateStore(
    loaderOverride: (@MainActor () async -> any AnchorStateStoreProtocol)?,
    screenshotScenario _: Never?
  ) async -> any AnchorStateStoreProtocol {
    if let loaderOverride {
      return await loaderOverride()
    }
    return await AnchorStateStore.load()
  }
  #endif

  static func assembleAnchorServices(
    overrides: AppEnvironment.Overrides,
    navServices: NavigationAndSensorServices,
    preferencesService: PreferencesService,
    stateStore: any AnchorStateStoreProtocol,
    debugContext: DebugBootstrapContext
  ) -> AnchorServices {
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(
      positioningService: navServices.positioningService
    )
    let alarmAudioService = overrides.alarmAudioService ?? AlarmAudioService()
    let anchorAlertOrchestrator: any AnchorAlertOrchestrating
    if let overrideOrchestrator = overrides.anchorAlertOrchestrator {
      anchorAlertOrchestrator = overrideOrchestrator
    } else {
      let systemAlarmClient: any AnchorSystemAlarmClientProtocol
      if let overrideClient = overrides.anchorSystemAlarmClient {
        systemAlarmClient = overrideClient
      } else {
        #if DEBUG
        if debugContext.scenario?.shotRequest != nil {
          systemAlarmClient = NoOpAnchorSystemAlarmClient()
        } else {
          systemAlarmClient = AlarmKitAnchorSystemAlarmClient()
        }
        #else
        systemAlarmClient = AlarmKitAnchorSystemAlarmClient()
        #endif
      }
      anchorAlertOrchestrator = AnchorAlertOrchestrator(
        alarmAudioService: alarmAudioService,
        notificationService: navServices.notificationService,
        systemAlarmClient: systemAlarmClient
      )
    }

    let anchorService = AnchorService(
      positioningService: navServices.positioningService,
      preferencesService: preferencesService,
      notificationService: navServices.notificationService,
      permissionService: navServices.permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      alarmAudioService: alarmAudioService,
      stateStore: stateStore,
      alertOrchestrator: anchorAlertOrchestrator,
      deferAlarmAlertResume: true
    )

    let liveActivityClient: any AnchorLiveActivityClientProtocol
    if let overrideClient = overrides.anchorLiveActivityClient {
      liveActivityClient = overrideClient
    } else {
      #if DEBUG
      if debugContext.scenario?.shotRequest != nil {
        liveActivityClient = NoOpAnchorLiveActivityClient()
      } else {
        liveActivityClient = ActivityKitAnchorLiveActivityClient()
      }
      #else
      liveActivityClient = ActivityKitAnchorLiveActivityClient()
      #endif
    }

    let anchorLiveActivityController = AnchorLiveActivityController(
      anchorService: anchorService,
      client: liveActivityClient
    )

    return AnchorServices(
      anchorService: anchorService,
      anchorAlertOrchestrator: anchorAlertOrchestrator,
      anchorLiveActivityController: anchorLiveActivityController
    )
  }
}

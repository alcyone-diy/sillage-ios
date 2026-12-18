//
//  AppEnvironment.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog
import UIKit

@Observable
@MainActor
final class AppEnvironment {
  static let keychainAccessibilityMigratedDefaultsKey = "keychain_accessibility_migrated_v1"

  private(set) var state: AppState = .uninitialized
  private(set) var needsProtectedDataHydration: Bool = false
  private(set) var didFailWhileProtectedDataUnavailable: Bool = false

  var canAccessProtectedData: Bool {
    isProtectedDataAvailable()
  }

  public private(set) var metadata: AppMetadata?
  public let bootDate: Date
  public let configuration: AppConfiguration
  public let offlineMapManager: OfflineMapManager
  public let offlineChartsProgressMonitor: OfflineChartsProgressMonitor
  /// Fetches the package decryption secret from `/partners/me/` after sign-in, so nothing secret
  /// ships in the binary; the secret lives in the Keychain.
  public let geoGaragePartnerSecretService: any GeoGaragePartnerSecretServiceProtocol

  /// Single geomagnetic declination actor shared across map callouts and waypoint editors so
  /// `WMM.COF` is loaded and parsed at most once per app launch.
  public let magneticDeclinationService: MagneticDeclinationService

  /// The app's single Keychain gateway, created once here and injected everywhere (no singleton).
  /// Never create another `KeychainManager` elsewhere: one actor instance serializes every `SecItem*` call.
  /// Collaborators take it as a required argument so tests must pass a mock instead of silently using the real Keychain.
  let keychainManager: any KeychainManaging
  private let userDefaults: UserDefaults
  private let isProtectedDataAvailable: @MainActor () -> Bool

  /// Holds bootstrap-only overrides until `.ready` is reached; preserved on `.error` so retries keep injected seams.
  @ObservationIgnored
  private var bootstrapOverrides: Overrides?

  @ObservationIgnored
  private var pendingBackgroundSessionCompletion: (@MainActor () -> Void)?
  @ObservationIgnored
  private(set) weak var activeChartDownloader: GeoGarageChartDownloader?
  @ObservationIgnored
  private var isHydratingProtectedData: Bool = false
  @ObservationIgnored
  private var didBecomeProtectedDataAvailableDuringBootstrap: Bool = false
  @ObservationIgnored
  private var geoGarageOfflineCoordinator: GeoGarageOfflineCoordinator?
  @ObservationIgnored
  private var readyWaiters: [UUID: CheckedContinuation<AppContainer?, Never>] = [:]
  @ObservationIgnored
  private var hasPendingAnchorSilenceCommand: Bool = false
  @ObservationIgnored
  private(set) var deferredDownloadCleanupTask: Task<Void, Never>?

  // MARK: - Private Bootstrap Assembly Types

  private struct DebugBootstrapContext {
    #if DEBUG
    let scenario: ScreenshotScenario?
    let developerSettingsService: DeveloperSettingsService
    #endif
  }

  private struct NavigationAndSensorServices {
    let positioningService: any PositioningService
    let kinematicsService: VesselKinematicsService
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

  private struct GeoGarageServices {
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

  // MARK: - Initialization

  init(overrides: Overrides = .init()) {
    let configuration = overrides.configuration ?? .fromBundle()
    // Only cache the short-lived GeoGarage access token in memory (read on every online tile request);
    // long-lived secrets like refreshToken and packageSecret remain uncached on the heap.
    let keychainManager = overrides.keychainManager ?? KeychainManager(
      cachedAccounts: [GeoGarageKeychainKeys.accessToken]
    )

    self.metadata = overrides.metadata
    self.bootDate = Date.now
    self.configuration = configuration
    self.keychainManager = keychainManager
    self.userDefaults = overrides.userDefaults ?? .standard
    self.isProtectedDataAvailable = overrides.isProtectedDataAvailable ?? {
      UIApplication.shared.isProtectedDataAvailable
    }
    self.offlineMapManager = overrides.offlineMapManager ?? OfflineMapManager()
    self.offlineChartsProgressMonitor = OfflineChartsProgressMonitor()
    self.geoGaragePartnerSecretService = overrides.partnerSecretService
      ?? GeoGaragePartnerSecretService(keychainManager: keychainManager)
    self.magneticDeclinationService = overrides.magneticDeclinationService
      ?? MagneticDeclinationService()

    // Strip collaborators already materialized onto `self` so `self` remains the single source of truth.
    var remainingOverrides = overrides
    remainingOverrides.metadata = nil
    remainingOverrides.configuration = nil
    remainingOverrides.keychainManager = nil
    remainingOverrides.userDefaults = nil
    remainingOverrides.isProtectedDataAvailable = nil
    remainingOverrides.offlineMapManager = nil
    remainingOverrides.partnerSecretService = nil
    remainingOverrides.magneticDeclinationService = nil
    self.bootstrapOverrides = remainingOverrides

    // Pure synchronous callback wiring (no I/O, no KVO, no unstructured Task in `init`).
    let progressMonitor = self.offlineChartsProgressMonitor
    self.offlineMapManager.onGlobalProgressChanged = { [weak progressMonitor] progress in
      progressMonitor?.updateMapLibreProgress(progress)
    }
  }

  /// Routes an iOS background `URLSession` completion handler across all `AppEnvironment` lifecycle windows:
  /// - `.error`: invokes immediately on `@MainActor` so iOS never times out waiting for a failed boot.
  /// - `activeChartDownloader != nil` (late `.bootstrapping` after downloader init, or `.ready`): forwards directly.
  /// - `.uninitialized` / early `.bootstrapping` (before downloader init): buffers for injection into `GeoGarageChartDownloader.init`.
  func registerBackgroundURLSessionCompletionHandler(_ handler: @escaping @MainActor () -> Void) {
    if case .error = state {
      Logger.caas.error("Received background URLSession completion handler while AppEnvironment is in .error state; invoking immediately.")
      handler()
      return
    }
    if let downloader = activeChartDownloader {
      downloader.setBackgroundCompletionHandler(handler)
    } else {
      if let supersededHandler = pendingBackgroundSessionCompletion {
        Logger.caas.warning("Replacing an unconsumed pending background URLSession completion handler; invoking previous handler first.")
        supersededHandler()
      }
      pendingBackgroundSessionCompletion = handler
    }
  }

  /// Number of callers currently suspended in `waitUntilReady()`; exposed for deterministic tests.
  var readyWaiterCount: Int {
    readyWaiters.count
  }

  /// Marks that a cold-launch `SilenceAnchorAlarmIntent` arrived before bootstrap completed.
  /// Consumed deterministically when reaching `.ready` so persisted `.dragging` never schedules
  /// a phantom resumed AlarmKit alarm or siren blip ahead of the user's Stop action.
  func markPendingAnchorSilenceCommand() {
    hasPendingAnchorSilenceCommand = true
  }

  /// Awaits until `AppEnvironment` finishes bootstrapping and reaches `.ready`, returning its
  /// `AppContainer`. Returns `nil` if bootstrap fails (`.error`) or the awaiting task is cancelled.
  ///
  /// Used by cold-launch `LiveActivityIntent` handlers (e.g. `SilenceAnchorAlarmIntent`) so
  /// Lock Screen actions wait deterministically for `AnchorService` without racing bootstrap.
  func waitUntilReady() async -> AppContainer? {
    switch state {
    case .ready(let container):
      return container
    case .error:
      return nil
    case .uninitialized, .bootstrapping:
      break
    }

    if Task.isCancelled {
      return nil
    }

    let waiterID = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        switch self.state {
        case .ready(let container):
          continuation.resume(returning: container)
        case .error:
          continuation.resume(returning: nil)
        case .uninitialized, .bootstrapping:
          if Task.isCancelled {
            continuation.resume(returning: nil)
          } else {
            self.readyWaiters[waiterID] = continuation
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.cancelReadyWaiter(id: waiterID)
      }
    }
  }

  private func cancelReadyWaiter(id: UUID) {
    guard let continuation = readyWaiters.removeValue(forKey: id) else { return }
    continuation.resume(returning: nil)
  }

  private func resumeReadyWaiters(with container: AppContainer?) {
    let waiters = readyWaiters
    readyWaiters.removeAll()
    for continuation in waiters.values {
      continuation.resume(returning: container)
    }
  }

  // MARK: - Bootstrap

  func bootstrap() async {
    if case .bootstrapping = state { return }
    if case .ready = state { return }
    state = .bootstrapping
    didFailWhileProtectedDataUnavailable = false
    didBecomeProtectedDataAvailableDuringBootstrap = false
    Logger.system.info("🚀 Starting AppEnvironment bootstrap sequence. Boot time: \(self.bootDate, privacy: .public)")

    let overrides = self.bootstrapOverrides ?? .init()

    // Phase 1: Strictly isolate ALL throwing bootstrap steps (`setupFileSystem`, `DatabaseManager`,
    // debug database seeding, and default checklist seeding). Returning early in `catch` guarantees
    // at compile time that Phase 2 cannot fail and that neither MapLibre nor a background `URLSession`
    // is ever started if Phase 1 fails.
    #if DEBUG
    let activeScreenshotScenario = DebugBootstrapper.resolveScenario(override: overrides.screenshotScenario)
    #endif

    let databaseManager: DatabaseManager
    let baroDatabaseManager: DatabaseManager
    let checklistCatalogService: ChecklistCatalogService
    let databaseFactory = overrides.databaseManagerFactory

    do {
      try await Task.detached {
        try AppBootstrapInfrastructure.setupFileSystem()
      }.value

      if let databaseFactory {
        databaseManager = try await Task.detached {
          try databaseFactory()
        }.value
      } else {
        #if DEBUG
        if activeScreenshotScenario?.shotRequest != nil {
          databaseManager = try await ScreenshotBootstrapper.makeIsolatedMainDatabase()
        } else {
          databaseManager = try await Task.detached {
            try DatabaseManager()
          }.value
        }
        #else
        databaseManager = try await Task.detached {
          try DatabaseManager()
        }.value
        #endif
      }

      #if DEBUG
      baroDatabaseManager = try await DebugBootstrapper.prepareDatabases(
        scenario: activeScreenshotScenario,
        databaseManager: databaseManager,
        hasCustomDatabaseFactory: databaseFactory != nil
      )
      #else
      baroDatabaseManager = databaseManager
      #endif

      checklistCatalogService = ChecklistCatalogService(databaseManager: databaseManager)
      try await checklistCatalogService.seedDefaultTemplatesIfNeeded()
    } catch {
      Logger.system.error("❌ AppEnvironment bootstrap failed: \(error.localizedDescription, privacy: .public)")
      didFailWhileProtectedDataUnavailable = !self.isProtectedDataAvailable()
      hasPendingAnchorSilenceCommand = false
      state = .error(error)
      resumeReadyWaiters(with: nil)
      if let pendingHandler = self.pendingBackgroundSessionCompletion {
        self.pendingBackgroundSessionCompletion = nil
        Logger.caas.error("Bootstrap failed with a pending background URLSession completion handler; invoking immediately to prevent OS timeout.")
        pendingHandler()
      }
      return
    }

    // Phase 2: Non-throwing service & ViewModel assembly (compiler-enforced: no `try` outside local closures).
    // Critical order: register `TileProxyURLProtocol` before starting MapLibre offline storage or map views.
    AppBootstrapInfrastructure.configureMapLibreProtocol()
    self.offlineMapManager.start()

    async let resolvedMetadata: AppMetadata? = self.metadata == nil
      ? AppMetadataProvider.resolve()
      : nil

    let messageService = MessageService()

    #if DEBUG
    let effectiveUserDefaults: UserDefaults = activeScreenshotScenario?.shotRequest != nil
      ? ScreenshotBootstrapper.makeEphemeralUserDefaults()
      : self.userDefaults
    #else
    let effectiveUserDefaults = self.userDefaults
    #endif

    let preferencesService = overrides.preferencesService ?? PreferencesService(
      defaults: effectiveUserDefaults,
      keychainManager: self.keychainManager
    )

    #if DEBUG
    if let shotRequest = activeScreenshotScenario?.shotRequest, overrides.preferencesService == nil {
      ScreenshotBootstrapper.applyPreferences(
        for: shotRequest,
        to: preferencesService,
        configuration: configuration
      )
    }
    let debugContext = DebugBootstrapContext(
      scenario: activeScreenshotScenario,
      developerSettingsService: DebugBootstrapper.makeDeveloperSettingsService(
        scenario: activeScreenshotScenario,
        userDefaults: effectiveUserDefaults
      )
    )
    #else
    let debugContext = DebugBootstrapContext()
    #endif

    let navServices = assembleNavigationAndSensorServices(
      overrides: overrides,
      databaseManager: databaseManager,
      baroDatabaseManager: baroDatabaseManager,
      preferencesService: preferencesService,
      messageService: messageService,
      debugContext: debugContext
    )

    let migrationStatus = await migrateKeychainIfProtectedDataAvailable()
    // Assemble independent subsystems synchronously before parallel hydration so `activeChartDownloader`
    // is registered ahead of any suspension point (preserving background URLSession completion delivery).
    let geoGarage = assembleGeoGarageServices(
      overrides: overrides,
      databaseManager: databaseManager,
      preferencesService: preferencesService,
      messageService: messageService,
      userDefaults: effectiveUserDefaults
    )
    let chartStorageService = ChartStorageService()
    let chartCatalogService = ChartCatalogService(
      preferencesService: preferencesService,
      chartStorageService: chartStorageService,
      configuration: configuration
    )

    // Extract Sendable / `@MainActor` references into local bindings before spawning `async let`
    // children so Swift 6 region isolation never attempts to send the enclosing assembly structs.
    let routeService = navServices.routeService
    let downloadRepository = geoGarage.downloadRepository
    let authService = geoGarage.authService
    let anchorStateStoreLoader = overrides.anchorStateStoreLoader
    #if DEBUG
    let screenshotScenario = debugContext.scenario
    #else
    let screenshotScenario: Never? = nil
    #endif

    // Parallelize strictly independent disk, Keychain, and SQLite loads to minimize cold-launch latency.
    async let anchorStateStore = loadAnchorStateStore(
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

    self.needsProtectedDataHydration = migrationStatus == .deferredForProtectedData
      || geoGarage.authService.isDeferredForProtectedData
      || resolvedCustomerIDStatus == .deferredForProtectedData
    geoGarage.coordinator.start()

    let anchorBundle = makeAnchorService(
      overrides: overrides,
      navServices: navServices,
      preferencesService: preferencesService,
      stateStore: resolvedAnchorStateStore,
      debugContext: debugContext
    )
    let anchorService = anchorBundle.anchorService
    let anchorAlertOrchestrator = anchorBundle.anchorAlertOrchestrator
    let anchorLiveActivityController = makeAnchorLiveActivityController(
      anchorService: anchorService,
      overrides: overrides,
      debugContext: debugContext
    )

    // ViewModels & post-assembly startup
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let activeRouteAlertViewModel = ActiveRouteAlertViewModel(feedback: SystemRouteAlertFeedback())
    let appViewModel = AppViewModel(
      preferencesService: preferencesService,
      chartImportService: ChartImportService(chartStorageService: chartStorageService),
      anchorService: anchorService,
      magneticDeclinationService: self.magneticDeclinationService
    )

    navServices.instrumentDampingService.start()
    // Subscribed before the service starts so no passage or arrival can be missed, and owned by the app (not a view).
    activeRouteAlertViewModel.start(events: navServices.activeNavigationService.routeEvents)
    // After the routes are loaded: any persisted active route progress is validated against them.
    await navServices.activeNavigationService.start(legacyDefaults: effectiveUserDefaults)

    let geoGarageSessionService = GeoGarageSessionService(
      authService: geoGarage.authService,
      chartCatalogService: chartCatalogService,
      messageService: messageService,
      keychainManager: keychainManager,
      configuration: configuration,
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
      anchorService: anchorService,
      waypointService: navServices.waypointService,
      activeNavigationService: navServices.activeNavigationService,
      magneticDeclinationService: self.magneticDeclinationService
    )
    let chartOverlayViewModel = ChartOverlayViewModel(
      instrumentDampingService: navServices.instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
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
      offlineMapManager: self.offlineMapManager,
      downloader: geoGarage.chartDownloader,
      keychainManager: keychainManager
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
    let checklistSessionService = ChecklistSessionService(databaseManager: databaseManager)
    let secondaryTelemetryViewModel = SecondaryTelemetryViewModel(batteryService: batteryService)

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

    offlineChartsProgressMonitor.start(
      geoGarageProgressStream: geoGarage.downloadService.downloadProgressStream()
    )

    let container = AppContainer(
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
      geoGarageSessionService: geoGarageSessionService,
      geoGarageLayerRepository: geoGarage.layerRepository,
      geoGarageDownloadRepository: geoGarage.downloadRepository,
      geoGaragePackageService: geoGarage.packageService,
      geoGarageChartDownloader: geoGarage.chartDownloader,
      geoGarageDownloadService: geoGarage.downloadService,
      geoGarageOfflineTileProvider: geoGarage.offlineTileProvider,
      anchorService: anchorService,
      anchorAlertOrchestrator: anchorAlertOrchestrator,
      anchorLiveActivityController: anchorLiveActivityController,
      kinematicsService: navServices.kinematicsService,
      appViewModel: appViewModel,
      chartViewModel: chartViewModel,
      chartOverlayViewModel: chartOverlayViewModel,
      savedTrackDisplayViewModel: savedTrackDisplayViewModel,
      activeTrackViewModel: activeTrackViewModel,
      barometerViewModel: barometerViewModel,
      anchorViewModel: anchorViewModel,
      activeRouteAlertViewModel: activeRouteAlertViewModel,
      permissionService: navServices.permissionService,
      offlineSelectionViewModel: offlineSelectionViewModel,
      networkMonitorService: geoGarage.networkMonitorService,
      notificationService: navServices.notificationService,
      secondaryTelemetryViewModel: secondaryTelemetryViewModel,
      checklistCatalogService: checklistCatalogService,
      checklistSessionService: checklistSessionService
    )
    #if DEBUG
    .withDeveloperSettings(debugContext.developerSettingsService)
    .withScreenshotScenario(debugContext.scenario)
    #endif

    if let resolved = await resolvedMetadata {
      self.metadata = resolved
    }

    // Arm the startup sync gate before `.ready` so early MapLibre tile requests wait briefly
    // for lazy slot registration instead of missing offline charts while SplashView stays unblocked.
    geoGarage.offlineTileProvider.beginInitialSync()

    Logger.system.info("✅ AppEnvironment bootstrap complete. Transitioning to ready.")
    state = .ready(container)
    // Reconcile chart background pause immediately after `.ready` with zero suspension points in between,
    // closing the race window where the screen locks or unlocks during SplashView / bootstrap `await`s.
    if !AppDelegate.isRunningUnitTests {
      if UIApplication.shared.applicationState == .background {
        container.chartOverlayViewModel.pauseForBackground()
        container.chartViewModel.pauseForBackground()
      } else {
        container.chartOverlayViewModel.resumeFromBackground()
        container.chartViewModel.resumeFromBackground()
      }
    }
    self.bootstrapOverrides = nil
    // Start external stop observation BEFORE resuming or silencing persisted alerts.
    container.anchorAlertOrchestrator.start { [weak anchorService = container.anchorService] in
      guard let anchorService,
            anchorService.status == .dragging,
            !anchorService.isMuted else {
        return
      }
      anchorService.silenceAlarm()
    }

    // Consume any cold-launch `SilenceAnchorAlarmIntent` deterministically at `.ready` instead of
    // merely skipping alert resumption: even if the intent's Task was cancelled before waking,
    // the user's Stop is honored (`isMuted = true`, residual system alarms stopped) and we never
    // leave `status == .dragging && !isMuted` silently un-alerted.
    let hadPendingSilence = self.hasPendingAnchorSilenceCommand
    self.hasPendingAnchorSilenceCommand = false
    if hadPendingSilence {
      if container.anchorService.status == .dragging {
        Logger.anchor.info("⚓️ Consuming pending cold-launch SilenceAnchorAlarmIntent before resuming alerts.")
        container.anchorService.silenceAlarm()
      } else {
        container.anchorAlertOrchestrator.stopAllAlerts(clearNotifications: false)
      }
    } else {
      container.anchorService.resumeDraggingAlertIfNeeded()
    }

    // Start after silence consumption with zero suspension points in between so
    // `SillageApp`'s `scenePhase == .active` foreground hook can never miss initial reconciliation
    // and Live Activity reconciliation immediately reflects `isMuted == true` on cold-launch Stop.
    container.anchorLiveActivityController.start()
    resumeReadyWaiters(with: container)

    geoGarage.coordinator.scheduleInitialSync(customerIDStatus: resolvedCustomerIDStatus)
    if !self.needsProtectedDataHydration {
      geoGarage.coordinator.schedulePackageSecretRestore()
    }

    var didResumeViaProtectedDataUnlock = false
    if self.didBecomeProtectedDataAvailableDuringBootstrap {
      self.didBecomeProtectedDataAvailableDuringBootstrap = false
      didResumeViaProtectedDataUnlock = await self.performProtectedDataHydrationIfNeeded()
    }

    if !hasPendingCAASDownloads && !didResumeViaProtectedDataUnlock {
      // Defer orphan background URLSession / staging cleanup past `.ready` so cold launch
      // does not block on `nsurlsessiond` XPC when no CAAS downloads are pending.
      let downloadService = container.geoGarageDownloadService
      deferredDownloadCleanupTask = Task { @MainActor [weak downloadService] in
        await downloadService?.cleanupOrphanedDownloadsIfIdle()
      }
    }
  }

  // MARK: - Private Subsystem Assemblers

  private func assembleNavigationAndSensorServices(
    overrides: Overrides,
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

    let kinematicsService = VesselKinematicsService(positioningService: positioningService)
    let instrumentDampingService = InstrumentDampingService(positioningService: kinematicsService)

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
      positioningService: kinematicsService,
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
      kinematicsService: kinematicsService,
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

  private func assembleGeoGarageServices(
    overrides: Overrides,
    databaseManager: DatabaseManager,
    preferencesService: PreferencesService,
    messageService: MessageService,
    userDefaults: UserDefaults
  ) -> GeoGarageServices {
    let authSession = overrides.authSession ?? .shared
    let tileProxyManager: any TileProxyManagerProtocol = overrides.tileProxyManager ?? TileProxyManager(
      keychainManager: self.keychainManager,
      configuration: self.configuration
    )

    let layerRepository = GeoGarageLayerRepository(
      databaseManager: databaseManager,
      userDefaults: userDefaults
    )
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

    self.geoGarageOfflineCoordinator?.stop()
    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: offlineTileProvider,
      preferencesService: preferencesService,
      partnerSecretService: self.geoGaragePartnerSecretService,
      keychainManager: keychainManager,
      onPackageSecretWarning: { [weak messageService] in
        guard let messageService else { return }
        Self.postPackageSecretWarning(on: messageService)
      },
      onOfflineReadersOpened: { [weak messageService] in
        messageService?.clear(category: .offlineCharts)
      },
      onProtectedDataHydrationRequired: { [weak self] in
        self?.needsProtectedDataHydration = true
      }
    )
    self.geoGarageOfflineCoordinator = coordinator
    coordinator.configureTileProxy(tileProxyManager: tileProxyManager)

    let packageService = GeoGaragePackageService(session: authSession)
    let initialBackgroundCompletion = self.pendingBackgroundSessionCompletion
    self.pendingBackgroundSessionCompletion = nil
    let chartDownloader = GeoGarageChartDownloader(
      packageService: packageService,
      downloadRepository: downloadRepository,
      sessionConfiguration: overrides.chartDownloaderSessionConfiguration,
      initialBackgroundCompletionHandler: initialBackgroundCompletion
    )
    self.activeChartDownloader = chartDownloader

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

  #if DEBUG
  private func loadAnchorStateStore(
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
  private func loadAnchorStateStore(
    loaderOverride: (@MainActor () async -> any AnchorStateStoreProtocol)?,
    screenshotScenario _: Never?
  ) async -> any AnchorStateStoreProtocol {
    if let loaderOverride {
      return await loaderOverride()
    }
    return await AnchorStateStore.load()
  }
  #endif

  private func makeAnchorService(
    overrides: Overrides,
    navServices: NavigationAndSensorServices,
    preferencesService: PreferencesService,
    stateStore: any AnchorStateStoreProtocol,
    debugContext: DebugBootstrapContext
  ) -> (anchorService: AnchorService, anchorAlertOrchestrator: any AnchorAlertOrchestrating) {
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
      deferDraggingAlertResume: true
    )
    return (anchorService: anchorService, anchorAlertOrchestrator: anchorAlertOrchestrator)
  }

  private func makeAnchorLiveActivityController(
    anchorService: AnchorService,
    overrides: Overrides,
    debugContext: DebugBootstrapContext
  ) -> AnchorLiveActivityController {
    let client: any AnchorLiveActivityClientProtocol
    if let overrideClient = overrides.anchorLiveActivityClient {
      client = overrideClient
    } else {
      #if DEBUG
      if debugContext.scenario?.shotRequest != nil {
        client = NoOpAnchorLiveActivityClient()
      } else {
        client = ActivityKitAnchorLiveActivityClient()
      }
      #else
      client = ActivityKitAnchorLiveActivityClient()
      #endif
    }

    return AnchorLiveActivityController(
      anchorService: anchorService,
      client: client
    )
  }

  // MARK: - Protected Data (BFU) & Keychain Migration

  /// Migrates legacy `WhenUnlocked` Keychain entries to `AfterFirstUnlock` once protected data is unlocked.
  /// Marks `UserDefaults` complete only if every account check/migration succeeds without error.
  @discardableResult
  private func migrateKeychainIfProtectedDataAvailable() async -> KeychainHydrationStatus {
    guard isProtectedDataAvailable() else {
      Logger.system.info("Protected data unavailable; deferring Keychain accessibility migration.")
      return .hydrated
    }
    guard !userDefaults.bool(forKey: Self.keychainAccessibilityMigratedDefaultsKey) else {
      return .hydrated
    }
    do {
      try await keychainManager.migrateAccessibilityIfNeeded(for: GeoGarageKeychainKeys.allAccounts)
      userDefaults.set(true, forKey: Self.keychainAccessibilityMigratedDefaultsKey)
      return .hydrated
    } catch {
      if error.isInteractionNotAllowed {
        Logger.system.warning("Keychain accessibility migration deferred: Keychain interaction not allowed.")
        return .deferredForProtectedData
      }
      Logger.system.error("Keychain accessibility migration failed: \(error.localizedDescription, privacy: .public)")
      return .hydrated
    }
  }

  /// Re-hydrates Keychain-backed GeoGarage credentials after a Before-First-Unlock (BFU) or locked boot.
  /// Triggered both from `AppDelegate.applicationProtectedDataDidBecomeAvailable(_:)` and foreground `scenePhase == .active`.
  func handleProtectedDataDidBecomeAvailable() async {
    _ = await performProtectedDataHydrationIfNeeded()
  }

  /// Internal implementation returning `true` when protected-data re-hydration completed and
  /// invoked `resumePendingDownloadIfNeeded()`, allowing `bootstrap()` to skip duplicate idle cleanup.
  private func performProtectedDataHydrationIfNeeded() async -> Bool {
    guard isProtectedDataAvailable() else { return false }

    if case .bootstrapping = state {
      didBecomeProtectedDataAvailableDuringBootstrap = true
      return false
    }

    guard case .ready(let container) = state else { return false }
    guard !isHydratingProtectedData else { return false }

    isHydratingProtectedData = true
    defer { isHydratingProtectedData = false }

    // If the startup offline sync is still in flight and hydration is not already flagged, let it
    // finish so a packageSecret-only `errSecInteractionNotAllowed` deferral updates
    // `needsProtectedDataHydration` before we decide whether re-hydration is required.
    if !needsProtectedDataHydration, let pendingSync = geoGarageOfflineCoordinator?.syncTask {
      await pendingSync.value
    }

    let migrationStatus = await migrateKeychainIfProtectedDataAvailable()

    guard migrationStatus == .deferredForProtectedData
      || needsProtectedDataHydration
      || container.geoGarageAuthService.isDeferredForProtectedData else {
      return false
    }

    Logger.system.info("Protected data available; re-hydrating deferred GeoGarage Keychain credentials.")

    let geoGarageStatus = await geoGarageOfflineCoordinator?.rehydrateAfterProtectedDataUnlock() ?? .hydrated

    let stillDeferred = migrationStatus == .deferredForProtectedData
      || geoGarageStatus == .deferredForProtectedData
    self.needsProtectedDataHydration = stillDeferred

    guard !stillDeferred else {
      Logger.system.warning("Protected data re-hydration still blocked by Keychain; keeping needsProtectedDataHydration = true.")
      return false
    }

    container.geoGarageSessionService.refreshLayersIfAuthenticated()
    geoGarageOfflineCoordinator?.schedulePackageSecretRestore()
    await container.geoGarageDownloadService.resumePendingDownloadIfNeeded()
    return true
  }

  // MARK: - Runtime Coordination Helpers

  /// Startup offline tile sync scheduled right after `state = .ready`; exposed so tests can await it.
  var initialOfflineSyncTask: Task<Void, Never>? {
    geoGarageOfflineCoordinator?.syncTask
  }

  /// Secret catch-up started after `state = .ready`; exposed so tests can await it.
  var packageSecretRestoreTask: Task<Void, Never>? {
    geoGarageOfflineCoordinator?.packageSecretRestoreTask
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

  // MARK: - Exposed Container & Stateless Services

  var geoGarageDownloadRepository: GeoGarageDownloadRepository? {
    guard case .ready(let container) = state else { return nil }
    return container.geoGarageDownloadRepository
  }

  public var checklistCatalogService: ChecklistCatalogService {
    guard case .ready(let container) = state else {
      fatalError("CRITICAL: ChecklistCatalogService accessed before AppEnvironment is ready.")
    }
    return container.checklistCatalogService
  }

  public var checklistSessionService: ChecklistSessionService {
    guard case .ready(let container) = state else {
      fatalError("CRITICAL: ChecklistSessionService accessed before AppEnvironment is ready.")
    }
    return container.checklistSessionService
  }

  public var trackService: TrackService {
    guard case .ready(let container) = state else {
      fatalError("CRITICAL: TrackService accessed before AppEnvironment is ready.")
    }
    return container.trackService
  }

  var lastKnownLocation: NavigationFix? {
    guard case .ready(let container) = state else { return nil }
    return container.positioningService.lastKnownLocation
  }

  // MARK: - Global Offline Charts Download Status

  /// Indicates whether an offline chart download is currently in progress across GeoGarage or MapLibre engines.
  var isDownloadingOfflineCharts: Bool {
    offlineChartsProgressMonitor.isDownloading
  }

  /// Normalized download progress value (0.0 to 1.0) when available, or nil when idle.
  var offlineChartsDownloadProgress: Double? {
    offlineChartsProgressMonitor.progress
  }

  // MARK: - Runtime Sensor Settings

  /// Single entry point for changing GPS accuracy at runtime.
  /// Keeps PreferencesService and CoreLocationPositioningService in sync.
  func updateGPSAccuracy(to mode: GPSAccuracyMode) {
    guard case .ready(let container) = state else { return }
    container.preferencesService.gpsAccuracyMode = mode
    container.positioningService.setDesiredAccuracy(mode)
  }

  #if DEBUG
  /// Single entry point for changing pausesLocationUpdatesAutomatically at runtime.
  /// Keeps DeveloperSettingsService and CoreLocationPositioningService in sync.
  func updatePausesLocationUpdatesAutomatically(to pauses: Bool) {
    guard case .ready(let container) = state else { return }
    container.developerSettingsService.pausesLocationUpdatesAutomatically = pauses
    container.positioningService.setPausesLocationUpdatesAutomatically(pauses)
  }
  #endif
}

#if DEBUG
extension AppEnvironment {
  @MainActor
  static var preview: AppEnvironment {
    let suiteName = "preview.appEnvironment"
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    defaults.removePersistentDomain(forName: suiteName)
    var overrides = Overrides()
    overrides.userDefaults = defaults
    return AppEnvironment(overrides: overrides)
  }
}
#endif

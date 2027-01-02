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
  static let keychainAccessibilityMigratedDefaultsKey = ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey

  private(set) var state: AppState = .uninitialized
  private(set) var didFailWhileProtectedDataUnavailable: Bool = false

  var needsProtectedDataHydration: Bool {
    protectedDataCoordinator.needsHydration
  }

  var canAccessProtectedData: Bool {
    protectedDataCoordinator.canAccessProtectedData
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
  private let protectedDataCoordinator: ProtectedDataHydrationCoordinator

  /// Holds bootstrap-only overrides until `.ready` is reached; preserved on `.error` so retries keep injected seams.
  @ObservationIgnored
  private var bootstrapOverrides: Overrides?

  @ObservationIgnored
  private var pendingBackgroundSessionCompletion: (@MainActor () -> Void)?
  @ObservationIgnored
  private(set) weak var activeChartDownloader: GeoGarageChartDownloader?
  @ObservationIgnored
  private var geoGarageOfflineCoordinator: GeoGarageOfflineCoordinator?
  @ObservationIgnored
  private var readyWaiters: [UUID: CheckedContinuation<AppContainer?, Never>] = [:]
  @ObservationIgnored
  private var hasPendingAnchorSilenceCommand: Bool = false
  @ObservationIgnored
  private(set) var deferredDownloadCleanupTask: Task<Void, Never>?

  // MARK: - Initialization

  init(overrides: Overrides = .init()) {
    let configuration = overrides.configuration ?? .fromBundle()
    // Only cache the short-lived GeoGarage access token in memory (read on every online tile request);
    // long-lived secrets like refreshToken and packageSecret remain uncached on the heap.
    let keychainManager = overrides.keychainManager ?? KeychainManager(
      cachedAccounts: [GeoGarageKeychainKeys.accessToken]
    )
    let userDefaults = overrides.userDefaults ?? .standard
    let isProtectedDataAvailable = overrides.isProtectedDataAvailable ?? {
      UIApplication.shared.isProtectedDataAvailable
    }

    self.metadata = overrides.metadata
    self.bootDate = Date.now
    self.configuration = configuration
    self.keychainManager = keychainManager
    self.userDefaults = userDefaults
    self.protectedDataCoordinator = ProtectedDataHydrationCoordinator(
      keychainManager: keychainManager,
      userDefaults: userDefaults,
      isProtectedDataAvailable: isProtectedDataAvailable
    )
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

  // MARK: - Cold-Launch Handoffs & Readiness Waiters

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

  /// Marks that a cold-launch Lock Screen silence command (`SilenceAnchorAlarmIntent` or
  /// `anchorActionSilence` notification action) arrived before bootstrap completed.
  /// Consumed deterministically when reaching `.ready` so persisted `.alarm` never schedules
  /// a phantom resumed AlarmKit alarm or siren blip ahead of the user's Stop action.
  func markPendingAnchorSilenceCommand() {
    hasPendingAnchorSilenceCommand = true
  }

  /// Awaits until `AppEnvironment` finishes bootstrapping and reaches `.ready`, returning its
  /// `AppContainer`. Returns `nil` if bootstrap fails (`.error`) or the awaiting task is cancelled.
  ///
  /// Used by cold-launch Lock Screen silence handlers (`SilenceAnchorAlarmIntent` and
  /// `anchorActionSilence` notification responses) so actions wait deterministically for
  /// `AnchorService` without racing bootstrap or letting iOS suspend the background process early.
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
    protectedDataCoordinator.resetForBootstrap()
    Logger.system.info("🚀 Starting AppEnvironment bootstrap sequence. Boot time: \(self.bootDate, privacy: .public)")

    let overrides = self.bootstrapOverrides ?? .init()

    // Phase 1: Strictly isolate ALL throwing bootstrap steps (filesystem, SQLite, template seeding).
    // Returning early in `catch` guarantees at compile time that neither MapLibre nor a background
    // `URLSession` is ever started if Phase 1 fails.
    let storage: AppStorageBootstrapper.BootstrappedStorage
    do {
      storage = try await AppStorageBootstrapper.prepare(overrides: overrides)
    } catch {
      handleBootstrapFailure(error)
      return
    }

    // Phase 2: Non-throwing service graph assembly, parallel cold-launch hydration, and recovery.
    let assemblyResult = await AppContainerAssembler.assemble(
      context: makeAssemblerContext(overrides: overrides),
      storage: storage
    )

    // Phase 3: Transition to `.ready` and run zero-suspension-point reconciliation.
    await finalizeReadyTransition(with: assemblyResult)
  }

  private func handleBootstrapFailure(_ error: any Error) {
    Logger.system.error("❌ AppEnvironment bootstrap failed: \(error.localizedDescription, privacy: .public)")
    didFailWhileProtectedDataUnavailable = !canAccessProtectedData
    hasPendingAnchorSilenceCommand = false
    state = .error(error)
    resumeReadyWaiters(with: nil)
    if let pendingHandler = self.pendingBackgroundSessionCompletion {
      self.pendingBackgroundSessionCompletion = nil
      Logger.caas.error("Bootstrap failed with a pending background URLSession completion handler; invoking immediately to prevent OS timeout.")
      pendingHandler()
    }
  }

  private func makeAssemblerContext(overrides: Overrides) -> AppContainerAssembler.Context {
    AppContainerAssembler.Context(
      overrides: overrides,
      configuration: configuration,
      keychainManager: keychainManager,
      userDefaults: userDefaults,
      offlineMapManager: offlineMapManager,
      offlineChartsProgressMonitor: offlineChartsProgressMonitor,
      geoGaragePartnerSecretService: geoGaragePartnerSecretService,
      magneticDeclinationService: magneticDeclinationService,
      protectedDataCoordinator: protectedDataCoordinator,
      needsMetadataResolution: metadata == nil,
      replaceGeoGarageCoordinator: { [weak self] coordinator in
        self?.geoGarageOfflineCoordinator?.stop()
        self?.geoGarageOfflineCoordinator = coordinator
      },
      claimBackgroundSessionCompletion: { [weak self] in
        guard let self else { return nil }
        let handler = self.pendingBackgroundSessionCompletion
        self.pendingBackgroundSessionCompletion = nil
        return handler
      },
      registerActiveChartDownloader: { [weak self] downloader in
        self?.activeChartDownloader = downloader
      }
    )
  }

  private func finalizeReadyTransition(with result: AppContainerAssembler.AssemblyResult) async {
    let container = result.container

    if let resolved = result.resolvedMetadata {
      self.metadata = resolved
    }

    // Arm the startup sync gate before `.ready` so early MapLibre tile requests wait briefly
    // for lazy slot registration instead of missing offline charts while SplashView stays unblocked.
    container.geoGarageOfflineTileProvider.beginInitialSync()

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
            anchorService.status.isAlarm,
            !anchorService.isMuted else {
        return
      }
      anchorService.silenceAlarm()
    }

    // Consume any cold-launch Lock Screen silence command (`SilenceAnchorAlarmIntent` or
    // `anchorActionSilence` notification action) deterministically at `.ready` instead of merely
    // skipping alert resumption: even if the handler's Task was cancelled before waking, the
    // persisted alarm is silenced cleanly while any brand-new live alarm or drag escalation that
    // fired during bootstrap `await`s remains unmuted (`SAFETY_INVARIANTS.md` §1).
    let hadPendingSilence = self.hasPendingAnchorSilenceCommand
    self.hasPendingAnchorSilenceCommand = false
    if hadPendingSilence {
      container.anchorService.consumePendingColdLaunchSilence()
    } else {
      container.anchorService.resumeAlarmAlertIfNeeded()
    }

    // Start after silence consumption with zero suspension points in between so
    // `SillageApp`'s `scenePhase == .active` foreground hook can never miss initial reconciliation
    // and Live Activity reconciliation immediately reflects `isMuted == true` on cold-launch Stop.
    container.anchorLiveActivityController.start()
    resumeReadyWaiters(with: container)

    result.geoGarageCoordinator.scheduleInitialSync(customerIDStatus: result.customerIDStatus)
    if !needsProtectedDataHydration {
      result.geoGarageCoordinator.schedulePackageSecretRestore()
    }

    let didResumeViaProtectedDataUnlock = await protectedDataCoordinator.replayUnlockDuringBootstrapIfNeeded(
      geoGarageCoordinator: result.geoGarageCoordinator,
      authService: container.geoGarageAuthService,
      sessionService: container.geoGarageSessionService,
      downloadService: container.geoGarageDownloadService
    )

    if !result.hasPendingCAASDownloads && !didResumeViaProtectedDataUnlock {
      // Defer orphan background URLSession / staging cleanup past `.ready` so cold launch
      // does not block on `nsurlsessiond` XPC when no CAAS downloads are pending.
      let downloadService = container.geoGarageDownloadService
      deferredDownloadCleanupTask = Task { @MainActor [weak downloadService] in
        await downloadService?.cleanupOrphanedDownloadsIfIdle()
      }
    }
  }

  // MARK: - Protected Data (BFU)

  /// Re-hydrates Keychain-backed GeoGarage credentials after a Before-First-Unlock (BFU) or locked boot.
  /// Triggered both from `AppDelegate.applicationProtectedDataDidBecomeAvailable(_:)` and foreground `scenePhase == .active`.
  func handleProtectedDataDidBecomeAvailable() async {
    guard canAccessProtectedData else { return }

    if case .bootstrapping = state {
      protectedDataCoordinator.recordUnlockDuringBootstrap()
      return
    }

    guard case .ready(let container) = state else { return }
    _ = await protectedDataCoordinator.performHydrationIfNeeded(
      geoGarageCoordinator: geoGarageOfflineCoordinator,
      authService: container.geoGarageAuthService,
      sessionService: container.geoGarageSessionService,
      downloadService: container.geoGarageDownloadService
    )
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

  // MARK: - Exposed Container & Stateless Services

  var geoGarageDownloadRepository: GeoGarageDownloadRepository? {
    guard case .ready(let container) = state else { return nil }
    return container.geoGarageDownloadRepository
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

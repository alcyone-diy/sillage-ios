//
//  GeoGarageOfflineCoordinator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import Synchronization

/// Coordinates GeoGarage offline chart credentials, reactive tile-reader synchronization,
/// `TileProxyURLProtocol` configuration, and startup package-secret recovery.
///
/// Lifecycle is explicit via `start()` / `stop()` with `[weak self]` captures so no
/// `nonisolated(unsafe)` task properties or `deinit` task cancellations are required.
@MainActor
final class GeoGarageOfflineCoordinator {

  private let authService: GeoGarageAuthService
  private let downloadRepository: any GeoGarageDownloadRepositoryProtocol
  private let offlineTileProvider: any GeoGarageOfflineTileProviderProtocol
  private let preferencesService: PreferencesService
  private let partnerSecretService: any GeoGaragePartnerSecretServiceProtocol
  private let keychainManager: any KeychainManaging
  private let onPackageSecretWarning: @MainActor () -> Void
  private let onOfflineReadersOpened: @MainActor () -> Void
  private let onProtectedDataHydrationRequired: @MainActor () -> Void

  /// Download attributes that affect which MBTiles readers are open, their lookup precedence,
  /// and their pre-parsed `coversTile` geographic coverage metadata (`zoomMax`, `boundsWKT`).
  /// Including `md5` ensures an in-place archive replacement at the same `relativePath` reopens
  /// the SQLite handle instead of reading a stale unlinked inode, while metadata-only edits
  /// (`customName`, `fileSize`, `requiresV3Compatibility`) do not trigger redundant reloads.
  private struct DownloadReaderIdentity: Equatable, Sendable {
    let id: UUID
    let layerID: String
    let relativePath: String
    let md5: String
    let zoomMax: Int
    let boundsWKT: String

    init(_ download: OfflineChartDownload) {
      self.id = download.id
      self.layerID = download.layerID
      self.relativePath = download.relativePath
      self.md5 = download.md5
      self.zoomMax = download.zoomMax
      self.boundsWKT = download.boundsWKT
    }
  }

  private var isStarted: Bool = false
  private var isRehydrating: Bool = false
  private var didConfigureTileProxy: Bool = false
  private var syncGeneration: UInt64 = 0
  private var activeSyncTaskID: UUID?
  private var lastSyncedDownloadIdentities: [DownloadReaderIdentity]?
  private var downloadsObservationTask: Task<Void, Never>?
  private var customerIDObservationTask: Task<Void, Never>?
  /// Active offline tile provider sync task (startup or reactive); exposed so tests can await it.
  private(set) var syncTask: Task<Void, Never>?

  /// Secret catch-up task started after boot or protected-data unlock; exposed so tests can await it.
  private(set) var packageSecretRestoreTask: Task<Void, Never>?

  init(
    authService: GeoGarageAuthService,
    downloadRepository: any GeoGarageDownloadRepositoryProtocol,
    offlineTileProvider: any GeoGarageOfflineTileProviderProtocol,
    preferencesService: PreferencesService,
    partnerSecretService: any GeoGaragePartnerSecretServiceProtocol,
    keychainManager: any KeychainManaging,
    onPackageSecretWarning: @escaping @MainActor () -> Void,
    onOfflineReadersOpened: @escaping @MainActor () -> Void,
    onProtectedDataHydrationRequired: @escaping @MainActor () -> Void = {}
  ) {
    self.authService = authService
    self.downloadRepository = downloadRepository
    self.offlineTileProvider = offlineTileProvider
    self.preferencesService = preferencesService
    self.partnerSecretService = partnerSecretService
    self.keychainManager = keychainManager
    self.onPackageSecretWarning = onPackageSecretWarning
    self.onOfflineReadersOpened = onOfflineReadersOpened
    self.onProtectedDataHydrationRequired = onProtectedDataHydrationRequired
  }

  // MARK: - Factory & TileProxy Configuration

  /// Creates the `GeoGarageOfflineTileProvider` with V3 compatibility reconciliation
  /// wired back into `downloadRepository` when a lazily opened package detects a format mismatch.
  static func makeOfflineTileProvider(
    downloadRepository: any GeoGarageDownloadRepositoryProtocol
  ) -> GeoGarageOfflineTileProvider {
    GeoGarageOfflineTileProvider(
      onCompatibilityMismatch: { [weak downloadRepository] reconciliations in
        guard let repo = downloadRepository, !reconciliations.isEmpty else { return }
        await Self.reconcileCompatibilityMismatches(reconciliations, in: repo)
      }
    )
  }

  /// Reads current download records and initiates the single batched `save` in one `@MainActor`
  /// turn so no concurrent metadata edit (e.g. `customName`) can slip between read and write start.
  private static func reconcileCompatibilityMismatches(
    _ reconciliations: [GeoGarageOfflineTileProvider.CompatibilityReconciliation],
    in repository: any GeoGarageDownloadRepositoryProtocol
  ) async {
    let downloadsByID = Dictionary(
      repository.downloads.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let updates = reconciliations.compactMap { item -> OfflineChartDownload? in
      guard let download = downloadsByID[item.downloadID],
            download.requiresV3Compatibility != item.requiresV3Compatibility else {
        return nil
      }
      return download.updatingRequiresV3Compatibility(item.requiresV3Compatibility)
    }
    guard !updates.isEmpty else { return }
    do {
      try await repository.save(updates)
      Logger.caas.info("Reconciled requiresV3Compatibility for \(updates.count, privacy: .public) package(s) in database.")
    } catch {
      Logger.caas.error("Failed to reconcile requiresV3Compatibility for \(updates.count, privacy: .public) package(s): \(error.localizedDescription, privacy: .public)")
    }
  }

  private final class AuthRefreshThrottle: Sendable {
    private let lastAttempt = Mutex<ContinuousClock.Instant?>(nil)

    func shouldAttemptRefresh(now: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
      lastAttempt.withLock { last in
        if let last, now - last < .seconds(10) {
          return false
        }
        last = now
        return true
      }
    }
  }

  /// Configures `TileProxyURLProtocol` with the offline tile provider and a rate-limited
  /// `nonisolated` 401/403 authentication failure callback.
  func configureTileProxy(tileProxyManager: any TileProxyManagerProtocol) {
    let authRefreshThrottle = AuthRefreshThrottle()
    let authFailureHandler = Self.makeRateLimitedAuthFailureHandler(
      authService: authService,
      throttle: authRefreshThrottle
    )
    TileProxyURLProtocol.configure(
      offlineTileProvider: offlineTileProvider,
      tileProxyManager: tileProxyManager,
      keychainManager: keychainManager,
      onAuthenticationFailure: authFailureHandler
    )
    didConfigureTileProxy = true
  }

  /// Built in a `nonisolated` context so the `@Sendable` callback invoked on arbitrary
  /// `URLProtocol` network threads never inherits `@MainActor` isolation before the lock check.
  private nonisolated static func makeRateLimitedAuthFailureHandler(
    authService: GeoGarageAuthService,
    throttle: AuthRefreshThrottle
  ) -> @Sendable () -> Void {
    { [weak authService] in
      guard throttle.shouldAttemptRefresh() else { return }
      Task { @MainActor in
        guard let authService else { return }
        do {
          _ = try await authService.refreshTokens()
        } catch {
          Logger.network.warning("GeoGarage token refresh after tile 401/403 failed: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }

  // MARK: - Lifecycle

  /// Idempotently starts observing download registry and customer ID changes.
  func start() {
    guard !isStarted else { return }
    isStarted = true

    let downloadsStream = downloadRepository.downloadsDidChangeStream
    let customerIDStream = preferencesService.geoGarageCustomerIDDidChangeStream

    downloadsObservationTask = Task { @MainActor [weak self] in
      for await _ in downloadsStream {
        guard !Task.isCancelled, let self else { break }
        self.handleDownloadsDidChange()
      }
    }

    customerIDObservationTask = Task { @MainActor [weak self] in
      for await _ in customerIDStream {
        guard !Task.isCancelled, let self else { break }
        self.scheduleSync()
      }
    }
  }

  /// Cancels and clears all observation, synchronization, and secret-recovery tasks,
  /// and resets static `TileProxyURLProtocol` dependencies if configured by this coordinator.
  func stop() {
    isStarted = false
    syncGeneration &+= 1
    lastSyncedDownloadIdentities = nil
    downloadsObservationTask?.cancel()
    downloadsObservationTask = nil
    customerIDObservationTask?.cancel()
    customerIDObservationTask = nil
    activeSyncTaskID = nil
    syncTask?.cancel()
    syncTask = nil
    offlineTileProvider.completeInitialSync()
    packageSecretRestoreTask?.cancel()
    packageSecretRestoreTask = nil
    if didConfigureTileProxy {
      TileProxyURLProtocol.reset()
      didConfigureTileProxy = false
    }
  }

  // MARK: - Synchronization & Protected Data Re-Hydration

  /// Re-hydrates Keychain-backed GeoGarage auth state, customer ID, and offline tile readers
  /// once protected data becomes available after a BFU or locked boot.
  @discardableResult
  func rehydrateAfterProtectedDataUnlock() async -> KeychainHydrationStatus {
    // Enter rehydration and invalidate `activeSyncTaskID` BEFORE cancelling `syncTask` so an
    // interrupted `scheduleInitialSync` does not prematurely release the initial-sync gate in its
    // `defer` while credentials are still being re-hydrated.
    isRehydrating = true
    activeSyncTaskID = nil
    syncTask?.cancel()
    syncTask = nil
    packageSecretRestoreTask?.cancel()
    packageSecretRestoreTask = nil

    defer {
      isRehydrating = false
      offlineTileProvider.completeInitialSync()
    }

    await authService.bootstrap()
    let customerIDStatus = await preferencesService.loadGeoGarageCustomerID()
    // Drain any buffered `geoGarageCustomerIDDidChangeStream` wakeup while `isRehydrating`
    // suppresses `scheduleSync()`, and ensure no concurrent `syncTask` remains before syncing.
    await Task.yield()
    syncTask?.cancel()
    syncTask = nil

    let secretStatus = await syncOfflineTileProvider(customerIDStatus: customerIDStatus)

    let stillDeferred = authService.isDeferredForProtectedData
      || customerIDStatus == .deferredForProtectedData
      || secretStatus == .deferredForProtectedData
    return stillDeferred ? .deferredForProtectedData : .hydrated
  }

  private func handleDownloadsDidChange() {
    guard !isRehydrating else { return }
    let currentIdentities = downloadRepository.downloads.map(DownloadReaderIdentity.init)
    if let lastSyncedDownloadIdentities, currentIdentities == lastSyncedDownloadIdentities {
      return
    }
    scheduleSync()
  }

  /// Schedules the startup offline tile provider sync off the launch critical path so `SplashView`
  /// transitions immediately without awaiting Keychain reads or package descriptor registration.
  func scheduleInitialSync(customerIDStatus: KeychainHydrationStatus = .hydrated) {
    guard !isRehydrating else { return }
    launchSyncTask(customerIDStatus: customerIDStatus)
  }

  private func scheduleSync() {
    guard !isRehydrating else { return }
    launchSyncTask(customerIDStatus: .hydrated)
  }

  private func launchSyncTask(customerIDStatus: KeychainHydrationStatus) {
    let taskID = UUID()
    activeSyncTaskID = taskID
    syncTask?.cancel()
    let provider = offlineTileProvider
    syncTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          // Only release the startup gate if this task is still the active sync and rehydration
          // has not taken ownership of the gate.
          if self.activeSyncTaskID == taskID, !self.isRehydrating {
            self.activeSyncTaskID = nil
            provider.completeInitialSync()
          }
        } else {
          // Coordinator deallocated while sync was pending: unblock any waiting tile requests.
          provider.completeInitialSync()
        }
      }
      guard let self else { return }
      let status = await self.syncOfflineTileProvider(customerIDStatus: customerIDStatus)
      guard !Task.isCancelled else { return }
      if status == .deferredForProtectedData {
        self.onProtectedDataHydrationRequired()
      }
    }
  }

  /// Synchronizes `offlineTileProvider` with the current download registry and Keychain credentials.
  /// On `errSecInteractionNotAllowed`, preserves open readers and returns `.deferredForProtectedData`.
  @discardableResult
  func syncOfflineTileProvider(
    customerIDStatus: KeychainHydrationStatus = .hydrated
  ) async -> KeychainHydrationStatus {
    let secret: String?
    do {
      secret = try await keychainManager.retrieveValidToken(for: GeoGaragePartnerSecretService.keychainAccount)
    } catch {
      if error.isInteractionNotAllowed {
        Logger.caas.warning("Deferred loading GeoGarage package secret: Keychain locked while protected data is unavailable.")
        return .deferredForProtectedData
      }
      Logger.caas.error("Failed to read GeoGarage package secret from Keychain: \(error.localizedDescription, privacy: .public)")
      guard !Task.isCancelled else { return .hydrated }
      syncGeneration &+= 1
      lastSyncedDownloadIdentities = nil
      await offlineTileProvider.close()
      invalidateTileProxyAncestorCacheIfConfigured()
      return .hydrated
    }

    guard !Task.isCancelled else { return .hydrated }

    if customerIDStatus == .deferredForProtectedData {
      return .deferredForProtectedData
    }

    guard let secret, !secret.isEmpty,
          let customerID = preferencesService.geoGarageCustomerID,
          !customerID.isEmpty else {
      syncGeneration &+= 1
      lastSyncedDownloadIdentities = nil
      await offlineTileProvider.close()
      invalidateTileProxyAncestorCacheIfConfigured()
      return .hydrated
    }

    let downloads = downloadRepository.downloads
    // Record the synced reader identities before registering lazy slots so later V3 compatibility
    // reconciliation writes emitted on lazy open are recognized as metadata-only and never trigger
    // a recursive reload loop.
    syncGeneration &+= 1
    let mySyncGeneration = syncGeneration
    lastSyncedDownloadIdentities = downloads.map(DownloadReaderIdentity.init)
    await offlineTileProvider.reloadDownloads(
      downloads,
      sharedSecret: secret,
      customerID: customerID
    )
    invalidateTileProxyAncestorCacheIfConfigured()
    // If this reload was cancelled and not superseded by a newer sync, clear the cached
    // identities so the aborted state is not treated as synced.
    if Task.isCancelled, syncGeneration == mySyncGeneration {
      lastSyncedDownloadIdentities = nil
    }
    return .hydrated
  }

  // MARK: - Package Secret Recovery

  /// Schedules one-shot recovery off the launch critical path so a boat without WAN never blocks on it.
  func schedulePackageSecretRestore() {
    packageSecretRestoreTask?.cancel()
    packageSecretRestoreTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.restorePackageSecretIfMissing()
    }
  }

  /// One-shot recovery of package credentials (secret and/or customerID) missing at launch.
  func restorePackageSecretIfMissing() async {
    // Wait for any in-flight startup sync before inspecting Keychain or restoring readers so
    // an initial sync observing a missing secret cannot race and close freshly restored readers.
    if let pendingSync = syncTask {
      await pendingSync.value
    }
    guard !Task.isCancelled else { return }
    guard authService.isGeoGarageAuthenticated else { return }

    let currentSecret: String?
    do {
      currentSecret = try await keychainManager.retrieveValidToken(for: GeoGaragePartnerSecretService.keychainAccount)
    } catch {
      if error.isInteractionNotAllowed {
        onProtectedDataHydrationRequired()
        return
      }
      currentSecret = nil
    }
    let currentCustomerID = preferencesService.geoGarageCustomerID
    let isSecretMissing = currentSecret == nil
    let isCustomerMissing = currentCustomerID == nil || currentCustomerID?.isEmpty == true
    guard isSecretMissing || isCustomerMissing else { return }
    guard let accessToken = try? await keychainManager.retrieveValidToken(for: GeoGarageKeychainKeys.accessToken) else { return }

    do {
      let secrets = try await partnerSecretService.refresh(accessToken: accessToken)
      Logger.network.info("Partner package secret restored at startup.")
      await applyRestoredSecrets(secrets, accessToken: accessToken, fallbackSecret: currentSecret)
      return
    } catch PartnerSecretError.unauthorized {
      // Access token expired since the last launch: refresh once, then a single retry.
      Logger.network.info("Partner package secret restore rejected the access token, refreshing once.")
    } catch PartnerSecretError.networkError(let description) {
      // Offline at launch: the next launch retries, no need to alarm the user.
      Logger.network.info("Partner package secret restore skipped, network unavailable: \(description, privacy: .public)")
      return
    } catch PartnerSecretError.cancelled {
      Logger.network.info("Partner package secret restore cancelled.")
      return
    } catch {
      Logger.network.error("Partner package secret restore failed: \(String(describing: error), privacy: .public)")
      onPackageSecretWarning()
      return
    }

    do {
      let tokens = try await authService.refreshTokens()
      let secrets = try await partnerSecretService.refresh(accessToken: tokens.access_token)
      Logger.network.info("Partner package secret restored at startup after a token refresh.")
      await applyRestoredSecrets(secrets, accessToken: tokens.access_token, fallbackSecret: currentSecret)
    } catch AuthError.tokenExpired {
      // Refresh token replaced, revoked or purged: the real cause is "session expired", already
      // published in `authError` and shown by Settings. A second message would mislead the user.
      Logger.network.info("Partner package secret restore stopped, the GeoGarage session has expired.")
    } catch AuthError.networkError(let error) {
      // Offline during the refresh: same policy as `/partners/me/` offline.
      Logger.network.info("Partner package secret restore skipped, token refresh offline: \(error.localizedDescription, privacy: .public)")
    } catch AuthError.cancelled {
      Logger.network.info("Partner package secret restore cancelled during the token refresh.")
    } catch PartnerSecretError.networkError(let description) {
      Logger.network.info("Partner package secret restore skipped after token refresh, network unavailable: \(description, privacy: .public)")
    } catch PartnerSecretError.cancelled {
      Logger.network.info("Partner package secret restore cancelled after token refresh.")
    } catch {
      Logger.network.error("Partner package secret restore failed after token refresh: \(String(describing: error), privacy: .public)")
      onPackageSecretWarning()
    }
  }

  private func applyRestoredSecrets(
    _ secrets: GeoGaragePartnerSecrets,
    accessToken: String,
    fallbackSecret: String?
  ) async {
    if let newCust = secrets.customerID, !newCust.isEmpty {
      preferencesService.geoGarageCustomerID = newCust
    }
    if preferencesService.geoGarageCustomerID == nil {
      _ = try? await authService.fetchAccountSettings(accessToken: accessToken)
    }
    let newSecret = secrets.packageSecret.isEmpty ? nil : secrets.packageSecret
    let resolvedSecret = newSecret ?? fallbackSecret
    if let resolvedSecret, let resolvedCust = preferencesService.geoGarageCustomerID, !resolvedCust.isEmpty {
      await openOfflineReaders(with: resolvedSecret, customerID: resolvedCust)
    }
  }

  /// Reopens the offline readers with freshly fetched credentials.
  private func openOfflineReaders(with packageSecret: String, customerID: String) async {
    onOfflineReadersOpened()
    guard !packageSecret.isEmpty, !customerID.isEmpty else {
      syncGeneration &+= 1
      lastSyncedDownloadIdentities = nil
      await offlineTileProvider.close()
      invalidateTileProxyAncestorCacheIfConfigured()
      return
    }
    let downloads = downloadRepository.downloads
    syncGeneration &+= 1
    let mySyncGeneration = syncGeneration
    lastSyncedDownloadIdentities = downloads.map(DownloadReaderIdentity.init)
    await offlineTileProvider.reloadDownloads(
      downloads,
      sharedSecret: packageSecret,
      customerID: customerID
    )
    invalidateTileProxyAncestorCacheIfConfigured()
    if Task.isCancelled, syncGeneration == mySyncGeneration {
      lastSyncedDownloadIdentities = nil
    }
  }

  /// Replaces the `TileProxyURLProtocol` overzoom ancestor cache after offline readers change so
  /// newly added, updated, or removed MBTiles packages take effect immediately.
  private func invalidateTileProxyAncestorCacheIfConfigured() {
    if didConfigureTileProxy {
      TileProxyURLProtocol.clearAncestorImageCache()
    }
  }
}

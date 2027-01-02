//
//  ProtectedDataHydrationCoordinator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog

/// Coordinates Before-First-Unlock (BFU) Keychain accessibility migration and non-reentrant
/// post-unlock re-hydration of GeoGarage credentials once iOS protected data becomes available.
@Observable
@MainActor
final class ProtectedDataHydrationCoordinator {
  static let keychainAccessibilityMigratedDefaultsKey = "keychain_accessibility_migrated_v1"

  private(set) var needsHydration: Bool = false

  var canAccessProtectedData: Bool {
    isProtectedDataAvailable()
  }

  private let keychainManager: any KeychainManaging
  private let userDefaults: UserDefaults
  private let isProtectedDataAvailable: @MainActor () -> Bool

  @ObservationIgnored
  private var isHydrating: Bool = false
  @ObservationIgnored
  private var didUnlockDuringBootstrap: Bool = false

  init(
    keychainManager: any KeychainManaging,
    userDefaults: UserDefaults,
    isProtectedDataAvailable: @escaping @MainActor () -> Bool
  ) {
    self.keychainManager = keychainManager
    self.userDefaults = userDefaults
    self.isProtectedDataAvailable = isProtectedDataAvailable
  }

  func resetForBootstrap() {
    didUnlockDuringBootstrap = false
    needsHydration = false
  }

  func markHydrationRequired() {
    needsHydration = true
  }

  func recordBootstrapHydrationState(
    migrationStatus: KeychainHydrationStatus,
    isAuthDeferredForProtectedData: Bool,
    customerIDStatus: KeychainHydrationStatus
  ) {
    needsHydration = needsHydration
      || migrationStatus == .deferredForProtectedData
      || isAuthDeferredForProtectedData
      || customerIDStatus == .deferredForProtectedData
  }

  func recordUnlockDuringBootstrap() {
    didUnlockDuringBootstrap = true
  }

  /// Migrates legacy `WhenUnlocked` Keychain entries to `AfterFirstUnlock` once protected data is unlocked.
  /// Marks `UserDefaults` complete only if every account check/migration succeeds without error.
  @discardableResult
  func migrateKeychainIfProtectedDataAvailable() async -> KeychainHydrationStatus {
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

  /// Replays a protected-data unlock that occurred while `AppEnvironment` was still `.bootstrapping`.
  /// Returns `true` when hydration ran and invoked `resumePendingDownloadIfNeeded()`.
  func replayUnlockDuringBootstrapIfNeeded(
    geoGarageCoordinator: GeoGarageOfflineCoordinator?,
    authService: GeoGarageAuthService,
    sessionService: GeoGarageSessionService,
    downloadService: GeoGarageDownloadService
  ) async -> Bool {
    guard didUnlockDuringBootstrap else { return false }
    didUnlockDuringBootstrap = false
    return await performHydrationIfNeeded(
      geoGarageCoordinator: geoGarageCoordinator,
      authService: authService,
      sessionService: sessionService,
      downloadService: downloadService
    )
  }

  /// Re-hydrates deferred Keychain credentials and GeoGarage offline readers when protected data is unlocked.
  /// Returns `true` when hydration completed and invoked `resumePendingDownloadIfNeeded()`,
  /// allowing `bootstrap()` to skip duplicate idle download cleanup.
  @discardableResult
  func performHydrationIfNeeded(
    geoGarageCoordinator: GeoGarageOfflineCoordinator?,
    authService: GeoGarageAuthService,
    sessionService: GeoGarageSessionService,
    downloadService: GeoGarageDownloadService
  ) async -> Bool {
    guard isProtectedDataAvailable() else { return false }
    guard !isHydrating else { return false }

    isHydrating = true
    defer { isHydrating = false }

    // If the startup offline sync is still in flight and hydration is not already flagged, let it
    // finish so a packageSecret-only `errSecInteractionNotAllowed` deferral updates
    // `needsHydration` before we decide whether re-hydration is required.
    if !needsHydration, let pendingSync = geoGarageCoordinator?.syncTask {
      await pendingSync.value
    }

    let migrationStatus = await migrateKeychainIfProtectedDataAvailable()

    guard migrationStatus == .deferredForProtectedData
      || needsHydration
      || authService.isDeferredForProtectedData else {
      return false
    }

    Logger.system.info("Protected data available; re-hydrating deferred GeoGarage Keychain credentials.")

    let geoGarageStatus = await geoGarageCoordinator?.rehydrateAfterProtectedDataUnlock() ?? .hydrated

    let stillDeferred = migrationStatus == .deferredForProtectedData
      || geoGarageStatus == .deferredForProtectedData
    needsHydration = stillDeferred

    guard !stillDeferred else {
      Logger.system.warning("Protected data re-hydration still blocked by Keychain; keeping needsHydration = true.")
      return false
    }

    sessionService.refreshLayersIfAuthenticated()
    geoGarageCoordinator?.schedulePackageSecretRestore()
    await downloadService.resumePendingDownloadIfNeeded()
    return true
  }
}

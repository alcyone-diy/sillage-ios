//
//  ProtectedDataHydrationCoordinatorTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Security
import Testing
@testable import Sillage

@MainActor
@Suite("ProtectedDataHydrationCoordinator")
struct ProtectedDataHydrationCoordinatorTests {

  @Test("Migration skips while protected data is unavailable and keeps marker unset")
  func migrationSkipsWhileLocked() async {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ProtectedDataHydration")
    defer { isolatedDefaults.tearDown() }
    let keychain = MockKeychainManager()
    let coordinator = ProtectedDataHydrationCoordinator(
      keychainManager: keychain,
      userDefaults: isolatedDefaults.defaults,
      isProtectedDataAvailable: { false }
    )

    let status = await coordinator.migrateKeychainIfProtectedDataAvailable()

    #expect(status == .hydrated)
    #expect(!coordinator.canAccessProtectedData)
    #expect(keychain.migrationCalls.isEmpty)
    #expect(!isolatedDefaults.defaults.bool(forKey: ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey))
  }

  @Test("Migration runs once when unlocked and becomes an idempotent no-op afterwards")
  func migrationRunsOnceAndSetsMarker() async {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ProtectedDataHydration")
    defer { isolatedDefaults.tearDown() }
    let keychain = MockKeychainManager()
    let coordinator = ProtectedDataHydrationCoordinator(
      keychainManager: keychain,
      userDefaults: isolatedDefaults.defaults,
      isProtectedDataAvailable: { true }
    )

    let firstStatus = await coordinator.migrateKeychainIfProtectedDataAvailable()
    let secondStatus = await coordinator.migrateKeychainIfProtectedDataAvailable()

    #expect(firstStatus == .hydrated)
    #expect(secondStatus == .hydrated)
    #expect(keychain.migrationCalls == [GeoGarageKeychainKeys.allAccounts])
    #expect(isolatedDefaults.defaults.bool(forKey: ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey))
  }

  @Test("Migration defers on errSecInteractionNotAllowed without marking completion and retries once unlocked")
  func migrationDefersOnInteractionNotAllowedThenSucceeds() async {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ProtectedDataHydration")
    defer { isolatedDefaults.tearDown() }
    let keychain = MockKeychainManager()
    keychain.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))
    let coordinator = ProtectedDataHydrationCoordinator(
      keychainManager: keychain,
      userDefaults: isolatedDefaults.defaults,
      isProtectedDataAvailable: { true }
    )

    let deferredStatus = await coordinator.migrateKeychainIfProtectedDataAvailable()
    #expect(deferredStatus == .deferredForProtectedData)
    #expect(!isolatedDefaults.defaults.bool(forKey: ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey))

    keychain.setStubbedError(nil)
    let retriedStatus = await coordinator.migrateKeychainIfProtectedDataAvailable()
    #expect(retriedStatus == .hydrated)
    #expect(keychain.migrationCalls == [GeoGarageKeychainKeys.allAccounts])
    #expect(isolatedDefaults.defaults.bool(forKey: ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey))
  }

  @Test("Permanent non-BFU Keychain error does not trigger protected-data deferral loop")
  func migrationHandlesPermanentErrorWithoutDeferral() async {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ProtectedDataHydration")
    defer { isolatedDefaults.tearDown() }
    let keychain = MockKeychainManager()
    keychain.setStubbedError(.decodingFailed)
    let coordinator = ProtectedDataHydrationCoordinator(
      keychainManager: keychain,
      userDefaults: isolatedDefaults.defaults,
      isProtectedDataAvailable: { true }
    )

    let status = await coordinator.migrateKeychainIfProtectedDataAvailable()
    #expect(status == .hydrated)
    #expect(!isolatedDefaults.defaults.bool(forKey: ProtectedDataHydrationCoordinator.keychainAccessibilityMigratedDefaultsKey))
  }

  @Test("Bootstrap hydration state tracks any deferred credential source without overwriting prior flags")
  func bootstrapHydrationStateTracksDeferrals() {
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ProtectedDataHydration")
    defer { isolatedDefaults.tearDown() }
    let coordinator = ProtectedDataHydrationCoordinator(
      keychainManager: MockKeychainManager(),
      userDefaults: isolatedDefaults.defaults,
      isProtectedDataAvailable: { true }
    )

    coordinator.recordBootstrapHydrationState(
      migrationStatus: .hydrated,
      isAuthDeferredForProtectedData: false,
      customerIDStatus: .hydrated
    )
    #expect(!coordinator.needsHydration)

    coordinator.recordBootstrapHydrationState(
      migrationStatus: .hydrated,
      isAuthDeferredForProtectedData: false,
      customerIDStatus: .deferredForProtectedData
    )
    #expect(coordinator.needsHydration)

    // Subsequent hydration recording within the same boot pass must not clear a prior deferral.
    coordinator.recordBootstrapHydrationState(
      migrationStatus: .hydrated,
      isAuthDeferredForProtectedData: false,
      customerIDStatus: .hydrated
    )
    #expect(coordinator.needsHydration)

    // Starting a new bootstrap pass resets prior deferral state cleanly.
    coordinator.resetForBootstrap()
    #expect(!coordinator.needsHydration)

    // An explicit `markHydrationRequired()` before `recordBootstrapHydrationState` is preserved.
    coordinator.markHydrationRequired()
    coordinator.recordBootstrapHydrationState(
      migrationStatus: .hydrated,
      isAuthDeferredForProtectedData: false,
      customerIDStatus: .hydrated
    )
    #expect(coordinator.needsHydration)
  }
}

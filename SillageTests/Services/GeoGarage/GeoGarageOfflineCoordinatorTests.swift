//
//  GeoGarageOfflineCoordinatorTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os
import Security
import SQLCipher
import Testing
@testable import Sillage

@Suite("GeoGarageOfflineCoordinator", .serialized)
@MainActor
struct GeoGarageOfflineCoordinatorTests {

  private final class SpyOfflineTileProvider: GeoGarageOfflineTileProviderProtocol, @unchecked Sendable {
    struct ReloadCall: Sendable, Equatable {
      let downloadIDs: [UUID]
      let sharedSecret: String
      let customerID: String
    }

    private let state = OSAllocatedUnfairLock<(
      reloads: [ReloadCall],
      closeCount: Int,
      completeInitialSyncCount: Int
    )>(
      initialState: (reloads: [], closeCount: 0, completeInitialSyncCount: 0)
    )

    var reloads: [ReloadCall] {
      state.withLock { $0.reloads }
    }

    var closeCount: Int {
      state.withLock { $0.closeCount }
    }

    var completeInitialSyncCount: Int {
      state.withLock { $0.completeInitialSyncCount }
    }

    func completeInitialSync() {
      state.withLock { $0.completeInitialSyncCount += 1 }
    }

    func hasPackages(forLayerID layerID: String) async -> Bool {
      false
    }

    func coversTile(layerID: String, z: Int, x: Int, y: Int) async -> Bool {
      false
    }

    func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data? {
      nil
    }

    func reloadDownloads(
      _ downloads: [OfflineChartDownload],
      sharedSecret: String,
      customerID: String
    ) async {
      let call = ReloadCall(
        downloadIDs: downloads.map(\.id),
        sharedSecret: sharedSecret,
        customerID: customerID
      )
      state.withLock { $0.reloads.append(call) }
    }

    func close() async {
      state.withLock { $0.closeCount += 1 }
    }
  }

  private struct Fixture {
    let coordinator: GeoGarageOfflineCoordinator
    let authService: GeoGarageAuthService
    let downloadRepository: GeoGarageDownloadRepository
    let tileProvider: SpyOfflineTileProvider
    let preferencesService: PreferencesService
    let partnerSecretService: MockGeoGaragePartnerSecretService
    let keychainManager: MockKeychainManager
    let isolatedDefaults: IsolatedUserDefaults
    let warningCount: OSAllocatedUnfairLock<Int>
    let readersOpenedCount: OSAllocatedUnfairLock<Int>
    let hydrationRequiredCount: OSAllocatedUnfairLock<Int>
  }

  private func makeFixture() throws -> Fixture {
    MockURLProtocol.reset()
    installPortalHandler()

    let databaseManager = try DatabaseManager.inMemory()
    let keychain = MockKeychainManager()
    let isolatedDefaults = IsolatedUserDefaults(prefix: "GeoGarageOfflineCoordinatorTests")
    let preferences = PreferencesService(defaults: isolatedDefaults.defaults, keychainManager: keychain)
    preferences.clearAll()

    let layerRepository = GeoGarageLayerRepository(databaseManager: databaseManager)
    let downloadRepository = GeoGarageDownloadRepository(databaseManager: databaseManager)
    let authSession = MockURLProtocol.makeMockSession()
    let authService = GeoGarageAuthService(
      preferencesService: preferences,
      layerRepository: layerRepository,
      keychainManager: keychain,
      session: authSession,
      configuration: .fromBundle()
    )
    let tileProvider = SpyOfflineTileProvider()
    let partnerSecretService = MockGeoGaragePartnerSecretService()

    let warningCount = OSAllocatedUnfairLock<Int>(initialState: 0)
    let readersOpenedCount = OSAllocatedUnfairLock<Int>(initialState: 0)
    let hydrationRequiredCount = OSAllocatedUnfairLock<Int>(initialState: 0)

    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: tileProvider,
      preferencesService: preferences,
      partnerSecretService: partnerSecretService,
      keychainManager: keychain,
      onPackageSecretWarning: {
        warningCount.withLock { $0 += 1 }
      },
      onOfflineReadersOpened: {
        readersOpenedCount.withLock { $0 += 1 }
      },
      onProtectedDataHydrationRequired: {
        hydrationRequiredCount.withLock { $0 += 1 }
      }
    )

    return Fixture(
      coordinator: coordinator,
      authService: authService,
      downloadRepository: downloadRepository,
      tileProvider: tileProvider,
      preferencesService: preferences,
      partnerSecretService: partnerSecretService,
      keychainManager: keychain,
      isolatedDefaults: isolatedDefaults,
      warningCount: warningCount,
      readersOpenedCount: readersOpenedCount,
      hydrationRequiredCount: hydrationRequiredCount
    )
  }

  private func installPortalHandler(tokenStatus: Int = 403, tokenBody: String = "") {
    MockURLProtocol.setHandler { request in
      let url = request.url ?? URL(fileURLWithPath: "/")
      let isTokenEndpoint = request.url?.path == "/o/token"
      let status = isTokenEndpoint ? tokenStatus : 403
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
      return (response, isTokenEndpoint ? Data(tokenBody.utf8) : Data())
    }
  }

  private func makeSampleDownload(id: UUID = UUID()) -> OfflineChartDownload {
    OfflineChartDownload(
      id: id,
      layerID: "shom",
      layerName: "SHOM",
      downloadDate: Date(),
      relativePath: "Charts/test_\(id.uuidString).mbtiles",
      md5: "abc123",
      zoomMax: 12,
      boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))"
    )
  }

  private func waitUntil(
    timeout: Duration = TestWait.safetyTimeout,
    condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline {
        return false
      }
      await Task.yield()
      try? await Task.sleep(for: .milliseconds(5))
    }
    return true
  }

  @Test("Reactive sync reloads offline tile provider on downloads and customerID changes")
  func reactiveSyncOnDownloadsAndCustomerIDChanges() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "shared-secret", for: GeoGaragePartnerSecretService.keychainAccount)
    fixture.preferencesService.geoGarageCustomerID = "cus_initial"

    fixture.coordinator.start()
    // Calling start() a second time must remain idempotent.
    fixture.coordinator.start()

    let download = makeSampleDownload()
    try await fixture.downloadRepository.save(download)

    let reloadedAfterDownload = await waitUntil {
      fixture.tileProvider.reloads.last == .init(
        downloadIDs: [download.id],
        sharedSecret: "shared-secret",
        customerID: "cus_initial"
      )
    }
    #expect(reloadedAfterDownload)

    fixture.preferencesService.geoGarageCustomerID = "cus_updated"
    let reloadedAfterCustomerID = await waitUntil {
      fixture.tileProvider.reloads.last == .init(
        downloadIDs: [download.id],
        sharedSecret: "shared-secret",
        customerID: "cus_updated"
      )
    }
    #expect(reloadedAfterCustomerID)

    fixture.preferencesService.geoGarageCustomerID = nil
    let closedAfterClear = await waitUntil {
      fixture.tileProvider.closeCount >= 1
    }
    #expect(closedAfterClear)
  }

  @Test("restorePackageSecretIfMissing succeeds directly and opens offline readers")
  func restorePackageSecretDirectSuccess() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "valid-access-token", for: GeoGarageKeychainKeys.accessToken)
    await fixture.authService.bootstrap()
    #expect(fixture.authService.isGeoGarageAuthenticated == true)

    fixture.partnerSecretService.secrets = GeoGaragePartnerSecrets(
      clientID: "client-1",
      customerID: "cus_restored",
      packageSecret: "restored-secret",
      teaSecret: ""
    )

    await fixture.coordinator.restorePackageSecretIfMissing()

    #expect(fixture.partnerSecretService.receivedAccessTokens == ["valid-access-token"])
    #expect(fixture.preferencesService.geoGarageCustomerID == "cus_restored")
    #expect(fixture.readersOpenedCount.withLock { $0 } == 1)
    #expect(fixture.warningCount.withLock { $0 } == 0)
    #expect(fixture.tileProvider.reloads.last == .init(
      downloadIDs: [],
      sharedSecret: "restored-secret",
      customerID: "cus_restored"
    ))
  }

  @Test("restorePackageSecretIfMissing refreshes token on 401 and retries successfully")
  func restorePackageSecretRefreshesOn401ThenRetries() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "expired-access-token", for: GeoGarageKeychainKeys.accessToken)
    try await fixture.keychainManager.save(token: "valid-refresh-token", for: GeoGarageKeychainKeys.refreshToken)
    await fixture.authService.bootstrap()

    installPortalHandler(
      tokenStatus: 200,
      tokenBody: #"{"access_token":"fresh-access-token","token_type":"Bearer","expires_in":3600,"refresh_token":"fresh-refresh-token","scope":"read"}"#
    )
    fixture.partnerSecretService.results = [
      .failure(.unauthorized),
      .success(GeoGaragePartnerSecrets(
        clientID: "client-1",
        customerID: "cus_after_refresh",
        packageSecret: "secret-after-refresh",
        teaSecret: ""
      ))
    ]

    await fixture.coordinator.restorePackageSecretIfMissing()

    #expect(fixture.partnerSecretService.receivedAccessTokens == ["expired-access-token", "fresh-access-token"])
    #expect(fixture.preferencesService.geoGarageCustomerID == "cus_after_refresh")
    #expect(fixture.readersOpenedCount.withLock { $0 } == 1)
    #expect(fixture.warningCount.withLock { $0 } == 0)
    #expect(fixture.tileProvider.reloads.last == .init(
      downloadIDs: [],
      sharedSecret: "secret-after-refresh",
      customerID: "cus_after_refresh"
    ))
  }

  @Test("restorePackageSecretIfMissing triggers onPackageSecretWarning on non-network failure")
  func restorePackageSecretFailureTriggersWarning() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "valid-access-token", for: GeoGarageKeychainKeys.accessToken)
    await fixture.authService.bootstrap()
    fixture.partnerSecretService.errorToThrow = .noProfile

    await fixture.coordinator.restorePackageSecretIfMissing()

    #expect(fixture.warningCount.withLock { $0 } == 1)
    #expect(fixture.readersOpenedCount.withLock { $0 } == 0)
    #expect(fixture.tileProvider.reloads.isEmpty)
  }

  @Test("rehydrateAfterProtectedDataUnlock defers while Keychain is locked and hydrates once unlocked")
  func rehydrateAfterProtectedDataUnlockBFUFlow() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "bfu-access-token", for: GeoGarageKeychainKeys.accessToken)
    try await fixture.keychainManager.save(token: "bfu-secret", for: GeoGaragePartnerSecretService.keychainAccount)
    try await fixture.keychainManager.save(token: "cus_bfu", for: GeoGarageKeychainKeys.customerID)

    // Simulate Before-First-Unlock Keychain lock.
    fixture.keychainManager.setStubbedError(.unexpectedStatus(errSecInteractionNotAllowed))

    let lockedStatus = await fixture.coordinator.rehydrateAfterProtectedDataUnlock()
    #expect(lockedStatus == .deferredForProtectedData)
    #expect(fixture.tileProvider.closeCount == 0)
    #expect(fixture.tileProvider.reloads.isEmpty)

    // Unlock protected data and re-hydrate.
    fixture.keychainManager.setStubbedError(nil)

    let unlockedStatus = await fixture.coordinator.rehydrateAfterProtectedDataUnlock()
    #expect(unlockedStatus == .hydrated)
    #expect(fixture.authService.isGeoGarageAuthenticated == true)
    #expect(fixture.preferencesService.geoGarageCustomerID == "cus_bfu")
    #expect(fixture.tileProvider.reloads.last == .init(
      downloadIDs: [],
      sharedSecret: "bfu-secret",
      customerID: "cus_bfu"
    ))
  }

  private final class SuspendingPartnerSecretService: GeoGaragePartnerSecretServiceProtocol, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(started: Bool, continuation: CheckedContinuation<Void, Never>?)>(
      initialState: (started: false, continuation: nil)
    )

    var hasStartedRefresh: Bool {
      state.withLock { $0.started }
    }

    func resumeRefresh() {
      let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
        let cont = state.continuation
        state.continuation = nil
        return cont
      }
      continuation?.resume()
    }

    func refresh(accessToken: String) async throws -> GeoGaragePartnerSecrets {
      await withCheckedContinuation { continuation in
        state.withLock {
          $0.started = true
          $0.continuation = continuation
        }
      }
      if Task.isCancelled {
        throw PartnerSecretError.cancelled
      }
      return GeoGaragePartnerSecrets(
        clientID: "client-1",
        customerID: "cus_from_suspended_restore",
        packageSecret: "secret_from_suspended_restore",
        teaSecret: ""
      )
    }
  }

  @Test("rehydrateAfterProtectedDataUnlock cancels in-flight restore task and avoids duplicate reload")
  func rehydrateCancelsInFlightRestoreAndAvoidsDuplicateReload() async throws {
    MockURLProtocol.reset()
    installPortalHandler()

    let databaseManager = try DatabaseManager.inMemory()
    let keychain = MockKeychainManager()
    let isolatedDefaults = IsolatedUserDefaults(prefix: "GeoGarageOfflineCoordinatorRehydrateRace")
    let preferences = PreferencesService(defaults: isolatedDefaults.defaults, keychainManager: keychain)
    preferences.clearAll()

    let layerRepository = GeoGarageLayerRepository(databaseManager: databaseManager)
    let downloadRepository = GeoGarageDownloadRepository(databaseManager: databaseManager)
    let authService = GeoGarageAuthService(
      preferencesService: preferences,
      layerRepository: layerRepository,
      keychainManager: keychain,
      session: MockURLProtocol.makeMockSession(),
      configuration: .fromBundle()
    )
    let tileProvider = SpyOfflineTileProvider()
    let suspendingSecretService = SuspendingPartnerSecretService()

    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: tileProvider,
      preferencesService: preferences,
      partnerSecretService: suspendingSecretService,
      keychainManager: keychain,
      onPackageSecretWarning: {},
      onOfflineReadersOpened: {}
    )
    defer {
      suspendingSecretService.resumeRefresh()
      coordinator.stop()
      isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    // Start active stream observations so `loadGeoGarageCustomerID()` emits onto an active listener.
    coordinator.start()

    // Seed access token with missing secret/customerID so `schedulePackageSecretRestore()` enters `refresh`.
    try await keychain.save(token: "valid-access-token", for: GeoGarageKeychainKeys.accessToken)
    await authService.bootstrap()

    coordinator.schedulePackageSecretRestore()
    let inFlightRestoreTask = try #require(coordinator.packageSecretRestoreTask)
    let enteredRefresh = await waitUntil { suspendingSecretService.hasStartedRefresh }
    #expect(enteredRefresh)

    // Populate Keychain credentials before protected-data rehydration runs.
    try await keychain.save(token: "rehydrated-secret", for: GeoGaragePartnerSecretService.keychainAccount)
    try await keychain.save(token: "cus_rehydrated", for: GeoGarageKeychainKeys.customerID)

    let status = await coordinator.rehydrateAfterProtectedDataUnlock()
    #expect(status == .hydrated)
    #expect(inFlightRestoreTask.isCancelled == true)
    #expect(coordinator.packageSecretRestoreTask == nil)

    // Unblock the cancelled refresh and allow any stray tasks to drain.
    suspendingSecretService.resumeRefresh()
    await inFlightRestoreTask.value
    try? await Task.sleep(for: .milliseconds(50))

    // Exactly one reload must have occurred (no concurrent duplicate from `geoGarageCustomerIDDidChangeStream`
    // and no late reload from the cancelled restore task).
    #expect(tileProvider.reloads == [
      .init(downloadIDs: [], sharedSecret: "rehydrated-secret", customerID: "cus_rehydrated")
    ])
  }

  @Test("stop() cancels observation streams and resets TileProxyURLProtocol when configured")
  func stopCancelsObservation() async throws {
    let fixture = try makeFixture()
    defer {
      TileProxyURLProtocol.resetForTesting()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "shared-secret", for: GeoGaragePartnerSecretService.keychainAccount)
    fixture.preferencesService.geoGarageCustomerID = "cus_active"

    let proxyManager = TileProxyManager(
      keychainManager: fixture.keychainManager,
      configuration: .fromBundle()
    )
    fixture.coordinator.configureTileProxy(tileProxyManager: proxyManager)
    #expect(TileProxyURLProtocol.offlineTileProvider != nil)
    #expect(TileProxyURLProtocol.onAuthenticationFailure != nil)

    fixture.coordinator.start()
    fixture.coordinator.stop()

    #expect(TileProxyURLProtocol.offlineTileProvider == nil)
    #expect(TileProxyURLProtocol.tileProxyManager == nil)
    #expect(TileProxyURLProtocol.keychainManager == nil)
    #expect(TileProxyURLProtocol.onAuthenticationFailure == nil)

    let download = makeSampleDownload()
    try await fixture.downloadRepository.save(download)
    fixture.preferencesService.geoGarageCustomerID = "cus_after_stop"

    try? await Task.sleep(for: .milliseconds(50))
    #expect(fixture.tileProvider.reloads.isEmpty)
    #expect(fixture.tileProvider.closeCount == 0)
  }

  @Test("Metadata-only download updates do not trigger reloadDownloads, while reader/coverage identity changes do")
  func metadataOnlyUpdatesSkipReload() async throws {
    let fixture = try makeFixture()
    defer {
      fixture.coordinator.stop()
      fixture.isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    try await fixture.keychainManager.save(token: "shared-secret", for: GeoGaragePartnerSecretService.keychainAccount)
    fixture.preferencesService.geoGarageCustomerID = "cus_meta"

    let initial = makeSampleDownload()
    try await fixture.downloadRepository.save(initial)
    await fixture.coordinator.syncOfflineTileProvider()
    #expect(fixture.tileProvider.reloads.count == 1)

    fixture.coordinator.start()

    // Renaming customName, updating fileSize, or toggling requiresV3Compatibility must NOT reload readers.
    try await fixture.downloadRepository.save(initial.updatingCustomName("Bretagne Sud"))
    try await fixture.downloadRepository.save(
      initial
        .updatingCustomName("Bretagne Sud")
        .updatingFileSize(Measurement(value: 4_096, unit: .bytes))
    )
    try await fixture.downloadRepository.save(
      initial
        .updatingCustomName("Bretagne Sud")
        .updatingRequiresV3Compatibility(true)
    )
    try? await Task.sleep(for: .milliseconds(60))
    #expect(fixture.tileProvider.reloads.count == 1)

    // Changing md5 at the same (id, layerID, relativePath) MUST trigger a reload (in-place replacement).
    let replacedArchive = OfflineChartDownload(
      id: initial.id,
      layerID: initial.layerID,
      layerName: initial.layerName,
      downloadDate: initial.downloadDate,
      relativePath: initial.relativePath,
      md5: "new_md5_after_redownload",
      zoomMax: initial.zoomMax,
      boundsWKT: initial.boundsWKT,
      fileSize: initial.fileSize,
      customName: "Bretagne Sud",
      requiresV3Compatibility: true
    )
    try await fixture.downloadRepository.save(replacedArchive)
    let reloadedAfterMD5Change = await waitUntil {
      fixture.tileProvider.reloads.count == 2
    }
    #expect(reloadedAfterMD5Change)

    // Changing relativePath MUST trigger a reload.
    let movedPath = OfflineChartDownload(
      id: replacedArchive.id,
      layerID: replacedArchive.layerID,
      layerName: replacedArchive.layerName,
      downloadDate: replacedArchive.downloadDate,
      relativePath: "Charts/moved_\(replacedArchive.id.uuidString).mbtiles",
      md5: replacedArchive.md5,
      zoomMax: replacedArchive.zoomMax,
      boundsWKT: replacedArchive.boundsWKT,
      fileSize: replacedArchive.fileSize,
      customName: "Bretagne Sud",
      requiresV3Compatibility: true
    )
    try await fixture.downloadRepository.save(movedPath)
    let reloadedAfterPathChange = await waitUntil {
      fixture.tileProvider.reloads.count == 3
    }
    #expect(reloadedAfterPathChange)

    // Changing layerID MUST trigger a reload.
    let movedLayer = OfflineChartDownload(
      id: movedPath.id,
      layerID: "ukho",
      layerName: movedPath.layerName,
      downloadDate: movedPath.downloadDate,
      relativePath: movedPath.relativePath,
      md5: movedPath.md5,
      zoomMax: movedPath.zoomMax,
      boundsWKT: movedPath.boundsWKT,
      fileSize: movedPath.fileSize,
      customName: movedPath.customName,
      requiresV3Compatibility: movedPath.requiresV3Compatibility
    )
    try await fixture.downloadRepository.save(movedLayer)
    let reloadedAfterLayerChange = await waitUntil {
      fixture.tileProvider.reloads.count == 4
    }
    #expect(reloadedAfterLayerChange)

    // Changing zoomMax or boundsWKT (even with identical md5 and relativePath) MUST trigger a reload
    // so `coversTile` immediately reflects updated geographic/zoom coverage.
    let updatedZoomMax = OfflineChartDownload(
      id: movedLayer.id,
      layerID: movedLayer.layerID,
      layerName: movedLayer.layerName,
      downloadDate: movedLayer.downloadDate,
      relativePath: movedLayer.relativePath,
      md5: movedLayer.md5,
      zoomMax: movedLayer.zoomMax + 1,
      boundsWKT: movedLayer.boundsWKT,
      fileSize: movedLayer.fileSize,
      customName: movedLayer.customName,
      requiresV3Compatibility: movedLayer.requiresV3Compatibility
    )
    try await fixture.downloadRepository.save(updatedZoomMax)
    let reloadedAfterZoomMaxChange = await waitUntil {
      fixture.tileProvider.reloads.count == 5
    }
    #expect(reloadedAfterZoomMaxChange)

    let updatedBoundsWKT = OfflineChartDownload(
      id: updatedZoomMax.id,
      layerID: updatedZoomMax.layerID,
      layerName: updatedZoomMax.layerName,
      downloadDate: updatedZoomMax.downloadDate,
      relativePath: updatedZoomMax.relativePath,
      md5: updatedZoomMax.md5,
      zoomMax: updatedZoomMax.zoomMax,
      boundsWKT: "POLYGON((-4.0 47.0, -3.0 47.0, -3.0 48.0, -4.0 48.0, -4.0 47.0))",
      fileSize: updatedZoomMax.fileSize,
      customName: updatedZoomMax.customName,
      requiresV3Compatibility: updatedZoomMax.requiresV3Compatibility
    )
    try await fixture.downloadRepository.save(updatedBoundsWKT)
    let reloadedAfterBoundsChange = await waitUntil {
      fixture.tileProvider.reloads.count == 6
    }
    #expect(reloadedAfterBoundsChange)

    // Deleting the download MUST trigger a reload.
    try await fixture.downloadRepository.delete(id: updatedBoundsWKT.id)
    let reloadedAfterDelete = await waitUntil {
      fixture.tileProvider.reloads.count == 7 && fixture.tileProvider.reloads.last?.downloadIDs == []
    }
    #expect(reloadedAfterDelete)
  }

  @Test("Batched V3 compatibility reconciliation persists in one write without triggering a reload loop")
  func batchedV3ReconciliationAvoidsReloadLoop() async throws {
    MockURLProtocol.reset()
    installPortalHandler()

    let databaseManager = try DatabaseManager.inMemory()
    let keychain = MockKeychainManager()
    let isolatedDefaults = IsolatedUserDefaults(prefix: "GeoGarageOfflineCoordinatorBatchV3")
    let preferences = PreferencesService(defaults: isolatedDefaults.defaults, keychainManager: keychain)
    preferences.clearAll()

    let layerRepository = GeoGarageLayerRepository(databaseManager: databaseManager)
    let downloadRepository = GeoGarageDownloadRepository(databaseManager: databaseManager)
    let authService = GeoGarageAuthService(
      preferencesService: preferences,
      layerRepository: layerRepository,
      keychainManager: keychain,
      session: MockURLProtocol.makeMockSession(),
      configuration: .fromBundle()
    )

    let secret = "batch_reconcile_secret"
    let customerID = "cus_batch_reconcile"
    try await keychain.save(token: secret, for: GeoGaragePartnerSecretService.keychainAccount)
    preferences.geoGarageCustomerID = customerID

    // Create two genuine SQLCipher v3 MBTiles files in a temporary Application Support subdirectory.
    let appSupportDir = try #require(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
    let subdirName = "TestBatchV3_\(UUID().uuidString)"
    let tempDir = appSupportDir.appendingPathComponent(subdirName, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: tempDir)
      isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }

    let encryptionKey = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: secret, customerID: customerID)
    func writeV3MBTiles(name: String) {
      let url = tempDir.appendingPathComponent(name)
      var db: OpaquePointer?
      #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
      guard let openDB = db else {
        Issue.record("Failed to create test SQLCipher v3 database \(name)")
        return
      }
      defer { sqlite3_close_v2(openDB) }
      let keyData = Data(encryptionKey.utf8)
      let rc = keyData.withUnsafeBytes { raw in
        sqlite3_key(openDB, raw.baseAddress, Int32(keyData.count))
      }
      #expect(rc == SQLITE_OK)
      #expect(sqlite3_exec(openDB, "PRAGMA cipher_compatibility = 3;", nil, nil, nil) == SQLITE_OK)
      let createSQL = """
      CREATE TABLE metadata (name text, value text);
      CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
      """
      #expect(sqlite3_exec(openDB, createSQL, nil, nil, nil) == SQLITE_OK)
    }

    writeV3MBTiles(name: "pack_a.mbtiles")
    writeV3MBTiles(name: "pack_b.mbtiles")

    let downloadA = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM A",
      downloadDate: Date(timeIntervalSince1970: 1_000),
      relativePath: "\(subdirName)/pack_a.mbtiles",
      md5: "md5_a",
      zoomMax: 12,
      boundsWKT: "POLYGON((0 0, 0 1, 1 1, 1 0, 0 0))",
      requiresV3Compatibility: false
    )
    let downloadB = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM B",
      downloadDate: Date(timeIntervalSince1970: 2_000),
      relativePath: "\(subdirName)/pack_b.mbtiles",
      md5: "md5_b",
      zoomMax: 12,
      boundsWKT: "POLYGON((1 0, 1 1, 2 1, 2 0, 1 0))",
      requiresV3Compatibility: false
    )
    try await downloadRepository.save([downloadA, downloadB])

    // Wrap the real provider so we can count reloadDownloads invocations accurately.
    final class CountingProviderProxy: GeoGarageOfflineTileProviderProtocol, @unchecked Sendable {
      let inner: GeoGarageOfflineTileProvider
      let reloadCount = OSAllocatedUnfairLock<Int>(initialState: 0)

      init(inner: GeoGarageOfflineTileProvider) {
        self.inner = inner
      }

      func hasPackages(forLayerID layerID: String) async -> Bool {
        await inner.hasPackages(forLayerID: layerID)
      }

      func coversTile(layerID: String, z: Int, x: Int, y: Int) async -> Bool {
        await inner.coversTile(layerID: layerID, z: z, x: x, y: y)
      }

      func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data? {
        await inner.tile(layerID: layerID, z: z, x: x, y: y)
      }

      func reloadDownloads(
        _ downloads: [OfflineChartDownload],
        sharedSecret: String,
        customerID: String
      ) async {
        reloadCount.withLock { $0 += 1 }
        await inner.reloadDownloads(downloads, sharedSecret: sharedSecret, customerID: customerID)
      }

      func close() async {
        await inner.close()
      }
    }

    let realProvider = GeoGarageOfflineCoordinator.makeOfflineTileProvider(
      downloadRepository: downloadRepository
    )
    let countingProvider = CountingProviderProxy(inner: realProvider)
    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: countingProvider,
      preferencesService: preferences,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      keychainManager: keychain,
      onPackageSecretWarning: {},
      onOfflineReadersOpened: {}
    )
    defer { coordinator.stop() }

    // Count downloadsDidChangeStream emissions during reconciliation.
    let stream = downloadRepository.downloadsDidChangeStream
    let emissionTask = Task { @MainActor () -> Int in
      var count = 0
      for await _ in stream {
        count += 1
        if count >= 3 { break }
      }
      return count
    }

    // Start reactive observation BEFORE syncing to verify reconciliation does not bounce back.
    coordinator.start()
    await coordinator.syncOfflineTileProvider()

    // Lazy opening: neither archive has been opened yet, so requiresV3Compatibility stays false.
    #expect(countingProvider.reloadCount.withLock { $0 } == 1)
    #expect(downloadRepository.downloads.allSatisfy { $0.requiresV3Compatibility == false })

    // Triggering a tile lookup on "shom" lazily opens both archives and reconciles both to V3
    // without triggering any reload loop back into `reloadDownloads`.
    let missingTile = await countingProvider.tile(layerID: "shom", z: 10, x: 1, y: 1)
    #expect(missingTile == nil)

    let bothReconciled = await waitUntil {
      downloadRepository.downloads.allSatisfy { $0.requiresV3Compatibility == true }
    }
    #expect(bothReconciled)

    try? await Task.sleep(for: .milliseconds(80))
    emissionTask.cancel()
    let streamEmissions = await emissionTask.value

    #expect(countingProvider.reloadCount.withLock { $0 } == 1)
    #expect(streamEmissions == 2)
    #expect(downloadRepository.downloads.allSatisfy { $0.requiresV3Compatibility == true })

    await countingProvider.close()
  }

  private actor GatingSecretKeychainManager: KeychainManaging {
    private var tokens: [String: String]
    private var gateAccount: String?
    private var onEnter: AsyncStream<Void>.Continuation?
    private var releaseStream: AsyncStream<Void>?

    init(tokens: [String: String]) {
      self.tokens = tokens
    }

    func installGate(
      account: String,
      onEnter: AsyncStream<Void>.Continuation,
      releaseStream: AsyncStream<Void>
    ) {
      self.gateAccount = account
      self.onEnter = onEnter
      self.releaseStream = releaseStream
    }

    func save(token: String, for account: String) async throws(KeychainError) {
      tokens[account] = token
    }

    func retrieveToken(for account: String) async throws(KeychainError) -> String? {
      if account == gateAccount, let onEnter, let releaseStream {
        self.gateAccount = nil
        self.onEnter = nil
        self.releaseStream = nil
        onEnter.yield()
        onEnter.finish()
        var iterator = releaseStream.makeAsyncIterator()
        _ = await iterator.next()
      }
      return tokens[account]
    }

    func deleteToken(for account: String) async throws(KeychainError) {
      tokens.removeValue(forKey: account)
    }

    func migrateAccessibilityIfNeeded(for accounts: [String]) async throws(KeychainError) {}
  }

  @Test("Superseded scheduleInitialSync does not release initialSync gate until superseding sync or rehydration finishes")
  func supersededInitialSyncPreservesGateUntilActiveSyncCompletes() async throws {
    MockURLProtocol.reset()
    installPortalHandler()

    let databaseManager = try DatabaseManager.inMemory()
    let keychain = GatingSecretKeychainManager(tokens: [
      GeoGarageKeychainKeys.accessToken: "gate-access",
      GeoGarageKeychainKeys.customerID: "cus_gate",
      GeoGaragePartnerSecretService.keychainAccount: "gate-secret"
    ])
    let isolatedDefaults = IsolatedUserDefaults(prefix: "GeoGarageOfflineCoordinatorGateHandoff")
    let preferences = PreferencesService(defaults: isolatedDefaults.defaults, keychainManager: keychain)
    preferences.clearAll()
    preferences.geoGarageCustomerID = "cus_gate"

    let layerRepository = GeoGarageLayerRepository(databaseManager: databaseManager)
    let downloadRepository = GeoGarageDownloadRepository(databaseManager: databaseManager)
    let authService = GeoGarageAuthService(
      preferencesService: preferences,
      layerRepository: layerRepository,
      keychainManager: keychain,
      session: MockURLProtocol.makeMockSession(),
      configuration: .fromBundle()
    )
    let tileProvider = SpyOfflineTileProvider()
    let coordinator = GeoGarageOfflineCoordinator(
      authService: authService,
      downloadRepository: downloadRepository,
      offlineTileProvider: tileProvider,
      preferencesService: preferences,
      partnerSecretService: MockGeoGaragePartnerSecretService(),
      keychainManager: keychain,
      onPackageSecretWarning: {},
      onOfflineReadersOpened: {}
    )
    defer {
      coordinator.stop()
      isolatedDefaults.tearDown()
      MockURLProtocol.reset()
    }
    coordinator.start()

    // Case A: scheduleInitialSync is superseded by a reactive scheduleSync while reading Keychain.
    let (entered1Stream, entered1Cont) = AsyncStream<Void>.makeStream()
    let (release1Stream, release1Cont) = AsyncStream<Void>.makeStream()
    await keychain.installGate(
      account: GeoGaragePartnerSecretService.keychainAccount,
      onEnter: entered1Cont,
      releaseStream: release1Stream
    )
    defer { release1Cont.finish() }

    coordinator.scheduleInitialSync()
    let initialTask = try #require(coordinator.syncTask)
    var entered1Iter = entered1Stream.makeAsyncIterator()
    _ = await entered1Iter.next()

    // Gate the superseding reactive sync too so we can assert completeInitialSync stays 0 while it runs.
    let (entered2Stream, entered2Cont) = AsyncStream<Void>.makeStream()
    let (release2Stream, release2Cont) = AsyncStream<Void>.makeStream()
    await keychain.installGate(
      account: GeoGaragePartnerSecretService.keychainAccount,
      onEnter: entered2Cont,
      releaseStream: release2Stream
    )
    defer { release2Cont.finish() }

    // Trigger scheduleSync() via download save -> cancels initialTask.
    try await downloadRepository.save(makeSampleDownload())
    var entered2Iter = entered2Stream.makeAsyncIterator()
    _ = await entered2Iter.next()

    // Let the cancelled initialTask exit -> its defer must NOT release the gate yet.
    release1Cont.finish()
    await initialTask.value
    #expect(tileProvider.completeInitialSyncCount == 0)

    // Now let the superseding reactive sync finish -> its defer MUST release the gate once.
    release2Cont.finish()
    let completedAfterReactive = await waitUntil { tileProvider.completeInitialSyncCount == 1 }
    #expect(completedAfterReactive)

    // Case B: scheduleInitialSync is superseded by rehydrateAfterProtectedDataUnlock().
    let (entered3Stream, entered3Cont) = AsyncStream<Void>.makeStream()
    let (release3Stream, release3Cont) = AsyncStream<Void>.makeStream()
    await keychain.installGate(
      account: GeoGaragePartnerSecretService.keychainAccount,
      onEnter: entered3Cont,
      releaseStream: release3Stream
    )
    defer { release3Cont.finish() }

    coordinator.scheduleInitialSync()
    let initialTask2 = try #require(coordinator.syncTask)
    var entered3Iter = entered3Stream.makeAsyncIterator()
    _ = await entered3Iter.next()

    // Gate rehydration's own Keychain read so we can verify completeInitialSync stays 1 until rehydration finishes.
    let (enteredRehydrateStream, enteredRehydrateCont) = AsyncStream<Void>.makeStream()
    let (releaseRehydrateStream, releaseRehydrateCont) = AsyncStream<Void>.makeStream()
    await keychain.installGate(
      account: GeoGaragePartnerSecretService.keychainAccount,
      onEnter: enteredRehydrateCont,
      releaseStream: releaseRehydrateStream
    )
    defer { releaseRehydrateCont.finish() }

    let rehydrateTask = Task { @MainActor in
      await coordinator.rehydrateAfterProtectedDataUnlock()
    }
    var enteredRehydrateIter = enteredRehydrateStream.makeAsyncIterator()
    _ = await enteredRehydrateIter.next()

    release3Cont.finish()
    await initialTask2.value
    #expect(tileProvider.completeInitialSyncCount == 1)

    releaseRehydrateCont.finish()
    let status = await rehydrateTask.value
    #expect(status == .hydrated)
    #expect(tileProvider.completeInitialSyncCount == 2)
  }
}

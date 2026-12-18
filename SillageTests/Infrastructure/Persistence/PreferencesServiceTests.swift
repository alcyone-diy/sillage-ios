//
//  PreferencesServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Observation
import XCTest
@testable import Sillage

@MainActor
final class PreferencesServiceTests: XCTestCase {

  private var isolatedDefaults: IsolatedUserDefaults?

  override func setUp() async throws {
    try await super.setUp()
    isolatedDefaults = IsolatedUserDefaults(prefix: "PreferencesServiceTests")
  }

  override func tearDown() async throws {
    isolatedDefaults?.tearDown()
    isolatedDefaults = nil
    try await super.tearDown()
  }

  func testBarometerAlarmIsDisabledByDefault() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let service = PreferencesService(defaults: defaults)

    XCTAssertFalse(service.isBaroAlarmEnabled, "Barometer alarm should be disabled by default")
  }

  func testHUDEditOpenCount_DefaultsToZeroAndIncrementsCorrectly() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let service = PreferencesService(defaults: defaults)
    XCTAssertEqual(service.hudEditOpenCount, 0)

    service.hudEditOpenCount += 1
    XCTAssertEqual(service.hudEditOpenCount, 1)

    let reloadedService = PreferencesService(defaults: defaults)
    XCTAssertEqual(reloadedService.hudEditOpenCount, 1)
  }

  func testPendingCAASDownloads_persistenceRoundTrip() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let service = PreferencesService(defaults: defaults)
    XCTAssertTrue(service.pendingCAASDownloads.isEmpty)

    let packageID1 = UUID()
    let packageID2 = UUID()
    let createdAt = Date(timeIntervalSince1970: 1_737_900_000)
    let pending1 = PendingCAASDownload(
      id: packageID1,
      packageID: packageID1,
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-5 47, 0 47, 0 50, -5 50, -5 47))",
      zoomMax: 14,
      createdAt: createdAt,
      replacesChartID: UUID()
    )
    let pending2 = PendingCAASDownload(
      id: packageID2,
      packageID: packageID2,
      layerID: "ukho",
      layerName: "UKHO Solent",
      boundsWKT: "POLYGON((-2 50, 0 50, 0 51, -2 51, -2 50))",
      zoomMax: 12,
      createdAt: createdAt
    )

    service.pendingCAASDownloads = [pending1, pending2]
    XCTAssertEqual(service.pendingCAASDownloads.count, 2)
    XCTAssertEqual(service.pendingCAASDownloads[0], pending1)
    XCTAssertEqual(service.pendingCAASDownloads[1], pending2)

    // Reload from new instance
    let reloadedService = PreferencesService(defaults: defaults)
    XCTAssertEqual(reloadedService.pendingCAASDownloads.count, 2)
    XCTAssertEqual(reloadedService.pendingCAASDownloads[0], pending1)
    XCTAssertEqual(reloadedService.pendingCAASDownloads[1], pending2)

    // Clear value
    service.pendingCAASDownloads = []
    XCTAssertTrue(service.pendingCAASDownloads.isEmpty)

    let clearedService = PreferencesService(defaults: defaults)
    XCTAssertTrue(clearedService.pendingCAASDownloads.isEmpty)
  }

  func testPendingCAASDownload_updatingPackageID() {
    let initial = PendingCAASDownload(
      id: UUID(),
      packageID: nil,
      layerID: "shom",
      layerName: "SHOM",
      boundsWKT: "POLYGON((-5 47, 0 47, 0 50, -5 50, -5 47))",
      zoomMax: 14,
      customName: "My Chart",
      replacesChartID: UUID()
    )
    let newPackageID = UUID()
    let updated = initial.updating(packageID: newPackageID)

    XCTAssertEqual(updated.id, initial.id)
    XCTAssertEqual(updated.packageID, newPackageID)
    XCTAssertEqual(updated.layerID, initial.layerID)
    XCTAssertEqual(updated.layerName, initial.layerName)
    XCTAssertEqual(updated.boundsWKT, initial.boundsWKT)
    XCTAssertEqual(updated.zoomMax, initial.zoomMax)
    XCTAssertEqual(updated.createdAt, initial.createdAt)
    XCTAssertEqual(updated.customName, initial.customName)
    XCTAssertEqual(updated.replacesChartID, initial.replacesChartID)
  }

  func testClearAll_ResetsAllPreferencesToDefaults() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let service = PreferencesService(defaults: defaults)

    service.savedChartSource = "customSource"
    service.savedGeoGarageLayerID = "customLayer"
    service.saveCameraState(coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0), zoom: 12.0, direction: 90.0)
    service.savedTrackingMode = .courseUp
    service.gloveModeEnabled = true
    service.hasAcceptedDisclaimer = true
    service.isOpenSeaMapOverlayEnabled = true
    service.geoGarageCustomerID = "cust123"
    service.hudEditOpenCount = 5
    service.isBaroAlarmEnabled = true
    service.barometerOffset = Measurement(value: 2.5, unit: .hectopascals)
    service.pendingCAASDownloads = [
      PendingCAASDownload(layerID: "test", layerName: "Test", boundsWKT: "POLYGON(())", zoomMax: 10)
    ]

    service.clearAll()

    XCTAssertNil(service.savedChartSource)
    XCTAssertNil(service.savedGeoGarageLayerID)
    XCTAssertNil(service.loadCameraState())
    XCTAssertNil(service.savedTrackingMode)
    XCTAssertFalse(service.gloveModeEnabled)
    XCTAssertFalse(service.hasAcceptedDisclaimer)
    XCTAssertFalse(service.isOpenSeaMapOverlayEnabled)
    XCTAssertNil(service.geoGarageCustomerID)
    XCTAssertEqual(service.hudEditOpenCount, 0)
    XCTAssertFalse(service.isBaroAlarmEnabled)
    XCTAssertEqual(service.barometerOffset.value, 0.0)
    XCTAssertTrue(service.pendingCAASDownloads.isEmpty)

    let reloaded = PreferencesService(defaults: defaults)
    XCTAssertNil(reloaded.savedChartSource)
    XCTAssertNil(reloaded.savedGeoGarageLayerID)
    XCTAssertNil(reloaded.loadCameraState())
    XCTAssertNil(reloaded.savedTrackingMode)
    XCTAssertFalse(reloaded.gloveModeEnabled)
    XCTAssertFalse(reloaded.hasAcceptedDisclaimer)
    XCTAssertFalse(reloaded.isOpenSeaMapOverlayEnabled)
    XCTAssertNil(reloaded.geoGarageCustomerID)
    XCTAssertEqual(reloaded.hudEditOpenCount, 0)
    XCTAssertFalse(reloaded.isBaroAlarmEnabled)
    XCTAssertEqual(reloaded.barometerOffset.value, 0.0)
    XCTAssertTrue(reloaded.pendingCAASDownloads.isEmpty)
  }

  func testCustomerIDIsNotLoadedSynchronouslyInInitAndHydratesAsynchronously() async throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let mockKeychain = MockKeychainManager(initialTokens: [
      GeoGarageKeychainKeys.customerID: "cus_async_loaded"
    ])

    let service = PreferencesService(defaults: defaults, keychainManager: mockKeychain)
    XCTAssertNil(service.geoGarageCustomerID, "Init must not perform synchronous Keychain IPC")

    await service.loadGeoGarageCustomerID()
    XCTAssertEqual(service.geoGarageCustomerID, "cus_async_loaded")
    XCTAssertNil(defaults.string(forKey: "geogarage_customer_id"), "CustomerID must not be mirrored in UserDefaults")
  }

  func testCustomerIDSetterDoesNotWriteToUserDefaultsOrKeychain() async throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let mockKeychain = MockKeychainManager()
    let service = PreferencesService(defaults: defaults, keychainManager: mockKeychain)

    service.geoGarageCustomerID = "cus_memory_only"
    let initialCustomerID = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.customerID)
    XCTAssertNil(initialCustomerID)
    XCTAssertNil(defaults.string(forKey: "geogarage_customer_id"))

    try await mockKeychain.save(token: "cus_persisted_by_auth", for: GeoGarageKeychainKeys.customerID)
    service.geoGarageCustomerID = nil
    let persistedCustomerID = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.customerID)
    XCTAssertEqual(persistedCustomerID, "cus_persisted_by_auth")
    XCTAssertNil(defaults.string(forKey: "geogarage_customer_id"))
  }

  func testLoadGeoGarageCustomerIDHandlesKeychainErrorGracefully() async throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    defaults.set("cus_legacy_preserved", forKey: "geogarage_customer_id")
    let mockKeychain = MockKeychainManager()
    let service = PreferencesService(defaults: defaults, keychainManager: mockKeychain)
    service.geoGarageCustomerID = "cus_existing"
    mockKeychain.setStubbedError(.unexpectedStatus(-25308))

    let status = await service.loadGeoGarageCustomerID()
    XCTAssertEqual(status, .deferredForProtectedData)
    XCTAssertEqual(service.geoGarageCustomerID, "cus_existing", "Existing in-memory value should remain intact when Keychain read fails")
    XCTAssertEqual(defaults.string(forKey: "geogarage_customer_id"), "cus_legacy_preserved", "Legacy UserDefaults key must not be deleted while Keychain is locked")

    // Permanent non-BFU Keychain error must return `.hydrated` so foreground transitions do not loop forever
    mockKeychain.setStubbedError(.decodingFailed)
    let nonBFUStatus = await service.loadGeoGarageCustomerID()
    XCTAssertEqual(nonBFUStatus, .hydrated)
  }

  func testLoadGeoGarageCustomerIDMigratesLegacyUserDefaultsOneShot() async throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    defaults.set("cus_legacy_defaults", forKey: "geogarage_customer_id")
    let mockKeychain = MockKeychainManager()

    let service = PreferencesService(defaults: defaults, keychainManager: mockKeychain)
    XCTAssertNil(service.geoGarageCustomerID, "Init must not read legacy customerID synchronously")

    await service.loadGeoGarageCustomerID()

    XCTAssertEqual(service.geoGarageCustomerID, "cus_legacy_defaults")
    let migratedToken = try await mockKeychain.retrieveToken(for: GeoGarageKeychainKeys.customerID)
    XCTAssertEqual(migratedToken, "cus_legacy_defaults")
    XCTAssertNil(defaults.string(forKey: "geogarage_customer_id"), "Legacy UserDefaults key must be removed after migration")
  }

  func testPendingCAASDownloads_encodingFailurePreservesExistingUserDefaultsData() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    enum StubEncodingError: Error { case failed }

    let initialPending = PendingCAASDownload(
      layerID: "shom",
      layerName: "SHOM France",
      boundsWKT: "POLYGON((-5 47, 0 47, 0 50, -5 50, -5 47))",
      zoomMax: 14
    )
    let seedService = PreferencesService(defaults: defaults)
    seedService.pendingCAASDownloads = [initialPending]
    let savedDataBeforeFailure = try XCTUnwrap(defaults.data(forKey: "pendingCAASDownloads"))

    let failingService = PreferencesService(
      defaults: defaults,
      encodePendingCAASDownloads: { _ in throw StubEncodingError.failed }
    )
    failingService.pendingCAASDownloads.append(
      PendingCAASDownload(
        layerID: "ukho",
        layerName: "UKHO Solent",
        boundsWKT: "POLYGON((-2 50, 0 50, 0 51, -2 51, -2 50))",
        zoomMax: 12
      )
    )

    XCTAssertEqual(defaults.data(forKey: "pendingCAASDownloads"), savedDataBeforeFailure)
    let reloadedService = PreferencesService(defaults: defaults)
    XCTAssertEqual(reloadedService.pendingCAASDownloads, [initialPending])
  }

  // MARK: - Telemetry Metrics Persistence

  func testDefaultTelemetryMetrics_LoadedWhenNoSavedPreferencesExist() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let preferences = PreferencesService(defaults: defaults)
    XCTAssertEqual(preferences.activeTelemetryMetrics, PreferencesService.defaultTelemetryMetrics)
    XCTAssertEqual(preferences.activeTelemetryMetrics, [.sog, .cog, .btw, .rng])
  }

  func testSaveAndLoadActiveTelemetryMetrics_PersistsCorrectly() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let preferences = PreferencesService(defaults: defaults)
    let customMetrics: [TelemetryMetric] = [.sog, .cog, .battery]

    preferences.activeTelemetryMetrics = customMetrics

    let reloadedPreferences = PreferencesService(defaults: defaults)
    XCTAssertEqual(reloadedPreferences.activeTelemetryMetrics, customMetrics)
  }

  func testSaveAndLoadEmptyActiveTelemetryMetrics_PersistsEmptyStateAcrossRelaunch() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let preferences = PreferencesService(defaults: defaults)

    preferences.activeTelemetryMetrics = []

    let reloadedPreferences = PreferencesService(defaults: defaults)
    XCTAssertEqual(reloadedPreferences.activeTelemetryMetrics, [])
  }

  func testCorruptedActiveTelemetryMetricsData_FallsBackToDefaultMetrics() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    defaults.set(Data("invalid-json".utf8), forKey: "sillage.telemetry.activeMetrics")

    let preferences = PreferencesService(defaults: defaults)
    XCTAssertEqual(preferences.activeTelemetryMetrics, PreferencesService.defaultTelemetryMetrics)
  }

  func testResetTelemetryMetricsToDefaults_RestoresDefaultConfiguration() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let preferences = PreferencesService(defaults: defaults)
    preferences.activeTelemetryMetrics = [.battery, .xte]

    XCTAssertEqual(preferences.activeTelemetryMetrics, [.battery, .xte])

    preferences.resetTelemetryMetricsToDefaults()
    XCTAssertEqual(preferences.activeTelemetryMetrics, PreferencesService.defaultTelemetryMetrics)
  }

  // MARK: - Equality Guards (Write & Observation Suppression)

  func testSaveCameraState_SkipsUnchangedFieldsWithoutTriggeringObservation() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    let service = PreferencesService(defaults: defaults)
    let coord = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)

    service.saveCameraState(coordinate: coord, zoom: 14.0, direction: 0.0)

    final class Flag: @unchecked Sendable { var triggered = false }
    let sameStateFlag = Flag()
    withObservationTracking {
      _ = service.savedLatitude
      _ = service.savedLongitude
      _ = service.savedZoom
      _ = service.savedDirection
    } onChange: {
      sameStateFlag.triggered = true
    }

    // Saving the exact same camera state must not trigger any @Observable invalidation
    service.saveCameraState(coordinate: coord, zoom: 14.0, direction: 0.0)
    XCTAssertFalse(sameStateFlag.triggered)

    // Updating only latitude/longitude must not invalidate zoom or direction observers
    let zoomDirectionFlag = Flag()
    withObservationTracking {
      _ = service.savedZoom
      _ = service.savedDirection
    } onChange: {
      zoomDirectionFlag.triggered = true
    }

    service.saveCameraState(
      coordinate: CLLocationCoordinate2D(latitude: 46.1600, longitude: -1.1530),
      zoom: 14.0,
      direction: 0.0
    )
    XCTAssertFalse(zoomDirectionFlag.triggered)
    XCTAssertEqual(service.savedLatitude, 46.1600)
    XCTAssertEqual(service.savedLongitude, -1.1530)
  }

  func testPendingCAASDownloads_NoOpWriteSkipsEncodingAndObservation() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    final class Counter: @unchecked Sendable { var count = 0 }
    let encodeCounter = Counter()
    let service = PreferencesService(
      defaults: defaults,
      encodePendingCAASDownloads: { list in
        encodeCounter.count += 1
        return try JSONEncoder().encode(list)
      }
    )

    final class Flag: @unchecked Sendable { var triggered = false }

    // 1. No-op empty write / removeAll() on already-empty array skips encoding and observation
    let emptyWriteFlag = Flag()
    withObservationTracking {
      _ = service.pendingCAASDownloads
    } onChange: {
      emptyWriteFlag.triggered = true
    }
    service.pendingCAASDownloads.removeAll()
    service.pendingCAASDownloads = []
    XCTAssertEqual(encodeCounter.count, 0)
    XCTAssertFalse(emptyWriteFlag.triggered)

    // 2. Writing a new item encodes once and triggers observation
    let item = PendingCAASDownload(
      layerID: "shom",
      layerName: "SHOM",
      boundsWKT: "POLYGON((-5 47, 0 47, 0 50, -5 50, -5 47))",
      zoomMax: 14,
      createdAt: Date(timeIntervalSince1970: 1_737_900_000)
    )
    service.pendingCAASDownloads = [item]
    XCTAssertEqual(encodeCounter.count, 1)
    XCTAssertTrue(emptyWriteFlag.triggered)

    // 3. Re-assigning an identical array skips re-encoding and observation
    let identicalWriteFlag = Flag()
    withObservationTracking {
      _ = service.pendingCAASDownloads
    } onChange: {
      identicalWriteFlag.triggered = true
    }
    service.pendingCAASDownloads = [item]
    XCTAssertEqual(encodeCounter.count, 1)
    XCTAssertFalse(identicalWriteFlag.triggered)
  }

  func testTrackingModes_NoOpWriteSkipsObservationAndClearAllRemovesCorruptedKeys() throws {
    let defaults = try XCTUnwrap(isolatedDefaults?.defaults)
    // Seed corrupted values before init so in-memory properties stay nil while raw UserDefaults keys exist
    defaults.set("invalid_mode", forKey: "savedTrackingMode")
    defaults.set("invalid_mode", forKey: "lastMapTrackingMode")
    defaults.set("not_a_double", forKey: "savedLatitude")

    let service = PreferencesService(defaults: defaults)
    XCTAssertNil(service.savedTrackingMode)
    XCTAssertNil(service.lastMapTrackingMode)
    XCTAssertNil(service.savedLatitude)

    service.clearAll()
    XCTAssertNil(defaults.object(forKey: "savedTrackingMode"))
    XCTAssertNil(defaults.object(forKey: "lastMapTrackingMode"))
    XCTAssertNil(defaults.object(forKey: "savedLatitude"))

    service.savedTrackingMode = .courseUp
    service.lastMapTrackingMode = .free

    final class Flag: @unchecked Sendable { var triggered = false }
    let sameModeFlag = Flag()
    withObservationTracking {
      _ = service.savedTrackingMode
      _ = service.lastMapTrackingMode
    } onChange: {
      sameModeFlag.triggered = true
    }

    service.savedTrackingMode = .courseUp
    service.lastMapTrackingMode = .free
    XCTAssertFalse(sameModeFlag.triggered)

    service.lastMapTrackingMode = .northUp
    XCTAssertTrue(sameModeFlag.triggered)
  }
}

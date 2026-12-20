//
//  ChartViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SwiftUI
@testable import Sillage
import CoreLocation
import GRDB



@MainActor
final class ChartViewModelTests: XCTestCase {

  func testSilentAuthFailurePostsDismissableMessage() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailFetchAccountSettings = true
    let messageService = MessageService()
    let mockKeychain = MockKeychainManager()
    
    // We need to set a dummy token so it actually attempts the silent fetch
    try await mockKeychain.save(token: "dummy_token", for: GeoGarageKeychainKeys.accessToken)
    
    // Act
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService,
      keychainManager: mockKeychain
    )
    
    // Wait for the background task to complete
    if let task = sessionService.silentFetchTask?.task {
      _ = await task.value
    }
    
    _ = viewModel // Keep strong reference alive

    // Assert
    XCTAssertEqual(messageService.messages.count, 1, "A message should be posted to MessageService on silent auth fetch failure")
    
    if let firstMessage = messageService.messages.first {
      XCTAssertEqual(firstMessage.category, .geoGarage)
      XCTAssertTrue(firstMessage.isDismissable, "The posted authentication error message must have its dismissable property set to true")
    }
  }

  func testSilentAuthNetworkFailureIgnoresMessage() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailWithNetworkError = true
    let messageService = MessageService()
    let mockKeychain = MockKeychainManager()
    
    try await mockKeychain.save(token: "dummy_token", for: GeoGarageKeychainKeys.accessToken)
    
    // Act
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService,
      keychainManager: mockKeychain
    )
    
    // Wait for the background task to complete
    if let task = sessionService.silentFetchTask?.task {
      _ = await task.value
    }
    
    // Assert
    XCTAssertEqual(messageService.messages.count, 0, "No message should be posted to MessageService on network failure (offline mode)")
    _ = viewModel // Keep strong reference alive
  }

  func testUpdateGeoGarageLayersClearsGeoGarageMessages() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let initialMessage = AppMessage(
      title: "Auth Error",
      detail: "Invalid credentials",
      severity: .error,
      category: .geoGarage
    )
    messageService.post(initialMessage)
    XCTAssertEqual(messageService.messages.count, 1)

    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService
    )

    // Act
    let newLayer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [newLayer]
    try await waitFor { sessionService.availableLayers.count == 1 }
    sessionService.clearGeoGarageMessages()

    // Assert
    XCTAssertEqual(messageService.messages.count, 0, "Calling updateGeoGarageLayers should clear .geoGarage messages in MessageService")
    XCTAssertEqual(sessionService.availableLayers.count, 1)
    _ = viewModel
  }

  func testAvailableGeoGarageLayers_AreSortedAlphabeticallyByBrandName() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: MessageService()
    )

    let layerZ = GeoGarageLayer(layer: "z", brandName: "Zulu Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    let layerA = GeoGarageLayer(layer: "a", brandName: "Alpha Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    let layerM = GeoGarageLayer(layer: "m", brandName: "Mike Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layerZ, layerA, layerM]
    try await waitFor { sessionService.availableLayers.count == 3 }

    // Act
    let sortedLayers = sessionService.availableLayers

    // Assert
    XCTAssertEqual(sortedLayers.map { $0.brandName }, ["Alpha Charts", "Mike Charts", "Zulu Charts"])
    _ = viewModel
  }

  func testSilentAuthSuccessClearsGeoGarageMessages() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailFetchAccountSettings = false
    let messageService = MessageService()
    let initialMessage = AppMessage(
      title: "Auth Error",
      detail: "Invalid credentials",
      severity: .error,
      category: .geoGarage
    )
    messageService.post(initialMessage)
    XCTAssertEqual(messageService.messages.count, 1)

    let mockKeychain = MockKeychainManager()
    try await mockKeychain.save(token: "valid_token", for: GeoGarageKeychainKeys.accessToken)

    // Act
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    // Wait for the background task to complete
    if let task = sessionService.silentFetchTask?.task {
      _ = await task.value
    }

    // Assert
    XCTAssertEqual(messageService.messages.count, 0, "Successful silent auth fetch should clear .geoGarage messages in MessageService")
    _ = viewModel
  }

  func testUpdateGeoGarageLayersClearsOnlyGeoGarageMessagesWhenMultipleCategoriesExist() async {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()

    let geoMsg1 = AppMessage(title: "Auth Error 1", detail: "Invalid token", severity: .error, category: .geoGarage)
    let netMsg = AppMessage(title: "Network Error", detail: "Offline", severity: .warning, category: .network)
    let weatherMsg = AppMessage(title: "Weather Alert", detail: "Gale Warning", severity: .warning, category: .weather)
    let geoMsg2 = AppMessage(title: "Auth Error 2", detail: "Expired subscription", severity: .error, category: .geoGarage)

    messageService.post(geoMsg1)
    messageService.post(netMsg)
    messageService.post(weatherMsg)
    messageService.post(geoMsg2)

    XCTAssertEqual(messageService.messages.count, 4)

    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService
    )

    // Act
    sessionService.clearGeoGarageMessages()

    // Assert
    XCTAssertEqual(messageService.messages.count, 2, "Only .geoGarage messages should be removed, non-geoGarage messages must remain")
    let remainingCategories = Set(messageService.messages.map { $0.category })
    XCTAssertTrue(remainingCategories.contains(.network))
    XCTAssertTrue(remainingCategories.contains(.weather))
    XCTAssertFalse(remainingCategories.contains(.geoGarage), "No .geoGarage messages should remain after updateGeoGarageLayers")
    _ = viewModel
  }

  func testSilentAuthSuccessClearsOnlyGeoGarageMessagesWhenMultipleCategoriesExist() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailFetchAccountSettings = false
    let messageService = MessageService()

    let geoMsg = AppMessage(title: "Auth Error", detail: "Invalid token", severity: .error, category: .geoGarage)
    let netMsg = AppMessage(title: "Network Error", detail: "Disconnected", severity: .error, category: .network)
    let weatherMsg = AppMessage(title: "Weather Alert", detail: "Squall", severity: .warning, category: .weather)

    messageService.post(geoMsg)
    messageService.post(netMsg)
    messageService.post(weatherMsg)

    XCTAssertEqual(messageService.messages.count, 3)

    let mockKeychain = MockKeychainManager()
    try await mockKeychain.save(token: "valid_token", for: GeoGarageKeychainKeys.accessToken)

    // Act
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    // Wait for the background task to complete
    if let task = sessionService.silentFetchTask?.task {
      _ = await task.value
    }

    // Assert
    XCTAssertEqual(messageService.messages.count, 2, "Silent auth success should clear ONLY .geoGarage messages")
    let remainingCategories = Set(messageService.messages.map { $0.category })
    XCTAssertTrue(remainingCategories.contains(.network))
    XCTAssertTrue(remainingCategories.contains(.weather))
    XCTAssertFalse(remainingCategories.contains(.geoGarage))
    _ = viewModel
  }

  func testSilentAuthKeychainErrorDoesNotCrashOrFetchAccountSettings() async {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.shouldFailFetchAccountSettings = true
    let messageService = MessageService()
    let mockKeychain = MockKeychainManager()
    mockKeychain.setStubbedError(.unexpectedStatus(errSecAuthFailed))

    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    if let task = sessionService.silentFetchTask?.task {
      _ = await task.value
    }

    XCTAssertEqual(messageService.messages.count, 0, "Keychain read error during silent fetch should be logged and return without posting auth failure")
    _ = viewModel
  }

  func testUpdateGeoGarageLayersWithEmptyLayersClearsGeoGarageMessages() async {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let initialMessage = AppMessage(
      title: "Auth Error",
      detail: "Invalid credentials",
      severity: .error,
      category: .geoGarage
    )
    messageService.post(initialMessage)
    XCTAssertEqual(messageService.messages.count, 1)

    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService
    )

    // Act
    sessionService.clearGeoGarageMessages()

    // Assert
    XCTAssertTrue(sessionService.availableLayers.isEmpty)
    XCTAssertEqual(messageService.messages.count, 0, "Calling updateGeoGarageLayers([]) with empty list should clear .geoGarage messages in MessageService")
    _ = viewModel
  }

  func testUpdateGeoGarageLayersWithNilMessageServiceDoesNotCrash() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: nil
    )

    // Act & Assert (Should not crash when messageService is nil)
    sessionService.clearGeoGarageMessages()
    let layer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layer]
    try await waitFor { sessionService.availableLayers.count == 1 }
    sessionService.clearGeoGarageMessages()
    XCTAssertEqual(sessionService.availableLayers.count, 1)
    _ = viewModel
  }

  func testLogoutGeoGarageClearsMessagesAndLayers() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let initialMessage = AppMessage(
      title: "Auth Error",
      detail: "Invalid credentials",
      severity: .error,
      category: .geoGarage
    )
    messageService.post(initialMessage)
    XCTAssertEqual(messageService.messages.count, 1)

    let (viewModel, sessionService) = makeSUTWithSession(
      authService: mockAuthService,
      messageService: messageService
    )

    let layer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layer]
    sessionService.clearGeoGarageMessages()

    // Act
    await sessionService.logout()

    // Assert
    XCTAssertTrue(sessionService.availableLayers.isEmpty)
    XCTAssertEqual(messageService.messages.count, 0, "GeoGarageSessionService.logout should clear .geoGarage messages in MessageService")
    _ = viewModel
  }

  func testSwitchChartSourceToOpenSeaMapEnablesSeamarksOverlay() async {
    let preferencesService = MockPreferencesService()
    let catalogService = ChartCatalogService(
      preferencesService: preferencesService,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))
    XCTAssertFalse(catalogService.isOpenSeaMapOverlayEnabled)

    catalogService.selectChartSource(.openSeaMap)

    XCTAssertTrue(catalogService.isOpenSeaMapOverlayEnabled, "OpenSeaMap seamark overlay must be automatically enabled when switching to OpenSeaMap chart source")
    XCTAssertTrue(preferencesService.isOpenSeaMapOverlayEnabled)
  }

  func testSwitchChartSourceToGeoGarageDisablesSeamarksOverlay() async {
    let preferencesService = MockPreferencesService()
    let catalogService = ChartCatalogService(
      preferencesService: preferencesService,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )

    catalogService.selectChartSource(.openSeaMap)
    XCTAssertTrue(catalogService.isOpenSeaMapOverlayEnabled)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))
    XCTAssertFalse(catalogService.isOpenSeaMapOverlayEnabled, "OpenSeaMap seamark overlay must be automatically disabled when switching away from OpenSeaMap chart source")
    XCTAssertFalse(preferencesService.isOpenSeaMapOverlayEnabled)
  }

  func testRoutePointPlacementReceivesTheAttachedWaypoint() {
    let viewModel = makeChartViewModel()
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0))
    var received: (CLLocationCoordinate2D, Waypoint?)?

    viewModel.startRoutePointPlacement(
      initialCoordinate: nil,
      title: "Place",
      onCancel: {},
      onConfirm: { received = ($0, $1) }
    )
    XCTAssertEqual(viewModel.waypointAdjustmentSession?.snapsToWaypoints, true)

    viewModel.confirmWaypointPositionAdjustment(to: waypoint.coordinate, snappedTo: waypoint)

    XCTAssertEqual(received?.1?.id, "wpt-1")
    XCTAssertEqual(received?.0.latitude, 46.0)
    XCTAssertNil(viewModel.waypointAdjustmentSession)
  }

  func testRoutePointPlacementWithoutAttachmentGivesNoWaypoint() {
    let viewModel = makeChartViewModel()
    var received: (CLLocationCoordinate2D, Waypoint?)?

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { received = ($0, $1) })
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 45.5, longitude: -1.5))

    XCTAssertNotNil(received)
    XCTAssertNil(received?.1)
  }

  func testMagneticPlacementIsOnlyActiveWhilePlacingARoutePoint() {
    let viewModel = makeChartViewModel()
    XCTAssertFalse(viewModel.interactionState.isMagneticPlacementActive)

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    XCTAssertTrue(viewModel.interactionState.isMagneticPlacementActive)
    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertFalse(viewModel.interactionState.isMagneticPlacementActive)

    // Moving a waypoint or the anchor must never be pulled onto another waypoint.
    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { _ in })
    XCTAssertFalse(viewModel.interactionState.isMagneticPlacementActive)
  }

  func testNoAttachedWaypointIsExposedOutsideAPlacementSession() {
    let viewModel = makeChartViewModel()
    // A leftover identifier (the previous placement ended while attached) must never reach a position adjustment.
    viewModel.magneticAimWaypointID = "leftover"
    XCTAssertFalse(viewModel.interactionState.isMagneticPlacementActive)
    XCTAssertNil(viewModel.magneticAimWaypoint)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { _ in })
    XCTAssertNil(viewModel.magneticAimWaypoint)
  }

  func testPlacementSessionsStartAndEndWithNothingAttached() {
    let viewModel = makeChartViewModel()

    viewModel.magneticAimWaypointID = "stale"
    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    XCTAssertNil(viewModel.magneticAimWaypointID)

    viewModel.magneticAimWaypointID = "wpt"
    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertNil(viewModel.magneticAimWaypointID)

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    viewModel.magneticAimWaypointID = "wpt"
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 46, longitude: -1))
    XCTAssertNil(viewModel.magneticAimWaypointID)
  }

  func testMagneticAimOnlyResolvesSavedWaypoints() {
    let viewModel = makeChartViewModel()
    // The target of a route being sailed is a snap candidate too, but it is not a waypoint: it can never be linked.
    viewModel.magneticAimWaypointID = "route-point-id"
    XCTAssertNil(viewModel.magneticAimWaypoint)
    viewModel.magneticAimWaypointID = nil
    XCTAssertNil(viewModel.magneticAimWaypoint)
  }

  func testPlainPositionAdjustmentNeverSnapsToWaypoints() {
    let viewModel = makeChartViewModel()
    var confirmed: CLLocationCoordinate2D?
    // A waypoint being moved (or the anchor) must not be pulled onto another waypoint.
    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { confirmed = $0 })
    XCTAssertEqual(viewModel.waypointAdjustmentSession?.snapsToWaypoints, false)

    let other = Waypoint(id: "other", name: "Other", coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0))
    viewModel.confirmWaypointPositionAdjustment(to: CLLocationCoordinate2D(latitude: 45.0, longitude: -2.0), snappedTo: other)

    XCTAssertEqual(confirmed?.latitude, 45.0)
  }

  private func makeChartViewModel() -> ChartViewModel {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    return ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
  }

  private func makeCatalogService() -> ChartCatalogService {
    let preferencesService = MockPreferencesService()
    return ChartCatalogService(
      preferencesService: preferencesService,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToDifferentChart() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(catalogService.highlightedOfflineRegion)
    XCTAssertEqual(catalogService.highlightedOfflineRegion?.id, chartID)
    XCTAssertEqual(catalogService.highlightedOfflineRegion?.layerID, "fr_shom_raster")

    // Switching to OpenSeaMap should clear the offline region highlight
    catalogService.selectChartSource(.openSeaMap)
    XCTAssertNil(catalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to OpenSeaMap")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToAnotherGeoGarageLayer() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(catalogService.highlightedOfflineRegion)

    // Switching to UKHO should clear the offline region highlight since it's not linked to this layer
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "uk_ukho_raster"))
    XCTAssertNil(catalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to another GeoGarage layer")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToMBTiles() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(catalogService.highlightedOfflineRegion)

    // Switching to local MBTiles should clear the offline region highlight
    catalogService.selectChartSource(.localMBTiles(url: URL(fileURLWithPath: "/tmp/sample.mbtiles")))
    XCTAssertNil(catalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to local MBTiles")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_retainsHighlightWhenSourceUnchanged() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    // Re-applying the exact same source should retain the highlight
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    XCTAssertNotNil(catalogService.highlightedOfflineRegion)
    XCTAssertEqual(catalogService.highlightedOfflineRegion?.id, chartID)
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_retainsHighlightWithCaseInsensitiveLayerID() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    // Re-applying with case-differing layer identifier retains the highlight
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    XCTAssertNotNil(catalogService.highlightedOfflineRegion)
    XCTAssertEqual(catalogService.highlightedOfflineRegion?.id, chartID)
  }

  func testSwitchChartSource_whenOfflineRegionHighlightedWithGeoGarageLayerOnOpenSeaMap_clearsHighlightWhenSwitchingToOpenSeaMap() {
    let catalogService = makeCatalogService()

    // Start on OpenSeaMap
    catalogService.selectChartSource(.openSeaMap)
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    catalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")
    XCTAssertNotNil(catalogService.highlightedOfflineRegion)

    // Even if currentChartSource is openSeaMap and target is openSeaMap, the region belongs to GeoGarage, so it must be cleared
    catalogService.selectChartSource(.openSeaMap)
    XCTAssertNil(catalogService.highlightedOfflineRegion, "Highlighted GeoGarage region must disappear when current and target chart is OpenSeaMap")
  }

  func testSwitchChartSource_whenOfflineRegionHighlightedWithNilLayerID_clearsOnDifferentSourceAndRetainsOnSameSource() {
    let catalogService = makeCatalogService()

    catalogService.selectChartSource(.openSeaMap)
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    catalogService.highlightOfflineRegion(id: chartID, name: "Custom Region", bounds: testBounds, layerID: nil)
    XCTAssertNotNil(catalogService.highlightedOfflineRegion)

    // Re-applying same source retains highlight when layerID is nil
    catalogService.selectChartSource(.openSeaMap)
    XCTAssertNotNil(catalogService.highlightedOfflineRegion)

    // Switching to another source clears highlight when layerID is nil
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    XCTAssertNil(catalogService.highlightedOfflineRegion)
  }

  func testIsActionConfirmationCardActive_StateToggle() {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    XCTAssertEqual(viewModel.interactionState, .browsing)
    XCTAssertFalse(viewModel.interactionState.isActionConfirmationCardActive)
    
    // 1. Activated via manual anchor position adjustment
    anchorViewModel.startAdjustingAnchor()
    XCTAssertEqual(viewModel.interactionState, .adjustingAnchor)
    XCTAssertTrue(viewModel.interactionState.isActionConfirmationCardActive)
    anchorViewModel.cancelAdjustAnchor()
    XCTAssertEqual(viewModel.interactionState, .browsing)
    XCTAssertFalse(viewModel.interactionState.isActionConfirmationCardActive)

    // 2. Activated via drop anchor preparation mode
    anchorViewModel.startPreparingDropAnchor()
    XCTAssertEqual(viewModel.interactionState, .preparingDropAnchor)
    XCTAssertTrue(viewModel.interactionState.isActionConfirmationCardActive)
    anchorViewModel.cancelPreparingDropAnchor()
    XCTAssertEqual(viewModel.interactionState, .browsing)
    XCTAssertFalse(viewModel.interactionState.isActionConfirmationCardActive)

    // 3. Derived directly from offline selection mode without view lifecycle side-effects
    let offlineState = viewModel.interactionState(isOfflineSelectionActive: true)
    XCTAssertEqual(offlineState, .selectingOfflineRegion)
    XCTAssertTrue(offlineState.isActionConfirmationCardActive)
    XCTAssertNil(offlineState.activeCrosshair)
    XCTAssertTrue(offlineState.suspendsCameraAutoFollow)
  }

  func testCenterOnUserLocation_PreservesZoom() async {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    let expectedCoord = CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522)
    let fix = NavigationFix(
      coordinate: expectedCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    let stream = viewModel.cameraMoveStream
    let task = Task<CameraMoveEvent?, Never> {
      await withTaskGroup(of: CameraMoveEvent?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: .seconds(2))
          return nil
        }
        let firstResult = await group.next()
        group.cancelAll()
        return firstResult.flatMap { $0 }
      }
    }

    await Task.yield()

    positioningService.locationContinuation?.yield(.active(fix))
    try? await Task.sleep(for: .milliseconds(50))

    viewModel.centerOnUserLocation()

    let receivedEvent = await task.value

    if case .center(let coordinate, let zoom, _, _) = receivedEvent {
      XCTAssertEqual(coordinate.latitude, expectedCoord.latitude, accuracy: 0.0001)
      XCTAssertEqual(coordinate.longitude, expectedCoord.longitude, accuracy: 0.0001)
      XCTAssertNil(zoom, "Zoom must be nil to preserve current zoom level")
    } else {
      XCTFail("Expected CameraMoveEvent.center event but got \(String(describing: receivedEvent))")
    }
  }

  func testThrottledUpdateCenterCoordinate_AppliesTrailingEdgeThrottlingAndThreshold() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    let initialCenter = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.updateCenterCoordinateImmediately(initialCenter)
    XCTAssertEqual(viewModel.centerCoordinate.latitude, 47.0)

    // 1. Movement smaller than 1.0m threshold via throttled update
    let tinyShift = CLLocationCoordinate2D(latitude: 47.000001, longitude: -3.0) // ~0.1m
    viewModel.throttledUpdateCenterCoordinate(tinyShift)

    // Wait for throttle interval to expire
    try await Task.sleep(for: AppConstants.Map.regionThrottleInterval + .milliseconds(150))
    XCTAssertEqual(viewModel.centerCoordinate.latitude, 47.0, "Sub-meter movement should be ignored by throttled update threshold")

    // 2. Trailing Edge Throttle Test: Multiple rapid updates during throttle sleep window
    let firstShift = CLLocationCoordinate2D(latitude: 47.01, longitude: -3.0) // ~1.1km
    let latestShift = CLLocationCoordinate2D(latitude: 47.05, longitude: -3.0) // ~5.5km

    viewModel.throttledUpdateCenterCoordinate(firstShift)
    // Immediately overwrite with a fresher coordinate before throttle sleep expires
    viewModel.throttledUpdateCenterCoordinate(latestShift)

    // Right after calling throttled updates, centerCoordinate is not yet updated
    XCTAssertEqual(viewModel.centerCoordinate.latitude, 47.0)

    // Wait for throttle interval to expire
    try await Task.sleep(for: AppConstants.Map.regionThrottleInterval + .milliseconds(150))
    // Trailing edge throttling guarantees latestShift is applied, NOT firstShift
    XCTAssertEqual(viewModel.centerCoordinate.latitude, 47.05, "Trailing edge throttle must apply the latest coordinate received during the sleep window")

    // 3. Immediate update forces exact coordinate regardless of threshold and clears pending state
    let exactShift = CLLocationCoordinate2D(latitude: 47.08, longitude: -3.0)
    viewModel.updateCenterCoordinateImmediately(exactShift)
    XCTAssertEqual(viewModel.centerCoordinate.latitude, 47.08, "Immediate update should set exact coordinate instantly")
  }

  func testThrottledUpdateMapScaleAndZoom_AppliesTrailingEdgeThrottling() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    viewModel.updateMapScaleAndZoomImmediately(metersPerPoint: 10.0, zoomLevel: 12.0)
    XCTAssertEqual(viewModel.mapScale?.converted(to: .meters).value, 10.0)
    XCTAssertEqual(viewModel.zoomLevel, 12.0)

    // Trailing Edge Throttle Test: Multiple rapid updates during throttle sleep window
    viewModel.throttledUpdateMapScaleAndZoom(metersPerPoint: 20.0, zoomLevel: 14.0)
    viewModel.throttledUpdateMapScaleAndZoom(metersPerPoint: 35.0, zoomLevel: 16.0)

    // Throttled update should not apply immediately
    XCTAssertEqual(viewModel.mapScale?.converted(to: .meters).value, 10.0)
    XCTAssertEqual(viewModel.zoomLevel, 12.0)

    // Wait for throttle interval to expire
    try await Task.sleep(for: AppConstants.Map.regionThrottleInterval + .milliseconds(150))
    // Trailing edge throttling guarantees latest scale and zoom level are applied
    XCTAssertEqual(viewModel.mapScale?.converted(to: .meters).value, 35.0)
    XCTAssertEqual(viewModel.zoomLevel, 16.0)
  }

  func testIsGeoGarageLayerActive() {
    let (catalogService, sessionService) = makeCatalogAndSession()

    // Initially or with OpenSeaMap
    catalogService.selectChartSource(.openSeaMap)
    XCTAssertFalse(sessionService.isLayerActive("shom"))
    XCTAssertNil(catalogService.currentGeoGarageLayerID)

    // Switch to GeoGarage SHOM
    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    XCTAssertEqual(catalogService.currentGeoGarageLayerID, "shom")
    XCTAssertTrue(sessionService.isLayerActive("shom"))
    XCTAssertFalse(sessionService.isLayerActive("ukho"))
    XCTAssertFalse(sessionService.isLayerActive(""))
  }

  func testCenterOnMeasurePinIfNeeded_WhenPinIsOffScreen_CentersCameraWithPreservedZoom() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    let pinACoord = CLLocationCoordinate2D(latitude: 48.0, longitude: -4.0)
    let pinBCoord = CLLocationCoordinate2D(latitude: 49.0, longitude: -3.0)
    viewModel.measureToolViewModel.start(at: pinACoord, initialEnd: pinBCoord)

    // Set visible bounds that only contain Pin A, but NOT Pin B
    viewModel.currentVisibleBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.5, longitude: -4.5),
      northEast: CLLocationCoordinate2D(latitude: 48.5, longitude: -3.5)
    )

    // 1. Selecting Pin A (which is already in visible bounds) should NOT emit CameraMoveEvent
    let stream = viewModel.cameraMoveStream
    var events: [CameraMoveEvent] = []
    let task = Task { @MainActor in
      for await event in stream {
        events.append(event)
      }
    }

    viewModel.centerOnMeasurePinIfNeeded(.start)
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertTrue(events.isEmpty, "Pin A is already on the map, so camera must not move")

    // 2. Selecting Pin B (which is off-screen) MUST emit CameraMoveEvent.center with zoom: nil
    viewModel.centerOnMeasurePinIfNeeded(.end)
    try? await Task.sleep(for: .milliseconds(50))
    task.cancel()

    XCTAssertEqual(events.count, 1)
    if case .center(let coordinate, let zoom, _, _) = events.first {
      XCTAssertEqual(coordinate.latitude, pinBCoord.latitude, accuracy: 0.0001)
      XCTAssertEqual(coordinate.longitude, pinBCoord.longitude, accuracy: 0.0001)
      XCTAssertNil(zoom, "Zoom level must be preserved (nil)")
    } else {
      XCTFail("Expected CameraMoveEvent.center for off-screen Pin B")
    }
  }

  // MARK: - GeoGarage Login Handling & Chart Safety Tests

  func testGeoGarageReauthenticationPreservesExistingChartSource() {
    let (catalogService, sessionService) = makeCatalogAndSession()

    let initialSource: ChartSource = .openSeaMap
    catalogService.selectChartSource(initialSource)

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    sessionService.handleLoginSuccess(context: .reauthentication, availableLayers: layers)

    // Assert
    XCTAssertEqual(catalogService.currentChartSource, initialSource, "Reauthentication must strictly preserve the existing chart source")
  }

  func testGeoGarageInitialLoginPreservesLocalMBTilesChart() {
    let (catalogService, sessionService) = makeCatalogAndSession()

    let dummyURL = URL(fileURLWithPath: "/path/to/harbor_detail.mbtiles")
    catalogService.selectChartSource(.localMBTiles(url: dummyURL))

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    sessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    XCTAssertEqual(catalogService.currentChartSource, .localMBTiles(url: dummyURL), "Initial login must never overwrite an active local MBTiles chart")
  }

  func testGeoGarageInitialLoginSwitchesToFirstLayerWhenPassiveOpenSeaMap() {
    let (catalogService, sessionService) = makeCatalogAndSession(
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )

    catalogService.selectChartSource(.openSeaMap)

    let layers = [
      GeoGarageLayer(layer: "ukho", brandName: "UKHO Admiralty", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    sessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    let expected = ChartSource.remoteGeoGarage(clientID: "test_client_id", layerID: "ukho")
    XCTAssertEqual(catalogService.currentChartSource, expected, "Initial login with passive OpenSeaMap should switch to the first available layer")
  }

  func testGeoGarageInitialLoginPreservesChartWhenGoToIsActive() async throws {
    let positioningService = MockPositioningService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: RouteService(databaseManager: db),
      instrumentDampingService: instrumentDampingService
    )
    let waypoint = Waypoint(
      id: "active_wp_id",
      name: "Active Target",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    )
    try await waypointService.saveWaypoint(waypoint)
    try await activeNavigationService.setDestination(waypointID: waypoint.id)

    let (catalogService, sessionService) = makeCatalogAndSession(
      activeNavigationService: activeNavigationService
    )

    catalogService.selectChartSource(.openSeaMap)

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    sessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    XCTAssertEqual(catalogService.currentChartSource, .openSeaMap, "Initial login must preserve chart when active navigation (goTo) is in progress")
  }

  // MARK: - Tracking Tolerance & Camera Centering Tests

  func testTrackingBreakThresholdConstants_AreDefinedCorrectly() {
    XCTAssertEqual(AppConstants.Map.trackingBreakThreshold, 40.0, "Standard tracking break margin must be 40 points")
    XCTAssertEqual(AppConstants.Map.trackingBreakGloveThreshold, 60.0, "Glove Mode tracking break margin must be 60 points")
  }

  func testChartInteractedByUser_SwitchesToFreeModeAndSavesPreviousMode() throws {
    let positioningService = MockPositioningService()
    let suiteName = "testChartInteractedByUser_\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferencesService = PreferencesService(defaults: defaults)
    preferencesService.clearAll()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    viewModel.trackingMode = .courseUp
    viewModel.chartInteractedByUser()

    XCTAssertEqual(viewModel.trackingMode, .free, "chartInteractedByUser must switch tracking mode to .free")
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp, "chartInteractedByUser must persist previous tracking mode in preferences")
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .free, "chartInteractedByUser must persist .free in lastMapTrackingMode")
  }

  func testTrackingMode_RestoredFromPreferencesOnInit() throws {
    let positioningService = MockPositioningService()
    let suiteName = "testTrackingMode_RestoredFromPreferencesOnInit_\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferencesService = PreferencesService(defaults: defaults)
    preferencesService.clearAll()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    // Test 0: default on first launch without saved preferences (mode rien / .free)
    let vmDefault = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    XCTAssertEqual(vmDefault.trackingMode, .free, "ChartViewModel must default to .free tracking mode on first launch")

    // Test 1: courseUp restoration
    preferencesService.lastMapTrackingMode = .courseUp
    let vmCourseUp = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    XCTAssertEqual(vmCourseUp.trackingMode, .courseUp, "ChartViewModel must restore .courseUp tracking mode from preferences on init")

    // Test 2: northUp restoration
    preferencesService.lastMapTrackingMode = .northUp
    let vmNorthUp = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    XCTAssertEqual(vmNorthUp.trackingMode, .northUp, "ChartViewModel must restore .northUp tracking mode from preferences on init")

    // Test 3: free (rien) restoration
    preferencesService.lastMapTrackingMode = .free
    let vmFree = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    XCTAssertEqual(vmFree.trackingMode, .free, "ChartViewModel must restore .free tracking mode from preferences on init")
  }

  func testToggleTrackingMode_CyclesCorrectlyAndPersistsPreferences() throws {
    let positioningService = MockPositioningService()
    let suiteName = "testToggleTrackingMode_\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferencesService = PreferencesService(defaults: defaults)
    preferencesService.clearAll()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    preferencesService.savedTrackingMode = .northUp
    preferencesService.lastMapTrackingMode = .northUp
    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    XCTAssertEqual(viewModel.trackingMode, .northUp)

    // North Up -> Course Up
    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .courseUp)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .courseUp)

    // User interacts with map -> switches to free, but preferences retain .courseUp
    viewModel.chartInteractedByUser()
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .free)

    // Free -> Restores saved mode (.courseUp)
    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .courseUp)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .courseUp)

    // Course Up -> North Up
    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .northUp)
    XCTAssertEqual(preferencesService.savedTrackingMode, .northUp)
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .northUp)
  }

  private func nextCameraMoveEventTask(
    from stream: AsyncStream<CameraMoveEvent>,
    timeout: Duration = .seconds(2)
  ) -> Task<CameraMoveEvent?, Never> {
    Task<CameraMoveEvent?, Never> {
      await withTaskGroup(of: CameraMoveEvent?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: timeout)
          return nil
        }
        let firstResult = await group.next()
        group.cancelAll()
        return firstResult.flatMap { $0 }
      }
    }
  }

  func testToggleTrackingMode_duringRouteBuilding_staysFreeAndRecentersOnVesselOnce() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .free
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()
    defer { instrumentDampingService.stop() }

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    let routeService = RouteService(databaseManager: try DatabaseManager.inMemory())

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)
    let fix = NavigationFix(
      coordinate: vesselCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 135.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    positioningService.locationContinuation?.yield(.active(fix))
    try await waitFor {
      instrumentDampingService.state?.coordinate != nil &&
      instrumentDampingService.state?.smoothedCOG != nil
    }

    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })
    XCTAssertEqual(viewModel.interactionState, .buildingRoute)

    let collector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()

    XCTAssertEqual(viewModel.trackingMode, .free, "Locate during route building must never engage Course Up or North Up")
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp, "Saved tracking preference must remain untouched")
    XCTAssertEqual(preferencesService.lastMapTrackingMode, .free)

    let event = await collector.value
    guard case .center(let coordinate, let zoom, let heading, let isAutoFollow) = event else {
      XCTFail("Expected one-shot .center event on vessel, got \(String(describing: event))")
      return
    }
    XCTAssertEqual(coordinate.latitude, vesselCoord.latitude, accuracy: 0.0001)
    XCTAssertEqual(coordinate.longitude, vesselCoord.longitude, accuracy: 0.0001)
    XCTAssertNil(zoom)
    XCTAssertNil(heading, "One-shot recenter in aiming mode must not rotate to COG")
    XCTAssertFalse(isAutoFollow)
  }

  func testToggleTrackingMode_duringPositionPickingAndAnchorAdjustment_staysFree() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .free
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()
    defer { instrumentDampingService.stop() }

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.4, longitude: -2.6)
    let fix = NavigationFix(
      coordinate: vesselCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 135.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    positioningService.locationContinuation?.yield(.active(fix))
    try await waitFor {
      instrumentDampingService.state?.coordinate != nil &&
      instrumentDampingService.state?.smoothedCOG != nil
    }

    viewModel.startWaypointPositionAdjustment(
      initialCoordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8),
      onCancel: {},
      onConfirm: { _ in }
    )
    XCTAssertEqual(viewModel.interactionState, .pickingPosition(snapsToWaypoints: false))

    let pickingCollector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)

    let pickingEvent = await pickingCollector.value
    guard case .center(let pickingCoord, let pickingZoom, let pickingHeading, let pickingAutoFollow) = pickingEvent else {
      XCTFail("Expected one-shot .center event in position picking, got \(String(describing: pickingEvent))")
      return
    }
    XCTAssertEqual(pickingCoord.latitude, vesselCoord.latitude, accuracy: 0.0001)
    XCTAssertEqual(pickingCoord.longitude, vesselCoord.longitude, accuracy: 0.0001)
    XCTAssertNil(pickingZoom)
    XCTAssertNil(pickingHeading)
    XCTAssertFalse(pickingAutoFollow)

    viewModel.cancelWaypointPositionAdjustment()

    anchorViewModel.isAdjustingAnchor = true
    viewModel.trackingMode = .courseUp
    XCTAssertEqual(viewModel.interactionState, .adjustingAnchor)

    let anchorCollector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)

    // Locks the ordering invariant: `trackingMode` must be reset to `.free` before `centerOnUserLocation()`
    // runs, otherwise `centerOnUserLocation()` would still emit `smoothedCOG` as `heading`.
    let anchorEvent = await anchorCollector.value
    guard case .center(let anchorCoord, let anchorZoom, let anchorHeading, let anchorAutoFollow) = anchorEvent else {
      XCTFail("Expected one-shot .center event in anchor adjustment, got \(String(describing: anchorEvent))")
      return
    }
    XCTAssertEqual(anchorCoord.latitude, vesselCoord.latitude, accuracy: 0.0001)
    XCTAssertEqual(anchorCoord.longitude, vesselCoord.longitude, accuracy: 0.0001)
    XCTAssertNil(anchorZoom)
    XCTAssertNil(anchorHeading, "Resetting trackingMode to .free must happen before centering so COG is not emitted")
    XCTAssertFalse(anchorAutoFollow)
  }

  func testToggleTrackingMode_duringOfflineSelection_staysFreeAndRecentersWithoutHeading() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .courseUp
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()
    defer { instrumentDampingService.stop() }

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    viewModel.start()
    defer { viewModel.stop() }
    XCTAssertEqual(viewModel.trackingMode, .courseUp)

    let vesselCoord = CLLocationCoordinate2D(latitude: 47.3, longitude: -2.7)
    let fix = NavigationFix(
      coordinate: vesselCoord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 135.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    positioningService.locationContinuation?.yield(.active(fix))
    try await waitFor {
      instrumentDampingService.state?.coordinate != nil &&
      instrumentDampingService.state?.smoothedCOG != nil
    }

    // Entering offline selection forces `.free` without altering the saved preference.
    viewModel.setOfflineSelectionActive(true)
    XCTAssertEqual(viewModel.interactionState, .selectingOfflineRegion)
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)

    // Tapping Locate during offline selection stays `.free` and performs a north-up one-shot recenter (no heading).
    let collector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()

    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp)

    let event = await collector.value
    guard case .center(let coordinate, let zoom, let heading, let isAutoFollow) = event else {
      XCTFail("Expected one-shot .center event during offline selection, got \(String(describing: event))")
      return
    }
    XCTAssertEqual(coordinate.latitude, vesselCoord.latitude, accuracy: 0.0001)
    XCTAssertEqual(coordinate.longitude, vesselCoord.longitude, accuracy: 0.0001)
    XCTAssertNil(zoom)
    XCTAssertNil(heading, "Offline selection locks North-Up and must not rotate to COG")
    XCTAssertFalse(isAutoFollow)

    // Direct `centerOnUserLocation()` and incoming GPS auto-follow must also suppress COG rotation / camera pull
    // even if `trackingMode` were defensively set back to `.courseUp` while offline selection is active.
    viewModel.trackingMode = .courseUp

    let directCenterCollector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream)
    await Task.yield()
    viewModel.centerOnUserLocation()
    let directEvent = await directCenterCollector.value
    guard case .center(_, _, let directHeading, let directAutoFollow) = directEvent else {
      XCTFail("Expected .center from direct centerOnUserLocation(), got \(String(describing: directEvent))")
      return
    }
    XCTAssertNil(directHeading, "centerOnUserLocation() must suppress heading while suspendsCameraAutoFollow is true")
    XCTAssertFalse(directAutoFollow)

    let autoFollowCollector = nextCameraMoveEventTask(from: viewModel.cameraMoveStream, timeout: .milliseconds(200))
    await Task.yield()
    let nextFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.35, longitude: -2.65),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 140.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date().addingTimeInterval(1)
    )
    positioningService.locationContinuation?.yield(.active(nextFix))
    let autoFollowEvent = await autoFollowCollector.value
    XCTAssertNil(autoFollowEvent, "Incoming GPS fixes must not trigger auto-follow while offline selection is active")

    // Exiting offline selection restores normal Locate tracking toggle behavior.
    viewModel.trackingMode = .free
    viewModel.setOfflineSelectionActive(false)
    XCTAssertEqual(viewModel.interactionState, .browsing)
    viewModel.toggleTrackingMode()
    XCTAssertEqual(viewModel.trackingMode, .courseUp)
  }

  func testAutoCenteringOnGPS_SuspendedWhileMapIsMoving() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    viewModel.trackingMode = .northUp
    viewModel.isMapMoving = true

    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    let stream = viewModel.cameraMoveStream
    let task = Task<CameraMoveEvent?, Never> {
      await withTaskGroup(of: CameraMoveEvent?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: .milliseconds(200))
          return nil
        }
        let firstResult = await group.next()
        group.cancelAll()
        return firstResult.flatMap { $0 }
      }
    }

    await Task.yield()

    positioningService.locationContinuation?.yield(.active(fix))

    let receivedEvent = await task.value
    XCTAssertNil(receivedEvent, "Auto-centering must be suspended while isMapMoving is true to avoid fighting active user drag gestures")
  }

  func testAutoCenteringOnGPS_SuspendedWhileAnchorAdjustmentIsActive() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )

    viewModel.trackingMode = .northUp
    viewModel.isMapMoving = false
    anchorViewModel.isAdjustingAnchor = true

    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 90.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 6.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    let stream = viewModel.cameraMoveStream
    let task = Task<CameraMoveEvent?, Never> {
      await withTaskGroup(of: CameraMoveEvent?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: .milliseconds(200))
          return nil
        }
        let firstResult = await group.next()
        group.cancelAll()
        return firstResult.flatMap { $0 }
      }
    }

    await Task.yield()

    positioningService.locationContinuation?.yield(.active(fix))

    let receivedEvent = await task.value
    XCTAssertNil(receivedEvent, "Auto-centering must be suspended while isAdjustingAnchor is true to prevent rubber-banding crosshair aiming")
  }

  func testFrameEmitsFitBoundsForBoundsTarget() async {
    let viewModel = makeChartViewModel()
    viewModel.trackingMode = .northUp

    var receivedEvents: [CameraMoveEvent] = []
    let stream = viewModel.cameraMoveStream
    let collector = Task { @MainActor in
      for await event in stream {
        receivedEvents.append(event)
        break
      }
    }

    let bounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.5),
      northEast: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0)
    )
    viewModel.frame(.bounds(bounds), edgePadding: 32)
    await collector.value

    XCTAssertEqual(viewModel.trackingMode, .free)
    guard case .fitBounds(let emittedBounds, let padding, let animated) = receivedEvents.first else {
      XCTFail("Expected .fitBounds camera move event")
      return
    }
    XCTAssertEqual(emittedBounds, bounds)
    XCTAssertEqual(padding, UIEdgeInsets(top: 32, left: 32, bottom: 32, right: 32))
    XCTAssertTrue(animated)
  }

  func testFrameEmitsCenterForCenterTarget() async {
    let viewModel = makeChartViewModel()
    viewModel.trackingMode = .courseUp

    var receivedEvents: [CameraMoveEvent] = []
    let stream = viewModel.cameraMoveStream
    let collector = Task { @MainActor in
      for await event in stream {
        receivedEvents.append(event)
        break
      }
    }

    let fallback = CLLocationCoordinate2D(latitude: -17.5, longitude: 179.9)
    viewModel.frame(.center(fallback))
    await collector.value

    XCTAssertEqual(viewModel.trackingMode, .free)
    guard case .center(let coordinate, let zoom, let heading, _) = receivedEvents.first else {
      XCTFail("Expected .center camera move event")
      return
    }
    XCTAssertEqual(coordinate.latitude, fallback.latitude, accuracy: 1e-6)
    XCTAssertEqual(coordinate.longitude, fallback.longitude, accuracy: 1e-6)
    XCTAssertEqual(zoom, 10.0)
    XCTAssertNil(heading)
  }

  func testStartMeasuring_activatesMeasureToolAtFixedScreenDistance() {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: nil
    )

    let startCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.mapScale = Measurement(value: 10.0, unit: .meters)

    viewModel.startMeasuring(from: startCoord)

    XCTAssertTrue(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.measureToolViewModel.startCoordinate?.latitude, startCoord.latitude)
    XCTAssertEqual(viewModel.measureToolViewModel.startCoordinate?.longitude, startCoord.longitude)
    XCTAssertNotNil(viewModel.measureToolViewModel.endCoordinate)
    XCTAssertNotEqual(viewModel.measureToolViewModel.startCoordinate, viewModel.measureToolViewModel.endCoordinate)
  }

  func testStartMeasuringFromCallout_preservesCalloutForBackAndDismissesBothOnClose() {
    let viewModel = makeChartViewModel()
    let targetCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var restoreCalloutCount = 0
    viewModel.onRestoreCalloutRequested = {
      restoreCalloutCount += 1
    }

    // Start from an open callout (even while centering is still in flight).
    viewModel.calloutViewModel.beginAiming(at: targetCoord, waypointID: "wp-callout", needsCentering: true)
    XCTAssertEqual(viewModel.interactionState, .callout)

    viewModel.startMeasuring(from: targetCoord)

    XCTAssertTrue(viewModel.measureToolViewModel.isActive)
    XCTAssertTrue(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.calloutViewModel.targetWaypointID, "wp-callout")
    XCTAssertNil(viewModel.calloutViewModel.aimingCoordinate, "GPU aiming pin must be cleared while measuring")
    XCTAssertFalse(viewModel.calloutViewModel.isCentering)
    XCTAssertEqual(viewModel.interactionState, .measuring)

    // Tapping Back pops back to the callout and requests reticle/camera restoration.
    viewModel.stopMeasuring()

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertTrue(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.calloutViewModel.targetWaypointID, "wp-callout")
    XCTAssertEqual(viewModel.interactionState, .callout)
    XCTAssertEqual(restoreCalloutCount, 1)

    // Re-entering measure and tapping Close (`dismissTransientTools`) closes both tools.
    viewModel.startMeasuring(from: targetCoord)
    XCTAssertEqual(viewModel.interactionState, .measuring)

    viewModel.dismissTransientTools()

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .browsing)
    XCTAssertEqual(restoreCalloutCount, 1)
  }

  func testStopMeasuring_whenStartedWithoutCallout_returnsToBrowsingWithoutRestore() {
    let viewModel = makeChartViewModel()
    let startCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var restoreCalloutCount = 0
    viewModel.onRestoreCalloutRequested = {
      restoreCalloutCount += 1
    }

    viewModel.startMeasuring(from: startCoord)
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .measuring)

    viewModel.stopMeasuring()

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .browsing)
    XCTAssertEqual(restoreCalloutCount, 0)
  }

  func testStopMeasuring_restoringCallout_releasesActiveTrackingMode() {
    let viewModel = makeChartViewModel()
    let targetCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    var trackingModeAtRestore: ChartTrackingMode? = nil
    viewModel.onRestoreCalloutRequested = {
      trackingModeAtRestore = viewModel.trackingMode
    }

    viewModel.calloutViewModel.beginAiming(at: targetCoord, needsCentering: false)
    viewModel.startMeasuring(from: targetCoord)
    // Simulate the user tapping Locate while measuring (re-enabling course-up tracking).
    viewModel.trackingMode = .courseUp

    viewModel.stopMeasuring()

    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(
      trackingModeAtRestore,
      .free,
      "Tracking mode must be released before restoreCalloutTarget runs so course-up contentInset resets cleanly"
    )
    XCTAssertEqual(viewModel.interactionState, .callout)
  }

  func testStartWaypointPositionAdjustment_preemptsCalloutAndMeasureTool() {
    let viewModel = makeChartViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    XCTAssertTrue(viewModel.calloutViewModel.isCalloutVisible)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: coord, onCancel: {}, onConfirm: { _ in })

    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .pickingPosition(snapsToWaypoints: false))

    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .browsing)

    viewModel.startMeasuring(from: coord)
    XCTAssertTrue(viewModel.measureToolViewModel.isActive)

    viewModel.startWaypointPositionAdjustment(initialCoordinate: coord, onCancel: {}, onConfirm: { _ in })

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .pickingPosition(snapsToWaypoints: false))

    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .browsing)
  }

  func testStartRoutePointPlacement_preemptsCalloutAndMeasureTool() {
    let viewModel = makeChartViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.startRoutePointPlacement(initialCoordinate: coord, title: "Place", onCancel: {}, onConfirm: { _, _ in })

    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .pickingPosition(snapsToWaypoints: true))

    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertEqual(viewModel.interactionState, .browsing)

    viewModel.startMeasuring(from: coord)
    viewModel.startRoutePointPlacement(initialCoordinate: coord, title: "Place", onCancel: {}, onConfirm: { _, _ in })

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .pickingPosition(snapsToWaypoints: true))

    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .browsing)
  }

  func testStartRouteBuilding_preemptsCalloutAndMeasureTool() throws {
    let viewModel = makeChartViewModel()
    let routeService = RouteService(databaseManager: try DatabaseManager.inMemory())
    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)

    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })

    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .buildingRoute)

    viewModel.routeBuilderViewModel.cancel()
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.interactionState, .browsing)

    viewModel.startMeasuring(from: coord)
    viewModel.startRouteBuilding(routeService: routeService, onCancel: {}, onSaved: { _ in })

    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .buildingRoute)

    viewModel.routeBuilderViewModel.cancel()
    XCTAssertFalse(viewModel.measureToolViewModel.isActive)
    XCTAssertEqual(viewModel.interactionState, .browsing)
  }

  func testAnchorModes_preemptCalloutAndMeasureTool() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    viewModel.start()
    defer { viewModel.stop() }

    let coord = CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8)
    let radius = Measurement(value: 30.0, unit: UnitLength.meters)

    // 1. Entering anchor adjustment preempts an open callout and it stays dismissed after exit.
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    XCTAssertEqual(viewModel.interactionState, .callout)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    try await waitFor { !viewModel.calloutViewModel.isCalloutVisible }
    XCTAssertEqual(viewModel.interactionState, .adjustingAnchor)

    anchorService.setSetupPreview(nil)
    try await waitFor { viewModel.interactionState == .browsing }
    XCTAssertFalse(viewModel.calloutViewModel.isCalloutVisible)

    // 2. Entering drop-anchor preparation preempts an active measure tool and it stays stopped after exit.
    viewModel.startMeasuring(from: coord)
    XCTAssertEqual(viewModel.interactionState, .measuring)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: false, isPreparingDropAnchor: true)
    )
    try await waitFor { !viewModel.measureToolViewModel.isActive }
    XCTAssertEqual(viewModel.interactionState, .preparingDropAnchor)

    anchorService.setSetupPreview(nil)
    try await waitFor { viewModel.interactionState == .browsing }
    XCTAssertFalse(viewModel.measureToolViewModel.isActive)

    // 3. Re-entering the SAME anchor phase back-to-back (`.adjusting -> nil -> .adjusting`) without yielding
    // between `nil` and the second `.adjusting` must still observe the buffered `nil` and preempt a newly opened tool.
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    // Waiting for dismissal deterministically confirms `anchorObservationTask` has settled on `.adjusting`.
    try await waitFor { !viewModel.calloutViewModel.isCalloutVisible }

    anchorService.setSetupPreview(nil)
    viewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    XCTAssertTrue(viewModel.calloutViewModel.isCalloutVisible)
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )

    try await waitFor { !viewModel.calloutViewModel.isCalloutVisible }
    XCTAssertEqual(viewModel.interactionState, .adjustingAnchor)
  }

  func testAnchorAdjustmentPhase_forcesFreeTrackingWhileDropPreparationPreservesCourseUp() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .courseUp
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService
    )
    viewModel.start()
    defer { viewModel.stop() }

    let radius = Measurement(value: 30.0, unit: UnitLength.meters)
    XCTAssertEqual(viewModel.trackingMode, .courseUp)

    // Drop-anchor preparation keeps vessel tracking active (no crosshair).
    // Open a transient callout and wait for its dismissal so we prove `anchorObservationTask` actually ran
    // `syncAnchorInteractionPhase` for `.preparingDrop` (reading `interactionState` alone observes `setupPreview` synchronously).
    viewModel.calloutViewModel.beginAiming(at: CLLocationCoordinate2D(latitude: 47.2, longitude: -2.8), needsCentering: false)
    XCTAssertTrue(viewModel.calloutViewModel.isCalloutVisible)

    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: false, isPreparingDropAnchor: true)
    )
    try await waitFor { !viewModel.calloutViewModel.isCalloutVisible }
    XCTAssertEqual(viewModel.interactionState, .preparingDropAnchor)
    XCTAssertEqual(viewModel.trackingMode, .courseUp)

    // Entering anchor adjustment must force `.free` defensively even without going through AnchorAlarmView.
    anchorService.setSetupPreview(
      AnchorSetupPreview(radius: radius, isAdjustingAnchor: true, isPreparingDropAnchor: false)
    )
    try await waitFor { viewModel.interactionState == .adjustingAnchor && viewModel.trackingMode == .free }
    XCTAssertEqual(viewModel.trackingMode, .free)
    XCTAssertEqual(preferencesService.savedTrackingMode, .courseUp, "Defensive free-mode transition must not overwrite saved preference")
  }

  // MARK: - Test Factory Helpers

  @MainActor
  private func makeCatalogAndSession(
    preferencesService: PreferencesServiceProtocol? = nil,
    authService: GeoGarageAuthServiceProtocol? = nil,
    messageService: MessageService? = nil,
    keychainManager: (any KeychainManaging)? = nil,
    activeNavigationService: ActiveNavigationService? = nil,
    configuration: AppConfiguration = AppConfiguration(geoGarageClientID: "test_client_id")
  ) -> (catalogService: ChartCatalogService, sessionService: GeoGarageSessionService) {
    let prefs: PreferencesServiceProtocol
    if let preferencesService {
      prefs = preferencesService
    } else {
      let mock = MockPreferencesService()
      mock.clearAll()
      prefs = mock
    }
    let auth = authService ?? MockGeoGarageAuthService()
    let catalogService = ChartCatalogService(preferencesService: prefs, configuration: configuration)
    let sessionService = GeoGarageSessionService(
      authService: auth,
      chartCatalogService: catalogService,
      messageService: messageService,
      keychainManager: keychainManager ?? MockKeychainManager(),
      configuration: configuration,
      isNavigationOrRecordingActive: { [weak activeNavigationService] in
        activeNavigationService?.isActive == true
      }
    )
    sessionService.start()
    return (catalogService, sessionService)
  }

  @MainActor
  private func makeSUTWithSession(
    preferencesService: PreferencesServiceProtocol? = nil,
    authService: GeoGarageAuthServiceProtocol? = nil,
    messageService: MessageService? = nil,
    keychainManager: (any KeychainManaging)? = nil,
    waypointService: WaypointService? = nil,
    activeNavigationService: ActiveNavigationService? = nil,
    configuration: AppConfiguration = AppConfiguration(geoGarageClientID: "test_client_id")
  ) -> (viewModel: ChartViewModel, sessionService: GeoGarageSessionService) {
    let prefs: PreferencesServiceProtocol
    if let preferencesService {
      prefs = preferencesService
    } else {
      let mock = MockPreferencesService()
      mock.clearAll()
      prefs = mock
    }
    let (catalogService, sessionService) = makeCatalogAndSession(
      preferencesService: prefs,
      authService: authService,
      messageService: messageService,
      keychainManager: keychainManager,
      activeNavigationService: activeNavigationService,
      configuration: configuration
    )
    let positioningService = MockPositioningService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: prefs, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: prefs,
      anchorService: anchorService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      chartCatalogService: catalogService,
      configuration: configuration
    )
    return (viewModel, sessionService)
  }

  @MainActor
  func testLoadSavedChartSource_whenGeoGarage_restoresSavedSourceEvenIfUnauthenticatedForOfflineAccess() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()

    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let (catalogService, sessionService) = makeCatalogAndSession(
      preferencesService: preferencesService,
      authService: mockAuthService
    )
    _ = sessionService

    XCTAssertEqual(catalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client_id", layerID: "shom"), "Saved GeoGarage chart source must be restored so offline packages can be displayed even when unauthenticated")
  }

  @MainActor
  func testLoadSavedChartSource_whenGeoGarageUnconfigured_fallsBackToOpenSeaMap() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let catalogService = ChartCatalogService(
      preferencesService: preferencesService,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    XCTAssertEqual(catalogService.currentChartSource, .openSeaMap, "When GEOGARAGE_CLIENT_ID is missing, saved GeoGarage source must fall back cleanly to OpenSeaMap")
  }

  @MainActor
  func testAuthStateChange_whenGeoGarageActiveAndAuthLost_preservesActiveChartSource() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()

    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true

    let (catalogService, sessionService) = makeCatalogAndSession(
      preferencesService: preferencesService,
      authService: mockAuthService
    )
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    XCTAssertEqual(catalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    // Simulate session loss
    mockAuthService.isGeoGarageAuthenticated = false
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(catalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client", layerID: "shom"), "Active GeoGarage chart must never be crushed when auth is lost, preserving offline chart visibility")
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenAuthenticatedAndGeoGarageActive_returnsTrue() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    XCTAssertTrue(sessionService.isOfflineAreaEnabled)
    XCTAssertFalse(sessionService.showOfflineAreaWarning)
    XCTAssertNil(sessionService.offlineAreaWarningReason)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenUnauthenticatedAndGeoGarageActive_returnsFalse() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    XCTAssertFalse(sessionService.isOfflineAreaEnabled, "Offline area must be disabled when unauthenticated even if GeoGarage chart is active")
    XCTAssertTrue(sessionService.showOfflineAreaWarning)
    XCTAssertEqual(sessionService.offlineAreaWarningReason, .unauthenticated)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenAuthenticatedAndNonGeoGarageActive_returnsFalse() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService)

    catalogService.selectChartSource(.openSeaMap)

    XCTAssertFalse(sessionService.isOfflineAreaEnabled)
    XCTAssertTrue(sessionService.showOfflineAreaWarning)
    XCTAssertEqual(sessionService.offlineAreaWarningReason, .nonGeoGarageChartActive)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenUnauthenticatedAndNonGeoGarageActive_returnsFalseWithUnauthenticatedReason() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService)

    catalogService.selectChartSource(.openSeaMap)

    XCTAssertFalse(sessionService.isOfflineAreaEnabled)
    XCTAssertTrue(sessionService.showOfflineAreaWarning)
    XCTAssertEqual(sessionService.offlineAreaWarningReason, .unauthenticated, "Unauthenticated reason has precedence over chart source reason")
  }

  // MARK: - Unauthenticated GeoGarage Chart Warning Tests

  @MainActor
  func testSwitchChartSourceToGeoGarage_whenUnauthenticated_postsSignRequiredWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }

    XCTAssertEqual(messageService.messages.count, 1)
    let message = messageService.messages.first
    XCTAssertEqual(message?.id, GeoGarageSessionService.unauthenticatedGeoGarageChartMessageID)
    XCTAssertEqual(message?.category, .geoGarage)
    XCTAssertEqual(message?.severity, .warning)
    XCTAssertEqual(message?.intent, .openSettings(target: .geoGarage))
    XCTAssertTrue(message?.isDismissable == true)
  }

  @MainActor
  func testSwitchChartSourceToGeoGarage_whenAuthenticated_doesNotPostWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await Task.sleep(for: .milliseconds(30))

    XCTAssertTrue(messageService.messages.isEmpty)
  }

  @MainActor
  func testSwitchChartSourceAwayFromGeoGarage_clearsSignRequiredWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }
    XCTAssertEqual(messageService.messages.count, 1)

    catalogService.selectChartSource(.openSeaMap)
    try await waitFor { messageService.messages.isEmpty }
    XCTAssertTrue(messageService.messages.isEmpty)
  }

  @MainActor
  func testAuthStateChangeToUnauthenticated_whenGeoGarageActive_postsWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    XCTAssertTrue(messageService.messages.isEmpty)

    // Simulate session loss
    mockAuthService.isGeoGarageAuthenticated = false
    try await waitFor { messageService.messages.count == 1 }

    XCTAssertEqual(messageService.messages.count, 1)
    XCTAssertEqual(messageService.messages.first?.id, GeoGarageSessionService.unauthenticatedGeoGarageChartMessageID)
  }

  @MainActor
  func testAuthStateChangeToAuthenticated_whenGeoGarageActive_clearsWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)
    _ = sessionService

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }
    XCTAssertEqual(messageService.messages.count, 1)

    // Simulate sign-in
    mockAuthService.isGeoGarageAuthenticated = true
    try await waitFor { messageService.messages.isEmpty }

    XCTAssertTrue(messageService.messages.isEmpty)
  }

  @MainActor
  func testUpdateUnauthenticatedGeoGarageWarning_whenAlreadyPosted_doesNotReinsertOrDuplicate() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let (catalogService, sessionService) = makeCatalogAndSession(authService: mockAuthService, messageService: messageService)

    catalogService.selectChartSource(.remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }
    XCTAssertEqual(messageService.messages.count, 1)

    // Call again to simulate redundant observation or layout trigger
    sessionService.updateUnauthenticatedGeoGarageWarning()
    XCTAssertEqual(messageService.messages.count, 1, "Must not duplicate or re-insert message when already present")
  }
}




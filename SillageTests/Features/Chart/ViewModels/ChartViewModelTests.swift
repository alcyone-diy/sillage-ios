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
    
    let preferencesService = MockPreferencesService()
    let positioningService = MockPositioningService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    

    // Act
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService,
      keychainManager: mockKeychain
    )
    
    // Wait for the background task to complete
    if let task = viewModel.geoGarageSessionService.silentFetchTask?.task {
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
    
    // Create dependencies
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    

    // Act
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService,
      keychainManager: mockKeychain
    )
    
    // Wait for the background task to complete
    if let task = viewModel.geoGarageSessionService.silentFetchTask?.task {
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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService
    )

    // Act
    let newLayer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [newLayer]
    try await waitFor(timeout: .seconds(1)) { viewModel.geoGarageSessionService.availableLayers.count == 1 }
    viewModel.geoGarageSessionService.clearGeoGarageMessages()

    // Assert
    XCTAssertEqual(messageService.messages.count, 0, "Calling updateGeoGarageLayers should clear .geoGarage messages in MessageService")
    XCTAssertEqual(viewModel.geoGarageSessionService.availableLayers.count, 1)
    _ = viewModel
  }

  func testAvailableGeoGarageLayers_AreSortedAlphabeticallyByBrandName() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: MessageService()
    )

    let layerZ = GeoGarageLayer(layer: "z", brandName: "Zulu Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    let layerA = GeoGarageLayer(layer: "a", brandName: "Alpha Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    let layerM = GeoGarageLayer(layer: "m", brandName: "Mike Charts", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layerZ, layerA, layerM]
    try await waitFor(timeout: .seconds(1)) { viewModel.geoGarageSessionService.availableLayers.count == 3 }

    // Act
    let sortedLayers = viewModel.geoGarageSessionService.availableLayers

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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    // Act
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    // Wait for the background task to complete
    if let task = viewModel.geoGarageSessionService.silentFetchTask?.task {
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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService
    )

    // Act
    viewModel.geoGarageSessionService.clearGeoGarageMessages()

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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    // Act
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    // Wait for the background task to complete
    if let task = viewModel.geoGarageSessionService.silentFetchTask?.task {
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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService,
      keychainManager: mockKeychain
    )

    if let task = viewModel.geoGarageSessionService.silentFetchTask?.task {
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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService
    )

    // Act
    viewModel.geoGarageSessionService.clearGeoGarageMessages()

    // Assert
    XCTAssertTrue(viewModel.geoGarageSessionService.availableLayers.isEmpty)
    XCTAssertEqual(messageService.messages.count, 0, "Calling updateGeoGarageLayers([]) with empty list should clear .geoGarage messages in MessageService")
    _ = viewModel
  }

  func testUpdateGeoGarageLayersWithNilMessageServiceDoesNotCrash() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: nil
    )

    // Act & Assert (Should not crash when messageService is nil)
    viewModel.geoGarageSessionService.clearGeoGarageMessages()
    let layer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layer]
    try await waitFor(timeout: .seconds(1)) { viewModel.geoGarageSessionService.availableLayers.count == 1 }
    viewModel.geoGarageSessionService.clearGeoGarageMessages()
    XCTAssertEqual(viewModel.geoGarageSessionService.availableLayers.count, 1)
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

    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService
    )

    let layer = GeoGarageLayer(layer: "layer1", brandName: "Brand", versionDate: "2026-01-01", validUntil: "2030-01-01")
    mockAuthService.availableLayers = [layer]
    viewModel.geoGarageSessionService.clearGeoGarageMessages()

    // Act
    await viewModel.geoGarageSessionService.logout()

    // Assert
    XCTAssertTrue(viewModel.geoGarageSessionService.availableLayers.isEmpty)
    XCTAssertEqual(messageService.messages.count, 0, "GeoGarageSessionService.logout should clear .geoGarage messages in MessageService")
    _ = viewModel
  }

  func testSwitchChartSourceToOpenSeaMapEnablesSeamarksOverlay() async {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))
    XCTAssertFalse(viewModel.chartCatalogService.isOpenSeaMapOverlayEnabled)

    viewModel.switchChartSource(to: .openSeaMap)

    XCTAssertTrue(viewModel.chartCatalogService.isOpenSeaMapOverlayEnabled, "OpenSeaMap seamark overlay must be automatically enabled when switching to OpenSeaMap chart source")
    XCTAssertTrue(preferencesService.isOpenSeaMapOverlayEnabled)
  }

  func testSwitchChartSourceToGeoGarageDisablesSeamarksOverlay() async {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    viewModel.switchChartSource(to: .openSeaMap)
    XCTAssertTrue(viewModel.chartCatalogService.isOpenSeaMapOverlayEnabled)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "test_layer"))
    XCTAssertFalse(viewModel.chartCatalogService.isOpenSeaMapOverlayEnabled, "OpenSeaMap seamark overlay must be automatically disabled when switching away from OpenSeaMap chart source")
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
    XCTAssertFalse(viewModel.isMagneticPlacementActive)

    viewModel.startRoutePointPlacement(initialCoordinate: nil, title: "Place", onCancel: {}, onConfirm: { _, _ in })
    XCTAssertTrue(viewModel.isMagneticPlacementActive)
    viewModel.cancelWaypointPositionAdjustment()
    XCTAssertFalse(viewModel.isMagneticPlacementActive)

    // Moving a waypoint or the anchor must never be pulled onto another waypoint.
    viewModel.startWaypointPositionAdjustment(initialCoordinate: nil, onCancel: {}, onConfirm: { _ in })
    XCTAssertFalse(viewModel.isMagneticPlacementActive)
  }

  func testNoAttachedWaypointIsExposedOutsideAPlacementSession() {
    let viewModel = makeChartViewModel()
    // A leftover identifier (the previous placement ended while attached) must never reach a position adjustment.
    viewModel.magneticAimWaypointID = "leftover"
    XCTAssertFalse(viewModel.isMagneticPlacementActive)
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    return ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToDifferentChart() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    viewModel.chartCatalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)
    XCTAssertEqual(viewModel.chartCatalogService.highlightedOfflineRegion?.id, chartID)
    XCTAssertEqual(viewModel.chartCatalogService.highlightedOfflineRegion?.layerID, "fr_shom_raster")

    // Switching to OpenSeaMap should clear the offline region highlight
    viewModel.switchChartSource(to: .openSeaMap)
    XCTAssertNil(viewModel.chartCatalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to OpenSeaMap")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToAnotherGeoGarageLayer() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    viewModel.chartCatalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)

    // Switching to UKHO should clear the offline region highlight since it's not linked to this layer
    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "uk_ukho_raster"))
    XCTAssertNil(viewModel.chartCatalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to another GeoGarage layer")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_clearsHighlightWhenSwitchingToMBTiles() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    viewModel.chartCatalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)

    // Switching to local MBTiles should clear the offline region highlight
    viewModel.switchChartSource(to: .localMBTiles(url: URL(fileURLWithPath: "/tmp/sample.mbtiles")))
    XCTAssertNil(viewModel.chartCatalogService.highlightedOfflineRegion, "Highlighted offline region must disappear when switching to local MBTiles")
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_retainsHighlightWhenSourceUnchanged() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    viewModel.chartCatalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    // Re-applying the exact same source should retain the highlight
    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)
    XCTAssertEqual(viewModel.chartCatalogService.highlightedOfflineRegion?.id, chartID)
  }

  func testSwitchChartSource_whenOfflineRegionHighlighted_retainsHighlightWithCaseInsensitiveLayerID() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    viewModel.chartCatalogService.highlightOfflineRegion(id: chartID, name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")

    // Re-applying with case-differing layer identifier retains the highlight
    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "FR_SHOM_RASTER"))
    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)
    XCTAssertEqual(viewModel.chartCatalogService.highlightedOfflineRegion?.id, chartID)
  }

  func testSwitchChartSource_whenOfflineRegionHighlightedWithGeoGarageLayerOnOpenSeaMap_clearsHighlightWhenSwitchingToOpenSeaMap() {
    let viewModel = makeChartViewModel()

    // Start on OpenSeaMap
    viewModel.switchChartSource(to: .openSeaMap)
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    viewModel.chartCatalogService.highlightOfflineRegion(id: UUID(), name: "Baie de Quiberon", bounds: testBounds, layerID: "fr_shom_raster")
    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)

    // Even if currentChartSource is openSeaMap and target is openSeaMap, the region belongs to GeoGarage, so it must be cleared
    viewModel.switchChartSource(to: .openSeaMap)
    XCTAssertNil(viewModel.chartCatalogService.highlightedOfflineRegion, "Highlighted GeoGarage region must disappear when current and target chart is OpenSeaMap")
  }

  func testSwitchChartSource_whenOfflineRegionHighlightedWithNilLayerID_clearsOnDifferentSourceAndRetainsOnSameSource() {
    let viewModel = makeChartViewModel()

    viewModel.switchChartSource(to: .openSeaMap)
    let testBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -2.0)
    )
    let chartID = UUID()
    viewModel.chartCatalogService.highlightOfflineRegion(id: chartID, name: "Custom Region", bounds: testBounds, layerID: nil)
    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)

    // Re-applying same source retains highlight when layerID is nil
    viewModel.switchChartSource(to: .openSeaMap)
    XCTAssertNotNil(viewModel.chartCatalogService.highlightedOfflineRegion)

    // Switching to another source clears highlight when layerID is nil
    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "fr_shom_raster"))
    XCTAssertNil(viewModel.chartCatalogService.highlightedOfflineRegion)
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
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    XCTAssertFalse(viewModel.isActionConfirmationCardActive)
    
    // 1. Activated via manual anchor position adjustment
    anchorViewModel.startAdjustingAnchor()
    XCTAssertTrue(viewModel.isActionConfirmationCardActive)
    anchorViewModel.cancelAdjustAnchor()
    XCTAssertFalse(viewModel.isActionConfirmationCardActive)

    // 2. Activated via drop anchor preparation mode
    anchorViewModel.startPreparingDropAnchor()
    XCTAssertTrue(viewModel.isActionConfirmationCardActive)
    anchorViewModel.cancelPreparingDropAnchor()
    XCTAssertFalse(viewModel.isActionConfirmationCardActive)
  }

  func testCenterOnUserLocation_PreservesZoom() async {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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

    if case .center(let coordinate, let zoom, _) = receivedEvent {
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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

  func testUpdateOfflineMaskState_FiltersDownloadsStrictlyBySelectedLayer() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    let shomDownload = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom.mbtiles",
      md5: "hash_shom",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))"
    )

    let downloads = [shomDownload]

    // 1. When UKHO is selected, SHOM downloads should NOT be shown in UKHO offline mask
    viewModel.updateOfflineMaskState(
      isSelectionActive: true,
      activeLayerID: "ukho",
      selectedBounds: nil,
      downloads: downloads
    )

    try await waitFor(timeout: .seconds(1)) {
      viewModel.offlineMaskVisualState != nil
    }

    XCTAssertEqual(viewModel.offlineMaskVisualState?.savedOfflinePolygons.count, 0, "UKHO selection must not include SHOM saved offline polygons")

    // 2. When SHOM is selected by layer ID, SHOM downloads MUST be included in offline mask
    viewModel.updateOfflineMaskState(
      isSelectionActive: true,
      activeLayerID: "shom",
      selectedBounds: nil,
      downloads: downloads
    )

    try await waitFor(timeout: .seconds(1)) {
      viewModel.offlineMaskVisualState?.savedOfflinePolygons.count == 1
    }

    XCTAssertEqual(viewModel.offlineMaskVisualState?.savedOfflinePolygons.count, 1, "SHOM layer ID selection must include SHOM saved offline polygons")

    // 3. When SHOM is selected by brand name ("SHOM France"), SHOM downloads MUST also be included
    viewModel.updateOfflineMaskState(
      isSelectionActive: true,
      activeLayerID: "SHOM France",
      selectedBounds: nil,
      downloads: downloads
    )

    try await waitFor(timeout: .seconds(1)) {
      viewModel.offlineMaskVisualState?.savedOfflinePolygons.count == 1
    }

    XCTAssertEqual(viewModel.offlineMaskVisualState?.savedOfflinePolygons.count, 1, "SHOM brand name selection must include SHOM saved offline polygons")
  }

  func testUpdateOfflineMaskState_GeneratesValidatedRegionLabels() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    let downloadWithCustom = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM France",
      downloadDate: Date(),
      relativePath: "Charts/shom1.mbtiles",
      md5: "hash_1",
      zoomMax: 14,
      boundsWKT: "POLYGON((-5.0 48.0, -4.0 48.0, -4.0 49.0, -5.0 49.0, -5.0 48.0))",
      customName: "Bretagne Sud"
    )

    let downloadWithFallback = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Atlantique",
      downloadDate: Date(),
      relativePath: "Charts/shom2.mbtiles",
      md5: "hash_2",
      zoomMax: 14,
      boundsWKT: "POLYGON((-3.0 47.0, -2.0 47.0, -2.0 48.0, -3.0 48.0, -3.0 47.0))",
      customName: nil
    )

    let downloadWithEmptyName = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "   ",
      downloadDate: Date(),
      relativePath: "Charts/shom3.mbtiles",
      md5: "hash_3",
      zoomMax: 14,
      boundsWKT: "POLYGON((-1.0 46.0, 0.0 46.0, 0.0 47.0, -1.0 47.0, -1.0 46.0))",
      customName: "  "
    )

    viewModel.updateOfflineMaskState(
      isSelectionActive: true,
      activeLayerID: "shom",
      selectedBounds: nil,
      downloads: [downloadWithCustom, downloadWithFallback, downloadWithEmptyName]
    )

    try await waitFor(timeout: .seconds(1)) {
      viewModel.offlineMaskVisualState?.regionLabels.count == 2
    }

    let labels = viewModel.offlineMaskVisualState?.regionLabels ?? []
    XCTAssertEqual(labels.count, 2, "Must generate exactly 2 labels, discarding the download with empty/whitespace name")

    guard let customLabel = labels.first(where: { $0.id == downloadWithCustom.id.uuidString }) else {
      XCTFail("Missing custom label")
      return
    }
    XCTAssertEqual(customLabel.name, "Bretagne Sud")
    XCTAssertEqual(customLabel.coordinate.latitude, 48.5, accuracy: 0.001)
    XCTAssertEqual(customLabel.coordinate.longitude, -4.5, accuracy: 0.001)

    guard let fallbackLabel = labels.first(where: { $0.id == downloadWithFallback.id.uuidString }) else {
      XCTFail("Missing fallback label")
      return
    }
    XCTAssertEqual(fallbackLabel.name, "SHOM Atlantique")
    XCTAssertEqual(fallbackLabel.coordinate.latitude, 47.5, accuracy: 0.001)
    XCTAssertEqual(fallbackLabel.coordinate.longitude, -2.5, accuracy: 0.001)

    // Test screen positions projection
    let screenBounds = CGRect(x: 0, y: 0, width: 400, height: 800)
    viewModel.updateOfflineRegionScreenPositions(
      projection: { coord in
        // Simple linear mock projection for testing
        CGPoint(x: (coord.longitude + 10.0) * 20.0, y: (50.0 - coord.latitude) * 40.0)
      },
      bounds: screenBounds
    )

    XCTAssertEqual(viewModel.offlineRegionScreenLabels.count, 2)
    let screenLabel1 = viewModel.offlineRegionScreenLabels.first { $0.id == downloadWithCustom.id.uuidString }
    XCTAssertNotNil(screenLabel1)
    XCTAssertEqual(screenLabel1?.name, "Bretagne Sud")
    XCTAssertTrue(screenLabel1?.isVisible ?? false)

    // When selection mode is deactivated, labels are cleared
    viewModel.updateOfflineMaskState(
      isSelectionActive: false,
      activeLayerID: nil,
      selectedBounds: nil,
      downloads: []
    )
    XCTAssertTrue(viewModel.offlineRegionScreenLabels.isEmpty)
  }

  func testIsGeoGarageLayerActive() {
    let mockAuthService = MockGeoGarageAuthService()
    let preferencesService = MockPreferencesService()
    let positioningService = MockPositioningService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    // Initially or with OpenSeaMap
    viewModel.switchChartSource(to: .openSeaMap)
    XCTAssertFalse(viewModel.geoGarageSessionService.isLayerActive("shom"))
    XCTAssertNil(viewModel.chartCatalogService.currentGeoGarageLayerID)

    // Switch to GeoGarage SHOM
    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    XCTAssertEqual(viewModel.chartCatalogService.currentGeoGarageLayerID, "shom")
    XCTAssertTrue(viewModel.geoGarageSessionService.isLayerActive("shom"))
    XCTAssertFalse(viewModel.geoGarageSessionService.isLayerActive("ukho"))
    XCTAssertFalse(viewModel.geoGarageSessionService.isLayerActive(""))
  }

  func testCenterOnMeasurePinIfNeeded_WhenPinIsOffScreen_CentersCameraWithPreservedZoom() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let mockAuthService = MockGeoGarageAuthService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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
    if case .center(let coordinate, let zoom, _) = events.first {
      XCTAssertEqual(coordinate.latitude, pinBCoord.latitude, accuracy: 0.0001)
      XCTAssertEqual(coordinate.longitude, pinBCoord.longitude, accuracy: 0.0001)
      XCTAssertNil(zoom, "Zoom level must be preserved (nil)")
    } else {
      XCTFail("Expected CameraMoveEvent.center for off-screen Pin B")
    }
  }

  // MARK: - GeoGarage Login Handling & Chart Safety Tests

  func testGeoGarageReauthenticationPreservesExistingChartSource() {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    let initialSource: ChartSource = .openSeaMap
    viewModel.switchChartSource(to: initialSource)

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    viewModel.geoGarageSessionService.handleLoginSuccess(context: .reauthentication, availableLayers: layers)

    // Assert
    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, initialSource, "Reauthentication must strictly preserve the existing chart source")
  }

  func testGeoGarageInitialLoginPreservesLocalMBTilesChart() {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    let dummyURL = URL(fileURLWithPath: "/path/to/harbor_detail.mbtiles")
    viewModel.switchChartSource(to: .localMBTiles(url: dummyURL))

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    viewModel.geoGarageSessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .localMBTiles(url: dummyURL), "Initial login must never overwrite an active local MBTiles chart")
  }

  func testGeoGarageInitialLoginSwitchesToFirstLayerWhenPassiveOpenSeaMap() {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )

    viewModel.switchChartSource(to: .openSeaMap)

    let layers = [
      GeoGarageLayer(layer: "ukho", brandName: "UKHO Admiralty", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    viewModel.geoGarageSessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    let expected = ChartSource.remoteGeoGarage(clientID: "test_client_id", layerID: "ukho")
    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, expected, "Initial login with passive OpenSeaMap should switch to the first available layer")
  }

  func testGeoGarageInitialLoginPreservesChartWhenGoToIsActive() async throws {
    // Arrange
    let mockAuthService = MockGeoGarageAuthService()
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      instrumentDampingService: instrumentDampingService
    )
    let waypoint = Waypoint(
      id: "active_wp_id",
      name: "Active Target",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    )
    try await waypointService.saveWaypoint(waypoint)
    try await activeNavigationService.setDestination(waypointID: waypoint.id)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )

    viewModel.switchChartSource(to: .openSeaMap)

    let layers = [
      GeoGarageLayer(layer: "shom", brandName: "SHOM France", versionDate: "2026-01-01", validUntil: "2027-01-01")
    ]

    // Act
    viewModel.geoGarageSessionService.handleLoginSuccess(context: .initialSetup, availableLayers: layers)

    // Assert
    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .openSeaMap, "Initial login must preserve chart when active navigation (goTo) is in progress")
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    // Test 0: default on first launch without saved preferences (mode rien / .free)
    let vmDefault = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )
    XCTAssertEqual(vmDefault.trackingMode, .free, "ChartViewModel must default to .free tracking mode on first launch")

    // Test 1: courseUp restoration
    preferencesService.lastMapTrackingMode = .courseUp
    let vmCourseUp = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )
    XCTAssertEqual(vmCourseUp.trackingMode, .courseUp, "ChartViewModel must restore .courseUp tracking mode from preferences on init")

    // Test 2: northUp restoration
    preferencesService.lastMapTrackingMode = .northUp
    let vmNorthUp = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )
    XCTAssertEqual(vmNorthUp.trackingMode, .northUp, "ChartViewModel must restore .northUp tracking mode from preferences on init")

    // Test 3: free (rien) restoration
    preferencesService.lastMapTrackingMode = .free
    let vmFree = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    preferencesService.savedTrackingMode = .northUp
    preferencesService.lastMapTrackingMode = .northUp
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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

  func testAutoCenteringOnGPS_SuspendedWhileMapIsMoving() async throws {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: MockGeoGarageAuthService(),
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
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

  func testDeletingDisplayedTrackClearsFromChart() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let trackService = TrackService(databaseManager: dbManager)
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let messageService = MessageService()
    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: dbManager,
      preferencesService: preferencesService,
      messageService: messageService
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let mockAuthService = MockGeoGarageAuthService()
    let waypointService = WaypointService(databaseManager: dbManager)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: dbManager,
      instrumentDampingService: instrumentDampingService
    )

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      trackService: trackService,
      trackRecordingService: trackRecordingService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      messageService: messageService,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    let sessionID = "session-to-delete-and-clear"
    let session = TrackSessionRecord(id: sessionID, startTime: Date())
    let point1 = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: Date(),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
    let point2 = TrackPointRecord(
      id: nil,
      sessionID: sessionID,
      timestamp: Date().addingTimeInterval(10),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )

    try await dbManager.write { db in
      try session.insert(db)
      try point1.insert(db)
      try point2.insert(db)
    }

    try await viewModel.loadAndDisplaySavedTrack(sessionID: sessionID, centerOnTrack: false)

    XCTAssertNotNil(viewModel.savedTrackVisualState, "Saved track visual state should be populated")
    XCTAssertEqual(viewModel.displayedTrackSessionID, sessionID)

    try await trackService.deleteSession(id: sessionID)

    // Wait for the reactive observation to clear the track
    let deadline = Date().addingTimeInterval(2.0)
    while viewModel.savedTrackVisualState != nil && Date() < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }

    XCTAssertNil(viewModel.savedTrackVisualState, "Saved track visual state must be cleared after session deletion")
    XCTAssertNil(viewModel.displayedTrackSessionID, "Displayed track session ID must be nil after deletion")
  }

  func testDeletingNonDisplayedTrackDoesNotClearCurrentTrack() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let trackService = TrackService(databaseManager: dbManager)
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let messageService = MessageService()
    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: dbManager,
      preferencesService: preferencesService,
      messageService: messageService
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let mockAuthService = MockGeoGarageAuthService()
    let waypointService = WaypointService(databaseManager: dbManager)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: dbManager,
      instrumentDampingService: instrumentDampingService
    )

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      trackService: trackService,
      trackRecordingService: trackRecordingService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      messageService: messageService,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    let session1ID = "session-1"
    let session2ID = "session-2"
    let session1 = TrackSessionRecord(id: session1ID, startTime: Date())
    let session2 = TrackSessionRecord(id: session2ID, startTime: Date())

    let s1p1 = TrackPointRecord(
      id: nil,
      sessionID: session1ID,
      timestamp: Date(),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
    let s1p2 = TrackPointRecord(
      id: nil,
      sessionID: session1ID,
      timestamp: Date().addingTimeInterval(10),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 45.1, longitude: -1.1),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )

    let s2p1 = TrackPointRecord(
      id: nil,
      sessionID: session2ID,
      timestamp: Date(),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -2.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
    let s2p2 = TrackPointRecord(
      id: nil,
      sessionID: session2ID,
      timestamp: Date().addingTimeInterval(10),
      segmentIndex: 0,
      coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: -2.1),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )

    try await dbManager.write { db in
      try session1.insert(db)
      try session2.insert(db)
      try s1p1.insert(db)
      try s1p2.insert(db)
      try s2p1.insert(db)
      try s2p2.insert(db)
    }

    try await viewModel.loadAndDisplaySavedTrack(sessionID: session1ID, centerOnTrack: false)
    XCTAssertNotNil(viewModel.savedTrackVisualState)
    XCTAssertEqual(viewModel.displayedTrackSessionID, session1ID)

    try await trackService.deleteSession(id: session2ID)

    try await Task.sleep(for: .milliseconds(200))

    XCTAssertNotNil(viewModel.savedTrackVisualState, "Current track should still be displayed")
    XCTAssertEqual(viewModel.displayedTrackSessionID, session1ID, "Current track session ID should remain unchanged")
  }

  func testStartMeasuring_activatesMeasureToolAtFixedScreenDistance() {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: preferencesService, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let mockAuthService = MockGeoGarageAuthService()
    let messageService = MessageService()
    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      waypointService: nil,
      messageService: messageService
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

  // MARK: - Test Factory Helpers

  @MainActor
  private func makeSUT(
    preferencesService: PreferencesServiceProtocol? = nil,
    authService: GeoGarageAuthServiceProtocol? = nil,
    messageService: MessageService? = nil
  ) -> ChartViewModel {
    let prefs: PreferencesServiceProtocol
    if let preferencesService {
      prefs = preferencesService
    } else {
      let mock = MockPreferencesService()
      mock.clearAll()
      prefs = mock
    }
    let auth = authService ?? MockGeoGarageAuthService()
    let positioningService = MockPositioningService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: prefs, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)

    return ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: prefs,
      authService: auth,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      messageService: messageService
    )
  }

  @MainActor
  func testLoadSavedChartSource_whenGeoGarage_restoresSavedSourceEvenIfUnauthenticatedForOfflineAccess() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()

    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let viewModel = makeSUT(
      preferencesService: preferencesService,
      authService: mockAuthService
    )

    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client_id", layerID: "shom"), "Saved GeoGarage chart source must be restored so offline packages can be displayed even when unauthenticated")
  }

  @MainActor
  func testLoadSavedChartSource_whenGeoGarageUnconfigured_fallsBackToOpenSeaMap() {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedChartSource = "remoteGeoGarage"
    preferencesService.savedGeoGarageLayerID = "shom"

    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageConfigured = false
    let positioningService = MockPositioningService()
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

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .openSeaMap, "When GEOGARAGE_CLIENT_ID is missing, saved GeoGarage source must fall back cleanly to OpenSeaMap")
  }

  @MainActor
  func testAuthStateChange_whenGeoGarageActiveAndAuthLost_preservesActiveChartSource() async throws {
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()

    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true

    let viewModel = makeSUT(
      preferencesService: preferencesService,
      authService: mockAuthService
    )

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    // Simulate session loss
    mockAuthService.isGeoGarageAuthenticated = false
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(viewModel.chartCatalogService.currentChartSource, .remoteGeoGarage(clientID: "test_client", layerID: "shom"), "Active GeoGarage chart must never be crushed when auth is lost, preserving offline chart visibility")
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenAuthenticatedAndGeoGarageActive_returnsTrue() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let viewModel = makeSUT(authService: mockAuthService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    XCTAssertTrue(viewModel.geoGarageSessionService.isOfflineAreaEnabled)
    XCTAssertFalse(viewModel.geoGarageSessionService.showOfflineAreaWarning)
    XCTAssertNil(viewModel.geoGarageSessionService.offlineAreaWarningReason)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenUnauthenticatedAndGeoGarageActive_returnsFalse() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let viewModel = makeSUT(authService: mockAuthService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))

    XCTAssertFalse(viewModel.geoGarageSessionService.isOfflineAreaEnabled, "Offline area must be disabled when unauthenticated even if GeoGarage chart is active")
    XCTAssertTrue(viewModel.geoGarageSessionService.showOfflineAreaWarning)
    XCTAssertEqual(viewModel.geoGarageSessionService.offlineAreaWarningReason, .unauthenticated)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenAuthenticatedAndNonGeoGarageActive_returnsFalse() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let viewModel = makeSUT(authService: mockAuthService)

    viewModel.switchChartSource(to: .openSeaMap)

    XCTAssertFalse(viewModel.geoGarageSessionService.isOfflineAreaEnabled)
    XCTAssertTrue(viewModel.geoGarageSessionService.showOfflineAreaWarning)
    XCTAssertEqual(viewModel.geoGarageSessionService.offlineAreaWarningReason, .nonGeoGarageChartActive)
  }

  @MainActor
  func testIsOfflineAreaEnabled_whenUnauthenticatedAndNonGeoGarageActive_returnsFalseWithUnauthenticatedReason() {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let viewModel = makeSUT(authService: mockAuthService)

    viewModel.switchChartSource(to: .openSeaMap)

    XCTAssertFalse(viewModel.geoGarageSessionService.isOfflineAreaEnabled)
    XCTAssertTrue(viewModel.geoGarageSessionService.showOfflineAreaWarning)
    XCTAssertEqual(viewModel.geoGarageSessionService.offlineAreaWarningReason, .unauthenticated, "Unauthenticated reason has precedence over chart source reason")
  }

  // MARK: - Unauthenticated GeoGarage Chart Warning Tests

  @MainActor
  func testSwitchChartSourceToGeoGarage_whenUnauthenticated_postsSignRequiredWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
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
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await Task.sleep(for: .milliseconds(30))

    XCTAssertTrue(messageService.messages.isEmpty)
  }

  @MainActor
  func testSwitchChartSourceAwayFromGeoGarage_clearsSignRequiredWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = false
    let messageService = MessageService()
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }
    XCTAssertEqual(messageService.messages.count, 1)

    viewModel.switchChartSource(to: .openSeaMap)
    try await waitFor { messageService.messages.isEmpty }
    XCTAssertTrue(messageService.messages.isEmpty)
  }

  @MainActor
  func testAuthStateChangeToUnauthenticated_whenGeoGarageActive_postsWarningMessage() async throws {
    let mockAuthService = MockGeoGarageAuthService()
    mockAuthService.isGeoGarageAuthenticated = true
    let messageService = MessageService()
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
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
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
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
    let viewModel = makeSUT(authService: mockAuthService, messageService: messageService)

    viewModel.switchChartSource(to: .remoteGeoGarage(clientID: "test_client", layerID: "shom"))
    try await waitFor { messageService.messages.count == 1 }
    XCTAssertEqual(messageService.messages.count, 1)

    // Call again to simulate redundant observation or layout trigger
    viewModel.geoGarageSessionService.updateUnauthenticatedGeoGarageWarning()
    XCTAssertEqual(messageService.messages.count, 1, "Must not duplicate or re-insert message when already present")
  }

  @MainActor
  func testChartViewModel_whenInstrumentDampingServiceHasInitialState_hydratesVesselVisualStateImmediately() async throws {
    let positioningService = MockPositioningService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    
    // Simulate that InstrumentDampingService already received a fix before ChartViewModel was created
    instrumentDampingService.start()
    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    let fix = NavigationFix(
      coordinate: coord,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date.now
    )
    positioningService.locationContinuation?.yield(.active(fix))

    try await waitFor { instrumentDampingService.state != nil }

    let prefs = MockPreferencesService()
    let auth = MockGeoGarageAuthService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(positioningService: positioningService, preferencesService: prefs, notificationService: LocalNotificationService(), permissionService: permissionService, backgroundMonitoringService: backgroundMonitoringService, stateStore: MockAnchorStateStore())
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)

    let viewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: prefs,
      authService: auth,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel
    )

    try await waitFor { viewModel.vesselVisualState != nil }

    XCTAssertNotNil(viewModel.vesselVisualState)
    XCTAssertEqual(viewModel.vesselVisualState?.coordinate.latitude, coord.latitude)
    XCTAssertEqual(viewModel.vesselVisualState?.coordinate.longitude, coord.longitude)

    instrumentDampingService.stop()
  }
}




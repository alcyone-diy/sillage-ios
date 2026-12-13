//
//  ChartViewModel+TestInit.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

extension ChartViewModel {
  /// Test-only convenience initializer creating in-memory tracking, catalog, and GeoGarage session dependencies.
  /// Calls `start()` by default, like the app bootstrap does.
  @MainActor
  convenience init(
    positioningService: PositioningService,
    instrumentDampingService: InstrumentDampingService<ContinuousClock>,
    preferencesService: PreferencesServiceProtocol,
    authService: GeoGarageAuthServiceProtocol = MockGeoGarageAuthService(),
    anchorService: AnchorService,
    databaseManager: DatabaseManager? = nil,
    trackService: TrackService? = nil,
    trackRecordingService: TrackRecordingService? = nil,
    waypointService: WaypointService? = nil,
    activeNavigationService: ActiveNavigationService? = nil,
    activeRouteService: ActiveRouteService? = nil,
    chartCatalogService: ChartCatalogService? = nil,
    geoGarageSessionService: GeoGarageSessionService? = nil,
    messageService: MessageService? = nil,
    keychainManager: (any KeychainManaging)? = nil,
    configuration: AppConfiguration = AppConfiguration(geoGarageClientID: "test_client_id"),
    autoStart: Bool = true
  ) {
    let db = databaseManager ?? (try? DatabaseManager.inMemory()) ?? {
      fatalError("Failed to initialize in-memory DatabaseManager for test")
    }()
    let resolvedTrackService = trackService ?? TrackService(databaseManager: db)
    let resolvedMessageService = messageService ?? MessageService()
    let resolvedTrackRecordingService = trackRecordingService ?? TrackRecordingService(
      positioningService: positioningService,
      databaseManager: db,
      preferencesService: preferencesService,
      messageService: resolvedMessageService
    )
    let resolvedKeychain = keychainManager ?? MockKeychainManager()
    let resolvedWaypointService = waypointService ?? WaypointService(databaseManager: db)
    let resolvedActiveNavigationService = activeNavigationService ?? ActiveNavigationService(
      databaseManager: db,
      instrumentDampingService: instrumentDampingService
    )
    let resolvedActiveRouteService = activeRouteService ?? ActiveRouteService(
      databaseManager: db,
      routeService: RouteService(databaseManager: db),
      activeNavigationService: resolvedActiveNavigationService,
      instrumentDampingService: instrumentDampingService
    )
    let resolvedCatalogService = chartCatalogService ?? ChartCatalogService(
      preferencesService: preferencesService,
      configuration: configuration
    )
    let resolvedSessionService = geoGarageSessionService ?? {
      let session = GeoGarageSessionService(
        authService: authService,
        chartCatalogService: resolvedCatalogService,
        messageService: messageService,
        keychainManager: resolvedKeychain,
        configuration: configuration,
        isNavigationOrRecordingActive: { [weak resolvedTrackRecordingService, weak resolvedActiveNavigationService] in
          (resolvedTrackRecordingService?.state ?? .idle) != .idle || resolvedActiveNavigationService?.goToWaypointID != nil
        }
      )
      session.start()
      return session
    }()
    self.init(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      chartCatalogService: resolvedCatalogService,
      geoGarageSessionService: resolvedSessionService,
      anchorService: anchorService,
      trackService: resolvedTrackService,
      trackRecordingService: resolvedTrackRecordingService,
      waypointService: resolvedWaypointService,
      activeNavigationService: resolvedActiveNavigationService,
      activeRouteService: resolvedActiveRouteService
    )
    // Mirrors the app bootstrap; pass `autoStart: false` to exercise the pure-init contract.
    if autoStart {
      start()
    }
  }
}

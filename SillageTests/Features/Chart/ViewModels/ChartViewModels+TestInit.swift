//
//  ChartViewModels+TestInit.swift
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
  /// Test-only convenience initializer creating in-memory navigation and catalog dependencies.
  /// Calls `start()` by default, like the app bootstrap does.
  @MainActor
  convenience init(
    instrumentDampingService: InstrumentDampingService<ContinuousClock>,
    preferencesService: PreferencesServiceProtocol,
    anchorService: AnchorService,
    databaseManager: DatabaseManager? = nil,
    waypointService: WaypointService? = nil,
    activeNavigationService: ActiveNavigationService? = nil,
    activeRouteService: ActiveRouteService? = nil,
    chartCatalogService: ChartCatalogService? = nil,
    configuration: AppConfiguration = AppConfiguration(geoGarageClientID: "test_client_id"),
    autoStart: Bool = true
  ) {
    let db = databaseManager ?? (try? DatabaseManager.inMemory()) ?? {
      fatalError("Failed to initialize in-memory DatabaseManager for test")
    }()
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
    self.init(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      chartCatalogService: resolvedCatalogService,
      anchorService: anchorService,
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

extension ChartOverlayViewModel {
  /// Test-only convenience initializer creating in-memory navigation dependencies.
  /// Calls `start()` by default, like the app bootstrap does.
  @MainActor
  convenience init(
    instrumentDampingService: InstrumentDampingService<ContinuousClock>,
    preferencesService: PreferencesServiceProtocol,
    anchorService: AnchorService,
    databaseManager: DatabaseManager? = nil,
    waypointService: WaypointService? = nil,
    activeNavigationService: ActiveNavigationService? = nil,
    activeRouteService: ActiveRouteService? = nil,
    autoStart: Bool = true
  ) {
    let db = databaseManager ?? (try? DatabaseManager.inMemory()) ?? {
      fatalError("Failed to initialize in-memory DatabaseManager for test")
    }()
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
    self.init(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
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

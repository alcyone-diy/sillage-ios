//
//  WaypointDetailViewModelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Waypoint Detail ViewModel Tests")
struct WaypointDetailViewModelTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)

  private func makeSUT(isVisible: Bool = false) async throws -> (
    sut: WaypointDetailViewModel,
    waypoint: Waypoint,
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService
  ) {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { nil },
      observeInstrumentState: { AsyncStream { $0.finish() } }
    )
    await activeNavigationService.start()

    let waypoint = Waypoint(
      id: "wpt-detail-1",
      name: "Chassiron",
      isVisible: isVisible,
      coordinate: Self.laRochelle
    )
    try await waypointService.saveWaypoint(waypoint)

    let sut = WaypointDetailViewModel(
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      editingWaypoint: waypoint,
      startEditable: false
    )
    return (sut, waypoint, waypointService, activeNavigationService)
  }

  @Test("Active Go To waypoint reports shown on chart and ignores visibility toggles without overwriting preference")
  func activeGoToVisibilityIsForcedOnWithoutMutatingPreference() async throws {
    let (sut, waypoint, waypointService, activeNavigationService) = try await makeSUT(isVisible: false)
    #expect(!sut.isGoTo)
    #expect(!sut.isVisible)
    #expect(!sut.isShownOnChart)

    try await activeNavigationService.setDestination(waypointID: waypoint.id)
    #expect(sut.isGoTo)
    #expect(sut.isShownOnChart)
    #expect(!sut.isVisible)

    // Calling setVisible while active Go To must neither mutate local preference nor persist a change.
    sut.setVisible(true)
    sut.setVisible(false)
    await sut.waitForPendingVisibilitySave()
    #expect(!sut.isVisible)
    #expect(try await waypointService.fetchWaypoint(id: waypoint.id)?.isVisible == false)

    // Editing and saving another field while Go To is active must keep the saved hidden preference.
    sut.isEditable = true
    sut.name = "Phare de Chassiron"
    let saved = await sut.save()
    #expect(saved)
    #expect(try await waypointService.fetchWaypoint(id: waypoint.id)?.isVisible == false)

    // Once Go To stops, effective visibility falls back to the preserved hidden preference.
    try await activeNavigationService.stopGoTo()
    #expect(!sut.isGoTo)
    #expect(!sut.isShownOnChart)
  }
}

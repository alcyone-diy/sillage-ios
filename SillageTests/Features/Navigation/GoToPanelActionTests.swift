//
//  GoToPanelActionTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import SwiftUI
import CoreLocation
@testable import Sillage

@Suite("GoToPanelAction")
@MainActor
struct GoToPanelActionTests {

  @MainActor
  private final class Harness {
    let db: DatabaseManager
    let waypointService: WaypointService
    let routeService: RouteService
    let activeNavigationService: ActiveNavigationService
    let panelManager: PanelManagerViewModel
    var pendingWaypointID: String?
    var capturedError: (any Error)?

    init() async throws {
      let db = try DatabaseManager.inMemory()
      self.db = db
      self.waypointService = WaypointService(databaseManager: db)
      self.routeService = RouteService(databaseManager: db)
      await routeService.start()
      self.activeNavigationService = ActiveNavigationService(
        databaseManager: db,
        routeService: routeService,
        currentInstrumentState: { nil },
        observeInstrumentState: { AsyncStream { $0.finish() } }
      )
      await activeNavigationService.start()
      self.panelManager = PanelManagerViewModel()
      self.panelManager.openPanel(.command)
    }

    var action: GoToPanelAction {
      GoToPanelAction(
        activeNavigationService: activeNavigationService,
        panelManager: panelManager,
        pendingWaypointID: Binding(
          get: { self.pendingWaypointID },
          set: { self.pendingWaypointID = $0 }
        ),
        onError: { error in
          self.capturedError = error
        }
      )
    }

    func tearDown() async {
      await activeNavigationService.flushPersistence()
      activeNavigationService.stop()
      routeService.stop()
    }
  }

  @Test("Starting Go To when idle sets destination and closes the panel")
  func startWhenIdleClosesPanel() async throws {
    let harness = try await Harness()
    let waypoint = Waypoint(
      id: "wp-1",
      name: "Belle-Ile",
      coordinate: CLLocationCoordinate2D(latitude: 47.33, longitude: -3.17)
    )
    try await harness.waypointService.saveWaypoint(waypoint)

    let task = try #require(harness.action.start(waypointID: waypoint.id))
    await task.value

    #expect(harness.activeNavigationService.goToWaypointID == waypoint.id)
    #expect(harness.pendingWaypointID == nil)
    #expect(harness.capturedError == nil)
    #expect(harness.panelManager.activePanel == .none)

    await harness.tearDown()
  }

  @Test("Starting Go To while a route is active stages confirmation and replaces it on confirm")
  func startWhileRouteActiveStagesConfirmation() async throws {
    let harness = try await Harness()
    let route = try await harness.routeService.createRoute(
      name: "Coastal",
      points: [
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.2))
      ]
    )
    let waypoint = Waypoint(
      id: "wp-override",
      name: "Groix",
      coordinate: CLLocationCoordinate2D(latitude: 47.64, longitude: -3.45)
    )
    try await harness.waypointService.saveWaypoint(waypoint)
    try await harness.activeNavigationService.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    let immediateTask = harness.action.start(waypointID: waypoint.id)
    #expect(immediateTask == nil)
    #expect(harness.pendingWaypointID == waypoint.id)
    #expect(harness.activeNavigationService.activeRoute?.routeID == route.id)
    #expect(harness.activeNavigationService.goToWaypointID == nil)
    #expect(harness.panelManager.activePanel == .command)

    await harness.action.confirmReplace(waypointID: waypoint.id).value

    #expect(harness.activeNavigationService.activeRoute == nil)
    #expect(harness.activeNavigationService.goToWaypointID == waypoint.id)
    #expect(harness.capturedError == nil)
    #expect(harness.panelManager.activePanel == .none)

    await harness.tearDown()
  }

  @Test("Starting Go To while another Go To is active stages confirmation and replaces it on confirm")
  func startWhileAnotherGoToActiveStagesConfirmation() async throws {
    let harness = try await Harness()
    let wp1 = Waypoint(
      id: "wp-1",
      name: "Quiberon",
      coordinate: CLLocationCoordinate2D(latitude: 47.48, longitude: -3.12)
    )
    let wp2 = Waypoint(
      id: "wp-2",
      name: "Houat",
      coordinate: CLLocationCoordinate2D(latitude: 47.39, longitude: -2.96)
    )
    try await harness.waypointService.saveWaypoint(wp1)
    try await harness.waypointService.saveWaypoint(wp2)
    try await harness.activeNavigationService.setDestination(waypointID: wp1.id)

    let immediateTask = harness.action.start(waypointID: wp2.id)
    #expect(immediateTask == nil)
    #expect(harness.pendingWaypointID == wp2.id)
    #expect(harness.activeNavigationService.goToWaypointID == wp1.id)
    #expect(harness.panelManager.activePanel == .command)

    await harness.action.confirmReplace(waypointID: wp2.id).value

    #expect(harness.activeNavigationService.goToWaypointID == wp2.id)
    #expect(harness.capturedError == nil)
    #expect(harness.panelManager.activePanel == .none)

    await harness.tearDown()
  }

  @Test("Stopping Go To clears destination without closing the panel")
  func stopKeepsPanelOpen() async throws {
    let harness = try await Harness()
    let waypoint = Waypoint(
      id: "wp-stop",
      name: "Hoedic",
      coordinate: CLLocationCoordinate2D(latitude: 47.34, longitude: -2.88)
    )
    try await harness.waypointService.saveWaypoint(waypoint)
    try await harness.activeNavigationService.setDestination(waypointID: waypoint.id)

    await harness.action.stop().value

    #expect(harness.activeNavigationService.goToWaypointID == nil)
    #expect(harness.capturedError == nil)
    #expect(harness.panelManager.activePanel == .command)

    await harness.tearDown()
  }

  @Test("A failed Go To reports the error and keeps the panel open so the alert stays visible")
  func errorKeepsPanelOpen() async throws {
    let harness = try await Harness()

    let task = try #require(harness.action.start(waypointID: "wp-missing"))
    await task.value

    #expect(harness.activeNavigationService.goToWaypointID == nil)
    #expect(harness.panelManager.activePanel == .command)
    #expect((harness.capturedError as? WaypointError) == .notFound)

    await harness.tearDown()
  }

  @Test("A failed replacement reports the error, keeps the panel open, and preserves the active navigation")
  func confirmReplaceErrorPreservesPreviousNavigationAndKeepsPanelOpen() async throws {
    let harness = try await Harness()
    let existing = Waypoint(
      id: "wp-existing",
      name: "Port-Haliguen",
      coordinate: CLLocationCoordinate2D(latitude: 47.49, longitude: -3.10)
    )
    try await harness.waypointService.saveWaypoint(existing)
    try await harness.activeNavigationService.setDestination(waypointID: existing.id)

    let immediateTask = harness.action.start(waypointID: "wp-deleted")
    #expect(immediateTask == nil)
    #expect(harness.pendingWaypointID == "wp-deleted")

    await harness.action.confirmReplace(waypointID: "wp-deleted").value

    #expect(harness.activeNavigationService.goToWaypointID == existing.id)
    #expect(harness.panelManager.activePanel == .command)
    #expect((harness.capturedError as? WaypointError) == .notFound)

    await harness.tearDown()
  }
}

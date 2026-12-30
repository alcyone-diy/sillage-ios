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

  @Test("Sub-meter coordinate change flags hasCoordinateChangedFromSavedPosition and active Go To rejects save and delete")
  func activeGoToRejectsSubMeterCoordinateSaveAndDelete() async throws {
    let (sut, waypoint, waypointService, activeNavigationService) = try await makeSUT(isVisible: true)
    try await activeNavigationService.setDestination(waypointID: waypoint.id)

    sut.isEditable = true
    #expect(!sut.hasCoordinateChangedFromSavedPosition)
    #expect(!sut.hasMovedFromSavedPosition)

    // Sub-meter (~0.22 m) shift: below 1.0 m route-leg threshold, still flagged as a coordinate change.
    let subMeter = CLLocationCoordinate2D(
      latitude: waypoint.coordinate.latitude + 0.000002,
      longitude: waypoint.coordinate.longitude
    )
    sut.updateCoordinate(subMeter)
    #expect(sut.hasCoordinateChangedFromSavedPosition)
    #expect(!sut.hasMovedFromSavedPosition)

    let saved = await sut.save()
    #expect(!saved)
    #expect((sut.activeError as? WaypointError) == .activeGoToTarget)

    sut.activeError = nil
    let deleted = await sut.delete()
    #expect(!deleted)
    #expect((sut.activeError as? WaypointError) == .activeGoToTarget)
    #expect(try await waypointService.fetchWaypoint(id: waypoint.id)?.coordinate == waypoint.coordinate)
  }

  @Test("resetCoordinateToSaved restores saved coordinate while keeping unsaved metadata edits")
  func resetCoordinateToSavedPreservesMetadata() async throws {
    let (sut, waypoint, waypointService, _) = try await makeSUT(isVisible: true)
    sut.isEditable = true
    sut.name = "Renamed Chassiron"
    sut.description = "Edited note"
    let shifted = CLLocationCoordinate2D(latitude: 46.25, longitude: -1.30)
    sut.updateCoordinate(shifted)
    #expect(sut.hasCoordinateChangedFromSavedPosition)

    sut.resetCoordinateToSaved()

    #expect(!sut.hasCoordinateChangedFromSavedPosition)
    #expect(sut.currentCoordinate == waypoint.coordinate)
    #expect(sut.name == "Renamed Chassiron")
    #expect(sut.description == "Edited note")
    #expect(waypointService.editPreview?.coordinate == waypoint.coordinate)
    #expect(waypointService.editPreview?.name == "Renamed Chassiron")
  }

  @Test("resetCoordinateToSaved recovers from an invalid mid-typing coordinate and resetVisibilityToSaved allows saving metadata after Go To activates")
  func resetRecoversInvalidCoordinateAndUnsavedVisibilityForGoToMetadataSave() async throws {
    let (sut, waypoint, waypointService, activeNavigationService) = try await makeSUT(isVisible: false)
    sut.isEditable = true
    sut.name = "Renamed Mid-Edit"
    // User toggled visibility and partially cleared latitude before Go To activated from the chart (iPad floating panel).
    sut.setVisible(true)
    sut.coordinateEditor.format = .dd
    sut.coordinateEditor.latDegreesText = ""
    #expect(!sut.isValid)
    #expect(sut.currentCoordinate == nil)
    #expect(!sut.hasCoordinateChangedFromSavedPosition)
    #expect(sut.isVisible)

    try await activeNavigationService.setDestination(waypointID: waypoint.id)
    sut.resetCoordinateToSaved()
    sut.resetVisibilityToSaved()

    #expect(sut.isValid)
    #expect(sut.currentCoordinate == waypoint.coordinate)
    #expect(!sut.isVisible)

    let saved = await sut.save()
    #expect(saved)
    let persisted = try #require(try await waypointService.fetchWaypoint(id: waypoint.id))
    #expect(persisted.name == "Renamed Mid-Edit")
    #expect(persisted.coordinate == waypoint.coordinate)
    #expect(!persisted.isVisible)
  }
}

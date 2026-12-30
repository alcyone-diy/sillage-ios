//
//  WaypointDetailCoordinateEditingTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("WaypointDetailViewModel Coordinate Editing Tests")
struct WaypointDetailCoordinateEditingTests {

  private static let highPrecisionCoordinate = CLLocationCoordinate2D(
    latitude: 46.137804321,
    longitude: -1.179208765
  )

  private func makeEditingFixture(
    coordinate: CLLocationCoordinate2D = highPrecisionCoordinate,
    startEditable: Bool = true
  ) async throws -> (
    viewModel: WaypointDetailViewModel,
    waypointService: WaypointService,
    waypoint: Waypoint
  ) {
    let dbManager = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: dbManager)
    let routeService = RouteService(databaseManager: dbManager)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: dbManager,
      routeService: routeService,
      currentInstrumentState: { nil },
      observeInstrumentState: { AsyncStream { $0.finish() } }
    )
    let waypoint = Waypoint(
      id: "wp-coord-test",
      name: "La Rochelle",
      description: "Outer harbor entrance",
      colorHex: Waypoint.defaultColorHex,
      isVisible: true,
      coordinate: coordinate
    )
    try await waypointService.saveWaypoint(waypoint)

    let viewModel = WaypointDetailViewModel(
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      editingWaypoint: waypoint,
      startEditable: startEditable
    )
    return (viewModel, waypointService, waypoint)
  }

  @Test("Renaming and round-tripping DDM -> DMS -> DD -> DDM without field edits preserves exact coordinates and reports no move")
  func renameAndFormatRoundTripPreservesExactCoordinate() async throws {
    let (vm, service, original) = try await makeEditingFixture()

    vm.name = "Port des Minimes"
    vm.coordinateEditor.format = .dms
    vm.coordinateEditor.format = .dd
    vm.coordinateEditor.format = .ddm

    #expect(vm.isValid)
    #expect(!vm.hasCoordinateChangedFromSavedPosition)

    let current = try #require(vm.currentCoordinate)
    #expect(current.latitude == original.coordinate.latitude)
    #expect(current.longitude == original.coordinate.longitude)

    let preview = try #require(service.editPreview)
    #expect(preview.name == "Port des Minimes")
    #expect(preview.coordinate.latitude == original.coordinate.latitude)
    #expect(preview.coordinate.longitude == original.coordinate.longitude)

    let saved = await vm.save()
    #expect(saved)

    let persisted = try #require(try await service.fetchWaypoint(id: original.id))
    #expect(persisted.name == "Port des Minimes")
    #expect(persisted.coordinate.latitude == original.coordinate.latitude)
    #expect(persisted.coordinate.longitude == original.coordinate.longitude)
  }

  @Test("Invalid mid-typing input disables validity while keeping the last valid chart edit preview")
  func invalidInputKeepsLastValidEditPreview() async throws {
    let (vm, service, original) = try await makeEditingFixture()

    let initialPreview = try #require(service.editPreview)
    #expect(initialPreview.coordinate.latitude == original.coordinate.latitude)
    #expect(initialPreview.coordinate.longitude == original.coordinate.longitude)

    // Move to a new valid position first so we verify the latest valid preview (not only the original) is preserved.
    vm.coordinateEditor.format = .dd
    vm.coordinateEditor.latDegreesText = "47.25000"
    let movedPreview = try #require(service.editPreview)
    #expect(abs(movedPreview.coordinate.latitude - 47.25) < 1e-9)
    #expect(vm.isValid)
    #expect(vm.hasCoordinateChangedFromSavedPosition)

    // Clear the latitude field mid-typing: validity drops, but the chart preview stays anchored at 47.25° N.
    vm.coordinateEditor.latDegreesText = ""
    #expect(!vm.isValid)
    #expect(vm.currentCoordinate == nil)
    let previewWhileEmpty = try #require(service.editPreview)
    #expect(abs(previewWhileEmpty.coordinate.latitude - 47.25) < 1e-9)
    #expect(previewWhileEmpty.coordinate.longitude == original.coordinate.longitude)

    // Enter out-of-range degrees in DMS: still invalid, preview still unchanged.
    vm.coordinateEditor.format = .dms
    vm.coordinateEditor.latDegreesText = "91"
    vm.coordinateEditor.latMinutesText = "00"
    vm.coordinateEditor.latSecondsText = "00.0"
    #expect(!vm.isValid)
    #expect(vm.currentCoordinate == nil)
    let previewWhileOutOfRange = try #require(service.editPreview)
    #expect(abs(previewWhileOutOfRange.coordinate.latitude - 47.25) < 1e-9)

    // Resume valid DMS typing: preview updates immediately.
    vm.coordinateEditor.latDegreesText = "48"
    vm.coordinateEditor.latMinutesText = "30"
    vm.coordinateEditor.latSecondsText = "00.0"
    #expect(vm.isValid)
    let resumedPreview = try #require(service.editPreview)
    #expect(abs(resumedPreview.coordinate.latitude - 48.5) < 1e-9)
  }

  @Test("revert() resynchronizes coordinate editor, clears paste feedback, and restores edit preview")
  func revertResynchronizesEditorAndPreview() async throws {
    let (vm, service, original) = try await makeEditingFixture()

    vm.name = "Edited Name"
    let pasted = vm.coordinateEditor.applyPastedText("48° 23' 15.0\" N, 004° 29' 06.0\" W")
    #expect(pasted)
    #expect(vm.coordinateEditor.format == .dms)
    #expect(vm.coordinateEditor.pasteFeedback == .pasted(.dms))
    #expect(vm.hasCoordinateChangedFromSavedPosition)

    let editedPreview = try #require(service.editPreview)
    #expect(abs(editedPreview.coordinate.latitude - (48.0 + 23.0 / 60.0 + 15.0 / 3600.0)) < 1e-9)

    vm.revert()

    #expect(!vm.isEditable)
    #expect(vm.name == original.name)
    #expect(vm.coordinateEditor.pasteFeedback == nil)
    #expect(!vm.hasCoordinateChangedFromSavedPosition)
    #expect(vm.coordinateEditor.latDegreesText == "46")
    #expect(vm.coordinateEditor.latMinutesText == "08")
    #expect(vm.coordinateEditor.latSecondsText == "16.1")

    let restoredCoord = try #require(vm.currentCoordinate)
    #expect(restoredCoord.latitude == original.coordinate.latitude)
    #expect(restoredCoord.longitude == original.coordinate.longitude)

    let restoredPreview = try #require(service.editPreview)
    #expect(restoredPreview.name == original.name)
    #expect(restoredPreview.coordinate.latitude == original.coordinate.latitude)
    #expect(restoredPreview.coordinate.longitude == original.coordinate.longitude)
  }

  @Test("updateCoordinate(_:) from chart crosshair resynchronizes editor in the active format and updates preview")
  func updateCoordinateFromChartCrosshairResynchronizesEditor() async throws {
    let (vm, service, _) = try await makeEditingFixture()

    vm.coordinateEditor.format = .dms
    let crosshairCoordinate = CLLocationCoordinate2D(latitude: -33.85678912, longitude: 151.21529674)
    vm.updateCoordinate(crosshairCoordinate)

    #expect(vm.coordinateEditor.format == .dms)
    #expect(vm.coordinateEditor.latHemisphere == .south)
    #expect(vm.coordinateEditor.latDegreesText == "33")
    #expect(vm.coordinateEditor.latMinutesText == "51")
    #expect(vm.coordinateEditor.latSecondsText == "24.4")
    #expect(vm.coordinateEditor.lonHemisphere == .east)
    #expect(vm.coordinateEditor.lonDegreesText == "151")
    #expect(vm.coordinateEditor.lonMinutesText == "12")
    #expect(vm.coordinateEditor.lonSecondsText == "55.1")

    let current = try #require(vm.currentCoordinate)
    #expect(current.latitude == crosshairCoordinate.latitude)
    #expect(current.longitude == crosshairCoordinate.longitude)

    let preview = try #require(service.editPreview)
    #expect(preview.coordinate.latitude == crosshairCoordinate.latitude)
    #expect(preview.coordinate.longitude == crosshairCoordinate.longitude)
    #expect(vm.hasCoordinateChangedFromSavedPosition)
  }

  @Test("Smart Paste publishes live draft waypoint and updates validity for new waypoints")
  func smartPasteUpdatesNewDraftWaypoint() async throws {
    let dbManager = try DatabaseManager.inMemory()
    let service = WaypointService(databaseManager: dbManager)
    let vm = WaypointDetailViewModel(
      waypointService: service,
      defaultName: "Pasted Waypoint",
      initialCoordinate: nil
    )

    #expect(!vm.isValid)
    #expect(service.draftWaypoint == nil)

    let pasted = vm.coordinateEditor.applyPastedText("46.13780, -1.17920")
    #expect(pasted)
    #expect(vm.coordinateEditor.format == .dd)
    #expect(vm.isValid)

    let draft = try #require(service.draftWaypoint)
    #expect(abs(draft.coordinate.latitude - 46.13780) < 1e-9)
    #expect(abs(draft.coordinate.longitude - (-1.17920)) < 1e-9)
  }

  @Test("Saving re-anchors editor precision so subsequent format switches report no movement")
  func saveReanchorsCoordinateEditor() async throws {
    let (vm, _, _) = try await makeEditingFixture()

    vm.coordinateEditor.format = .dd
    vm.coordinateEditor.latDegreesText = "47.12345"
    vm.coordinateEditor.lonDegreesText = "2.54321"
    #expect(vm.hasCoordinateChangedFromSavedPosition)

    let saved = await vm.save()
    #expect(saved)
    #expect(!vm.hasCoordinateChangedFromSavedPosition)

    vm.coordinateEditor.format = .dms
    vm.coordinateEditor.format = .ddm
    #expect(!vm.hasCoordinateChangedFromSavedPosition)
  }

  @Test("Cancelling a modal mask session leaves draft, preview, and format untouched")
  func cancellingModalMaskSessionDoesNotAlterDraftOrPreview() async throws {
    let (vm, service, original) = try await makeEditingFixture()

    let controller = MarineCoordinateMaskController(
      initialCoordinate: vm.coordinateEditor.coordinate,
      format: vm.coordinateEditor.format
    )
    controller.selectFormat(.dms)
    controller.clearActiveAxis()
    controller.enterDigit(4)
    controller.enterDigit(8)
    controller.enterDigit(1)
    controller.enterDigit(5)
    controller.enterDigit(3)
    controller.enterDigit(0)
    controller.enterDigit(0)

    // Sheet Cancel dismisses without invoking onConfirm: viewModel state must remain unchanged.
    #expect(vm.coordinateEditor.format == .ddm)
    #expect(!vm.hasCoordinateChangedFromSavedPosition)
    let current = try #require(vm.currentCoordinate)
    #expect(current.latitude == original.coordinate.latitude)
    #expect(current.longitude == original.coordinate.longitude)

    let preview = try #require(service.editPreview)
    #expect(preview.coordinate.latitude == original.coordinate.latitude)
    #expect(preview.coordinate.longitude == original.coordinate.longitude)
  }

  @Test("Confirming a modal mask session commits coordinate and format, updating edit preview and new draft validity")
  func confirmingModalMaskSessionUpdatesEditorPreviewAndDraft() async throws {
    let (vm, service, original) = try await makeEditingFixture()

    // 1. Format-only switch + Done preserves exact coordinate without reporting movement.
    let formatOnlyController = MarineCoordinateMaskController(
      initialCoordinate: vm.coordinateEditor.coordinate,
      format: vm.coordinateEditor.format
    )
    formatOnlyController.selectFormat(.dms)
    let unchangedCoord = try #require(formatOnlyController.resolvedCoordinate)
    vm.coordinateEditor.setCoordinate(unchangedCoord, format: formatOnlyController.format, notify: true)

    #expect(vm.coordinateEditor.format == .dms)
    #expect(!vm.hasCoordinateChangedFromSavedPosition)
    #expect(vm.currentCoordinate?.latitude == original.coordinate.latitude)
    #expect(vm.currentCoordinate?.longitude == original.coordinate.longitude)

    // 2. Editing in modal + Done updates active format, edit preview, and movement detection.
    let editController = MarineCoordinateMaskController(
      initialCoordinate: vm.coordinateEditor.coordinate,
      format: vm.coordinateEditor.format
    )
    #expect(editController.applyPastedText("48.39000, -4.48600"))
    let committedCoord = try #require(editController.resolvedCoordinate)
    vm.coordinateEditor.setCoordinate(committedCoord, format: editController.format, notify: true)

    #expect(vm.coordinateEditor.format == .dd)
    #expect(vm.isValid)
    #expect(vm.hasCoordinateChangedFromSavedPosition)
    let preview = try #require(service.editPreview)
    #expect(abs(preview.coordinate.latitude - 48.39) < 1e-9)
    #expect(abs(preview.coordinate.longitude - (-4.486)) < 1e-9)

    // 3. New waypoint starting with nil coordinate becomes valid and publishes a live draft on Done.
    let dbManager = try DatabaseManager.inMemory()
    let draftService = WaypointService(databaseManager: dbManager)
    let newVM = WaypointDetailViewModel(
      waypointService: draftService,
      defaultName: "Modal Waypoint",
      initialCoordinate: nil
    )
    #expect(!newVM.isValid)
    #expect(draftService.draftWaypoint == nil)

    let draftController = MarineCoordinateMaskController(
      initialCoordinate: newVM.coordinateEditor.coordinate,
      format: newVM.coordinateEditor.format
    )
    #expect(draftController.applyPastedText("46° 08.268' N, 001° 10.752' W"))
    let draftCoord = try #require(draftController.resolvedCoordinate)
    newVM.coordinateEditor.setCoordinate(draftCoord, format: draftController.format, notify: true)

    #expect(newVM.isValid)
    #expect(newVM.coordinateEditor.format == .ddm)
    let draft = try #require(draftService.draftWaypoint)
    #expect(abs(draft.coordinate.latitude - draftCoord.latitude) < 1e-9)
    #expect(abs(draft.coordinate.longitude - draftCoord.longitude) < 1e-9)
  }

  @Test("Editing only latitude in modal mask preserves exact untouched longitude precision")
  func editingSingleAxisInModalMaskPreservesExactUntouchedAxis() async throws {
    let (vm, service, original) = try await makeEditingFixture(coordinate: Self.highPrecisionCoordinate)

    let controller = MarineCoordinateMaskController(
      initialCoordinate: vm.coordinateEditor.coordinate,
      format: vm.coordinateEditor.format
    )
    // Edit only latitude (47° 15.000' N = 47.25°); longitude stays untouched despite sub-milliminute precision.
    controller.clearActiveAxis()
    for digit in [4, 7, 1, 5, 0, 0, 0] {
      controller.enterDigit(digit)
    }

    let committedCoord = try #require(controller.resolvedCoordinate)
    vm.coordinateEditor.setCoordinate(committedCoord, format: controller.format, notify: true)

    #expect(vm.isValid)
    #expect(vm.hasCoordinateChangedFromSavedPosition)

    let current = try #require(vm.currentCoordinate)
    #expect(abs(current.latitude - 47.25) < 1e-9)
    #expect(current.longitude == original.coordinate.longitude)

    let preview = try #require(service.editPreview)
    #expect(abs(preview.coordinate.latitude - 47.25) < 1e-9)
    #expect(preview.coordinate.longitude == original.coordinate.longitude)
  }
}

//
//  MarineCoordinateMaskControllerTests.swift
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
@Suite("MarineCoordinateMaskController Tests")
struct MarineCoordinateMaskControllerTests {

  // MARK: - Helpers

  private func enterDigits(_ digits: String, into controller: MarineCoordinateMaskController) {
    for character in digits {
      if let digit = character.wholeNumberValue {
        controller.enterDigit(digit)
      }
    }
  }

  // MARK: - Template Layout

  @Test("CoordinateMaskTemplate defines expected groups, slot counts, and required prefixes for all formats")
  func templateDefinitions() {
    let latDDM = CoordinateMaskTemplate(axis: .latitude, format: .ddm)
    #expect(latDDM.slotCount == 7)
    #expect(latDDM.requiredPrefixCount == 4)
    #expect(latDDM.groups.count == 2)
    #expect(latDDM.groups[0].slotIndices == 0..<2)
    #expect(latDDM.groups[0].decimalBeforeSlot == nil)
    #expect(latDDM.groups[0].unitSymbol == "°")
    #expect(latDDM.groups[1].slotIndices == 2..<7)
    #expect(latDDM.groups[1].decimalBeforeSlot == 4)
    #expect(latDDM.groups[1].unitSymbol == "'")

    let lonDDM = CoordinateMaskTemplate(axis: .longitude, format: .ddm)
    #expect(lonDDM.slotCount == 8)
    #expect(lonDDM.requiredPrefixCount == 5)
    #expect(lonDDM.groups[0].slotIndices == 0..<3)
    #expect(lonDDM.groups[1].slotIndices == 3..<8)
    #expect(lonDDM.groups[1].decimalBeforeSlot == 5)

    let latDMS = CoordinateMaskTemplate(axis: .latitude, format: .dms)
    #expect(latDMS.slotCount == 7)
    #expect(latDMS.requiredPrefixCount == 6)
    #expect(latDMS.groups.count == 3)
    #expect(latDMS.groups[0].slotIndices == 0..<2)
    #expect(latDMS.groups[1].slotIndices == 2..<4)
    #expect(latDMS.groups[2].slotIndices == 4..<7)
    #expect(latDMS.groups[2].decimalBeforeSlot == 6)
    #expect(latDMS.groups[2].unitSymbol == "\"")

    let lonDMS = CoordinateMaskTemplate(axis: .longitude, format: .dms)
    #expect(lonDMS.slotCount == 8)
    #expect(lonDMS.requiredPrefixCount == 7)
    #expect(lonDMS.groups[2].decimalBeforeSlot == 7)

    let latDD = CoordinateMaskTemplate(axis: .latitude, format: .dd)
    #expect(latDD.slotCount == 7)
    #expect(latDD.requiredPrefixCount == 2)
    #expect(latDD.groups.count == 1)
    #expect(latDD.groups[0].slotIndices == 0..<7)
    #expect(latDD.groups[0].decimalBeforeSlot == 2)
    #expect(latDD.groups[0].unitSymbol == "°")

    let lonDD = CoordinateMaskTemplate(axis: .longitude, format: .dd)
    #expect(lonDD.slotCount == 8)
    #expect(lonDD.requiredPrefixCount == 3)
    #expect(lonDD.groups[0].slotIndices == 0..<8)
    #expect(lonDD.groups[0].decimalBeforeSlot == 3)
  }

  // MARK: - Continuous Entry

  @Test("Continuous entry flows from Latitude into Longitude and stops on the final Longitude tile")
  func continuousEntryLatToLonAndTerminalStop() throws {
    let controller = MarineCoordinateMaskController(format: .ddm)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 0))
    #expect(!controller.canConfirm)

    // Out-of-range digit calls are safely ignored.
    controller.enterDigit(-1)
    controller.enterDigit(10)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 0))
    #expect(!controller.hasAnyDigit(for: .latitude))

    // Enter 7 latitude digits: 46° 08.268' N -> auto-advances to Longitude index 0.
    enterDigits("4608268", into: controller)
    #expect(controller.latSlots == [4, 6, 0, 8, 2, 6, 8])
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(controller.activeAxis == .longitude)
    #expect(controller.isAxisComplete(.latitude))
    #expect(!controller.canConfirm)

    // Flip longitude hemisphere to W and enter 8 longitude digits: 001° 10.752' W.
    controller.setHemisphere(.west, for: .longitude)
    enterDigits("00110752", into: controller)
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 7, 5, 2])
    // Cursor stops on the final Longitude tile (index 7).
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 7))
    #expect(controller.canConfirm)

    let coord = try #require(controller.resolvedCoordinate)
    #expect(abs(coord.latitude - (46.0 + 8.268 / 60.0)) < 1e-9)
    #expect(abs(coord.longitude - (-(1.0 + 10.752 / 60.0))) < 1e-9)

    // Entering another digit overwrites the final tile in place without advancing past index 7.
    controller.enterDigit(9)
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 7, 5, 9])
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 7))
  }

  // MARK: - Ghost Zeros & Safety Guards

  @Test("Ghost zeros resolve trailing decimal tiles in DDM, DMS, and DD")
  func ghostZerosAcrossAllFormats() throws {
    // DDM: 46° 08.2––' N / 001° 10.–––' W -> 46° 08.200' N / 001° 10.000' W
    let ddm = MarineCoordinateMaskController(format: .ddm)
    enterDigits("46082", into: ddm)
    #expect(ddm.ghostZeroIndices(for: .latitude) == [5, 6])
    #expect(ddm.hasGhostZeros(for: .latitude))

    ddm.jumpToOtherAxis()
    ddm.setHemisphere(.west, for: .longitude)
    enterDigits("00110", into: ddm)
    #expect(ddm.ghostZeroIndices(for: .longitude) == [5, 6, 7])
    #expect(ddm.canConfirm)

    let ddmCoord = try #require(ddm.resolvedCoordinate)
    #expect(abs(ddmCoord.latitude - (46.0 + 8.2 / 60.0)) < 1e-9)
    #expect(abs(ddmCoord.longitude - (-(1.0 + 10.0 / 60.0))) < 1e-9)

    // DMS: 46° 08' 16.–" N / 001° 10' 45.–" W -> .0"
    let dms = MarineCoordinateMaskController(format: .dms)
    enterDigits("460816", into: dms)
    #expect(dms.ghostZeroIndices(for: .latitude) == [6])
    dms.jumpToOtherAxis()
    dms.setHemisphere(.west, for: .longitude)
    enterDigits("0011045", into: dms)
    #expect(dms.ghostZeroIndices(for: .longitude) == [7])
    #expect(dms.canConfirm)

    let dmsCoord = try #require(dms.resolvedCoordinate)
    #expect(abs(dmsCoord.latitude - (46.0 + 8.0 / 60.0 + 16.0 / 3_600.0)) < 1e-9)
    #expect(abs(dmsCoord.longitude - (-(1.0 + 10.0 / 60.0 + 45.0 / 3_600.0))) < 1e-9)

    // DD: 46.13–––° N / 001.–––––° W -> 46.13000° N / 1.00000° W
    let dd = MarineCoordinateMaskController(format: .dd)
    enterDigits("4613", into: dd)
    #expect(dd.ghostZeroIndices(for: .latitude) == [4, 5, 6])
    dd.jumpToOtherAxis()
    dd.setHemisphere(.west, for: .longitude)
    enterDigits("001", into: dd)
    #expect(dd.ghostZeroIndices(for: .longitude) == [3, 4, 5, 6, 7])
    #expect(dd.canConfirm)

    let ddCoord = try #require(dd.resolvedCoordinate)
    #expect(abs(ddCoord.latitude - 46.13) < 1e-9)
    #expect(abs(ddCoord.longitude - (-1.0)) < 1e-9)
  }

  @Test("Ghost zeros reject internal decimal holes and incomplete prefixes (including after Clear)")
  func ghostZerosSafetyRejection() {
    let controller = MarineCoordinateMaskController(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      format: .ddm
    )
    #expect(controller.canConfirm)

    // Internal hole: 46° 08.2–8' (delete slot 5 leaving slot 6 = 8)
    controller.selectSlot(.latitude, index: 5)
    controller.deleteBackward()
    #expect(controller.latSlots == [4, 6, 0, 8, 2, nil, 8])
    #expect(controller.ghostZeroIndices(for: .latitude).isEmpty)
    #expect(!controller.isAxisComplete(.latitude))
    #expect(!controller.canConfirm)

    // Clear active axis -> must never silently resolve to 00° 00.000'.
    controller.clearActiveAxis()
    #expect(controller.latSlots == Array(repeating: nil, count: 7))
    #expect(controller.ghostZeroIndices(for: .latitude).isEmpty)
    #expect(!controller.isAxisComplete(.latitude))
    #expect(!controller.canConfirm)
    #expect(controller.axisError(for: .latitude) == nil)
    #expect(controller.formattedCoordinateForCopy == nil)

    // Partial integer prefix: 46° 0–.–––' (missing second whole-minute digit)
    enterDigits("460", into: controller)
    #expect(controller.ghostZeroIndices(for: .latitude).isEmpty)
    #expect(!controller.isAxisComplete(.latitude))
    #expect(!controller.canConfirm)

    // Filling the 4th prefix digit activates ghost zeros on indices 4, 5, 6.
    controller.enterDigit(8)
    #expect(controller.ghostZeroIndices(for: .latitude) == [4, 5, 6])
    #expect(controller.isAxisComplete(.latitude))
    #expect(controller.canConfirm)
  }

  // MARK: - Contextual Backspace

  @Test("Contextual backspace distinguishes sequential typing, manual selection, Lat/Lon boundary, and terminal slot")
  func contextualBackspaceBehaviors() {
    // 1. Sequential typing undo
    let controller = MarineCoordinateMaskController(format: .ddm)
    enterDigits("46082", into: controller)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 5))
    #expect(controller.isTypingSequential)

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 4))
    #expect(controller.latSlots == [4, 6, 0, 8, nil, nil, nil])

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 3))
    #expect(controller.latSlots == [4, 6, 0, nil, nil, nil, nil])

    // 2. Crossing back from Longitude index 0 into Latitude index 6 when typed sequentially
    controller.clearActiveAxis()
    enterDigits("4608268", into: controller)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 6))
    #expect(controller.latSlots == [4, 6, 0, 8, 2, 6, nil])

    // 3. Terminal Longitude slot: 1st backspace erases in place, 2nd steps left
    controller.enterDigit(8)
    enterDigits("00110752", into: controller)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 7))

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 7))
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 7, 5, nil])

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 6))
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 7, nil, nil])

    // 4. Manual selection: 1st backspace erases selected slot in place, 2nd steps left
    controller.selectSlot(.latitude, index: 3)
    #expect(!controller.isTypingSequential)

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 3))
    #expect(controller.latSlots == [4, 6, 0, nil, 2, 6, 8])

    controller.deleteBackward()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 2))
    #expect(controller.latSlots == [4, 6, nil, nil, 2, 6, 8])

    // 5. Once digits are entered into Longitude, repeated backspace stops at lon[0] without erasing Latitude
    let lonGuard = MarineCoordinateMaskController(format: .ddm)
    enterDigits("4608268", into: lonGuard)
    #expect(lonGuard.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    enterDigits("01", into: lonGuard)
    #expect(lonGuard.cursor == CoordinateMaskCursor(axis: .longitude, index: 2))

    lonGuard.deleteBackward() // erases lon[1]
    lonGuard.deleteBackward() // erases lon[0]
    #expect(lonGuard.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    lonGuard.deleteBackward() // must stay at lon[0], Latitude untouched
    #expect(lonGuard.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(lonGuard.latSlots == [4, 6, 0, 8, 2, 6, 8])

    // 6. Manual jump to Longitude index 0 does not cross back into Latitude on repeated backspace
    controller.enterDigit(0)
    controller.enterDigit(8)
    controller.jumpToOtherAxis()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))

    controller.deleteBackward() // clears lon[0] in place
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(controller.lonSlots[0] == nil)

    controller.deleteBackward() // stays at lon[0], Latitude untouched
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(controller.latSlots == [4, 6, 0, 8, 2, 6, 8])
  }

  // MARK: - Navigation & Hemisphere Controls

  @Test("Cursor navigation and hemisphere toggles respect bounds and axis guards")
  func navigationAndHemisphereControls() throws {
    let initial = CLLocationCoordinate2D(latitude: 46.137812345, longitude: -1.179234567)
    let controller = MarineCoordinateMaskController(initialCoordinate: initial, format: .ddm)

    // Left at (lat, 0) clamps; right walks across to (lon, 0)
    controller.moveCursorLeft()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 0))

    controller.selectSlot(.latitude, index: 99)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 6))

    controller.moveCursorRight()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))

    controller.moveCursorLeft()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .latitude, index: 6))

    controller.selectSlot(.longitude, index: 7)
    controller.moveCursorRight()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 7))

    // Axis guard rejects mismatched hemispheres
    controller.setHemisphere(.west, for: .latitude)
    controller.setHemisphere(.south, for: .longitude)
    #expect(controller.latHemisphere == .north)
    #expect(controller.lonHemisphere == .west)

    // Toggling hemisphere flips sign while preserving exact unrounded magnitude
    controller.toggleHemisphere(for: .latitude)
    controller.toggleActiveHemisphere() // active is longitude -> flips W to E
    #expect(controller.latHemisphere == .south)
    #expect(controller.lonHemisphere == .east)

    let flipped = try #require(controller.resolvedCoordinate)
    #expect(flipped.latitude == -initial.latitude)
    #expect(flipped.longitude == abs(initial.longitude))

    // Clear active axis (longitude) preserves hemisphere (.east) and resets cursor to 0
    controller.clearActiveAxis()
    #expect(controller.lonHemisphere == .east)
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(!controller.hasAnyDigit(for: .longitude))
    #expect(controller.isAxisComplete(.latitude))
  }

  // MARK: - Format Round-Trip Without Drift

  @Test("Format round-trip DDM -> DMS -> DD -> DDM preserves exact coordinates without rounding drift")
  func formatRoundTripHasNoDrift() throws {
    let exact = CLLocationCoordinate2D(latitude: 46.1378123456, longitude: -1.1792345678)
    let controller = MarineCoordinateMaskController(initialCoordinate: exact, format: .ddm)

    controller.selectFormat(.dms)
    #expect(controller.format == .dms)
    #expect(controller.latSlots == [4, 6, 0, 8, 1, 6, 1])
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 4, 5, 2])
    #expect(try #require(controller.resolvedCoordinate) == exact)

    controller.selectFormat(.dd)
    #expect(controller.format == .dd)
    #expect(controller.latSlots == [4, 6, 1, 3, 7, 8, 1])
    #expect(controller.lonSlots == [0, 0, 1, 1, 7, 9, 2, 3])
    #expect(try #require(controller.resolvedCoordinate) == exact)

    controller.selectFormat(.ddm)
    #expect(controller.format == .ddm)
    #expect(controller.latSlots == [4, 6, 0, 8, 2, 6, 9])
    #expect(controller.lonSlots == [0, 0, 1, 1, 0, 7, 5, 4])
    #expect(try #require(controller.resolvedCoordinate) == exact)

    // Manual edit followed by DDM -> DMS -> DD -> DDM also stays drift-free.
    controller.clearActiveAxis()
    enterDigits("46082", into: controller) // 46° 08.200' via ghost zeros
    let editedLat = try #require(controller.resolvedValue(for: .latitude))
    controller.selectFormat(.dms)
    controller.selectFormat(.dd)
    controller.selectFormat(.ddm)
    #expect(try #require(controller.resolvedValue(for: .latitude)) == editedLat)
    #expect(try #require(controller.resolvedValue(for: .longitude)) == exact.longitude)
  }

  // MARK: - Nautical Edge Cases

  @Test("Nautical boundaries: poles, anti-meridian, zero hemisphere preservation, and out-of-bounds errors")
  func nauticalBoundaryAndOutOfBoundsCases() throws {
    // South Pole & West Anti-Meridian: -90°, -180°
    let boundaries = MarineCoordinateMaskController(format: .ddm)
    boundaries.setHemisphere(.south, for: .latitude)
    enterDigits("9000000", into: boundaries)
    boundaries.setHemisphere(.west, for: .longitude)
    enterDigits("18000000", into: boundaries)

    let extreme = try #require(boundaries.resolvedCoordinate)
    #expect(extreme.latitude == -90.0)
    #expect(extreme.longitude == -180.0)
    #expect(boundaries.axisError(for: .latitude) == nil)
    #expect(boundaries.axisError(for: .longitude) == nil)

    // 90° 00.001' exceeds maximum
    boundaries.selectSlot(.latitude, index: 6)
    boundaries.enterDigit(1)
    #expect(boundaries.axisError(for: .latitude) == .exceedsMaximum(max: 90))
    #expect(!boundaries.canConfirm)

    // Zero preserves S / W hemisphere across format switches
    let origin = MarineCoordinateMaskController(format: .ddm)
    origin.setHemisphere(.south, for: .latitude)
    enterDigits("0000000", into: origin)
    origin.setHemisphere(.west, for: .longitude)
    enterDigits("00000000", into: origin)

    origin.selectFormat(.dms)
    #expect(origin.latHemisphere == .south)
    #expect(origin.lonHemisphere == .west)

    origin.selectFormat(.dd)
    #expect(origin.latHemisphere == .south)
    #expect(origin.lonHemisphere == .west)
    let originCoord = try #require(origin.resolvedCoordinate)
    #expect(originCoord.latitude == 0.0)
    #expect(originCoord.longitude == 0.0)

    // Degrees > 90° (even before minutes are entered)
    let invalid = MarineCoordinateMaskController(format: .ddm)
    enterDigits("95", into: invalid)
    #expect(invalid.axisError(for: .latitude) == .degreesOutOfRange(max: 90))
    #expect(!invalid.canConfirm)

    // Minutes >= 60' in DDM
    invalid.clearActiveAxis()
    enterDigits("4665", into: invalid)
    #expect(invalid.axisError(for: .latitude) == .minutesOutOfRange)
    #expect(!invalid.canConfirm)

    // Seconds >= 60" in DMS
    let dmsInvalid = MarineCoordinateMaskController(format: .dms)
    enterDigits("460860", into: dmsInvalid)
    #expect(dmsInvalid.axisError(for: .latitude) == .secondsOutOfRange)
    #expect(!dmsInvalid.canConfirm)

    // Longitude > 180°
    invalid.jumpToOtherAxis()
    enterDigits("185", into: invalid)
    #expect(invalid.axisError(for: .longitude) == .degreesOutOfRange(max: 180))
  }

  // MARK: - Smart Paste & Copy

  @Test("Smart Paste accepts W and French O, switches format, and formattedCoordinateForCopy always uses W")
  func smartPasteAndCopy() throws {
    let controller = MarineCoordinateMaskController(format: .dd)

    // Paste French DMS with 'O' cardinal -> switches to .dms and resolves to West.
    let pastedFrench = controller.applyPastedText("46° 08' 16,1\" N / 001° 10' 45,1\" O")
    #expect(pastedFrench)
    #expect(controller.format == .dms)
    #expect(controller.pasteFeedback == .pasted(.dms))
    #expect(controller.pasteAttemptCount == 1)
    #expect(controller.lonHemisphere == .west)
    #expect(controller.canConfirm)

    let copiedDMS = try #require(controller.formattedCoordinateForCopy)
    #expect(copiedDMS == "46° 08' 16.1\" N / 001° 10' 45.1\" W")

    // Paste DDM with 'W' cardinal -> switches to .ddm.
    let pastedDDM = controller.applyPastedText("46° 08.268' N, 001° 10.752' W")
    #expect(pastedDDM)
    #expect(controller.format == .ddm)
    #expect(controller.pasteFeedback == .pasted(.ddm))
    #expect(controller.pasteAttemptCount == 2)
    #expect(controller.formattedCoordinateForCopy == "46° 08.268' N / 001° 10.752' W")

    // Switching format or toggling hemisphere clears stale paste feedback.
    controller.selectFormat(.dd)
    #expect(controller.pasteFeedback == nil)

    _ = controller.applyPastedText("46° 08.268' N, 001° 10.752' W")
    #expect(controller.pasteFeedback == .pasted(.ddm))
    controller.toggleHemisphere(for: .latitude)
    #expect(controller.pasteFeedback == nil)

    // Invalid clipboard emits feedback without clobbering existing coordinate.
    let pastedInvalid = controller.applyPastedText("not a coordinate")
    #expect(!pastedInvalid)
    #expect(controller.pasteFeedback == .invalidClipboard)
    #expect(controller.pasteAttemptCount == 4)
    #expect(controller.canConfirm)

    controller.clearPasteFeedback()
    #expect(controller.pasteFeedback == nil)
  }

  // MARK: - Unsaved Changes Tracking

  @Test("hasUnsavedChanges tracks digit, hemisphere, and paste mutations while ignoring format-only switches")
  func unsavedChangesTracking() {
    let emptyController = MarineCoordinateMaskController(format: .ddm)
    #expect(!emptyController.hasUnsavedChanges)

    // Pure cursor movement and format-only inspection must not block interactive swipe-to-dismiss.
    emptyController.moveCursorRight()
    emptyController.jumpToOtherAxis()
    emptyController.selectSlot(.latitude, index: 0)
    emptyController.selectFormat(.dms)
    emptyController.selectFormat(.dd)
    emptyController.selectFormat(.ddm)
    #expect(!emptyController.hasUnsavedChanges)

    // Failed paste leaves state untouched.
    #expect(!emptyController.applyPastedText("invalid"))
    #expect(!emptyController.hasUnsavedChanges)

    // Typing a digit marks unsaved changes; clearing back to empty resets it.
    emptyController.enterDigit(4)
    #expect(emptyController.hasUnsavedChanges)
    emptyController.clearActiveAxis()
    #expect(!emptyController.hasUnsavedChanges)

    // Existing coordinate: format-only switches stay clean; hemisphere and digit round-trips revert cleanly.
    let initial = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
    let populated = MarineCoordinateMaskController(initialCoordinate: initial, format: .ddm)
    #expect(!populated.hasUnsavedChanges)

    populated.selectFormat(.dms)
    #expect(!populated.hasUnsavedChanges)
    populated.selectFormat(.dd)
    #expect(!populated.hasUnsavedChanges)
    populated.selectFormat(.ddm)
    #expect(!populated.hasUnsavedChanges)

    populated.toggleHemisphere(for: .latitude)
    #expect(populated.hasUnsavedChanges)
    populated.toggleHemisphere(for: .latitude)
    #expect(!populated.hasUnsavedChanges)

    // Edit first latitude digit (4 -> 5 -> 4) to verify digit round-trip reverts cleanly.
    populated.selectSlot(.latitude, index: 0)
    populated.enterDigit(5)
    #expect(populated.hasUnsavedChanges)
    populated.selectSlot(.latitude, index: 0)
    populated.enterDigit(4)
    #expect(!populated.hasUnsavedChanges)

    #expect(populated.applyPastedText("48° 23.456' N, 004° 29.123' W"))
    #expect(populated.hasUnsavedChanges)

    // Invalid initial coordinate behaves like an empty controller for unsaved-change tracking.
    let invalidInitial = MarineCoordinateMaskController(
      initialCoordinate: kCLLocationCoordinate2DInvalid,
      format: .ddm
    )
    #expect(!invalidInitial.hasUnsavedChanges)
    invalidInitial.selectFormat(.dms)
    #expect(!invalidInitial.hasUnsavedChanges)
    invalidInitial.enterDigit(1)
    #expect(invalidInitial.hasUnsavedChanges)
  }

  @Test("deleteBackward returns true only when a slot is erased or the cursor moves")
  func deleteBackwardReturnValue() {
    let controller = MarineCoordinateMaskController(format: .ddm)

    // Already empty at latitude index 0 -> no-op.
    #expect(!controller.deleteBackward())

    // Clearing paste feedback alone must not report a backspace mutation.
    #expect(!controller.applyPastedText("invalid"))
    #expect(!controller.deleteBackward())
    #expect(controller.pasteFeedback == nil)

    // Empty latitude slot 0 with a digit in a later slot -> still a no-op at index 0.
    controller.selectSlot(.latitude, index: 1)
    controller.enterDigit(6)
    controller.selectSlot(.latitude, index: 0)
    #expect(!controller.deleteBackward())

    // Guarded longitude index 0 (empty, without sequential cross-over from latitude) -> no-op.
    controller.jumpToOtherAxis()
    #expect(controller.cursor == CoordinateMaskCursor(axis: .longitude, index: 0))
    #expect(!controller.deleteBackward())

    // Sequential entry -> backspace returns true until boundary, then false.
    controller.selectSlot(.latitude, index: 0)
    controller.clearActiveAxis()
    enterDigits("46", into: controller)
    #expect(controller.deleteBackward())
    #expect(controller.deleteBackward())
    #expect(!controller.deleteBackward())

    // Terminal longitude digit erases in place and returns true.
    enterDigits("460826800110752", into: controller)
    #expect(controller.deleteBackward())
    #expect(controller.lonSlots[7] == nil)
  }

  @Test("Latitude and Longitude templates align to the same 8 visual columns across all formats")
  func templateColumnAlignment() {
    for format in CoordinateFormat.allCases {
      let lat = CoordinateMaskTemplate(axis: .latitude, format: format)
      let lon = CoordinateMaskTemplate(axis: .longitude, format: format)
      #expect(lat.leadingPlaceholderCount == 1)
      #expect(lon.leadingPlaceholderCount == 0)
      #expect(lat.leadingPlaceholderCount + lat.slotCount == lon.leadingPlaceholderCount + lon.slotCount)
      #expect(lat.leadingPlaceholderCount + lat.slotCount == 8)
    }
  }
}

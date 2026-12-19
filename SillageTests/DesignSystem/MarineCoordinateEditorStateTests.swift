//
//  MarineCoordinateEditorStateTests.swift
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
@Suite("MarineCoordinateEditorState Tests")
struct MarineCoordinateEditorStateTests {

  @Test("Blank initialization has no coordinate and suppresses empty-field errors")
  func blankInitialization() {
    let editor = MarineCoordinateEditorState()

    #expect(editor.format == .ddm)
    #expect(editor.coordinate == nil)
    #expect(editor.isValid == false)
    #expect(editor.latitudeError == nil)
    #expect(editor.longitudeError == nil)
    #expect(editor.pasteFeedback == nil)

    // Switching formats on a blank form should stay clean and error-free.
    editor.format = .dms
    #expect(editor.latitudeError == nil)
    #expect(editor.longitudeError == nil)
    editor.format = .dd
    #expect(editor.latitudeError == nil)
    #expect(editor.longitudeError == nil)
  }

  @Test("Format round-trip without edits preserves exact coordinate with zero drift or notifications")
  func formatRoundTripPreservesExactCoordinate() throws {
    let exact = CLLocationCoordinate2D(latitude: 46.137804321, longitude: -1.179208765)
    let editor = MarineCoordinateEditorState(initialCoordinate: exact)

    var callbackCount = 0
    editor.onCoordinateChanged = { _ in
      callbackCount += 1
    }

    #expect(editor.latHemisphere == .north)
    #expect(editor.latDegreesText == "46")
    #expect(editor.latMinutesText == "08.268")
    #expect(editor.lonHemisphere == .west)
    #expect(editor.lonDegreesText == "1")
    #expect(editor.lonMinutesText == "10.753")

    editor.format = .dms
    #expect(editor.latDegreesText == "46")
    #expect(editor.latMinutesText == "08")
    #expect(editor.latSecondsText == "16.1")
    #expect(editor.lonDegreesText == "1")
    #expect(editor.lonMinutesText == "10")
    #expect(editor.lonSecondsText == "45.2")

    editor.format = .dd
    #expect(editor.latDegreesText == "46.13780")
    #expect(editor.lonDegreesText == "1.17921")

    editor.format = .ddm
    let resolved = try #require(editor.coordinate)
    #expect(resolved.latitude == exact.latitude)
    #expect(resolved.longitude == exact.longitude)
    #expect(callbackCount == 0)
  }

  @Test("Editing only latitude preserves exact longitude across format switches")
  func editingSingleAxisPreservesUntouchedAxis() throws {
    let exact = CLLocationCoordinate2D(latitude: 46.137804321, longitude: -1.179208765)
    let editor = MarineCoordinateEditorState(initialCoordinate: exact)

    var received: [CLLocationCoordinate2D?] = []
    editor.onCoordinateChanged = { received.append($0) }

    // Writing the identical string value must be a no-op and preserve exactLatitude.
    editor.latDegreesText = "46"
    #expect(received.isEmpty)
    #expect(try #require(editor.coordinate).latitude == exact.latitude)

    // Changing latitude drops exactLatitude while keeping exactLongitude intact.
    editor.latDegreesText = "47"
    let afterEdit = try #require(editor.coordinate)
    #expect(abs(afterEdit.latitude - (47.0 + 8.268 / 60.0)) < 1e-9)
    #expect(afterEdit.longitude == exact.longitude)
    #expect(received.count == 1)

    // Switching format reformats edited latitude from parsed value and untouched longitude from exactLongitude.
    editor.format = .dms
    let afterSwitch = try #require(editor.coordinate)
    #expect(afterSwitch.longitude == exact.longitude)
  }

  @Test("Hemisphere flips update sign while preserving exact magnitude and reject wrong-axis hemispheres")
  func hemisphereFlipsAndAxisGuard() throws {
    let exact = CLLocationCoordinate2D(latitude: 46.137804321, longitude: -1.179208765)
    let editor = MarineCoordinateEditorState(initialCoordinate: exact)

    var notifications = 0
    editor.onCoordinateChanged = { _ in notifications += 1 }

    editor.latHemisphere = .south
    #expect(try #require(editor.coordinate).latitude == -exact.latitude)
    #expect(notifications == 1)

    editor.latHemisphere = .north
    #expect(try #require(editor.coordinate).latitude == exact.latitude)
    #expect(notifications == 2)

    // Rejects wrong-axis hemisphere assignment cleanly.
    editor.latHemisphere = .east
    #expect(editor.latHemisphere == .north)
    #expect(notifications == 2)

    editor.lonHemisphere = .north
    #expect(editor.lonHemisphere == .west)
    #expect(notifications == 2)
  }

  @Test("Intermediate typing and out-of-range input emit accurate axis errors and validity")
  func intermediateTypingAndValidationErrors() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
    )

    var notifications: [CLLocationCoordinate2D?] = []
    editor.onCoordinateChanged = { notifications.append($0) }

    // Trailing decimal separator (dot or comma) parses smoothly without error flicker.
    editor.latMinutesText = "08,"
    #expect(editor.latitudeError == nil)
    #expect(editor.isValid == true)
    #expect(abs(try #require(editor.coordinate).latitude - (46.0 + 8.0 / 60.0)) < 1e-9)

    // Incomplete non-empty axis surfaces `.incomplete` and clears coordinate.
    editor.latMinutesText = ""
    #expect(editor.latitudeError == .incomplete)
    #expect(editor.isValid == false)
    #expect(editor.coordinate == nil)
    #expect(notifications.last == Optional<CLLocationCoordinate2D>.none)

    // Out-of-range degrees surfaces `.degreesOutOfRange(max: 90)`.
    editor.latMinutesText = "05.000"
    editor.latDegreesText = "91"
    #expect(editor.latitudeError == .degreesOutOfRange(max: 90))
    #expect(editor.isValid == false)

    // Switching format while latitude is invalid clears latitude fields cleanly while keeping longitude valid.
    editor.format = .dd
    #expect(editor.latDegreesText.isEmpty)
    #expect(editor.latitudeError == nil)
    #expect(editor.isValid == false)
    #expect(editor.parsedLongitude != nil)
  }

  @Test("Smart Paste switches to detected format, updates coordinate, and reports feedback")
  func smartPasteSuccessAndFailure() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: 20.0),
      format: .ddm
    )

    var received: [CLLocationCoordinate2D?] = []
    editor.onCoordinateChanged = { received.append($0) }

    // Paste Google Maps DD format.
    let ddAccepted = editor.applyPastedText("46.13780, -1.17920")
    #expect(ddAccepted == true)
    #expect(editor.format == .dd)
    #expect(editor.pasteFeedback == .pasted(.dd))
    #expect(editor.pasteAttemptCount == 1)
    #expect(editor.latHemisphere == .north)
    #expect(editor.latDegreesText == "46.13780")
    #expect(editor.lonHemisphere == .west)
    #expect(editor.lonDegreesText == "1.17920")
    let pastedCoord = try #require(editor.coordinate)
    #expect(abs(pastedCoord.latitude - 46.13780) < 1e-9)
    #expect(abs(pastedCoord.longitude - (-1.17920)) < 1e-9)
    #expect(received.count == 1)

    // Paste DMS with French cardinal 'O'.
    let dmsAccepted = editor.applyPastedText("46° 08' 16.1\" N, 1° 10' 45.1\" O")
    #expect(dmsAccepted == true)
    #expect(editor.format == .dms)
    #expect(editor.pasteFeedback == .pasted(.dms))
    #expect(editor.pasteAttemptCount == 2)
    #expect(editor.lonHemisphere == .west)
    #expect(received.count == 2)

    // Invalid clipboard leaves state untouched and surfaces `.invalidClipboard`.
    let beforeInvalid = try #require(editor.coordinate)
    let rejected = editor.applyPastedText("not a coordinate")
    #expect(rejected == false)
    #expect(editor.pasteFeedback == .invalidClipboard)
    #expect(editor.pasteAttemptCount == 3)
    #expect(editor.format == .dms)
    let afterInvalid = try #require(editor.coordinate)
    #expect(afterInvalid.latitude == beforeInvalid.latitude)
    #expect(afterInvalid.longitude == beforeInvalid.longitude)
    #expect(received.count == 2)

    // Nil clipboard also reports `.invalidClipboard`.
    #expect(editor.applyPastedText(nil) == false)
    #expect(editor.pasteFeedback == .invalidClipboard)
    #expect(editor.pasteAttemptCount == 4)

    editor.clearPasteFeedback()
    #expect(editor.pasteFeedback == nil)
  }

  @Test("Programmatic setCoordinate respects notify flag and handles invalid coordinates")
  func programmaticSetCoordinate() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0),
      format: .dms
    )

    var callbackCount = 0
    editor.onCoordinateChanged = { _ in callbackCount += 1 }

    // Default notify == false keeps format intact and suppresses callback.
    let updated = CLLocationCoordinate2D(latitude: 48.123456, longitude: -4.654321)
    editor.setCoordinate(updated)
    #expect(editor.format == .dms)
    #expect(try #require(editor.coordinate).latitude == updated.latitude)
    #expect(try #require(editor.coordinate).longitude == updated.longitude)
    #expect(callbackCount == 0)

    // Explicit notify == true fires callback when coordinate changes.
    let notifiedCoord = CLLocationCoordinate2D(latitude: 43.2965, longitude: 5.3698)
    editor.setCoordinate(notifiedCoord, format: .ddm, notify: true)
    #expect(editor.format == .ddm)
    #expect(callbackCount == 1)

    // External setCoordinate clears any stale Smart Paste feedback.
    #expect(editor.applyPastedText("not valid") == false)
    #expect(editor.pasteFeedback == .invalidClipboard)
    editor.setCoordinate(updated)
    #expect(editor.pasteFeedback == nil)

    // Invalid coordinate clears all fields cleanly.
    editor.setCoordinate(kCLLocationCoordinate2DInvalid)
    #expect(editor.coordinate == nil)
    #expect(editor.isValid == false)
    #expect(editor.latDegreesText.isEmpty)
    #expect(editor.lonDegreesText.isEmpty)
  }

  @Test("Format round-trip after manual edit preserves edited value with zero drift or notifications")
  func formatRoundTripAfterManualEditHasNoDrift() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      format: .ddm
    )

    // Manually enter 46° 08.266' N (which rounds to 46° 08' 16.0" N in DMS — 0.00067' away if re-parsed).
    editor.latMinutesText = "08.266"
    let editedCoordinate = try #require(editor.coordinate)
    #expect(abs(editedCoordinate.latitude - (46.0 + 8.266 / 60.0)) < 1e-12)

    var callbackCount = 0
    editor.onCoordinateChanged = { _ in callbackCount += 1 }

    editor.format = .dms
    #expect(editor.latSecondsText == "16.0")
    editor.format = .ddm
    #expect(editor.latMinutesText == "08.266")

    let roundTripped = try #require(editor.coordinate)
    #expect(roundTripped.latitude == editedCoordinate.latitude)
    #expect(roundTripped.longitude == editedCoordinate.longitude)
    #expect(callbackCount == 0)
  }

  @Test("Origin (0, 0) preserves user-selected hemisphere across format switches")
  func originPreservesZeroHemisphereAcrossFormats() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),
      format: .ddm
    )

    editor.latHemisphere = .south
    editor.lonHemisphere = .west

    editor.format = .dms
    #expect(editor.latHemisphere == .south)
    #expect(editor.lonHemisphere == .west)

    editor.format = .dd
    #expect(editor.latHemisphere == .south)
    #expect(editor.lonHemisphere == .west)

    editor.format = .ddm
    #expect(editor.latHemisphere == .south)
    #expect(editor.lonHemisphere == .west)

    let resolved = try #require(editor.coordinate)
    #expect(resolved.latitude == 0.0)
    #expect(resolved.longitude == 0.0)
  }

  @Test("Boundary poles, anti-meridian, and exceedsMaximum validation")
  func boundaryPolesAndExceedsMaximum() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: -90.0, longitude: 180.0),
      format: .ddm
    )

    #expect(editor.isValid == true)
    #expect(try #require(editor.coordinate).latitude == -90.0)
    #expect(try #require(editor.coordinate).longitude == 180.0)

    editor.latMinutesText = "00.001"
    #expect(editor.latitudeError == .exceedsMaximum(max: 90))
    #expect(editor.isValid == false)

    editor.latMinutesText = "00.000"
    editor.lonMinutesText = "00.001"
    #expect(editor.longitudeError == .exceedsMaximum(max: 180))
    #expect(editor.isValid == false)
  }

  @Test("DMS and DD editing validates minutes, seconds, degrees, and malformed input")
  func dmsAndDDEditingValidation() throws {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792),
      format: .dms
    )

    editor.latMinutesText = "60"
    #expect(editor.latitudeError == .minutesOutOfRange)
    #expect(editor.isValid == false)

    editor.latMinutesText = "08"
    editor.latSecondsText = "60.0"
    #expect(editor.latitudeError == .secondsOutOfRange)
    #expect(editor.isValid == false)

    editor.latSecondsText = "16,5"
    #expect(editor.latitudeError == nil)
    #expect(editor.isValid == true)
    #expect(abs(try #require(editor.coordinate).latitude - (46.0 + 8.0 / 60.0 + 16.5 / 3_600.0)) < 1e-9)

    editor.format = .dd
    editor.lonDegreesText = "180.00001"
    #expect(editor.longitudeError == .degreesOutOfRange(max: 180))
    #expect(editor.isValid == false)

    editor.lonDegreesText = "abc"
    #expect(editor.longitudeError == .invalidNumber)
    #expect(editor.isValid == false)
  }

  @Test("Smart Paste of an identical coordinate switches format and emits feedback without duplicate change notification")
  func smartPasteIdenticalCoordinateInAnotherFormat() {
    let editor = MarineCoordinateEditorState(
      initialCoordinate: CLLocationCoordinate2D(latitude: 46.13780, longitude: -1.17920),
      format: .ddm
    )

    var callbackCount = 0
    editor.onCoordinateChanged = { _ in callbackCount += 1 }

    let accepted = editor.applyPastedText("46.13780, -1.17920")
    #expect(accepted == true)
    #expect(editor.format == .dd)
    #expect(editor.pasteFeedback == .pasted(.dd))
    #expect(editor.pasteAttemptCount == 1)
    #expect(callbackCount == 0)
  }
}

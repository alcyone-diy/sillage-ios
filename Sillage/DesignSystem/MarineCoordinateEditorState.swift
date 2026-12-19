//
//  MarineCoordinateEditorState.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Observation

/// Observable state backing `MarineCoordinateSection` for multi-format (DDM / DMS / DD) coordinate editing.
///
/// Uses `String` input buffers rather than `TextField(value:format:)` because `.numberPad` and `.decimalPad`
/// keyboards have no Return key, so SwiftUI only commits `value:` bindings on focus loss—breaking live chart
/// previews and Save button validation. Preserves exact unrounded coordinates per axis until the user edits
/// a numeric field so format switches and non-position edits never introduce rounding drift.
@MainActor
@Observable
public final class MarineCoordinateEditorState {

  /// Transient feedback emitted after a Smart Paste attempt.
  public enum PasteFeedback: Equatable, Sendable {
    case pasted(CoordinateFormat)
    case invalidClipboard
  }

  // MARK: - Format & Editable Fields

  public var format: CoordinateFormat {
    didSet {
      guard !isUpdatingFields, format != oldValue else { return }
      reformatFields(from: oldValue, to: format)
    }
  }

  public var latHemisphere: CoordinateHemisphere = .north {
    didSet {
      guard !isUpdatingFields, latHemisphere != oldValue else { return }
      guard latHemisphere.axis == .latitude else {
        isUpdatingFields = true
        latHemisphere = oldValue
        isUpdatingFields = false
        return
      }
      if let exactLatitude {
        self.exactLatitude = exactLatitude == 0.0 ? 0.0 : abs(exactLatitude) * latHemisphere.sign
      }
      notifyCoordinateIfChanged()
    }
  }

  public var latDegreesText: String = "" {
    didSet {
      guard !isUpdatingFields, latDegreesText != oldValue else { return }
      exactLatitude = nil
      notifyCoordinateIfChanged()
    }
  }

  public var latMinutesText: String = "" {
    didSet {
      guard !isUpdatingFields, latMinutesText != oldValue else { return }
      exactLatitude = nil
      notifyCoordinateIfChanged()
    }
  }

  public var latSecondsText: String = "" {
    didSet {
      guard !isUpdatingFields, latSecondsText != oldValue else { return }
      exactLatitude = nil
      notifyCoordinateIfChanged()
    }
  }

  public var lonHemisphere: CoordinateHemisphere = .east {
    didSet {
      guard !isUpdatingFields, lonHemisphere != oldValue else { return }
      guard lonHemisphere.axis == .longitude else {
        isUpdatingFields = true
        lonHemisphere = oldValue
        isUpdatingFields = false
        return
      }
      if let exactLongitude {
        self.exactLongitude = exactLongitude == 0.0 ? 0.0 : abs(exactLongitude) * lonHemisphere.sign
      }
      notifyCoordinateIfChanged()
    }
  }

  public var lonDegreesText: String = "" {
    didSet {
      guard !isUpdatingFields, lonDegreesText != oldValue else { return }
      exactLongitude = nil
      notifyCoordinateIfChanged()
    }
  }

  public var lonMinutesText: String = "" {
    didSet {
      guard !isUpdatingFields, lonMinutesText != oldValue else { return }
      exactLongitude = nil
      notifyCoordinateIfChanged()
    }
  }

  public var lonSecondsText: String = "" {
    didSet {
      guard !isUpdatingFields, lonSecondsText != oldValue else { return }
      exactLongitude = nil
      notifyCoordinateIfChanged()
    }
  }

  // MARK: - Smart Paste Feedback

  public private(set) var pasteFeedback: PasteFeedback?
  public private(set) var pasteAttemptCount: Int = 0

  /// Optional callback fired whenever the resolved `coordinate` changes due to user edits or Smart Paste.
  @ObservationIgnored
  public var onCoordinateChanged: ((CLLocationCoordinate2D?) -> Void)?

  // MARK: - Exact Coordinate Preservation

  // Kept per axis so editing only latitude (or switching formats before typing) never drifts untouched axes.
  private var exactLatitude: CLLocationDegrees?
  private var exactLongitude: CLLocationDegrees?

  @ObservationIgnored
  private var isUpdatingFields: Bool = false

  @ObservationIgnored
  private var lastResolvedCoordinate: CLLocationCoordinate2D?

  // MARK: - Initialization

  public init(
    initialCoordinate: CLLocationCoordinate2D? = nil,
    format: CoordinateFormat = .ddm
  ) {
    self.format = format
    if let initialCoordinate {
      setCoordinate(initialCoordinate, format: format, notify: false)
    }
  }

  // MARK: - Parsed Values & Validation

  /// Latitude parsed directly from the current text fields in `format`, or `nil` when invalid/empty.
  public var parsedLatitude: CLLocationDegrees? {
    parseAxis(.latitude, format: format)
  }

  /// Longitude parsed directly from the current text fields in `format`, or `nil` when invalid/empty.
  public var parsedLongitude: CLLocationDegrees? {
    parseAxis(.longitude, format: format)
  }

  /// Current valid coordinate, preferring preserved exact axis values when those axes have not been edited.
  public var coordinate: CLLocationCoordinate2D? {
    guard let latitude = exactLatitude ?? parsedLatitude,
          let longitude = exactLongitude ?? parsedLongitude else {
      return nil
    }
    return CoordinateParser.coordinate(latitude: latitude, longitude: longitude)
  }

  /// Whether both axes currently produce a valid geographic coordinate.
  public var isValid: Bool {
    coordinate != nil
  }

  /// Validation error for latitude, shown only when at least one active latitude field is non-empty.
  public var latitudeError: CoordinateValidationError? {
    validationError(for: .latitude)
  }

  /// Validation error for longitude, shown only when at least one active longitude field is non-empty.
  public var longitudeError: CoordinateValidationError? {
    validationError(for: .longitude)
  }

  // MARK: - Programmatic Updates & Smart Paste

  /// Synchronizes the editor with an external coordinate (e.g. initial load, revert, or chart crosshair adjustment).
  ///
  /// Passing `nil` or an invalid coordinate clears all numeric fields. By default `notify` is `false` so callers
  /// synchronizing state inside `init`, `revert()`, or external updates do not trigger re-entrant draft updates.
  public func setCoordinate(
    _ newCoordinate: CLLocationCoordinate2D?,
    format targetFormat: CoordinateFormat? = nil,
    notify: Bool = false
  ) {
    isUpdatingFields = true
    if let targetFormat, format != targetFormat {
      format = targetFormat
    }

    if let newCoordinate, CLLocationCoordinate2DIsValid(newCoordinate) {
      exactLatitude = newCoordinate.latitude
      exactLongitude = newCoordinate.longitude
      populateAxis(.latitude, with: newCoordinate.latitude, in: format, preserveZeroHemisphere: false)
      populateAxis(.longitude, with: newCoordinate.longitude, in: format, preserveZeroHemisphere: false)
    } else {
      exactLatitude = nil
      exactLongitude = nil
      clearAxisFields(.latitude)
      clearAxisFields(.longitude)
    }
    pasteFeedback = nil
    isUpdatingFields = false

    if notify {
      notifyCoordinateIfChanged()
    } else {
      lastResolvedCoordinate = coordinate
    }
  }

  /// Parses freeform clipboard text in DDM, DMS, or DD notation and applies it when valid.
  ///
  /// Switches to the detected format so the user can visually verify the exact pasted figures.
  @discardableResult
  public func applyPastedText(_ text: String?) -> Bool {
    pasteAttemptCount &+= 1
    guard let text, let parsed = CoordinateParser.parseFreeform(text) else {
      pasteFeedback = .invalidClipboard
      return false
    }

    setCoordinate(parsed.coordinate, format: parsed.detectedFormat, notify: true)
    pasteFeedback = .pasted(parsed.detectedFormat)
    return true
  }

  /// Clears any visible Smart Paste feedback banner.
  public func clearPasteFeedback() {
    guard pasteFeedback != nil else { return }
    pasteFeedback = nil
  }

  // MARK: - Private Formatting & Parsing Helpers

  private func reformatFields(from oldFormat: CoordinateFormat, to newFormat: CoordinateFormat) {
    let latValue = exactLatitude ?? parseAxis(.latitude, format: oldFormat)
    let lonValue = exactLongitude ?? parseAxis(.longitude, format: oldFormat)

    // Re-anchor exact axis values before reformatting so format round-trips (e.g. DDM -> DMS -> DDM)
    // after a manual edit never accumulate rounding drift or emit spurious coordinate-change callbacks.
    isUpdatingFields = true
    if let latValue {
      exactLatitude = latValue
      populateAxis(.latitude, with: latValue, in: newFormat, preserveZeroHemisphere: true)
    } else {
      exactLatitude = nil
      clearAxisFields(.latitude)
    }

    if let lonValue {
      exactLongitude = lonValue
      populateAxis(.longitude, with: lonValue, in: newFormat, preserveZeroHemisphere: true)
    } else {
      exactLongitude = nil
      clearAxisFields(.longitude)
    }
    isUpdatingFields = false

    notifyCoordinateIfChanged()
  }

  private func populateAxis(
    _ axis: CoordinateAxis,
    with degrees: CLLocationDegrees,
    in targetFormat: CoordinateFormat,
    preserveZeroHemisphere: Bool
  ) {
    let resolvedHemisphere: CoordinateHemisphere
    if preserveZeroHemisphere && degrees == 0.0 {
      resolvedHemisphere = axis == .latitude ? latHemisphere : lonHemisphere
    } else {
      resolvedHemisphere = axis.defaultHemisphere(for: degrees)
    }

    let degText: String
    let minText: String
    let secText: String

    switch targetFormat {
    case .ddm:
      guard let components = DDMAxisComponents(decimalDegrees: degrees, axis: axis) else {
        clearAxisFields(axis)
        return
      }
      degText = String(components.degrees)
      minText = components.formattedMinutes
      secText = ""

    case .dms:
      guard let components = DMSAxisComponents(decimalDegrees: degrees, axis: axis) else {
        clearAxisFields(axis)
        return
      }
      degText = String(components.degrees)
      minText = components.formattedMinutes
      secText = components.formattedSeconds

    case .dd:
      guard let components = DDAxisComponents(decimalDegrees: degrees, axis: axis) else {
        clearAxisFields(axis)
        return
      }
      degText = components.formattedDegrees
      minText = ""
      secText = ""
    }

    switch axis {
    case .latitude:
      latHemisphere = resolvedHemisphere
      latDegreesText = degText
      latMinutesText = minText
      latSecondsText = secText
    case .longitude:
      lonHemisphere = resolvedHemisphere
      lonDegreesText = degText
      lonMinutesText = minText
      lonSecondsText = secText
    }
  }

  private func clearAxisFields(_ axis: CoordinateAxis) {
    switch axis {
    case .latitude:
      latDegreesText = ""
      latMinutesText = ""
      latSecondsText = ""
    case .longitude:
      lonDegreesText = ""
      lonMinutesText = ""
      lonSecondsText = ""
    }
  }

  private func parseAxis(_ axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> CLLocationDegrees? {
    try? parseAxisThrowing(axis, format: targetFormat)
  }

  private func validationError(for axis: CoordinateAxis) -> CoordinateValidationError? {
    let activeTexts = activeFieldTexts(for: axis, format: format)
    let hasAnyInput = activeTexts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    guard hasAnyInput else { return nil }

    do {
      _ = try parseAxisThrowing(axis, format: format)
      return nil
    } catch {
      return error
    }
  }

  private func activeFieldTexts(for axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> [String] {
    let deg = axis == .latitude ? latDegreesText : lonDegreesText
    let min = axis == .latitude ? latMinutesText : lonMinutesText
    let sec = axis == .latitude ? latSecondsText : lonSecondsText

    switch targetFormat {
    case .ddm:
      return [deg, min]
    case .dms:
      return [deg, min, sec]
    case .dd:
      return [deg]
    }
  }

  private func parseAxisThrowing(
    _ axis: CoordinateAxis,
    format targetFormat: CoordinateFormat
  ) throws(CoordinateValidationError) -> CLLocationDegrees {
    let hemisphere = axis == .latitude ? latHemisphere : lonHemisphere
    let deg = axis == .latitude ? latDegreesText : lonDegreesText
    let min = axis == .latitude ? latMinutesText : lonMinutesText
    let sec = axis == .latitude ? latSecondsText : lonSecondsText

    switch targetFormat {
    case .ddm:
      return try CoordinateParser.parseDDMAxis(
        degreesText: deg,
        minutesText: min,
        hemisphere: hemisphere,
        axis: axis
      )
    case .dms:
      return try CoordinateParser.parseDMSAxis(
        degreesText: deg,
        minutesText: min,
        secondsText: sec,
        hemisphere: hemisphere,
        axis: axis
      )
    case .dd:
      return try CoordinateParser.parseDDAxis(
        degreesText: deg,
        hemisphere: hemisphere,
        axis: axis
      )
    }
  }

  private func notifyCoordinateIfChanged() {
    let current = coordinate
    guard lastResolvedCoordinate != current else { return }
    lastResolvedCoordinate = current
    onCoordinateChanged?(current)
  }
}

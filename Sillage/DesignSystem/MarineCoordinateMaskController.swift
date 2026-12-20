//
//  MarineCoordinateMaskController.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Observation

/// Visual and structural layout of the fixed-width digit mask for one `(axis, format)` pair.
public struct CoordinateMaskTemplate: Equatable, Sendable {
  /// Contiguous cluster of digit tiles rendered together with tighter intra-group spacing
  /// and an optional decimal separator and trailing unit symbol (e.g. `MM.mmm'`).
  public struct Group: Equatable, Identifiable, Sendable {
    public let id: Int
    public let slotIndices: Range<Int>
    /// Slot index immediately preceded by a `.` decimal separator, if this group has a fractional part.
    public let decimalBeforeSlot: Int?
    public let unitSymbol: String

    public init(id: Int, slotIndices: Range<Int>, decimalBeforeSlot: Int?, unitSymbol: String) {
      self.id = id
      self.slotIndices = slotIndices
      self.decimalBeforeSlot = decimalBeforeSlot
      self.unitSymbol = unitSymbol
    }
  }

  public let axis: CoordinateAxis
  public let format: CoordinateFormat
  public let groups: [Group]
  /// Total number of digit tiles for this axis (`7` for latitude, `8` for longitude across all formats).
  public let slotCount: Int
  /// Number of invisible leading placeholder tiles (`1` for latitude, `0` for longitude) so both strips
  /// share identical 8-column tile widths and vertical alignment of degrees, minutes, seconds, and punctuation.
  public let leadingPlaceholderCount: Int
  /// Number of leading integer-part slots (degrees, plus whole minutes/seconds) that must be filled
  /// explicitly before trailing empty fractional slots can resolve as ghost zeros.
  public let requiredPrefixCount: Int

  private static let maxDegreeWidth: Int = CoordinateAxis.allCases.map(\.degreeDigitWidth).max() ?? 0

  public init(axis: CoordinateAxis, format: CoordinateFormat) {
    let d = axis.degreeDigitWidth
    self.axis = axis
    self.format = format
    self.leadingPlaceholderCount = max(Self.maxDegreeWidth - d, 0)

    switch format {
    case .ddm:
      // [DD°] [MM.mmm'] (7 slots Lat) / [DDD°] [MM.mmm'] (8 slots Lon)
      self.groups = [
        Group(id: 0, slotIndices: 0..<d, decimalBeforeSlot: nil, unitSymbol: "°"),
        Group(id: 1, slotIndices: d..<(d + 5), decimalBeforeSlot: d + 2, unitSymbol: "'")
      ]
      self.slotCount = d + 5
      self.requiredPrefixCount = d + 2

    case .dms:
      // [DD°] [MM'] [SS.s"] (7 slots Lat) / [DDD°] [MM'] [SS.s"] (8 slots Lon)
      self.groups = [
        Group(id: 0, slotIndices: 0..<d, decimalBeforeSlot: nil, unitSymbol: "°"),
        Group(id: 1, slotIndices: d..<(d + 2), decimalBeforeSlot: nil, unitSymbol: "'"),
        Group(id: 2, slotIndices: (d + 2)..<(d + 5), decimalBeforeSlot: d + 4, unitSymbol: "\"")
      ]
      self.slotCount = d + 5
      self.requiredPrefixCount = d + 4

    case .dd:
      // [DD.ddddd°] (7 slots Lat) / [DDD.ddddd°] (8 slots Lon)
      self.groups = [
        Group(id: 0, slotIndices: 0..<(d + 5), decimalBeforeSlot: d, unitSymbol: "°")
      ]
      self.slotCount = d + 5
      self.requiredPrefixCount = d
    }
  }
}

/// Active digit cursor position inside the two-axis coordinate mask editor.
public struct CoordinateMaskCursor: Hashable, Sendable {
  public let axis: CoordinateAxis
  public let index: Int

  public init(axis: CoordinateAxis, index: Int) {
    self.axis = axis
    self.index = index
  }
}

/// Pure, UI-independent controller driving the fixed-width marine coordinate mask editor.
///
/// Supports continuous left-to-right digit entry across Latitude → Longitude, trailing decimal ghost zeros
/// once all required integer slots are filled (never for missing degrees or whole minutes/seconds),
/// contextual backspace (`⌫`), drift-free format switching, and Smart Paste / Copy.
@MainActor
@Observable
public final class MarineCoordinateMaskController {

  // MARK: - Observable State

  public private(set) var format: CoordinateFormat
  public private(set) var cursor: CoordinateMaskCursor
  public private(set) var latHemisphere: CoordinateHemisphere = .north
  public private(set) var lonHemisphere: CoordinateHemisphere = .east
  public private(set) var latSlots: [Int?]
  public private(set) var lonSlots: [Int?]
  public private(set) var pasteFeedback: MarineCoordinateEditorState.PasteFeedback?
  public private(set) var pasteAttemptCount: Int = 0

  /// Whether the next `⌫` behaves as continuous typing undo (step back and erase) rather than
  /// erasing the manually selected tile in place.
  public private(set) var isTypingSequential: Bool = false

  // MARK: - Exact Coordinate & Cursor Transition State

  private struct Snapshot: Equatable {
    let latHemisphere: CoordinateHemisphere
    let lonHemisphere: CoordinateHemisphere
    let latSlots: [Int?]
    let lonSlots: [Int?]
  }

  // Precomputed per format so format-only inspection switches (e.g. DDM -> DMS) never look like unsaved edits.
  @ObservationIgnored
  private let initialSnapshots: [CoordinateFormat: Snapshot]

  // Preserved per axis until a digit on that axis is edited, preventing rounding drift on format switches.
  @ObservationIgnored
  private var exactLatitude: CLLocationDegrees?
  @ObservationIgnored
  private var exactLongitude: CLLocationDegrees?

  // True right after writing the final Longitude tile (where the cursor cannot advance further),
  // so an immediate `⌫` erases that just-typed tile in place before stepping left on a second press.
  @ObservationIgnored
  private var didFillTerminalLongitude: Bool = false

  // True only immediately after sequential typing auto-advances from the last Latitude tile to Longitude index 0
  // (before any digit is typed on Longitude). Allows an immediate `⌫` to undo a mistyped final Latitude digit,
  // while preventing repeated `⌫` presses on Longitude from accidentally erasing an already-entered Latitude.
  @ObservationIgnored
  private var canCrossBackToLatitude: Bool = false

  // MARK: - Initialization

  public init(
    initialCoordinate: CLLocationCoordinate2D? = nil,
    format: CoordinateFormat = .ddm
  ) {
    let validInitial = initialCoordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }
    var snapshots: [CoordinateFormat: Snapshot] = [:]
    for candidateFormat in CoordinateFormat.allCases {
      let emptyLat = Array<Int?>(repeating: nil, count: CoordinateMaskTemplate(axis: .latitude, format: candidateFormat).slotCount)
      let emptyLon = Array<Int?>(repeating: nil, count: CoordinateMaskTemplate(axis: .longitude, format: candidateFormat).slotCount)
      if let validInitial {
        let encodedLat = Self.encodeAxis(
          .latitude,
          with: validInitial.latitude,
          in: candidateFormat,
          preserveZeroHemisphere: false,
          currentHemisphere: .north
        )
        let encodedLon = Self.encodeAxis(
          .longitude,
          with: validInitial.longitude,
          in: candidateFormat,
          preserveZeroHemisphere: false,
          currentHemisphere: .east
        )
        snapshots[candidateFormat] = Snapshot(
          latHemisphere: encodedLat?.hemisphere ?? .north,
          lonHemisphere: encodedLon?.hemisphere ?? .east,
          latSlots: encodedLat?.slots ?? emptyLat,
          lonSlots: encodedLon?.slots ?? emptyLon
        )
      } else {
        snapshots[candidateFormat] = Snapshot(
          latHemisphere: .north,
          lonHemisphere: .east,
          latSlots: emptyLat,
          lonSlots: emptyLon
        )
      }
    }

    let emptyLat = Array<Int?>(repeating: nil, count: CoordinateMaskTemplate(axis: .latitude, format: format).slotCount)
    let emptyLon = Array<Int?>(repeating: nil, count: CoordinateMaskTemplate(axis: .longitude, format: format).slotCount)
    let initialState = snapshots[format]

    self.format = format
    self.cursor = CoordinateMaskCursor(axis: .latitude, index: 0)
    self.latHemisphere = initialState?.latHemisphere ?? .north
    self.lonHemisphere = initialState?.lonHemisphere ?? .east
    self.latSlots = initialState?.latSlots ?? emptyLat
    self.lonSlots = initialState?.lonSlots ?? emptyLon
    self.initialSnapshots = snapshots

    if let validInitial {
      exactLatitude = validInitial.latitude
      exactLongitude = validInitial.longitude
    }
  }

  // MARK: - Derived Read State

  /// Axis currently focused by the digit cursor.
  public var activeAxis: CoordinateAxis {
    cursor.axis
  }

  /// Structural template for the given axis in the active `format`.
  public func template(for axis: CoordinateAxis) -> CoordinateMaskTemplate {
    CoordinateMaskTemplate(axis: axis, format: format)
  }

  /// Current digit slots (`nil` when empty) for `axis`.
  public func slots(for axis: CoordinateAxis) -> [Int?] {
    axis == .latitude ? latSlots : lonSlots
  }

  /// Current cardinal hemisphere for `axis`.
  public func hemisphere(for axis: CoordinateAxis) -> CoordinateHemisphere {
    axis == .latitude ? latHemisphere : lonHemisphere
  }

  /// Trailing empty fractional slot indices that implicitly resolve to `0`.
  ///
  /// Why strictly guarded by `requiredPrefixCount` and no internal holes: an incomplete prefix (e.g. after `Clear`)
  /// must never silently resolve to `00° 00.000'`, and a gapped fraction like `08.2–8'` is ambiguous.
  public func ghostZeroIndices(for axis: CoordinateAxis) -> Set<Int> {
    ghostZeroIndices(for: axis, format: format)
  }

  /// Whether at least one trailing decimal tile on `axis` is currently resolved as a ghost zero.
  public func hasGhostZeros(for axis: CoordinateAxis) -> Bool {
    !ghostZeroIndices(for: axis).isEmpty
  }

  /// Whether at least one tile on `axis` contains an explicit digit.
  public func hasAnyDigit(for axis: CoordinateAxis) -> Bool {
    slots(for: axis).contains { $0 != nil }
  }

  /// Bounds validation error for `axis` (never `.incomplete`), surfaced as soon as filled fields exceed limits.
  public func axisError(for axis: CoordinateAxis) -> CoordinateValidationError? {
    if let resolvedDigits = resolvedDigits(for: axis, format: format) {
      do {
        _ = try parseResolvedDigits(resolvedDigits, axis: axis, format: format)
        return nil
      } catch {
        return error == .incomplete ? nil : error
      }
    }
    return earlyBoundsError(for: axis, format: format)
  }

  /// Validated decimal degrees for `axis`, preferring the preserved exact value when untouched.
  public func resolvedValue(for axis: CoordinateAxis) -> CLLocationDegrees? {
    if let exact = exactValue(for: axis) {
      return exact
    }
    return parseAxisValue(axis, format: format)
  }

  /// Whether `axis` currently resolves to a valid geographic value.
  public func isAxisComplete(_ axis: CoordinateAxis) -> Bool {
    resolvedValue(for: axis) != nil
  }

  /// Combined valid coordinate across both axes, or `nil` when either axis is incomplete or out of bounds.
  public var resolvedCoordinate: CLLocationCoordinate2D? {
    guard let latitude = resolvedValue(for: .latitude),
          let longitude = resolvedValue(for: .longitude) else {
      return nil
    }
    return CoordinateParser.coordinate(latitude: latitude, longitude: longitude)
  }

  /// Whether the coordinate is complete, valid, and safe to confirm or copy.
  public var canConfirm: Bool {
    resolvedCoordinate != nil
  }

  /// Whether digits or hemispheres differ from the initial coordinate rendered in the active format.
  ///
  /// Switching display format alone (e.g. DDM -> DMS to inspect or copy) keeps this `false` so
  /// swipe-to-dismiss remains unobstructed unless the user actually edits the coordinate.
  public var hasUnsavedChanges: Bool {
    guard let reference = initialSnapshots[format] else {
      return false
    }
    return Snapshot(
      latHemisphere: latHemisphere,
      lonHemisphere: lonHemisphere,
      latSlots: latSlots,
      lonSlots: lonSlots
    ) != reference
  }

  /// Coordinate formatted in the active `format` (using SHOM/IHO `W` in French), or `nil` when not confirmable.
  public var formattedCoordinateForCopy: String? {
    guard let coordinate = resolvedCoordinate else { return nil }
    return CoordinateFormatStyle(format: format).format(coordinate)
  }

  // MARK: - Digit Entry & Contextual Backspace

  /// Writes a single decimal digit (`0...9`) into the active tile and advances the cursor,
  /// continuing seamlessly from the last Latitude tile into the first Longitude tile.
  public func enterDigit(_ digit: Int) {
    guard (0...9).contains(digit) else { return }

    clearPasteFeedback()
    setSlot(digit, at: cursor)
    invalidateExactValue(for: cursor.axis)

    let currentTemplate = template(for: cursor.axis)
    if cursor.index + 1 < currentTemplate.slotCount {
      if cursor.axis == .longitude {
        canCrossBackToLatitude = false
      }
      cursor = CoordinateMaskCursor(axis: cursor.axis, index: cursor.index + 1)
      didFillTerminalLongitude = false
    } else if cursor.axis == .latitude {
      cursor = CoordinateMaskCursor(axis: .longitude, index: 0)
      canCrossBackToLatitude = true
      didFillTerminalLongitude = false
    } else {
      canCrossBackToLatitude = false
      didFillTerminalLongitude = true
    }

    if !isTypingSequential {
      isTypingSequential = true
    }
  }

  /// Contextual backspace (`⌫`):
  /// - In continuous typing (`isTypingSequential == true`), steps back one tile and erases the just-typed digit
  ///   (except immediately after filling the final Longitude tile, which erases in place first).
  /// - After manual selection (`selectSlot`, `◀`, `▶`, `LON`/`LAT`), erases the selected tile in place
  ///   so a second press steps backward.
  ///
  /// - Returns: `true` if a digit slot was cleared or the cursor moved, `false` when already at a stop boundary.
  @discardableResult
  public func deleteBackward() -> Bool {
    clearPasteFeedback()

    if didFillTerminalLongitude {
      let hadDigit = slot(at: cursor) != nil
      setSlot(nil, at: cursor)
      invalidateExactValue(for: cursor.axis)
      didFillTerminalLongitude = false
      if !isTypingSequential {
        isTypingSequential = true
      }
      return hadDigit
    }

    if !isTypingSequential {
      if slot(at: cursor) != nil {
        setSlot(nil, at: cursor)
        invalidateExactValue(for: cursor.axis)
        isTypingSequential = true
        return true
      }
      if let previous = previousCursorForBackspace(from: cursor) {
        cursor = previous
        setSlot(nil, at: previous)
        invalidateExactValue(for: previous.axis)
        isTypingSequential = true
        return true
      }
      return false
    }

    if let previous = previousCursorForBackspace(from: cursor) {
      cursor = previous
      setSlot(nil, at: previous)
      invalidateExactValue(for: previous.axis)
      return true
    } else {
      let hadDigit = slot(at: cursor) != nil
      if hadDigit {
        setSlot(nil, at: cursor)
        invalidateExactValue(for: cursor.axis)
      }
      if isTypingSequential {
        isTypingSequential = false
      }
      return hadDigit
    }
  }

  // MARK: - Cursor Navigation & Axis Controls

  /// Moves the cursor to a specific `(axis, index)` tile and enters manual selection mode.
  public func selectSlot(_ axis: CoordinateAxis, index: Int) {
    let slotCount = template(for: axis).slotCount
    guard slotCount > 0 else { return }
    let clampedIndex = min(max(index, 0), slotCount - 1)
    let target = CoordinateMaskCursor(axis: axis, index: clampedIndex)
    if cursor != target {
      cursor = target
    }
    resetSequentialTypingFlags()
  }

  /// Moves the cursor one tile to the left, crossing from Longitude index 0 to the last Latitude tile.
  public func moveCursorLeft() {
    let target: CoordinateMaskCursor
    if cursor.index > 0 {
      target = CoordinateMaskCursor(axis: cursor.axis, index: cursor.index - 1)
    } else if cursor.axis == .longitude {
      let lastLatIndex = template(for: .latitude).slotCount - 1
      target = CoordinateMaskCursor(axis: .latitude, index: lastLatIndex)
    } else {
      target = cursor
    }

    if cursor != target {
      cursor = target
    }
    resetSequentialTypingFlags()
  }

  /// Moves the cursor one tile to the right, crossing from the last Latitude tile to Longitude index 0.
  public func moveCursorRight() {
    let currentTemplate = template(for: cursor.axis)
    let target: CoordinateMaskCursor
    if cursor.index + 1 < currentTemplate.slotCount {
      target = CoordinateMaskCursor(axis: cursor.axis, index: cursor.index + 1)
    } else if cursor.axis == .latitude {
      target = CoordinateMaskCursor(axis: .longitude, index: 0)
    } else {
      target = cursor
    }

    if cursor != target {
      cursor = target
    }
    resetSequentialTypingFlags()
  }

  /// Jumps the cursor to the first tile of the opposite axis (`Latitude` ↔ `Longitude`).
  public func jumpToOtherAxis() {
    let otherAxis: CoordinateAxis = cursor.axis == .latitude ? .longitude : .latitude
    cursor = CoordinateMaskCursor(axis: otherAxis, index: 0)
    resetSequentialTypingFlags()
  }

  /// Clears all digit tiles on the active axis while preserving its cardinal hemisphere,
  /// returning the cursor to tile 0 of that axis.
  public func clearActiveAxis() {
    clearPasteFeedback()
    let axis = cursor.axis
    clearSlots(for: axis, format: format)
    invalidateExactValue(for: axis)
    let target = CoordinateMaskCursor(axis: axis, index: 0)
    if cursor != target {
      cursor = target
    }
    resetSequentialTypingFlags()
  }

  /// Toggles the cardinal hemisphere for `axis` (`N` ↔ `S`, `E` ↔ `W`).
  public func toggleHemisphere(for axis: CoordinateAxis) {
    setHemisphere(hemisphere(for: axis).opposite, for: axis)
  }

  /// Toggles the cardinal hemisphere of the currently active axis.
  public func toggleActiveHemisphere() {
    toggleHemisphere(for: cursor.axis)
  }

  /// Sets the cardinal hemisphere for `axis`, ignoring hemispheres belonging to the other axis.
  public func setHemisphere(_ hemisphere: CoordinateHemisphere, for axis: CoordinateAxis) {
    guard hemisphere.axis == axis else { return }

    switch axis {
    case .latitude:
      guard latHemisphere != hemisphere else { return }
      clearPasteFeedback()
      latHemisphere = hemisphere
      if let exactLatitude {
        self.exactLatitude = exactLatitude == 0.0 ? 0.0 : abs(exactLatitude) * hemisphere.sign
      }
    case .longitude:
      guard lonHemisphere != hemisphere else { return }
      clearPasteFeedback()
      lonHemisphere = hemisphere
      if let exactLongitude {
        self.exactLongitude = exactLongitude == 0.0 ? 0.0 : abs(exactLongitude) * hemisphere.sign
      }
    }
  }

  // MARK: - Format Switching & Smart Paste

  /// Switches the active coordinate format while preserving exact per-axis precision (zero rounding drift)
  /// and keeping the user's chosen hemisphere at `0°`.
  public func selectFormat(_ newFormat: CoordinateFormat) {
    guard newFormat != format else { return }

    clearPasteFeedback()
    let latValue = exactLatitude ?? parseAxisValue(.latitude, format: format)
    let lonValue = exactLongitude ?? parseAxisValue(.longitude, format: format)

    format = newFormat

    if let latValue {
      exactLatitude = latValue
      populateAxis(.latitude, with: latValue, in: newFormat, preserveZeroHemisphere: true)
    } else {
      exactLatitude = nil
      clearSlots(for: .latitude, format: newFormat)
    }

    if let lonValue {
      exactLongitude = lonValue
      populateAxis(.longitude, with: lonValue, in: newFormat, preserveZeroHemisphere: true)
    } else {
      exactLongitude = nil
      clearSlots(for: .longitude, format: newFormat)
    }

    cursor = CoordinateMaskCursor(axis: cursor.axis, index: 0)
    resetSequentialTypingFlags()
  }

  /// Parses freeform clipboard text in DDM, DMS, or DD notation (accepting both `W` and French `O`),
  /// switches to the detected format, and populates both axes when valid.
  @discardableResult
  public func applyPastedText(_ text: String?) -> Bool {
    pasteAttemptCount &+= 1
    guard let text, let parsed = CoordinateParser.parseFreeform(text) else {
      pasteFeedback = .invalidClipboard
      return false
    }

    format = parsed.detectedFormat
    exactLatitude = parsed.coordinate.latitude
    exactLongitude = parsed.coordinate.longitude
    populateAxis(.latitude, with: parsed.coordinate.latitude, in: parsed.detectedFormat, preserveZeroHemisphere: false)
    populateAxis(.longitude, with: parsed.coordinate.longitude, in: parsed.detectedFormat, preserveZeroHemisphere: false)

    cursor = CoordinateMaskCursor(axis: .latitude, index: 0)
    resetSequentialTypingFlags()
    pasteFeedback = .pasted(parsed.detectedFormat)
    return true
  }

  /// Clears any visible Smart Paste feedback banner.
  public func clearPasteFeedback() {
    guard pasteFeedback != nil else { return }
    pasteFeedback = nil
  }

  // MARK: - Private Helpers

  private func resetSequentialTypingFlags() {
    if isTypingSequential {
      isTypingSequential = false
    }
    didFillTerminalLongitude = false
    canCrossBackToLatitude = false
  }

  private func previousCursorForBackspace(from current: CoordinateMaskCursor) -> CoordinateMaskCursor? {
    if current.index > 0 {
      return CoordinateMaskCursor(axis: current.axis, index: current.index - 1)
    }
    if current.axis == .longitude && canCrossBackToLatitude {
      let lastLatIndex = template(for: .latitude).slotCount - 1
      return CoordinateMaskCursor(axis: .latitude, index: lastLatIndex)
    }
    return nil
  }

  private func slot(at target: CoordinateMaskCursor) -> Int? {
    let axisSlots = slots(for: target.axis)
    guard axisSlots.indices.contains(target.index) else { return nil }
    return axisSlots[target.index]
  }

  private func setSlot(_ digit: Int?, at target: CoordinateMaskCursor) {
    switch target.axis {
    case .latitude:
      guard latSlots.indices.contains(target.index), latSlots[target.index] != digit else { return }
      latSlots[target.index] = digit
    case .longitude:
      guard lonSlots.indices.contains(target.index), lonSlots[target.index] != digit else { return }
      lonSlots[target.index] = digit
    }
  }

  private func clearSlots(for axis: CoordinateAxis, format targetFormat: CoordinateFormat) {
    let empty = Array<Int?>(repeating: nil, count: CoordinateMaskTemplate(axis: axis, format: targetFormat).slotCount)
    switch axis {
    case .latitude:
      latSlots = empty
    case .longitude:
      lonSlots = empty
    }
  }

  private func exactValue(for axis: CoordinateAxis) -> CLLocationDegrees? {
    axis == .latitude ? exactLatitude : exactLongitude
  }

  private func invalidateExactValue(for axis: CoordinateAxis) {
    switch axis {
    case .latitude:
      exactLatitude = nil
    case .longitude:
      exactLongitude = nil
    }
  }

  private func populateAxis(
    _ axis: CoordinateAxis,
    with degrees: CLLocationDegrees,
    in targetFormat: CoordinateFormat,
    preserveZeroHemisphere: Bool
  ) {
    guard let encoded = Self.encodeAxis(
      axis,
      with: degrees,
      in: targetFormat,
      preserveZeroHemisphere: preserveZeroHemisphere,
      currentHemisphere: hemisphere(for: axis)
    ) else {
      invalidateExactValue(for: axis)
      clearSlots(for: axis, format: targetFormat)
      return
    }

    switch axis {
    case .latitude:
      latHemisphere = encoded.hemisphere
      latSlots = encoded.slots
    case .longitude:
      lonHemisphere = encoded.hemisphere
      lonSlots = encoded.slots
    }
  }

  private static func encodeAxis(
    _ axis: CoordinateAxis,
    with degrees: CLLocationDegrees,
    in targetFormat: CoordinateFormat,
    preserveZeroHemisphere: Bool,
    currentHemisphere: CoordinateHemisphere
  ) -> (hemisphere: CoordinateHemisphere, slots: [Int?])? {
    let resolvedHemisphere: CoordinateHemisphere
    if preserveZeroHemisphere && degrees == 0.0 {
      resolvedHemisphere = currentHemisphere
    } else {
      resolvedHemisphere = axis.defaultHemisphere(for: degrees)
    }

    let degreePattern = "%0\(axis.degreeDigitWidth)d"
    let digitString: String

    switch targetFormat {
    case .ddm:
      guard let components = DDMAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return nil
      }
      let degPart = String(format: degreePattern, components.degrees)
      let minPart = components.formattedMinutes.replacingOccurrences(of: ".", with: "")
      digitString = degPart + minPart

    case .dms:
      guard let components = DMSAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return nil
      }
      let degPart = String(format: degreePattern, components.degrees)
      let minPart = components.formattedMinutes
      let secPart = components.formattedSeconds.replacingOccurrences(of: ".", with: "")
      digitString = degPart + minPart + secPart

    case .dd:
      guard let components = DDAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return nil
      }
      // DDAxisComponents.formattedDegrees omits leading zeros on the integer degree part;
      // pad explicitly to axis.degreeDigitWidth so the fixed-width mask tiles align.
      let totalHundredThousandths = Int((components.degrees * 100_000.0).rounded())
      let intPart = totalHundredThousandths / 100_000
      let fracPart = totalHundredThousandths % 100_000
      let degPart = String(format: degreePattern, intPart)
      let fracString = String(format: "%05d", fracPart)
      digitString = degPart + fracString
    }

    let populated: [Int?] = digitString.map { $0.wholeNumberValue }
    let expectedCount = CoordinateMaskTemplate(axis: axis, format: targetFormat).slotCount
    guard populated.count == expectedCount else {
      return nil
    }

    return (hemisphere: resolvedHemisphere, slots: populated)
  }

  private func ghostZeroIndices(for axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> Set<Int> {
    let template = CoordinateMaskTemplate(axis: axis, format: targetFormat)
    let axisSlots = slots(for: axis)
    guard axisSlots.count == template.slotCount else { return [] }

    // Every integer-part slot (degrees + whole minutes/seconds) must be explicitly filled.
    for index in 0..<template.requiredPrefixCount where axisSlots[index] == nil {
      return []
    }

    guard let firstEmptyFraction = (template.requiredPrefixCount..<template.slotCount).first(where: { axisSlots[$0] == nil }) else {
      return []
    }

    // Reject internal holes such as `46° 08.2–8'`.
    for index in (firstEmptyFraction + 1)..<template.slotCount where axisSlots[index] != nil {
      return []
    }

    return Set(firstEmptyFraction..<template.slotCount)
  }

  private func resolvedDigits(for axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> [Int]? {
    let template = CoordinateMaskTemplate(axis: axis, format: targetFormat)
    let axisSlots = slots(for: axis)
    guard axisSlots.count == template.slotCount else { return nil }

    let ghostIndices = ghostZeroIndices(for: axis, format: targetFormat)
    var resolved: [Int] = []
    resolved.reserveCapacity(template.slotCount)

    for index in 0..<template.slotCount {
      if let digit = axisSlots[index] {
        resolved.append(digit)
      } else if ghostIndices.contains(index) {
        resolved.append(0)
      } else {
        return nil
      }
    }
    return resolved
  }

  private func parseAxisValue(_ axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> CLLocationDegrees? {
    guard let digits = resolvedDigits(for: axis, format: targetFormat) else { return nil }
    return try? parseResolvedDigits(digits, axis: axis, format: targetFormat)
  }

  private func parseResolvedDigits(
    _ digits: [Int],
    axis: CoordinateAxis,
    format targetFormat: CoordinateFormat
  ) throws(CoordinateValidationError) -> CLLocationDegrees {
    let d = axis.degreeDigitWidth
    let currentHemisphere = hemisphere(for: axis)

    switch targetFormat {
    case .ddm:
      let degreesText = joinDigits(digits[0..<d])
      let minutesText = joinDigits(digits[d..<(d + 2)]) + "." + joinDigits(digits[(d + 2)..<(d + 5)])
      return try CoordinateParser.parseDDMAxis(
        degreesText: degreesText,
        minutesText: minutesText,
        hemisphere: currentHemisphere,
        axis: axis
      )

    case .dms:
      let degreesText = joinDigits(digits[0..<d])
      let minutesText = joinDigits(digits[d..<(d + 2)])
      let secondsText = joinDigits(digits[(d + 2)..<(d + 4)]) + "." + joinDigits(digits[(d + 4)..<(d + 5)])
      return try CoordinateParser.parseDMSAxis(
        degreesText: degreesText,
        minutesText: minutesText,
        secondsText: secondsText,
        hemisphere: currentHemisphere,
        axis: axis
      )

    case .dd:
      let degreesText = joinDigits(digits[0..<d]) + "." + joinDigits(digits[d..<(d + 5)])
      return try CoordinateParser.parseDDAxis(
        degreesText: degreesText,
        hemisphere: currentHemisphere,
        axis: axis
      )
    }
  }

  /// Surfaces out-of-range errors on already-filled prefix groups before the entire axis is complete
  /// (e.g. `95° ––.–––'` or `46° 65' ––.–"`), so the user catches mistakes immediately.
  private func earlyBoundsError(for axis: CoordinateAxis, format targetFormat: CoordinateFormat) -> CoordinateValidationError? {
    let axisSlots = slots(for: axis)
    let d = axis.degreeDigitWidth
    guard axisSlots.count == d + 5 else { return nil }

    let degrees = integerValue(from: axisSlots[0..<d])
    if let degrees, degrees > axis.maxDegrees {
      return .degreesOutOfRange(max: axis.maxDegrees)
    }

    switch targetFormat {
    case .ddm:
      if let minutes = integerValue(from: axisSlots[d..<(d + 2)]) {
        if minutes >= 60 {
          return .minutesOutOfRange
        }
        if degrees == axis.maxDegrees && minutes > 0 {
          return .exceedsMaximum(max: axis.maxDegrees)
        }
      }
      if degrees == axis.maxDegrees && axisSlots[(d + 2)..<(d + 5)].contains(where: { ($0 ?? 0) > 0 }) {
        return .exceedsMaximum(max: axis.maxDegrees)
      }

    case .dms:
      if let minutes = integerValue(from: axisSlots[d..<(d + 2)]) {
        if minutes >= 60 {
          return .minutesOutOfRange
        }
        if degrees == axis.maxDegrees && minutes > 0 {
          return .exceedsMaximum(max: axis.maxDegrees)
        }
      }
      if let seconds = integerValue(from: axisSlots[(d + 2)..<(d + 4)]) {
        if seconds >= 60 {
          return .secondsOutOfRange
        }
        if degrees == axis.maxDegrees && seconds > 0 {
          return .exceedsMaximum(max: axis.maxDegrees)
        }
      }
      if degrees == axis.maxDegrees && (axisSlots[d + 4] ?? 0) > 0 {
        return .exceedsMaximum(max: axis.maxDegrees)
      }

    case .dd:
      if degrees == axis.maxDegrees && axisSlots[d..<(d + 5)].contains(where: { ($0 ?? 0) > 0 }) {
        return .degreesOutOfRange(max: axis.maxDegrees)
      }
    }

    return nil
  }

  private func integerValue(from slice: ArraySlice<Int?>) -> Int? {
    var result = 0
    for slot in slice {
      guard let digit = slot else { return nil }
      result = result * 10 + digit
    }
    return result
  }

  private func joinDigits(_ slice: ArraySlice<Int>) -> String {
    slice.map(String.init).joined()
  }
}

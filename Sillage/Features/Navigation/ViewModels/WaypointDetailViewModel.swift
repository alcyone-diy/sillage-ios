//
//  WaypointDetailViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-06-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import CoreLocation
import SwiftUI

@MainActor
@Observable
public final class WaypointDetailViewModel {
  public var name: String = "" {
    didSet {
      guard !isSuppressingDraftUpdates else { return }
      updateDraftWaypoint()
    }
  }
  public var description: String = ""
  
  public var trimmedDescription: String? {
    let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
  
  public let coordinateEditor: MarineCoordinateEditorState
  
  public var activeError: Error?
  public var isSaving: Bool = false
  public var color: Color = Color(hex: Waypoint.defaultColorHex) ?? .blue {
    didSet {
      guard !isSuppressingDraftUpdates else { return }
      updateDraftWaypoint()
    }
  }
  public var isVisible: Bool = true {
    didSet {
      guard !isSuppressingDraftUpdates else { return }
      updateDraftWaypoint()
    }
  }
  public var isEditable: Bool {
    didSet {
      guard isEditable != oldValue else { return }
      if isEditable {
        visibilitySaveGeneration &+= 1
        visibilitySaveTask?.cancel()
        visibilitySaveTask = nil
      }
      guard !isSuppressingDraftUpdates else { return }
      publishEditPreview()
    }
  }
  
  public var isGoTo: Bool {
    guard let id = editingWaypointID else { return false }
    return activeNavigationService?.goToWaypointID == id
  }

  /// Effective visibility on the chart: always `true` while this waypoint is the active Go To target,
  /// without overwriting the saved `isVisible` preference (which takes effect again once Go To stops).
  public var isShownOnChart: Bool {
    isGoTo || isVisible
  }
  
  // MARK: - Point Information (Ephemeris & Magnetism)
  
  public var sunEphemeris: SunEphemeris? = nil
  public var magneticDeclination: Measurement<UnitAngle>? = nil
  public var isPointInfoLoading: Bool = false
  public private(set) var pointInfoDate: Date? = nil

  /// Dynamic conversion instruction for the magnetic declination section footer.
  public var magneticDeclinationFooterText: String? {
    magneticDeclination?.marineDeclinationConversionFooter
  }
  
  private let waypointService: WaypointService
  private let activeNavigationService: ActiveNavigationService?
  private let astronomicalService: AstronomicalService
  private let magneticDeclinationService: MagneticDeclinationService
  private var pointInfoLoadGeneration: UInt64 = 0
  private var visibilitySaveGeneration: UInt64 = 0
  private var visibilitySaveTask: Task<Void, Never>?
  public let editingWaypointID: String?
  private var originalWaypoint: Waypoint?
  private let draftID: String?
  private var isSaved: Bool = false
  @ObservationIgnored
  private var isSuppressingDraftUpdates: Bool = false
  
  @ObservationIgnored
  internal var persistWaypointHandler: (@MainActor (Waypoint) async throws -> Void)?
  
  public init(
    waypointService: WaypointService,
    defaultName: String? = nil,
    initialCoordinate: CLLocationCoordinate2D? = nil,
    astronomicalService: AstronomicalService = AstronomicalService(),
    magneticDeclinationService: MagneticDeclinationService = MagneticDeclinationService()
  ) {
    self.waypointService = waypointService
    self.activeNavigationService = nil
    self.astronomicalService = astronomicalService
    self.magneticDeclinationService = magneticDeclinationService
    self.editingWaypointID = nil
    self.originalWaypoint = nil
    self.draftID = UUID().uuidString
    self.isEditable = true
    self.coordinateEditor = MarineCoordinateEditorState(initialCoordinate: initialCoordinate)
    self.isSuppressingDraftUpdates = true
    
    if let defaultName {
      self.name = defaultName
    } else {
      let timeString = Date.now.formatted(date: .omitted, time: .standard)
      self.name = "\(String(localized: "Waypoint")) \(timeString)"
    }
    
    self.coordinateEditor.onCoordinateChanged = { [weak self] _ in
      self?.updateDraftWaypoint()
    }
    self.isSuppressingDraftUpdates = false
    updateDraftWaypoint()
  }
  
  public init(
    waypointService: WaypointService,
    activeNavigationService: ActiveNavigationService,
    editingWaypoint: Waypoint,
    startEditable: Bool = false,
    astronomicalService: AstronomicalService = AstronomicalService(),
    magneticDeclinationService: MagneticDeclinationService = MagneticDeclinationService()
  ) {
    self.waypointService = waypointService
    self.activeNavigationService = activeNavigationService
    self.astronomicalService = astronomicalService
    self.magneticDeclinationService = magneticDeclinationService
    self.editingWaypointID = editingWaypoint.id
    self.originalWaypoint = editingWaypoint
    self.draftID = nil
    self.isEditable = startEditable
    self.coordinateEditor = MarineCoordinateEditorState(initialCoordinate: editingWaypoint.coordinate)
    self.isSuppressingDraftUpdates = true
    self.name = editingWaypoint.name
    self.description = editingWaypoint.description ?? ""
    self.color = editingWaypoint.displayColor
    self.isVisible = editingWaypoint.isVisible
    self.coordinateEditor.onCoordinateChanged = { [weak self] _ in
      self?.updateDraftWaypoint()
    }
    self.isSuppressingDraftUpdates = false
    updateDraftWaypoint()
  }
  
  public func revert() {
    guard let original = originalWaypoint else { return }
    visibilitySaveGeneration &+= 1
    visibilitySaveTask?.cancel()
    visibilitySaveTask = nil
    let wasSuppressing = isSuppressingDraftUpdates
    isSuppressingDraftUpdates = true
    defer {
      isSuppressingDraftUpdates = wasSuppressing
      if !wasSuppressing {
        updateDraftWaypoint()
      }
    }
    self.name = original.name
    self.description = original.description ?? ""
    self.color = original.displayColor
    self.isVisible = original.isVisible
    coordinateEditor.setCoordinate(original.coordinate, notify: false)
    self.isEditable = false
  }

  public func setVisible(_ newValue: Bool) {
    guard !isGoTo else { return }
    guard isVisible != newValue else { return }
    isVisible = newValue

    guard !isEditable, let original = originalWaypoint else { return }

    visibilitySaveGeneration &+= 1
    let currentGeneration = visibilitySaveGeneration
    let previousTask = visibilitySaveTask
    previousTask?.cancel()

    let updatedWaypoint = Waypoint(
      id: original.id,
      name: original.name,
      description: original.description,
      symbol: original.symbol,
      colorHex: original.colorHex,
      isVisible: newValue,
      coordinate: original.coordinate,
      timestamp: original.timestamp
    )

    visibilitySaveTask = Task { [weak self] in
      await previousTask?.value
      guard let self, !Task.isCancelled, self.visibilitySaveGeneration == currentGeneration else { return }
      do {
        if let handler = self.persistWaypointHandler {
          try await handler(updatedWaypoint)
        } else {
          try await self.waypointService.saveWaypoint(updatedWaypoint)
        }
        guard !Task.isCancelled, self.visibilitySaveGeneration == currentGeneration else { return }
        self.originalWaypoint = updatedWaypoint
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, self.visibilitySaveGeneration == currentGeneration else { return }
        self.isVisible = self.originalWaypoint?.isVisible ?? original.isVisible
        self.activeError = error
      }
    }
  }

  internal func waitForPendingVisibilitySave() async {
    await visibilitySaveTask?.value
  }
  
  public var currentCoordinate: CLLocationCoordinate2D? {
    coordinateEditor.coordinate
  }

  public func updateCoordinate(_ coordinate: CLLocationCoordinate2D) {
    coordinateEditor.setCoordinate(coordinate, notify: false)
    updateDraftWaypoint()
  }

  /// Restores only the coordinate editor to the persisted coordinate while keeping unsaved metadata edits
  /// (name, description, color). Used if active navigation locks this waypoint while the editor is open (e.g. iPad).
  public func resetCoordinateToSaved() {
    guard let original = originalWaypoint else { return }
    coordinateEditor.setCoordinate(original.coordinate, notify: false)
    updateDraftWaypoint()
  }

  /// Restores only the persisted visibility preference while keeping unsaved metadata edits (name, description,
  /// color). Used if Go To becomes active on this waypoint while the editor is open (e.g. iPad).
  public func resetVisibilityToSaved() {
    guard let original = originalWaypoint else { return }
    if isVisible != original.isVisible {
      isVisible = original.isVisible
    }
  }

  public var isValid: Bool {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    return coordinateEditor.isValid
  }
  
  private func updateDraftWaypoint() {
    guard !isSuppressingDraftUpdates else { return }
    
    if editingWaypointID == nil, let draftID {
      guard let coordinate = currentCoordinate else {
        waypointService.setDraftWaypoint(nil)
        return
      }
      
      let draft = Waypoint(
        id: draftID,
        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
        description: trimmedDescription,
        symbol: nil,
        colorHex: color.hexString,
        isVisible: isVisible,
        coordinate: coordinate
      )
      waypointService.setDraftWaypoint(draft)
      return
    }

    publishEditPreview()
  }

  /// Publishes the unsaved state of an existing waypoint so the chart previews it live.
  /// Invalid coordinates (mid-typing DDM/DMS/DD) keep the last valid preview instead of jumping.
  private func publishEditPreview() {
    guard let waypointID = editingWaypointID, let coordinate = currentCoordinate else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    waypointService.setEditPreview(
      WaypointEditPreview(
        waypointID: waypointID,
        name: trimmed.isEmpty ? (originalWaypoint?.name ?? "") : trimmed,
        coordinate: coordinate,
        colorHex: color.hexString ?? originalWaypoint?.validDisplayColorHex,
        isVisible: isVisible
      )
    )
  }

  /// Ends the live preview (called when the editing session is dismissed) so the chart falls back to persisted values.
  public func endEditPreview() {
    guard let waypointID = editingWaypointID else { return }
    waypointService.clearEditPreview(for: waypointID)
  }

  public func cancelDraft() {
    guard editingWaypointID == nil, !isSaved else { return }
    waypointService.setDraftWaypoint(nil)
  }
  
  /// Whether the edited coordinate differs at all from the persisted coordinate (including sub-meter edits).
  /// Used to enforce `SAFETY_INVARIANTS.md` §4 locking on active `Go To` targets and waypoints linked to active routes.
  public var hasCoordinateChangedFromSavedPosition: Bool {
    guard let original = originalWaypoint,
          let coordinate = currentCoordinate else {
      return false
    }
    return original.coordinate.latitude != coordinate.latitude
      || original.coordinate.longitude != coordinate.longitude
  }

  /// Whether the edited position differs from the saved one by more than a route leg can resolve.
  /// Used to ask what inactive routes using this waypoint should do before the move is saved.
  public var hasMovedFromSavedPosition: Bool {
    guard let original = originalWaypoint,
          let coordinate = currentCoordinate,
          let distance = original.coordinate.geodesicDistance(to: coordinate) else {
      return false
    }
    return distance >= Route.minimumLegLength
  }

  /// - Parameter detachingRoutePoints: when `true`, routes using this waypoint keep their points where they are
  ///   instead of following the waypoint (see `WaypointService.saveWaypoint`).
  public func save(detachingRoutePoints: Bool = false) async -> Bool {
    guard isValid,
          let coordinate = currentCoordinate else { return false }
    
    isSaving = true
    defer { isSaving = false }
    
    let targetID = editingWaypointID ?? draftID ?? UUID().uuidString
    let waypoint = Waypoint(
      id: targetID,
      name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      description: trimmedDescription,
      symbol: nil,
      colorHex: color.hexString,
      isVisible: isVisible,
      coordinate: coordinate
    )
    
    do {
      try await waypointService.saveWaypoint(waypoint, detachingRoutePoints: detachingRoutePoints)
      isSaved = true
      self.originalWaypoint = waypoint
      coordinateEditor.setCoordinate(waypoint.coordinate, notify: false)
      if editingWaypointID == nil {
        waypointService.setDraftWaypoint(nil)
      }
      return true
    } catch {
      self.activeError = error
      return false
    }
  }

  public func delete() async -> Bool {
    guard let id = editingWaypointID else { return false }
    
    isSaving = true
    defer { isSaving = false }
    
    do {
      try await waypointService.deleteWaypoint(id: id)
      return true
    } catch {
      self.activeError = error
      return false
    }
  }

  /// Loads astronomical ephemeris and magnetic declination in parallel for the current waypoint coordinate.
  public func loadPointInformation(for date: Date = Date()) async {
    pointInfoLoadGeneration &+= 1
    let currentGeneration = pointInfoLoadGeneration

    guard let coordinate = currentCoordinate,
          CLLocationCoordinate2DIsValid(coordinate) else {
      sunEphemeris = nil
      magneticDeclination = nil
      pointInfoDate = nil
      isPointInfoLoading = false
      return
    }

    pointInfoDate = date
    sunEphemeris = nil
    magneticDeclination = nil
    isPointInfoLoading = true

    let astroService = self.astronomicalService
    let magService = self.magneticDeclinationService

    async let ephemeris = astroService.calculateEphemeris(
      for: coordinate,
      date: date,
      timeZone: .current
    )
    async let declination = magService.calculateDeclination(for: coordinate, date: date)

    let (ephemResult, declResult) = await (ephemeris, declination)

    guard self.pointInfoLoadGeneration == currentGeneration else { return }
    guard !Task.isCancelled else {
      self.isPointInfoLoading = false
      return
    }
    self.sunEphemeris = ephemResult
    self.magneticDeclination = declResult
    self.isPointInfoLoading = false
  }
}

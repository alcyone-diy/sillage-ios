//
//  RouteDetailViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import Observation
import OSLog

/// Local logic of the route detail screen: name editing/validation, visibility and deletion.
/// The route itself is always read live from `RouteService` so the screen reflects waypoint-driven updates.
@MainActor
@Observable
public final class RouteDetailViewModel {
  public let routeID: String
  public var nameDraft: String
  public var activeError: (any Error)?
  /// True from the start of `duplicate()` until it fails; it stays true after a success (see `duplicate()`).
  /// The view disables the Duplicate button meanwhile.
  public private(set) var isDuplicating = false

  private let routeService: RouteService

  public var route: Route? {
    routeService.route(id: routeID)
  }

  /// The error to show: this screen's own, or one published by the service while the screen did not exist
  /// (e.g. a point placed on the chart while the panel was suspended).
  public var displayedError: (any Error)? {
    activeError ?? routeService.pendingEditError
  }

  public func dismissError() {
    activeError = nil
    routeService.dismissPendingEditError()
  }

  /// Pure initializer: only reads in-memory state, no I/O.
  public init(routeID: String, routeService: RouteService) {
    self.routeID = routeID
    self.routeService = routeService
    self.nameDraft = routeService.route(id: routeID)?.name ?? ""
  }

  /// Persists the edited name. An empty/blank name is rejected and the field reverts to the saved name,
  /// so a route can never end up unnamed.
  public func commitName() {
    guard let route else { return }
    let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      nameDraft = route.name
      return
    }
    guard trimmed != route.name else {
      nameDraft = trimmed
      return
    }
    nameDraft = trimmed
    let routeID = self.routeID
    // The service (app-lifetime) is captured strongly on purpose: the name is committed when the screen disappears,
    // and the ViewModel may already be deallocated by the time the task starts — a weak `self` would drop the rename.
    let routeService = self.routeService
    Task { [weak self] in
      do {
        try await routeService.renameRoute(id: routeID, to: trimmed)
      } catch {
        self?.activeError = error
      }
    }
  }

  /// The route being sailed is always drawn on the chart, so its visibility toggle is locked to ON
  /// without overwriting the saved preference (which takes effect again once navigation stops).
  public var isVisibilityLocked: Bool {
    routeService.lockedRouteID == routeID
  }

  /// Effective visibility on the chart: always `true` while the route is being sailed.
  public var isShownOnChart: Bool {
    isVisibilityLocked || (route?.isVisible ?? false)
  }

  public func setVisibility(_ isVisible: Bool) {
    guard !isVisibilityLocked else { return }
    let routeID = self.routeID
    let routeService = self.routeService
    Task { [weak self] in
      do {
        try await routeService.setRouteVisibility(id: routeID, isVisible: isVisible)
      } catch {
        self?.activeError = error
      }
    }
  }

  // MARK: - Point Editing

  /// Removing is only offered while the route keeps its minimum of 2 points (the service enforces it too).
  public var canRemovePoints: Bool {
    (route?.points.count ?? 0) > Route.minimumPointCount
  }

  public func movePoints(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    guard let route else { return }
    commit(RoutePointEditing.moving(route.points, fromOffsets: offsets, toOffset: destination))
  }

  public func removePoints(atOffsets offsets: IndexSet) {
    guard let route else { return }
    commit(RoutePointEditing.removing(route.points, atOffsets: offsets))
  }

  public func reverse() {
    guard let route else { return }
    commit(RoutePointEditing.reversed(route.points))
  }

  /// Where the crosshair starts when inserting at `index`: the middle of the leg being split, or the last point.
  public func insertionStartCoordinate(at index: Int) -> CLLocationCoordinate2D? {
    guard let route else { return nil }
    if index == route.points.count {
      return route.points.last?.coordinate
    }
    return route.midpoint(ofLegAt: index - 1)
  }

  /// Duplicates the route and returns the copy so the view can open it.
  /// Returns `nil` without doing anything once a duplication has started: a double tap (gloves, a boat pitching)
  /// must not create two copies nor trigger two navigations.
  ///
  /// The guard deliberately stays closed after a success: the view then replaces this screen with the copy, and
  /// the pop animation lasts long enough (~0.35 s) for a second tap to land. Only a failure releases it, otherwise
  /// the button would stay disabled for good. This assumes the screen is discarded right after a success; if the
  /// user opens a sub-screen during the save, the replacement is skipped and the button stays disabled until
  /// this screen is recreated.
  public func duplicate() async -> Route? {
    guard !isDuplicating else { return nil }
    isDuplicating = true
    do {
      return try await routeService.duplicateRoute(id: routeID)
    } catch {
      activeError = error
      isDuplicating = false
      return nil
    }
  }

  /// Persists an edited point list. The service validates it (min 2 points, no identical consecutive points) and
  /// rejects it as a whole, in which case the list simply keeps showing the unchanged route.
  private func commit(_ points: [RoutePoint]) {
    let routeID = self.routeID
    // Service captured strongly on purpose (app-lifetime): same reasoning as `commitName()`.
    let routeService = self.routeService
    Task { [weak self] in
      do {
        try await routeService.replacePoints(routeID: routeID, with: points)
      } catch {
        self?.activeError = error
      }
    }
  }

  /// Deletes the route. Returns `true` on success so the view can pop itself.
  public func deleteRoute() async -> Bool {
    do {
      try await routeService.deleteRoute(id: routeID)
      return true
    } catch {
      Logger.navigation.error("Failed to delete route \(self.routeID, privacy: .public): \(error.localizedDescription, privacy: .public)")
      activeError = error
      return false
    }
  }
}

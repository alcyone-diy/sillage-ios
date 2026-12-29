//
//  PanelManagerViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import SwiftUI
import Observation

/// A view model managing the state and UI flow for panels.
@MainActor
@Observable
public final class PanelManagerViewModel {

  public enum ActivePanel: Equatable {
    case none
    case command
  }

  /// Represents the UI destinations within the Command Panel.
  ///
  /// - Important: `CommandPanelView` uses a homogeneous `NavigationStack(path: $commandPath)`
  ///   typed to `[CommandDestination]`. Do NOT declare local navigation enums or nested
  ///   `.navigationDestination(for:)` in child views. All pushable destinations must be added
  ///   here and declared at the root level in `CommandPanelView.swift`.
  public enum CommandDestination: Hashable {
    case settings
    case tracks
    case waypoints
    case routes
    case routeDetail(String)
    case routeStart(String)
    case trackSessionDetail(sessionID: TrackSession.ID, session: TrackSession? = nil)
    case waypointDetail(String, waypoint: Waypoint? = nil)
    case waypointDraft(CoordinateWrapper)
    case baroAlarm
    case anchorAlarm
    case geoGarageLogin(context: GeoGarageLoginContext = .initialSetup)
    case offlineCharts
    case offlineChartDetail(id: UUID)
    case chartPreferences
    case cogPreferences
    case legalList
    case legalDetail(LegalDocumentID)
    case versionInfo
    case modelsInfo
#if DEBUG
    case debugMenu
    case alarmKitPoC
#endif
    case checklists
    case checklistCategories
    case checklistCategoryDetail(ChecklistCategoryDetailPayload)
    case checklistTemplateDetail(ChecklistTemplateDetailPayload)
    /// Active checklist session execution view.
    case checklistSession(ChecklistSessionPayload)
  }

  /// The currently active panel visible to the user.
  public var activePanel: ActivePanel = .none

  /// The view stack path for the Command Panel.
  public var commandPath: [CommandDestination] = []

  /// Tracks whether the panel is temporarily suspended (preserving `commandPath` across dismiss).
  @ObservationIgnored public private(set) var isSuspended = false

  /// Incremented when the panel opens from closed (not by `resumePanel()`, nor by a destination pushed while it is
  /// open), in the same update as `activePanel`. Why: views key per-opening state on it (a fresh identity for the
  /// floating card, its starting detent) without an `onChange`, which runs one frame late and would mount the panel
  /// twice or show the previous detent for a frame.
  public private(set) var openGeneration = 0

  // MARK: - Action Confirmation Card Layout State
  public var actionConfirmationCardHeight: CGFloat = 0
  public var actionConfirmationCardBottomPadding: CGFloat = 0

  public init() {}

  /// Opens the specified panel.
  public func openPanel(_ panel: ActivePanel) {
    isSuspended = false
    withAnimation(.spring(response: 0.45, dampingFraction: 1.0)) {
      if activePanel == .none && panel != .none { openGeneration += 1 }
      activePanel = panel
    }
  }

  /// Opens the command panel specifically directed to the Anchor Alarm sub-view.
  public func openAnchorAlarmPanel() {
    openCommandDestination(.anchorAlarm)
  }

  /// Opens the command panel specifically directed to the Offline Charts sub-view.
  public func openOfflineChartsPanel() {
    openCommandDestination(.offlineCharts)
  }

  private func openCommandDestination(_ destination: CommandDestination) {
    if commandPath.last != destination {
      commandPath.append(destination)
    }
    openPanel(.command)
  }

  /// Opens the command panel specifically directed to a route's detail screen.
  public func openRouteDetailPanel(routeID: String) {
    openCommandDestination(.routeDetail(routeID))
  }

  /// Dispatches an incoming notification or deep-link intent to its matching command destination.
  func dispatchNotificationIntent(_ intent: NotificationIntent) {
    switch intent {
    case .barometerDrop:
      openCommandDestination(.baroAlarm)
    case .anchorWatch, .anchorDragging, .anchorGPSDegraded:
      openCommandDestination(.anchorAlarm)
    case .anchorActionSilence, .appTerminated:
      break
    }
  }

  /// Closes any active panel and resets the UI path state after the dismiss animation completes.
  public func closePanel() {
    isSuspended = false
    withAnimation(.spring(response: 0.45, dampingFraction: 1.0)) {
      activePanel = .none
    } completion: { [weak self] in
      guard let self, self.activePanel == .none, !self.isSuspended else { return }
      self.resetCommandPath()
    }
  }

  /// Suspends the active panel by closing it without clearing the command path,
  /// allowing it to be resumed after an interactive chart action (e.g. waypoint position adjustment).
  public func suspendPanel() {
    isSuspended = true
    withAnimation(.spring(response: 0.45, dampingFraction: 1.0)) {
      activePanel = .none
    }
  }

  /// Resumes a previously suspended panel. Does nothing if the panel is no longer suspended
  /// (e.g. an alarm or notification took over and was later closed while the user was aiming on the chart).
  public func resumePanel() {
    guard isSuspended else { return }
    isSuspended = false
    withAnimation(.spring(response: 0.45, dampingFraction: 1.0)) {
      activePanel = .command
    }
  }

  /// Updates the coordinate of the active waypoint draft at the top of `commandPath`,
  /// preserving its identity so `NavigationStack` does not recreate the destination.
  public func updateActiveWaypointDraftCoordinate(_ newCoordinate: CLLocationCoordinate2D) {
    guard let last = commandPath.last, case .waypointDraft(let oldItem) = last else { return }
    commandPath[commandPath.count - 1] = .waypointDraft(
      CoordinateWrapper(id: oldItem.id, coordinate: newCoordinate, defaultName: oldItem.defaultName)
    )
  }

  /// Replaces the current screen with `destination` in two visible steps: the current screen is popped, then
  /// `destination` is pushed once the pop animation has finished. The user sees the old screen leave and the new
  /// one arrive, and "back" from the new screen goes to the one before, not to a screen they have just left.
  /// The push is deferred (never started during the pop) to avoid a pop/push glitch.
  ///
  /// `expectedTop` is the screen the caller replaces. The caller usually decides after an `await` (e.g. a save), by
  /// which time the user may have gone back: without this check we would pop and replace whatever screen is now
  /// on top. Does nothing if the top is not `expectedTop`.
  public func replaceTop(replacing expectedTop: CommandDestination, with destination: CommandDestination) {
    guard commandPath.last == expectedTop else { return }
    var remainingPath = commandPath
    remainingPath.removeLast()
    withAnimation(.default) {
      commandPath = remainingPath
    } completion: { [weak self] in
      // Compared on the whole path, not its depth: another screen opened meanwhile at the same depth must not
      // receive the push. Back again or panel closed during the pop: do nothing.
      guard let self, self.commandPath == remainingPath else { return }
      withAnimation(.default) {
        self.commandPath.append(destination)
      }
    }
  }

  /// Handles UIKit native sheet dismissal completion.
  /// Clears the command path only when the panel is genuinely closed (not suspended or rotating to a drawer).
  public func handleSheetDismissed() {
    guard activePanel == .none, !isSuspended else { return }
    resetCommandPath()
  }

  /// Toggles the visibility of the specified panel.
  /// If it is already active, it is closed. Otherwise, it is opened.
  public func togglePanel(_ panel: ActivePanel) {
    if activePanel == panel {
      closePanel()
    } else {
      openPanel(panel)
    }
  }

  /// Resets the UI path to the root menu.
  private func resetCommandPath() {
    guard !commandPath.isEmpty else { return }
    commandPath.removeAll()
  }

  // MARK: - Intent Dispatch
  
  public func handle(intent: AppMessageIntent) {
    switch intent {
    case .openSettings(let target):
      if target == .geoGarage {
        commandPath.append(.geoGarageLogin(context: .reauthentication))
      } else {
        commandPath.append(.settings)
      }
    case .none:
      break
    }
  }

  // MARK: - Permission & Action Handling

  /// The pending action waiting for a permission grant.
  private var pendingAction: (@MainActor () -> Void)? = nil
  private var pendingGateType: PermissionGateType? = nil

  /// Evaluates the permission and executes the action, or prepares the request if necessary.
  func executeOrRequestPermission(
      type: PermissionGateType,
      in service: PermissionService,
      action: @escaping @MainActor () -> Void
  ) -> PermissionGateType? {
      
      // 1. Source of truth is guaranteed by the enum
      let status = type.currentStatus(in: service)
      
      // 2. Evaluation
      if status == .authorized {
          action()
          return nil
      } else {
          self.pendingGateType = type
          self.pendingAction = action
          return type
      }
  }

  /// Called when a permission status changes to authorized.
  /// Executes any pending action for that permission.
  func finalizePendingLocationAction() {
      if case .location = pendingGateType {
          pendingAction?()
          pendingAction = nil
          pendingGateType = nil
      }
  }
  
  func finalizePendingMotionAction() {
      if case .motion = pendingGateType {
          pendingAction?()
          pendingAction = nil
          pendingGateType = nil
      }
  }
  
  func finalizePendingNotificationAction() {
      if case .notification = pendingGateType {
          pendingAction?()
          pendingAction = nil
          pendingGateType = nil
      }
  }

  /// Clears any deferred permission-gated action without executing it (e.g. when preempted by a critical alarm).
  func cancelPendingAction() {
      pendingAction = nil
      pendingGateType = nil
  }
}

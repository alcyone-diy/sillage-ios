//
//  ChartInteractionState.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation
import SwiftUI

/// Single source of truth for the chart's active interaction mode and its derived UI, gesture,
/// and camera rules (Focus Mode confirmation card, crosshair zoom anchoring, auto-follow suspension,
/// and magnetic waypoint snapping).
public enum ChartInteractionState: Equatable, Sendable {
  /// Standard chart navigation (no modal overlay or aiming tool).
  case browsing
  /// Contextual map callout is visible with its aiming reticle (40% viewport height).
  case callout
  /// 2-point distance/bearing measurement tool is active (draggable pins, no crosshair).
  case measuring
  /// Offline chart region selection crop box and download confirmation card.
  case selectingOfflineRegion
  /// Manual anchor position adjustment (`AnchorAdjustHUD`, centered crosshair).
  case adjustingAnchor
  /// Drop anchor preparation (`AnchorDropHUD`, confirmation card while vessel tracking stays active).
  case preparingDropAnchor
  /// On-chart position picking (`WaypointAdjustHUD`, centered crosshair): either a plain position
  /// (`snapsToWaypoints == false`) or a route point placement (`snapsToWaypoints == true`).
  case pickingPosition(snapsToWaypoints: Bool)
  /// Multi-point route creation (`RouteBuilderHUD`, centered crosshair, snaps to waypoints).
  case buildingRoute

  /// Zoom-anchor crosshair mode active on the chart.
  public enum Crosshair: Equatable, Sendable {
    /// Centered position-picker / anchor-drop zoom anchor (`positionPickerCrosshairYFraction`, 50%).
    case positionPicker
    /// Contextual callout aiming reticle (`aimingCrosshairYFraction`, 40%).
    case calloutAiming

    public var yFraction: CGFloat {
      switch self {
      case .positionPicker:
        return AppConstants.Map.positionPickerCrosshairYFraction
      case .calloutAiming:
        return AppConstants.Map.aimingCrosshairYFraction
      }
    }
  }

  /// Resolves the active chart interaction state from the underlying feature flags in deterministic priority order.
  public static func resolve(
    isAdjustingAnchor: Bool = false,
    isPreparingDropAnchor: Bool = false,
    isPickingPosition: Bool = false,
    positionPickerSnapsToWaypoints: Bool = false,
    isBuildingRoute: Bool = false,
    isOfflineSelectionActive: Bool = false,
    isMeasuring: Bool = false,
    isCalloutVisible: Bool = false
  ) -> ChartInteractionState {
    if isAdjustingAnchor {
      return .adjustingAnchor
    }
    if isPreparingDropAnchor {
      return .preparingDropAnchor
    }
    if isPickingPosition {
      return .pickingPosition(snapsToWaypoints: positionPickerSnapsToWaypoints)
    }
    if isBuildingRoute {
      return .buildingRoute
    }
    if isOfflineSelectionActive {
      return .selectingOfflineRegion
    }
    if isMeasuring {
      return .measuring
    }
    if isCalloutVisible {
      return .callout
    }
    return .browsing
  }

  /// Whether a `MarineActionConfirmationCard` overlay is presented on screen, enabling Focus Mode
  /// (hiding the top telemetry HUD and non-map FABs, elevating the locate button, and blocking long-press callouts).
  public var isActionConfirmationCardActive: Bool {
    switch self {
    case .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute, .selectingOfflineRegion:
      return true
    case .browsing, .callout, .measuring:
      return false
    }
  }

  /// Active crosshair anchoring zoom gestures, or `nil` when zooming should use MapLibre's default touch anchor.
  public var activeCrosshair: Crosshair? {
    switch self {
    case .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
      return .positionPicker
    case .callout:
      return .calloutAiming
    case .browsing, .measuring, .selectingOfflineRegion:
      return nil
    }
  }

  /// Whether incoming GPS fixes, Course-Up look-ahead inset, and rough-sea pan tolerance tracking
  /// must be suspended so the camera never pulls or rotates the chart away from a fixed
  /// screen-centered aiming crosshair or north-up offline region selection.
  public var suspendsCameraAutoFollow: Bool {
    switch self {
    case .adjustingAnchor, .pickingPosition, .buildingRoute, .selectingOfflineRegion:
      return true
    case .browsing, .callout, .measuring, .preparingDropAnchor:
      return false
    }
  }

  /// Whether small manual drags must not snap back onto the vessel when the gesture finishes.
  /// True whenever camera auto-follow is suspended or the contextual callout reticle is active.
  public var suspendsTrackingSnapBack: Bool {
    suspendsCameraAutoFollow || self == .callout
  }

  /// Whether the screen-centered placement crosshair magnetically attaches to saved waypoints.
  /// Plain position adjustments (waypoint move, anchor) never snap to other waypoints.
  public var isMagneticPlacementActive: Bool {
    switch self {
    case .buildingRoute:
      return true
    case .pickingPosition(let snapsToWaypoints):
      return snapsToWaypoints
    case .browsing, .callout, .measuring, .selectingOfflineRegion, .adjustingAnchor, .preparingDropAnchor:
      return false
    }
  }
}

/// Generic on-chart position picking session (crosshair + confirmation card).
/// Started with waypoint position adjustment and also used to place a route point, hence the configurable `title`.
public struct WaypointPositionAdjustmentSession {
  /// What happens when the crosshair is confirmed. The case also determines whether the crosshair snaps while aiming.
  public enum Confirmation {
    /// A plain position (a waypoint being moved, the anchor): the crosshair never snaps to other waypoints.
    case position(@MainActor (CLLocationCoordinate2D) -> Void)
    /// A route point: the crosshair is pulled onto nearby waypoints, and the waypoint it is attached to (if any) is
    /// handed over with the exact position, so the point can be linked to it.
    case routePoint(@MainActor (CLLocationCoordinate2D, Waypoint?) -> Void)
  }

  public let initialCoordinate: CLLocationCoordinate2D?
  public let title: LocalizedStringKey
  public let onCancel: @MainActor () -> Void
  public let confirmation: Confirmation

  public var snapsToWaypoints: Bool {
    if case .routePoint = confirmation { return true }
    return false
  }

  public init(
    initialCoordinate: CLLocationCoordinate2D?,
    title: LocalizedStringKey = "Drag map to adjust waypoint position",
    onCancel: @MainActor @escaping () -> Void,
    confirmation: Confirmation
  ) {
    self.initialCoordinate = initialCoordinate
    self.title = title
    self.onCancel = onCancel
    self.confirmation = confirmation
  }
}

//
//  MapFeatureVocabulary.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Standardized keys for the MLNFeature attributes dictionary.
enum MapFeatureKey: String {
  case type = "featureType"
  case id = "id"
  case name = "name"
  case course = "course"
  case isStale = "isStale"
  case isDegraded = "isDegraded"
  case isMajorTick = "isMajorTick"
  case color = "color"
  case status = "status"
  case icon = "icon"
  case sortKey = "sortKey"
}

/// Standardized values for the `MapFeatureKey.type` attribute.
enum MapFeatureType: String {
  case anchorPoint = "anchorPoint"
  case anchorRadius = "anchorRadius"
  case anchorRode = "anchorRode"
  case anchorSwing = "anchorSwing"
  case bearingLine = "bearingLine"
  case vectorLine = "vectorLine"
  case vectorTick = "vectorTick"
  case vessel = "vessel"
  case waypoint = "waypoint"
  case routeLine = "routeLine"
  case routePoint = "routePoint"
  case measureLine = "measureLine"
  case measurePin = "measurePin"
  case targetAimingCrosshair = "targetAimingCrosshair"
  case offlineMask = "offlineMask"
  case offlineRegionsBorder = "offlineRegionsBorder"
  case offlineHighlight = "offlineHighlight"
  case offlineSelection = "offlineSelection"
  case offlineSelectionCorners = "offlineSelectionCorners"
}

/// Standardized GPU sprite image names registered in `MLNStyle`.
enum MapSpriteIdentifier {
  static let vesselCursor = "vessel-cursor"
  static let vesselStationaryCursor = "vessel-stationary-cursor"
  static let targetAimingCrosshair = "target-aiming-crosshair"
  static let routeDirectionArrow = "route-direction-arrow"

  /// Complete numbered badge of a route point (1-based ordinal within its route), drawn in the route color.
  /// Stable name without theme/scale suffix so `RouteStyleRenderer` overwrites badges in place via `MLNStyle.setImage`.
  static func routePointBadge(colorHex: String, number: Int) -> String {
    "route-point-badge-\(routeBadgeColorToken(colorHex))-\(number)"
  }

  /// One spelling per color (`" #aabbcc "` and `"AABBCC"` share their sprites). Idempotent.
  static func routeBadgeColorToken(_ colorHex: String) -> String {
    colorHex
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "#", with: "")
      .uppercased()
  }

  static func anchorIcon(for status: AnchorVisualStatus) -> String {
    "anchor-icon-\(status.rawValue)"
  }

  static func measurePinIcon(for pin: ActiveMeasurePin, isSelected: Bool) -> String {
    let pinLetter = pin == .start ? "a" : "b"
    let stateKey = isSelected ? "selected" : "idle"
    return "measure-pin-\(pinLetter)-\(stateKey)"
  }
}

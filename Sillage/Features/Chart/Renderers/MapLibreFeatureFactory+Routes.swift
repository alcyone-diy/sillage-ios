//
//  MapLibreFeatureFactory+Routes.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import MapLibre
import SwiftUI

extension MapLibreFeatureFactory {

  /// Canonical `#RRGGBB` / `#RRGGBBAA` color for a route visual state, falling back to `Route.defaultColorHex`
  /// when `colorHex` is invalid. Shared by route lines and point badges so they never disagree.
  static func resolvedRouteColorHex(_ colorHex: String) -> String {
    let token = MapSpriteIdentifier.routeBadgeColorToken(colorHex)
    if Color(hex: token) != nil {
      return "#\(token)"
    }
    return Route.defaultColorHex
  }

  /// One feature per route (≥ 2 coordinates), colored per feature. A route crossing the anti-meridian becomes a
  /// multi-polyline split at ±180° so MapLibre never draws a leg across the whole world.
  static func createRouteLinesFeature(from states: [RouteVisualState]) -> MLNShapeCollectionFeature? {
    let features: [MLNShape & MLNFeature] = states.compactMap { state in
      let parts = AntiMeridianSplitter.split(state.coordinates)
      guard !parts.isEmpty else { return nil }

      let feature: MLNShape & MLNFeature
      if parts.count == 1 {
        var coordinates = parts[0]
        feature = MLNPolylineFeature(coordinates: &coordinates, count: UInt(coordinates.count))
      } else {
        let polylines = parts.map { part -> MLNPolyline in
          var coordinates = part
          return MLNPolyline(coordinates: &coordinates, count: UInt(coordinates.count))
        }
        feature = MLNMultiPolylineFeature(polylines: polylines)
      }
      feature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.routeLine.rawValue,
        MapFeatureKey.id.rawValue: state.id,
        MapFeatureKey.color.rawValue: resolvedRouteColorHex(state.colorHex)
      ]
      return feature
    }
    guard !features.isEmpty else { return nil }
    return MLNShapeCollectionFeature(shapes: features)
  }

  /// One point per route vertex, carrying the badge sprite name of its 1-based ordinal.
  ///
  /// Stacking (`sortKey`, higher drawn on top): a later state (the draft comes last) covers an earlier route, and
  /// within a route a lower ordinal covers a higher one, so the departure and the next legs stay readable when
  /// zoomed out.
  static func createRoutePointsFeature(from states: [RouteVisualState]) -> MLNShapeCollectionFeature? {
    var features: [MLNPointFeature] = []
    var routeBaseSortKey = 0
    for state in states {
      let resolvedColorHex = resolvedRouteColorHex(state.colorHex)
      let pointCount = state.coordinates.count
      for (index, coordinate) in state.coordinates.enumerated() {
        let feature = MLNPointFeature()
        feature.coordinate = coordinate
        feature.attributes = [
          MapFeatureKey.type.rawValue: MapFeatureType.routePoint.rawValue,
          MapFeatureKey.id.rawValue: state.id,
          MapFeatureKey.icon.rawValue: MapSpriteIdentifier.routePointBadge(
            colorHex: resolvedColorHex,
            number: index + 1
          ),
          // Packed sequential integers stay exact in MapLibre's 32-bit float `symbol-sort-key` (exact up to 2^24)
          // regardless of how many routes are displayed simultaneously.
          MapFeatureKey.sortKey.rawValue: Double(routeBaseSortKey + pointCount - 1 - index)
        ]
        features.append(feature)
      }
      routeBaseSortKey += pointCount
    }
    guard !features.isEmpty else { return nil }
    return MLNShapeCollectionFeature(shapes: features)
  }
}

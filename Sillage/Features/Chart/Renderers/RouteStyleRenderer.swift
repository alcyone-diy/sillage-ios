//
//  RouteStyleRenderer.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import MapLibre
import OSLog
import SwiftUI
import UIKit

/// Manages the planned-route layers: colored leg lines, direction chevrons, and numbered point badges.
@MainActor
enum RouteStyleRenderer {

  private static let lineWidth = 3.5
  private static let arrowSpacing = 90.0

  static func ensureLayers(in style: MLNStyle) {
    // Same GeoJSON quantization ceiling as waypoints so route points stay pixel-locked to the aiming crosshair.
    let sourceOptions: [MLNShapeSourceOption: Any] = [
      .maximumZoomLevel: NSNumber(value: AppConstants.Cartography.Zoom.globalMaximum)
    ]

    // 1. Leg lines (color driven per feature) and 2. direction chevrons repeated along them
    let linesSource = MapStyleStack.ensureShapeSource(.routeLines, options: sourceOptions, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.routeLine.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.routeLine.rawValue, source: linesSource)
      layer.lineWidth = NSExpression(forConstantValue: lineWidth)
      layer.lineColor = NSExpression(forKeyPath: MapFeatureKey.color.rawValue)
      layer.lineCap = NSExpression(forConstantValue: "round")
      layer.lineJoin = NSExpression(forConstantValue: "round")
      MapStyleStack.insertLayer(layer, identifier: .routeLine, into: style)
    }
    if style.layer(withIdentifier: MapLayerIdentifier.routeDirectionArrows.rawValue) == nil {
      let layer = MLNSymbolStyleLayer(identifier: MapLayerIdentifier.routeDirectionArrows.rawValue, source: linesSource)
      layer.symbolPlacement = NSExpression(forConstantValue: "line")
      layer.symbolSpacing = NSExpression(forConstantValue: arrowSpacing)
      layer.iconImageName = NSExpression(forConstantValue: MapSpriteIdentifier.routeDirectionArrow)
      layer.iconRotationAlignment = NSExpression(forConstantValue: "map")
      layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
      layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
      MapStyleStack.insertLayer(layer, identifier: .routeDirectionArrows, into: style)
    }

    // 3. Point badges: one complete sprite per point (see `RouteGraphicsFactory.createPointBadgeImage`)
    let pointsSource = MapStyleStack.ensureShapeSource(.routePoints, options: sourceOptions, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.routePointBadges.rawValue) == nil {
      let layer = MLNSymbolStyleLayer(identifier: MapLayerIdentifier.routePointBadges.rawValue, source: pointsSource)
      layer.iconImageName = NSExpression(forKeyPath: MapFeatureKey.icon.rawValue)
      layer.iconAnchor = NSExpression(forConstantValue: "center")
      layer.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
      layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
      layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
      // Explicit stacking; the default viewport-y order would let a badge cover the departure point.
      layer.symbolSortKey = NSExpression(forKeyPath: MapFeatureKey.sortKey.rawValue)
      MapStyleStack.insertLayer(layer, identifier: .routePointBadges, into: style)
    }
  }

  static func applyTheme(_ theme: MarineTheme, in style: MLNStyle) {
    // TODO(night mode): the chevron fill and the digits of the point badges are pure white/black, which would hurt
    // night vision. When the night palette lands, take them from `MarineTheme` and add them to the badge variant.
    let haloColor = UIColor(theme.colors.chartSymbolHalo)

    if let arrow = RouteGraphicsFactory.createDirectionArrowImage(fill: .white, halo: haloColor) {
      style.setImage(arrow, forName: MapSpriteIdentifier.routeDirectionArrow)
    }
  }

  /// Overwrites badge sprites in place when the theme, appearance, or display scale changes, without rebuilding
  /// route GeoJSON sources. No-op when `pointBadgeVariant` is unchanged (e.g. standard ↔ gloveMode).
  static func refreshPointBadges(
    for states: [RouteVisualState],
    theme: MarineTheme,
    in style: MLNStyle,
    badgeRegistry: inout StyleSpriteRegistry
  ) {
    let halo = UIColor(theme.colors.chartSymbolHalo)
    let variant = RouteGraphicsFactory.pointBadgeVariant(halo: halo)
    registerMissingPointBadges(for: states, halo: halo, variant: variant, in: style, registry: &badgeRegistry)
  }

  static func updateRoutes(
    states: [RouteVisualState],
    theme: MarineTheme,
    in style: MLNStyle,
    badgeRegistry: inout StyleSpriteRegistry
  ) {
    refreshPointBadges(for: states, theme: theme, in: style, badgeRegistry: &badgeRegistry)

    if let linesSource = style.source(withIdentifier: MapSourceIdentifier.routeLines.rawValue) as? MLNShapeSource {
      linesSource.shape = MapLibreFeatureFactory.createRouteLinesFeature(from: states)
    }
    if let pointsSource = style.source(withIdentifier: MapSourceIdentifier.routePoints.rawValue) as? MLNShapeSource {
      pointsSource.shape = MapLibreFeatureFactory.createRoutePointsFeature(from: states)
    }
  }

  /// Uploads the badge sprites strictly on demand (one per route color and ordinal), since routes have no fixed size.
  private static func registerMissingPointBadges(
    for states: [RouteVisualState],
    halo: UIColor,
    variant: String,
    in style: MLNStyle,
    registry: inout StyleSpriteRegistry
  ) {
    var highestOrdinalByColor: [String: Int] = [:]
    for state in states where !state.coordinates.isEmpty {
      let resolvedColorHex = MapLibreFeatureFactory.resolvedRouteColorHex(state.colorHex)
      let color = MapSpriteIdentifier.routeBadgeColorToken(resolvedColorHex)
      highestOrdinalByColor[color] = max(highestOrdinalByColor[color] ?? 0, state.coordinates.count)
    }
    for (color, highestOrdinal) in highestOrdinalByColor {
      guard let fill = badgeFillColor(for: color) else {
        Logger.mapStyle.warning("Invalid route color \(color, privacy: .public); point badges not rendered")
        continue
      }
      for number in 1...highestOrdinal {
        let name = MapSpriteIdentifier.routePointBadge(colorHex: color, number: number)
        guard !registry.contains(name, in: style, variant: variant) else { continue }
        if let image = RouteGraphicsFactory.createPointBadgeImage(number: number, fill: fill, halo: halo) {
          style.setImage(image, forName: name)
          registry.insert(name, in: style, variant: variant)
        } else {
          Logger.mapStyle.warning("Failed to render route point badge sprite \(name, privacy: .public)")
        }
      }
    }
  }

  private static func badgeFillColor(for colorHex: String) -> UIColor? {
    guard let color = Color(hex: colorHex) else { return nil }
    return UIColor(color)
  }
}

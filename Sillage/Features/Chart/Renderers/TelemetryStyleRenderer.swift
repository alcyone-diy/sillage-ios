//
//  TelemetryStyleRenderer.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import MapLibre
import OSLog
import SwiftUI
import UIKit

/// Manages live vessel telemetry layers (GPS accuracy polygon, COG vector & ticks, vessel cursor).
@MainActor
enum TelemetryStyleRenderer {

  /// GPU crossfade duration when switching between the directional arrow and the stationary GPS dot.
  static let vesselCursorTransitionDuration: TimeInterval = 0.5

  private static var vesselCursorTransition: MLNTransition {
    let duration = UIAccessibility.isReduceMotionEnabled ? 0.0 : vesselCursorTransitionDuration
    return MLNTransition(duration: duration, delay: 0.0)
  }

  static func ensureLayers(in style: MLNStyle) {
    // 1. GPS Accuracy Polygon
    let gpsSource = MapStyleStack.ensureShapeSource(.gpsAccuracy, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.gpsAccuracyFill.rawValue) == nil {
      let layer = MLNFillStyleLayer(identifier: MapLayerIdentifier.gpsAccuracyFill.rawValue, source: gpsSource)
      layer.fillOpacity = NSExpression(forConstantValue: MarineTheme.ChartMetrics.gpsAccuracyFillOpacity)
      MapStyleStack.insertLayer(layer, identifier: .gpsAccuracyFill, into: style)
    }
    if style.layer(withIdentifier: MapLayerIdentifier.gpsAccuracyStroke.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.gpsAccuracyStroke.rawValue, source: gpsSource)
      layer.lineOpacity = NSExpression(forConstantValue: MarineTheme.ChartMetrics.gpsAccuracyStrokeOpacity)
      layer.lineWidth = NSExpression(forConstantValue: MarineTheme.ChartMetrics.gpsAccuracyLineWidth)
      MapStyleStack.insertLayer(layer, identifier: .gpsAccuracyStroke, into: style)
    }

    // 2. Heading / COG Vector & Distance Ticks
    let headingSource = MapStyleStack.ensureShapeSource(.heading, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.headingLine.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.headingLine.rawValue, source: headingSource)
      layer.predicate = NSPredicate(format: "%K == %@", MapFeatureKey.type.rawValue, MapFeatureType.vectorLine.rawValue)
      layer.lineWidth = NSExpression(forConstantValue: MarineTheme.ChartMetrics.headingLineWidth)
      MapStyleStack.insertLayer(layer, identifier: .headingLine, into: style)
    }
    if style.layer(withIdentifier: MapLayerIdentifier.headingTick.rawValue) == nil {
      let layer = MLNCircleStyleLayer(identifier: MapLayerIdentifier.headingTick.rawValue, source: headingSource)
      layer.predicate = NSPredicate(format: "%K == %@", MapFeatureKey.type.rawValue, MapFeatureType.vectorTick.rawValue)
      layer.circleRadius = headingTickRadiusExpression()
      layer.circleStrokeWidth = NSExpression(forConstantValue: 1.0)
      MapStyleStack.insertLayer(layer, identifier: .headingTick, into: style)
    }

    // 3. Vessel Symbol Cursors (two stacked layers sharing the `vessel` source so MapLibre GPU-interpolates
    // `iconOpacityTransition` smoothly between the directional arrow and the stationary GPS dot).
    let vesselSource = MapStyleStack.ensureShapeSource(.vessel, in: style)
    let transition = vesselCursorTransition

    if style.layer(withIdentifier: MapLayerIdentifier.vesselStationarySymbol.rawValue) == nil {
      let layer = MLNSymbolStyleLayer(identifier: MapLayerIdentifier.vesselStationarySymbol.rawValue, source: vesselSource)
      layer.iconImageName = NSExpression(forConstantValue: MapSpriteIdentifier.vesselStationaryCursor)
      layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
      layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
      layer.iconAnchor = NSExpression(forConstantValue: "center")
      layer.iconOpacity = NSExpression(forConstantValue: 0.0)
      layer.iconOpacityTransition = transition
      MapStyleStack.insertLayer(layer, identifier: .vesselStationarySymbol, into: style)
    }

    if style.layer(withIdentifier: MapLayerIdentifier.vesselSymbol.rawValue) == nil {
      let layer = MLNSymbolStyleLayer(identifier: MapLayerIdentifier.vesselSymbol.rawValue, source: vesselSource)
      layer.iconImageName = NSExpression(forConstantValue: MapSpriteIdentifier.vesselCursor)
      layer.iconRotationAlignment = NSExpression(forConstantValue: "map")
      // Driven explicitly on `updateVessel` only when `course != nil` so a fading-out arrow keeps its last heading
      // during the 0.5 s crossfade instead of snapping to North (0°).
      layer.iconRotation = NSExpression(forConstantValue: 0.0)
      layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
      layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
      layer.iconAnchor = NSExpression(forConstantValue: "center")
      // Initialized once at layer creation; `applyTheme` intentionally never writes `iconOpacity`
      // so `updateVessel` / `updateDataStaleState` own crossfade and degraded GPS opacity without clobbering.
      layer.iconOpacity = NSExpression(forConstantValue: 0.0)
      layer.iconOpacityTransition = transition
      MapStyleStack.insertLayer(layer, identifier: .vesselSymbol, into: style)
    }
  }

  static func applyTheme(_ theme: MarineTheme, in style: MLNStyle) {
    let accentColor = UIColor(theme.colors.accent)
    let haloColor = UIColor(theme.colors.chartSymbolHalo)

    if let vesselImage = VesselGraphicsFactory.createVesselImage(
      size: MarineTheme.ChartMetrics.vesselCursorBaseSize,
      color: accentColor,
      strokeColor: haloColor
    ) {
      style.setImage(vesselImage, forName: MapSpriteIdentifier.vesselCursor)
      Logger.mapStyle.debug("Updated vessel cursor sprite image for theme")
    }

    if let stationaryVesselImage = VesselGraphicsFactory.createStationaryVesselImage(
      size: MarineTheme.ChartMetrics.vesselStationaryCursorBaseSize,
      color: accentColor,
      strokeColor: haloColor
    ) {
      style.setImage(stationaryVesselImage, forName: MapSpriteIdentifier.vesselStationaryCursor)
      Logger.mapStyle.debug("Updated stationary vessel cursor sprite image for theme")
    }

    if let gpsFillLayer = style.layer(withIdentifier: MapLayerIdentifier.gpsAccuracyFill.rawValue) as? MLNFillStyleLayer {
      gpsFillLayer.fillColor = NSExpression(forConstantValue: accentColor)
    }

    if let gpsStrokeLayer = style.layer(withIdentifier: MapLayerIdentifier.gpsAccuracyStroke.rawValue) as? MLNLineStyleLayer {
      gpsStrokeLayer.lineColor = NSExpression(forConstantValue: accentColor)
    }

    if let headingLineLayer = style.layer(withIdentifier: MapLayerIdentifier.headingLine.rawValue) as? MLNLineStyleLayer {
      headingLineLayer.lineColor = NSExpression(forConstantValue: UIColor(theme.colors.vectorCOG))
    }

    if let headingTickLayer = style.layer(withIdentifier: MapLayerIdentifier.headingTick.rawValue) as? MLNCircleStyleLayer {
      headingTickLayer.circleColor = NSExpression(forConstantValue: UIColor(theme.colors.vectorTick))
      headingTickLayer.circleStrokeColor = NSExpression(forConstantValue: haloColor)
    }
  }

  static func updateVessel(state: VesselVisualState?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.vessel.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createVesselFeature(from: state)

    guard let state else {
      applyVesselOpacities(moving: 0.0, stationary: 0.0, in: style)
      return
    }

    if let course = state.course,
       let movingLayer = style.layer(withIdentifier: MapLayerIdentifier.vesselSymbol.rawValue) as? MLNSymbolStyleLayer {
      movingLayer.iconRotation = NSExpression(forConstantValue: course.converted(to: .degrees).value)
    }

    let opacities = vesselLayerOpacities(hasVessel: true, hasCourse: state.course != nil, isStale: state.isStale)
    applyVesselOpacities(moving: opacities.moving, stationary: opacities.stationary, in: style)
  }

  static func updateHeadingVector(data: HeadingVectorData?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.heading.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createHeadingVectorFeature(from: data)
  }

  static func updateGpsAccuracy(state: GpsAccuracyVisualState?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.gpsAccuracy.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createAccuracyFeature(from: state)
  }

  static func updateDataStaleState(
    isStale: Bool,
    hasVessel: Bool = true,
    hasCourse: Bool = false,
    in style: MLNStyle
  ) {
    let opacities = vesselLayerOpacities(hasVessel: hasVessel, hasCourse: hasCourse, isStale: isStale)
    applyVesselOpacities(moving: opacities.moving, stationary: opacities.stationary, in: style)
  }

  private static func applyVesselOpacities(moving: Double, stationary: Double, in style: MLNStyle) {
    if let movingLayer = style.layer(withIdentifier: MapLayerIdentifier.vesselSymbol.rawValue) as? MLNSymbolStyleLayer,
       constantDoubleValue(of: movingLayer.iconOpacity) != moving {
      movingLayer.iconOpacityTransition = vesselCursorTransition
      movingLayer.iconOpacity = NSExpression(forConstantValue: moving)
    }
    if let stationaryLayer = style.layer(withIdentifier: MapLayerIdentifier.vesselStationarySymbol.rawValue) as? MLNSymbolStyleLayer,
       constantDoubleValue(of: stationaryLayer.iconOpacity) != stationary {
      stationaryLayer.iconOpacityTransition = vesselCursorTransition
      stationaryLayer.iconOpacity = NSExpression(forConstantValue: stationary)
    }
  }

  /// Safely extracts a constant `Double` without triggering `NSInternalInconsistencyException`
  /// if a non-constant `NSExpression` is ever assigned to the layer.
  private static func constantDoubleValue(of expression: NSExpression?) -> Double? {
    guard let expression, expression.expressionType == .constantValue else { return nil }
    return (expression.constantValue as? NSNumber)?.doubleValue
  }

  // MARK: - Pure Expression & State Builders (Testable without MLNStyle)

  static func vesselLayerOpacities(
    hasVessel: Bool,
    hasCourse: Bool,
    isStale: Bool
  ) -> (moving: Double, stationary: Double) {
    guard hasVessel else { return (moving: 0.0, stationary: 0.0) }
    let activeOpacity = isStale ? 0.4 : 1.0
    return hasCourse ? (moving: activeOpacity, stationary: 0.0) : (moving: 0.0, stationary: activeOpacity)
  }

  static func headingTickRadiusExpression() -> NSExpression {
    NSExpression(
      forMLNConditional: NSPredicate(format: "%K == YES", MapFeatureKey.isMajorTick.rawValue),
      trueExpression: NSExpression(forConstantValue: 4.0),
      falseExpression: NSExpression(forConstantValue: 2.0)
    )
  }
}

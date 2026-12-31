//
//  MapStyleControllerTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import MapLibre
import XCTest
@testable import Sillage

@MainActor
final class MapStyleControllerTests: XCTestCase {

  func testMapLayerIdentifier_ZIndexOrderingAndUniqueness() {
    let allLayers = MapLayerIdentifier.allCases
    let uniqueRawValues = Set(allLayers.map(\.rawValue))
    XCTAssertEqual(uniqueRawValues.count, allLayers.count, "Every MapLayerIdentifier must have a unique raw string")

    for (index, identifier) in allLayers.enumerated() {
      XCTAssertEqual(identifier.zIndex, index)
      if index > 0 {
        XCTAssertLessThan(allLayers[index - 1], identifier)
      }
    }

    // Critical nautical stacking invariants:
    // 1. Base raster & seamark overlay sit at the bottom
    XCTAssertLessThan(MapLayerIdentifier.baseRaster, .seamarkOverlay)
    XCTAssertLessThan(MapLayerIdentifier.seamarkOverlay, .offlineMask)

    // 2. GPS accuracy sits below tracks, routes, waypoints, and anchor watch
    XCTAssertLessThan(MapLayerIdentifier.gpsAccuracyStroke, .savedTrack)
    XCTAssertLessThan(MapLayerIdentifier.savedTrack, .activeTrack)
    XCTAssertLessThan(MapLayerIdentifier.activeTrack, .routeLine)
    XCTAssertLessThan(MapLayerIdentifier.routeLine, .routeDirectionArrows)
    XCTAssertLessThan(MapLayerIdentifier.routeDirectionArrows, .routePointBadges)
    XCTAssertLessThan(MapLayerIdentifier.visibleWaypoints, .goToWaypoint)
    XCTAssertLessThan(MapLayerIdentifier.goToWaypoint, .routePointBadges)
    XCTAssertLessThan(MapLayerIdentifier.routePointBadges, .anchorRadiusFill)

    // 3. Vessel cursor & COG vector render above tracks, waypoints, and anchor watch
    XCTAssertLessThan(MapLayerIdentifier.anchorPoint, .headingLine)
    XCTAssertLessThan(MapLayerIdentifier.headingTick, .vesselStationarySymbol)
    XCTAssertLessThan(MapLayerIdentifier.vesselStationarySymbol, .vesselSymbol)

    // 4. Interactive measure pins & aiming crosshair sit at the very top
    XCTAssertLessThan(MapLayerIdentifier.vesselSymbol, .measurePins)
    XCTAssertLessThan(MapLayerIdentifier.measurePins, .targetAimingCrosshair)
  }

  func testMapSourceIdentifier_AllRawValuesAreUnique() {
    let allSources = MapSourceIdentifier.allCases
    let uniqueRawValues = Set(allSources.map(\.rawValue))
    XCTAssertEqual(uniqueRawValues.count, allSources.count)
  }

  func testMapSpriteIdentifier_GeneratesExpectedDeterministicNames() {
    XCTAssertEqual(MapSpriteIdentifier.anchorIcon(for: .setup), "anchor-icon-setup")
    XCTAssertEqual(MapSpriteIdentifier.anchorIcon(for: .dropped), "anchor-icon-dropped")
    XCTAssertEqual(MapSpriteIdentifier.anchorIcon(for: .armed), "anchor-icon-armed")
    XCTAssertEqual(MapSpriteIdentifier.anchorIcon(for: .dragging), "anchor-icon-dragging")

    XCTAssertEqual(MapSpriteIdentifier.measurePinIcon(for: .start, isSelected: true), "measure-pin-a-selected")
    XCTAssertEqual(MapSpriteIdentifier.measurePinIcon(for: .start, isSelected: false), "measure-pin-a-idle")
    XCTAssertEqual(MapSpriteIdentifier.measurePinIcon(for: .end, isSelected: true), "measure-pin-b-selected")
    XCTAssertEqual(MapSpriteIdentifier.measurePinIcon(for: .end, isSelected: false), "measure-pin-b-idle")
  }

  func testAnchorStyleRenderer_RodeDashPatternVariesStructurallyByStatus() {
    XCTAssertEqual(AnchorStyleRenderer.rodeDashPattern(for: .setup), AnchorStyleMetrics.standardDashPattern)
    XCTAssertEqual(AnchorStyleRenderer.rodeDashPattern(for: .dropped), AnchorStyleMetrics.standardDashPattern)
    XCTAssertEqual(AnchorStyleRenderer.rodeDashPattern(for: .armed), AnchorStyleMetrics.armedRodeDashPattern)
    XCTAssertNil(AnchorStyleRenderer.rodeDashPattern(for: .dragging), "Dragging alarm rode must render as a solid line")
  }

  func testAnchorStyleRenderer_BuildStyleExpressionsProducesValidMapLibreJSONMatchExpressions() {
    let expressions = AnchorStyleRenderer.buildStyleExpressions(for: .standard)

    let allExpressions: [NSExpression] = [
      expressions.pointIconImageName,
      expressions.fillColor,
      expressions.fillOpacity,
      expressions.dashedStrokeColor,
      expressions.dashedStrokeOpacity,
      expressions.solidStrokeColor,
      expressions.solidStrokeWidth,
      expressions.solidStrokeOpacity,
      expressions.rodeLineColor,
      expressions.rodeLineWidth,
      expressions.rodeLineOpacity,
      expressions.swingLineColor,
      expressions.swingLineWidth,
      expressions.swingLineOpacity
    ]

    for expression in allExpressions {
      // `mgl_jsonExpressionObject` runs MapLibre Native's C++ expression serializer;
      // verifies zero Objective-C runtime exceptions and valid Style Spec `match` output.
      guard let jsonArray = expression.mgl_jsonExpressionObject as? [Any] else {
        XCTFail("Expected MapLibre JSON array expression for \(expression)")
        continue
      }
      XCTAssertEqual(jsonArray.first as? String, "match")
      if jsonArray.count > 1, let getOp = jsonArray[1] as? [String] {
        XCTAssertEqual(getOp, ["get", MapFeatureKey.status.rawValue])
      } else {
        XCTFail("Expected ['get', 'status'] input expression in \(jsonArray)")
      }
    }
  }

  func testTelemetryStyleRenderer_ConditionalExpressionsAndVesselCrossfadeOpacities() {
    let tickRadiusExpr = TelemetryStyleRenderer.headingTickRadiusExpression()
    guard let tickJSON = tickRadiusExpr.mgl_jsonExpressionObject as? [Any] else {
      XCTFail("Expected MapLibre JSON array for headingTickRadiusExpression")
      return
    }
    XCTAssertEqual(tickJSON.first as? String, "case")

    let noVessel = TelemetryStyleRenderer.vesselLayerOpacities(hasVessel: false, hasCourse: false, isStale: true)
    XCTAssertEqual(noVessel.moving, 0.0)
    XCTAssertEqual(noVessel.stationary, 0.0)

    let movingActive = TelemetryStyleRenderer.vesselLayerOpacities(hasVessel: true, hasCourse: true, isStale: false)
    XCTAssertEqual(movingActive.moving, 1.0)
    XCTAssertEqual(movingActive.stationary, 0.0)

    let stationaryActive = TelemetryStyleRenderer.vesselLayerOpacities(hasVessel: true, hasCourse: false, isStale: false)
    XCTAssertEqual(stationaryActive.moving, 0.0)
    XCTAssertEqual(stationaryActive.stationary, 1.0)

    let stationaryStale = TelemetryStyleRenderer.vesselLayerOpacities(hasVessel: true, hasCourse: false, isStale: true)
    XCTAssertEqual(stationaryStale.moving, 0.0)
    XCTAssertEqual(stationaryStale.stationary, 0.4)

    let movingStale = TelemetryStyleRenderer.vesselLayerOpacities(hasVessel: true, hasCourse: true, isStale: true)
    XCTAssertEqual(movingStale.moving, 0.4)
    XCTAssertEqual(movingStale.stationary, 0.0)

    XCTAssertEqual(TelemetryStyleRenderer.vesselCursorTransitionDuration, 0.5)
  }

  func testVesselGraphicsFactory_StationaryCursorGeneratesExpectedSizedSpriteAndRejectsInvalidSize() {
    let validSize = MarineTheme.ChartMetrics.vesselStationaryCursorBaseSize
    let sprite = VesselGraphicsFactory.createStationaryVesselImage(
      size: validSize,
      color: .systemBlue,
      strokeColor: .white
    )
    XCTAssertNotNil(sprite)
    XCTAssertEqual(sprite?.size, validSize)

    // Identical parameters hit the cache and return the same instance.
    let cached = VesselGraphicsFactory.createStationaryVesselImage(
      size: validSize,
      color: .systemBlue,
      strokeColor: .white
    )
    XCTAssertTrue(sprite === cached)

    // Non-positive dimensions return nil safely.
    XCTAssertNil(VesselGraphicsFactory.createStationaryVesselImage(size: .zero, color: .systemBlue))
  }
}

//
//  MapLibreFeatureFactory.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import MapLibre

struct AnchorFeatures {
  let pointFeature: MLNPointFeature?
  let radiusFeature: MLNPolygonFeature?
  let rodeLineFeature: MLNPolylineFeature?
  let swingLineFeature: MLNPolylineFeature?
}

@MainActor
enum MapLibreFeatureFactory {
  static func createAnchorFeatures(from state: AnchorVisualState?) -> AnchorFeatures {
    guard let state else {
      return AnchorFeatures(pointFeature: nil, radiusFeature: nil, rodeLineFeature: nil, swingLineFeature: nil)
    }
    
    let pointFeature = MLNPointFeature()
    pointFeature.coordinate = state.pointCoordinate
    pointFeature.attributes = [
      MapFeatureKey.type.rawValue: MapFeatureType.anchorPoint.rawValue,
      MapFeatureKey.status.rawValue: state.status.rawValue
    ]
    
    let radiusFeature: MLNPolygonFeature? = {
      guard let radius = state.radius,
            let polygonCoords = state.pointCoordinate.circularPolygon(radius: radius) else {
        return nil
      }
      var coords = polygonCoords
      let feature = MLNPolygonFeature(coordinates: &coords, count: UInt(coords.count))
      feature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.anchorRadius.rawValue,
        MapFeatureKey.status.rawValue: state.status.rawValue
      ]
      return feature
    }()
    
    let rodeLineFeature: MLNPolylineFeature? = nil


    let swingLineFeature: MLNPolylineFeature? = {
      guard state.swingCoordinates.count >= 2 else {
        return nil
      }
      var coords = state.swingCoordinates
      let feature = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
      feature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.anchorSwing.rawValue,
        MapFeatureKey.status.rawValue: state.status.rawValue
      ]
      return feature
    }()
    
    return AnchorFeatures(
      pointFeature: pointFeature,
      radiusFeature: radiusFeature,
      rodeLineFeature: rodeLineFeature,
      swingLineFeature: swingLineFeature
    )
  }

  
  static func createVesselFeature(from state: VesselVisualState?) -> MLNPointFeature? {
    guard let state = state else { return nil }
    let feature = MLNPointFeature()
    feature.coordinate = state.coordinate
    var attributes: [String: Any] = [
      MapFeatureKey.type.rawValue: MapFeatureType.vessel.rawValue,
      MapFeatureKey.isStale.rawValue: state.isStale,
      MapFeatureKey.isDegraded.rawValue: state.isDegraded
    ]
    if let course = state.course {
      attributes[MapFeatureKey.course.rawValue] = course.converted(to: .degrees).value
    }
    feature.attributes = attributes
    return feature
  }

  static func createHeadingVectorFeature(from data: HeadingVectorData?) -> MLNShapeCollectionFeature? {
    guard let data = data else { return nil }
    var shapes: [MLNShape] = []
    
    var lineCoords = data.lineCoordinates
    let lineFeature = MLNPolylineFeature(coordinates: &lineCoords, count: UInt(lineCoords.count))
    lineFeature.attributes = [MapFeatureKey.type.rawValue: MapFeatureType.vectorLine.rawValue]
    shapes.append(lineFeature)
    
    for tick in data.majorTickCoordinates {
      let tickFeature = MLNPointFeature()
      tickFeature.coordinate = tick
      tickFeature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.vectorTick.rawValue,
        MapFeatureKey.isMajorTick.rawValue: true,
      ]
      shapes.append(tickFeature)
    }
    
    for tick in data.minorTickCoordinates {
      let tickFeature = MLNPointFeature()
      tickFeature.coordinate = tick
      tickFeature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.vectorTick.rawValue,
        MapFeatureKey.isMajorTick.rawValue: false,
      ]
      shapes.append(tickFeature)
    }
    
    return MLNShapeCollectionFeature(shapes: shapes)
  }

  static func createAccuracyFeature(from state: GpsAccuracyVisualState?) -> MLNPolygonFeature? {
    guard let state = state, !state.coordinates.isEmpty else { return nil }
    var coords = state.coordinates
    let feature = MLNPolygonFeature(coordinates: &coords, count: UInt(coords.count))
    return feature
  }

  static func createSavedTrackFeature(from state: SavedTrackVisualState?) -> MLNShape? {
    guard let state = state, !state.segments.isEmpty else { return nil }
    if state.segments.count == 1 {
      var coordinates = state.segments[0]
      return MLNPolylineFeature(coordinates: &coordinates, count: UInt(coordinates.count))
    } else {
      let polylines = state.segments.map { coords -> MLNPolyline in
        var mutableCoords = coords
        return MLNPolyline(coordinates: &mutableCoords, count: UInt(mutableCoords.count))
      }
      return MLNMultiPolylineFeature(polylines: polylines)
    }
  }

  static func createGoToWaypointFeature(from state: WaypointVisualState?) -> MLNPointFeature? {
    guard let state = state else { return nil }
    let feature = MLNPointFeature()
    feature.coordinate = state.coordinate
    feature.attributes = [
      MapFeatureKey.type.rawValue: MapFeatureType.waypoint.rawValue,
      MapFeatureKey.id.rawValue: state.id,
      MapFeatureKey.name.rawValue: state.name,
      MapFeatureKey.color.rawValue: state.colorHex
    ]
    return feature
  }

  static func createVisibleWaypointsFeature(from states: [WaypointVisualState]) -> MLNShapeCollectionFeature? {
    guard !states.isEmpty else { return nil }
    let features: [MLNPointFeature] = states.map { waypoint in
      let feature = MLNPointFeature()
      feature.coordinate = waypoint.coordinate
      feature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.waypoint.rawValue,
        MapFeatureKey.id.rawValue: waypoint.id,
        MapFeatureKey.name.rawValue: waypoint.name,
        MapFeatureKey.color.rawValue: waypoint.colorHex
      ]
      return feature
    }
    return MLNShapeCollectionFeature(shapes: features)
  }

  static func createBearingLineFeature(from state: BearingLineVisualState?) -> MLNPolylineFeature? {
    guard let state = state, state.coordinates.count >= 2 else { return nil }
    var coordinates = state.coordinates
    let feature = MLNPolylineFeature(coordinates: &coordinates, count: UInt(coordinates.count))
    var attributes: [String: Any] = [
      MapFeatureKey.type.rawValue: MapFeatureType.bearingLine.rawValue
    ]
    if let color = state.colorHex {
      attributes[MapFeatureKey.color.rawValue] = color
    }
    feature.attributes = attributes
    return feature
  }


  static func createActiveTrackFeature(from points: ArraySlice<TrackPoint>) -> MLNShape? {

    guard points.count >= 2 else { return nil }
    
    var segments: [[CLLocationCoordinate2D]] = []
    var currentSegment: [CLLocationCoordinate2D] = []
    currentSegment.reserveCapacity(points.count)
    var currentSegmentIndex: Int?
    
    for point in points {
      if let currentIdx = currentSegmentIndex, currentIdx != point.segmentIndex {
        if currentSegment.count >= 2 {
          segments.append(currentSegment)
        }
        // Do not pre-reserve `points.count` on each segment split: fragmented multi-segment
        // tracks would otherwise allocate O(segments * points) memory.
        currentSegment = []
      }
      currentSegmentIndex = point.segmentIndex
      currentSegment.append(point.coordinate)
    }
    
    if currentSegment.count >= 2 {
      segments.append(currentSegment)
    }

    guard !segments.isEmpty else { return nil }

    if segments.count == 1 {
      var coordinates = segments[0]
      return MLNPolylineFeature(coordinates: &coordinates, count: UInt(coordinates.count))
    } else {
      let polylines = segments.map { coords -> MLNPolyline in
        var mutableCoords = coords
        return MLNPolyline(coordinates: &mutableCoords, count: UInt(mutableCoords.count))
      }
      return MLNMultiPolylineFeature(polylines: polylines)
    }
  }

  // MARK: - Generic Region Shape Builders

  /// Creates a polygon shape (`MLNPolygonFeature` or `MLNShapeCollectionFeature`) from closed coordinate rings.
  static func createPolygonShape(from rings: [[CLLocationCoordinate2D]], featureType: MapFeatureType) -> MLNShape? {
    guard !rings.isEmpty else { return nil }

    if rings.count == 1 {
      var coords = rings[0]
      guard coords.count >= 3 else { return nil }
      let feature = MLNPolygonFeature(coordinates: &coords, count: UInt(coords.count))
      feature.attributes = [MapFeatureKey.type.rawValue: featureType.rawValue]
      return feature
    } else {
      let polygonFeatures = rings.compactMap { ring -> MLNPolygonFeature? in
        guard ring.count >= 3 else { return nil }
        var mutableRing = ring
        let feature = MLNPolygonFeature(coordinates: &mutableRing, count: UInt(mutableRing.count))
        feature.attributes = [MapFeatureKey.type.rawValue: featureType.rawValue]
        return feature
      }
      guard !polygonFeatures.isEmpty else { return nil }
      return MLNShapeCollectionFeature(shapes: polygonFeatures)
    }
  }

  /// Creates a polyline shape (`MLNPolylineFeature` or `MLNMultiPolylineFeature`) from coordinate rings.
  static func createPolylineShape(from rings: [[CLLocationCoordinate2D]], featureType: MapFeatureType) -> MLNShape? {
    guard !rings.isEmpty else { return nil }

    if rings.count == 1 {
      var coords = rings[0]
      guard coords.count >= 2 else { return nil }
      let feature = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
      feature.attributes = [MapFeatureKey.type.rawValue: featureType.rawValue]
      return feature
    } else {
      let polylines = rings.compactMap { ring -> MLNPolyline? in
        guard ring.count >= 2 else { return nil }
        var mutableRing = ring
        return MLNPolyline(coordinates: &mutableRing, count: UInt(mutableRing.count))
      }
      guard !polylines.isEmpty else { return nil }
      let feature = MLNMultiPolylineFeature(polylines: polylines)
      feature.attributes = [MapFeatureKey.type.rawValue: featureType.rawValue]
      return feature
    }
  }

  // MARK: - Offline Regions & Masks

  /// Creates polygon features representing the filled areas of all saved offline regions.
  static func createOfflineMaskFeature(from state: OfflineMaskVisualState?) -> MLNShape? {
    guard let state, state.isActive else { return nil }
    return createPolygonShape(from: state.savedOfflinePolygons, featureType: .offlineMask)
  }

  /// Creates polyline features delineating the boundaries of all saved offline regions.
  static func createOfflineRegionsBorderFeature(from state: OfflineMaskVisualState?) -> MLNShape? {
    guard let state, state.isActive else { return nil }
    return createPolylineShape(from: state.savedOfflinePolygons, featureType: .offlineRegionsBorder)
  }

  /// Creates a polygon feature representing the boundary and coverage area of a highlighted offline chart.
  static func createOfflineHighlightFeature(from bounds: GeographicBoundingBox) -> MLNShape? {
    createPolygonShape(from: [bounds.polygonCoordinates], featureType: .offlineHighlight)
  }

  /// Creates a polygon feature representing the active offline selection zone.
  static func createOfflineSelectionFeature(from bounds: GeographicBoundingBox) -> MLNShape? {
    createPolygonShape(from: [bounds.polygonCoordinates], featureType: .offlineSelection)
  }

  /// Creates point features representing the 4 draggable corner handles of the active offline selection zone.
  static func createOfflineSelectionCornersFeature(from bounds: GeographicBoundingBox) -> MLNShape? {
    let corners = [
      CLLocationCoordinate2D(latitude: bounds.northEast.latitude, longitude: bounds.southWest.longitude), // NW
      CLLocationCoordinate2D(latitude: bounds.northEast.latitude, longitude: bounds.northEast.longitude), // NE
      CLLocationCoordinate2D(latitude: bounds.southWest.latitude, longitude: bounds.northEast.longitude), // SE
      CLLocationCoordinate2D(latitude: bounds.southWest.latitude, longitude: bounds.southWest.longitude)  // SW
    ]
    let pointFeatures = corners.map { coord -> MLNPointFeature in
      let feature = MLNPointFeature()
      feature.coordinate = coord
      feature.attributes = [MapFeatureKey.type.rawValue: MapFeatureType.offlineSelectionCorners.rawValue]
      return feature
    }
    return MLNShapeCollectionFeature(shapes: pointFeatures)
  }

  // MARK: - Chart Tools (Measure & Target Aiming Crosshair)

  /// Creates a 2-point polyline feature for the interactive distance/bearing measure tool.
  static func createMeasureLineFeature(from state: MeasureState) -> MLNPolylineFeature? {
    switch state {
    case .inactive:
      return nil
    case .active(let start, let end):
      var coordinates = [start, end]
      let feature = MLNPolylineFeature(coordinates: &coordinates, count: 2)
      feature.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.measureLine.rawValue
      ]
      return feature
    }
  }

  /// Creates point features for Measure Pins A and B with data-driven icon and z-order attributes.
  static func createMeasurePinsFeature(
    from state: MeasureState,
    activePin: ActiveMeasurePin
  ) -> MLNShapeCollectionFeature? {
    switch state {
    case .inactive:
      return nil
    case .active(let start, let end):
      let featureA = MLNPointFeature()
      featureA.coordinate = start
      featureA.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.measurePin.rawValue,
        MapFeatureKey.id.rawValue: "A",
        MapFeatureKey.icon.rawValue: MapSpriteIdentifier.measurePinIcon(for: .start, isSelected: activePin == .start),
        MapFeatureKey.sortKey.rawValue: activePin == .start ? 2 : 1
      ]

      let featureB = MLNPointFeature()
      featureB.coordinate = end
      featureB.attributes = [
        MapFeatureKey.type.rawValue: MapFeatureType.measurePin.rawValue,
        MapFeatureKey.id.rawValue: "B",
        MapFeatureKey.icon.rawValue: MapSpriteIdentifier.measurePinIcon(for: .end, isSelected: activePin == .end),
        MapFeatureKey.sortKey.rawValue: activePin == .end ? 2 : 1
      ]

      return MLNShapeCollectionFeature(shapes: [featureA, featureB])
    }
  }

  /// Creates a point feature for the GPU target aiming crosshair during map centering flights.
  static func createTargetAimingCrosshairFeature(from coordinate: CLLocationCoordinate2D?) -> MLNPointFeature? {
    guard let coordinate else { return nil }
    let feature = MLNPointFeature()
    feature.coordinate = coordinate
    feature.attributes = [
      MapFeatureKey.type.rawValue: MapFeatureType.targetAimingCrosshair.rawValue
    ]
    return feature
  }
}


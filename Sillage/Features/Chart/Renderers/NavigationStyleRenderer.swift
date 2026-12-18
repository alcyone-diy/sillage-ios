//
//  NavigationStyleRenderer.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import MapLibre
import SwiftUI
import UIKit

/// Manages nautical navigation layers (active track, saved track, waypoints, GoTo target, bearing line).
@MainActor
enum NavigationStyleRenderer {

  static func ensureLayers(in style: MLNStyle) {
    // 1. Active Track
    let activeTrackSource = MapStyleStack.ensureShapeSource(.activeTrack, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.activeTrack.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.activeTrack.rawValue, source: activeTrackSource)
      layer.lineWidth = NSExpression(forConstantValue: 4.0)
      MapStyleStack.insertLayer(layer, identifier: .activeTrack, into: style)
    }

    // 2. Saved Track
    let savedTrackSource = MapStyleStack.ensureShapeSource(.savedTrack, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.savedTrack.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.savedTrack.rawValue, source: savedTrackSource)
      layer.lineWidth = NSExpression(forConstantValue: 4.0)
      MapStyleStack.insertLayer(layer, identifier: .savedTrack, into: style)
    }

    // 3. Bearing Line (color driven per-feature from target waypoint hex attribute)
    let bearingLineSource = MapStyleStack.ensureShapeSource(.bearingLine, in: style)
    if style.layer(withIdentifier: MapLayerIdentifier.bearingLine.rawValue) == nil {
      let layer = MLNLineStyleLayer(identifier: MapLayerIdentifier.bearingLine.rawValue, source: bearingLineSource)
      layer.lineWidth = NSExpression(forConstantValue: 1.5)
      layer.lineColor = NSExpression(forKeyPath: MapFeatureKey.color.rawValue)
      layer.lineDashPattern = NSExpression(forConstantValue: [4.0, 4.0])
      MapStyleStack.insertLayer(layer, identifier: .bearingLine, into: style)
    }

    // Align GeoJSON tile quantization with global overzoom ceiling (z22) so waypoint circles stay
    // pixel-locked to the SwiftUI aiming crosshair at extreme zoom levels.
    let waypointSourceOptions: [MLNShapeSourceOption: Any] = [
      .maximumZoomLevel: NSNumber(value: AppConstants.Cartography.Zoom.globalMaximum)
    ]

    // 4. Visible Waypoints
    let visibleWaypointsSource = MapStyleStack.ensureShapeSource(
      .visibleWaypoints,
      options: waypointSourceOptions,
      in: style
    )
    if style.layer(withIdentifier: MapLayerIdentifier.visibleWaypoints.rawValue) == nil {
      let layer = MLNCircleStyleLayer(identifier: MapLayerIdentifier.visibleWaypoints.rawValue, source: visibleWaypointsSource)
      layer.circleRadius = NSExpression(forConstantValue: 6.0)
      layer.circleColor = NSExpression(forKeyPath: MapFeatureKey.color.rawValue)
      layer.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
      MapStyleStack.insertLayer(layer, identifier: .visibleWaypoints, into: style)
    }

    // 5. Target GoTo Waypoint
    let goToWaypointSource = MapStyleStack.ensureShapeSource(
      .goToWaypoint,
      options: waypointSourceOptions,
      in: style
    )
    if style.layer(withIdentifier: MapLayerIdentifier.goToWaypoint.rawValue) == nil {
      let layer = MLNCircleStyleLayer(identifier: MapLayerIdentifier.goToWaypoint.rawValue, source: goToWaypointSource)
      layer.circleRadius = NSExpression(forConstantValue: 8.0)
      layer.circleColor = NSExpression(forKeyPath: MapFeatureKey.color.rawValue)
      layer.circleStrokeWidth = NSExpression(forConstantValue: 2.0)
      MapStyleStack.insertLayer(layer, identifier: .goToWaypoint, into: style)
    }
  }

  static func applyTheme(_ theme: MarineTheme, in style: MLNStyle) {
    let haloColor = UIColor(theme.colors.chartSymbolHalo)

    if let activeTrackLayer = style.layer(withIdentifier: MapLayerIdentifier.activeTrack.rawValue) as? MLNLineStyleLayer {
      activeTrackLayer.lineColor = NSExpression(forConstantValue: UIColor(theme.colors.trackActive))
    }

    if let savedTrackLayer = style.layer(withIdentifier: MapLayerIdentifier.savedTrack.rawValue) as? MLNLineStyleLayer {
      savedTrackLayer.lineColor = NSExpression(forConstantValue: UIColor(theme.colors.trackSaved))
    }

    if let visibleWaypointsLayer = style.layer(withIdentifier: MapLayerIdentifier.visibleWaypoints.rawValue) as? MLNCircleStyleLayer {
      visibleWaypointsLayer.circleStrokeColor = NSExpression(forConstantValue: haloColor)
    }

    if let goToWaypointLayer = style.layer(withIdentifier: MapLayerIdentifier.goToWaypoint.rawValue) as? MLNCircleStyleLayer {
      goToWaypointLayer.circleStrokeColor = NSExpression(forConstantValue: haloColor)
    }
  }

  /// Caches `MLNPolylineFeature` instances for completed historical segments of the live active track so
  /// 1 Hz GPS appends only rebuild the trailing active segment instead of re-allocating every segment.
  /// Intentionally never retains `ArraySlice<TrackPoint>` so `TrackRecordingService.trackPoints` keeps CoW refcount == 1.
  /// Explicitly invalidated via `reset()` on every `reloadStyle`.
  @MainActor
  final class ActiveTrackPolylineCache {
    private(set) var completedPolylines: [MLNPolylineFeature] = []
    private var completedPointCount: Int = 0
    private var headTimestamp: Date?
    private var headSegmentIndex: Int?
    private var headCoordinate: CLLocationCoordinate2D?
    private var lastCompletedTimestamp: Date?
    private var lastCompletedSegmentIndex: Int?
    private var lastCompletedCoordinate: CLLocationCoordinate2D?

    func reset() {
      completedPolylines.removeAll(keepingCapacity: false)
      completedPointCount = 0
      headTimestamp = nil
      headSegmentIndex = nil
      headCoordinate = nil
      lastCompletedTimestamp = nil
      lastCompletedSegmentIndex = nil
      lastCompletedCoordinate = nil
    }

    func makeFeature(from points: ArraySlice<TrackPoint>) -> MLNShape? {
      guard points.count >= 2 else {
        reset()
        return nil
      }

      if !isPrefixStillValid(for: points) {
        reset()
      }

      let scanStart = points.index(points.startIndex, offsetBy: completedPointCount)
      guard scanStart < points.endIndex else {
        return assembleShape(trailingCoordinates: [])
      }

      var currentSegmentCoords: [CLLocationCoordinate2D] = []
      // Pre-reserve for the active trailing segment (avoids ~14 reallocations/s on long single-segment tracks);
      // segment splits below reset to `[]` without reserving to avoid O(segments * points) memory on fragmented tracks.
      currentSegmentCoords.reserveCapacity(points.count - completedPointCount)
      var currentSegmentIndex: Int?
      var scannedOffset = completedPointCount
      var previousPoint: TrackPoint?

      var idx = scanStart
      while idx < points.endIndex {
        let point = points[idx]
        if let activeIdx = currentSegmentIndex, activeIdx != point.segmentIndex {
          if currentSegmentCoords.count >= 2 {
            var coords = currentSegmentCoords
            completedPolylines.append(MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count)))
          }
          if completedPointCount == 0, let first = points.first {
            headTimestamp = first.timestamp
            headSegmentIndex = first.segmentIndex
            headCoordinate = first.coordinate
          }
          completedPointCount = scannedOffset
          if let prev = previousPoint {
            lastCompletedTimestamp = prev.timestamp
            lastCompletedSegmentIndex = prev.segmentIndex
            lastCompletedCoordinate = prev.coordinate
          }
          currentSegmentCoords = []
        }
        currentSegmentIndex = point.segmentIndex
        currentSegmentCoords.append(point.coordinate)
        previousPoint = point
        scannedOffset += 1
        points.formIndex(after: &idx)
      }

      return assembleShape(trailingCoordinates: currentSegmentCoords)
    }

    private func isPrefixStillValid(for points: ArraySlice<TrackPoint>) -> Bool {
      guard completedPointCount > 0 else { return true }
      guard points.count >= completedPointCount,
            let first = points.first,
            first.timestamp == headTimestamp,
            first.segmentIndex == headSegmentIndex,
            first.coordinate == headCoordinate else {
        return false
      }
      let boundaryIdx = points.index(points.startIndex, offsetBy: completedPointCount - 1)
      let boundaryPoint = points[boundaryIdx]
      guard boundaryPoint.timestamp == lastCompletedTimestamp,
            boundaryPoint.segmentIndex == lastCompletedSegmentIndex,
            boundaryPoint.coordinate == lastCompletedCoordinate else {
        return false
      }
      if points.count > completedPointCount {
        let nextIdx = points.index(after: boundaryIdx)
        guard points[nextIdx].segmentIndex != lastCompletedSegmentIndex else {
          return false
        }
      }
      return true
    }

    private func assembleShape(trailingCoordinates: [CLLocationCoordinate2D]) -> MLNShape? {
      if completedPolylines.isEmpty {
        guard trailingCoordinates.count >= 2 else { return nil }
        var coords = trailingCoordinates
        return MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
      }

      if trailingCoordinates.count < 2 {
        if completedPolylines.count == 1 {
          return completedPolylines[0]
        }
        return MLNMultiPolylineFeature(polylines: completedPolylines)
      }

      var coords = trailingCoordinates
      let activePolyline = MLNPolyline(coordinates: &coords, count: UInt(coords.count))
      var allPolylines: [MLNPolyline] = []
      allPolylines.reserveCapacity(completedPolylines.count + 1)
      allPolylines.append(contentsOf: completedPolylines)
      allPolylines.append(activePolyline)
      return MLNMultiPolylineFeature(polylines: allPolylines)
    }
  }

  static func updateActiveTrack(
    points: ArraySlice<TrackPoint>,
    in style: MLNStyle,
    cache: ActiveTrackPolylineCache
  ) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.activeTrack.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = cache.makeFeature(from: points)
  }

  static func updateSavedTrack(state: SavedTrackVisualState?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.savedTrack.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createSavedTrackFeature(from: state)
  }

  static func updateVisibleWaypoints(states: [WaypointVisualState], in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.visibleWaypoints.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createVisibleWaypointsFeature(from: states)
  }

  static func updateGoToWaypoint(state: WaypointVisualState?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.goToWaypoint.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createGoToWaypointFeature(from: state)
  }

  static func updateBearingLine(state: BearingLineVisualState?, in style: MLNStyle) {
    guard let source = style.source(withIdentifier: MapSourceIdentifier.bearingLine.rawValue) as? MLNShapeSource else {
      return
    }
    source.shape = MapLibreFeatureFactory.createBearingLineFeature(from: state)
  }
}

//
//  NavigationStyleRendererActiveTrackTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import MapLibre
import Testing
@testable import Sillage

@MainActor
@Suite("NavigationStyleRenderer Active Track Tests")
struct NavigationStyleRendererActiveTrackTests {

  private static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
  private static let accuracy = Measurement<UnitLength>(value: 5, unit: .meters)

  private func makePoint(offset: TimeInterval, segmentIndex: Int, lat: Double, lon: Double) -> TrackPoint {
    TrackPoint(
      timestamp: Self.baseDate.addingTimeInterval(offset),
      segmentIndex: segmentIndex,
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      horizontalAccuracy: Self.accuracy
    )
  }

  @Test("Returns nil for empty or single-point active track")
  func returnsNilForInsufficientPoints() {
    let cache = NavigationStyleRenderer.ActiveTrackPolylineCache()
    let empty: [TrackPoint] = []
    #expect(cache.makeFeature(from: empty[...]) == nil)

    let onePoint = [makePoint(offset: 0, segmentIndex: 0, lat: 48.0, lon: -4.0)]
    #expect(cache.makeFeature(from: onePoint[...]) == nil)
  }

  @Test("Returns nil when every segment contains only a single point")
  func returnsNilForSingletonOnlySegments() {
    let cache = NavigationStyleRenderer.ActiveTrackPolylineCache()
    let singletonOnlyPoints = [
      makePoint(offset: 0, segmentIndex: 0, lat: 48.00, lon: -4.00),
      makePoint(offset: 1, segmentIndex: 1, lat: 48.05, lon: -4.05),
      makePoint(offset: 2, segmentIndex: 2, lat: 48.10, lon: -4.10)
    ]
    #expect(cache.makeFeature(from: singletonOnlyPoints[...]) == nil)
  }

  @Test("Builds single-segment polyline and multi-segment multipolyline skipping singletons")
  func buildsSingleAndMultiSegmentTracks() throws {
    let singleCache = NavigationStyleRenderer.ActiveTrackPolylineCache()
    let singlePoints = [
      makePoint(offset: 0, segmentIndex: 0, lat: 48.00, lon: -4.00),
      makePoint(offset: 1, segmentIndex: 0, lat: 48.01, lon: -4.01)
    ]
    let singleShape = try #require(singleCache.makeFeature(from: singlePoints[...]))
    let singlePolyline = try #require(singleShape as? MLNPolylineFeature)
    #expect(singlePolyline.pointCount == 2)

    let multiCache = NavigationStyleRenderer.ActiveTrackPolylineCache()
    let multiPoints = [
      makePoint(offset: 0, segmentIndex: 0, lat: 48.00, lon: -4.00),
      makePoint(offset: 1, segmentIndex: 0, lat: 48.01, lon: -4.01),
      // Singleton segment should be skipped
      makePoint(offset: 2, segmentIndex: 1, lat: 48.05, lon: -4.05),
      makePoint(offset: 3, segmentIndex: 2, lat: 48.10, lon: -4.10),
      makePoint(offset: 4, segmentIndex: 2, lat: 48.11, lon: -4.11),
      makePoint(offset: 5, segmentIndex: 2, lat: 48.12, lon: -4.12)
    ]
    let multiShape = try #require(multiCache.makeFeature(from: multiPoints[...]))
    let multiPolyline = try #require(multiShape as? MLNMultiPolylineFeature)
    #expect(multiPolyline.polylines.count == 2)
    #expect(multiPolyline.polylines[0].pointCount == 2)
    #expect(multiPolyline.polylines[1].pointCount == 3)
  }
}

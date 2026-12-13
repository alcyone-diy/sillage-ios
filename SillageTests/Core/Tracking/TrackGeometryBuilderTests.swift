//
//  TrackGeometryBuilderTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("Track Geometry Builder Tests")
struct TrackGeometryBuilderTests {

  private func makePoint(
    lat: CLLocationDegrees,
    lon: CLLocationDegrees,
    segmentIndex: Int = 0,
    timestampOffset: TimeInterval = 0
  ) -> TrackPoint {
    TrackPoint(
      timestamp: Date(timeIntervalSince1970: 1_700_000_000 + timestampOffset),
      segmentIndex: segmentIndex,
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters)
    )
  }

  // MARK: - Degenerate / < 2 Points

  @Test("Returns nil for empty or single-point tracks")
  func fewerThanTwoPointsReturnsNil() {
    #expect(TrackGeometryBuilder.build(from: []) == nil)
    #expect(TrackGeometryBuilder.build(from: [makePoint(lat: 46.15, lon: -1.15)]) == nil)
  }

  @Test("Returns nil when every segment contains only a single point")
  func singlePointSegmentsOnlyReturnsNil() {
    let points = [
      makePoint(lat: 46.15, lon: -1.15, segmentIndex: 0),
      makePoint(lat: 46.20, lon: -1.20, segmentIndex: 1),
      makePoint(lat: 46.25, lon: -1.25, segmentIndex: 2)
    ]

    #expect(TrackGeometryBuilder.build(from: points) == nil)
  }

  // MARK: - Single & Multi-Segment

  @Test("Builds a single segment and exact bounding box for a standard track")
  func singleSegmentGeometryAndBounds() throws {
    let points = [
      makePoint(lat: 46.10, lon: -1.30, segmentIndex: 0, timestampOffset: 0),
      makePoint(lat: 46.25, lon: -1.10, segmentIndex: 0, timestampOffset: 10),
      makePoint(lat: 46.15, lon: -1.20, segmentIndex: 0, timestampOffset: 20)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    #expect(geometry.segments[0] == points.map(\.coordinate))

    let bounds = try #require(geometry.bounds)
    #expect(bounds.southWest == CLLocationCoordinate2D(latitude: 46.10, longitude: -1.30))
    #expect(bounds.northEast == CLLocationCoordinate2D(latitude: 46.25, longitude: -1.10))
  }

  @Test("Splits multi-segment tracks and discards isolated 1-point segments")
  func multiSegmentsDropsIsolatedPoints() throws {
    let points = [
      makePoint(lat: 46.0, lon: -1.0, segmentIndex: 0),
      makePoint(lat: 46.1, lon: -1.1, segmentIndex: 0),
      // Isolated single-point segment (e.g. brief GPS resume/pause) must be ignored
      makePoint(lat: 46.5, lon: -1.5, segmentIndex: 1),
      makePoint(lat: 47.0, lon: -2.0, segmentIndex: 2),
      makePoint(lat: 47.1, lon: -2.1, segmentIndex: 2),
      makePoint(lat: 47.2, lon: -2.2, segmentIndex: 2)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 2)
    #expect(geometry.segments[0].count == 2)
    #expect(geometry.segments[1].count == 3)
    #expect(geometry.segments[0].first == CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0))
    #expect(geometry.segments[1].last == CLLocationCoordinate2D(latitude: 47.2, longitude: -2.2))

    let bounds = try #require(geometry.bounds)
    #expect(bounds.southWest == CLLocationCoordinate2D(latitude: 46.0, longitude: -2.2))
    #expect(bounds.northEast == CLLocationCoordinate2D(latitude: 47.2, longitude: -1.0))
  }

  @Test("Discarded isolated 1-point segments outside the track neither widen bounds nor trigger false anti-meridian")
  func discardedIsolatedPointDoesNotPolluteBoundsOrAntimeridian() throws {
    let points = [
      // Isolated outlier far away on the opposite hemisphere (would trigger abs(lon - lastLon) > 180)
      makePoint(lat: -40.0, lon: 179.0, segmentIndex: 0),
      makePoint(lat: 46.0, lon: -2.0, segmentIndex: 1),
      makePoint(lat: 46.5, lon: -1.5, segmentIndex: 1),
      // Trailing isolated outlier far north
      makePoint(lat: 80.0, lon: 175.0, segmentIndex: 2)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    #expect(geometry.segments[0].count == 2)

    let bounds = try #require(geometry.bounds)
    #expect(bounds.southWest == CLLocationCoordinate2D(latitude: 46.0, longitude: -2.0))
    #expect(bounds.northEast == CLLocationCoordinate2D(latitude: 46.5, longitude: -1.5))
  }

  // MARK: - Anti-Meridian Handling

  @Test("Sets bounds to nil when a track crosses the anti-meridian eastward")
  func eastwardAntimeridianCrossingClearsBounds() throws {
    let points = [
      makePoint(lat: -17.5, lon: 179.0, segmentIndex: 0),
      makePoint(lat: -17.8, lon: 179.8, segmentIndex: 0),
      makePoint(lat: -18.0, lon: -179.5, segmentIndex: 0)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    #expect(geometry.segments[0].count == 3)
    #expect(geometry.bounds == nil)
  }

  @Test("Sets bounds to nil when a track crosses the anti-meridian westward")
  func westwardAntimeridianCrossingClearsBounds() throws {
    let points = [
      makePoint(lat: -18.0, lon: -179.5, segmentIndex: 0),
      makePoint(lat: -17.5, lon: 179.5, segmentIndex: 0)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    #expect(geometry.bounds == nil)
  }

  @Test("Does not treat an exact 180 degree longitude jump as an anti-meridian crossing")
  func exact180DegreeDeltaKeepsBounds() throws {
    let points = [
      makePoint(lat: 0.0, lon: -90.0, segmentIndex: 0),
      makePoint(lat: 10.0, lon: 90.0, segmentIndex: 0)
    ]

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.bounds != nil)
    #expect(geometry.bounds?.southWest == CLLocationCoordinate2D(latitude: 0.0, longitude: -90.0))
    #expect(geometry.bounds?.northEast == CLLocationCoordinate2D(latitude: 10.0, longitude: 90.0))
  }

  // MARK: - Decimation (> 10,000 points)

  @Test("Keeps all points when count is at or below the 10,000-point threshold")
  func noDecimationAtThreshold() throws {
    let count = 10_000
    let points = (0..<count).map { i in
      makePoint(
        lat: 46.0 + Double(i) * 0.0001,
        lon: -1.0 - Double(i) * 0.0001,
        segmentIndex: 0,
        timestampOffset: TimeInterval(i)
      )
    }

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    #expect(geometry.segments[0].count == count)
  }

  @Test("Decimates tracks above 10,000 points while always preserving first and last coordinates")
  func decimatesLargeTracksPreservingEndpoints() throws {
    let count = 25_001
    let points = (0..<count).map { i in
      makePoint(
        lat: 45.0 + Double(i) * 0.0001,
        lon: -2.0 + Double(i) * 0.0001,
        segmentIndex: 0,
        timestampOffset: TimeInterval(i)
      )
    }

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 1)
    let segment = geometry.segments[0]
    // strideCount = 25_001 / 10_000 = 2 -> indices 0, 2, 4, ..., 25_000 (12_501 points)
    #expect(segment.count == 12_501)
    #expect(segment.first == points.first?.coordinate)
    #expect(segment.last == points.last?.coordinate)

    let bounds = try #require(geometry.bounds)
    #expect(bounds.southWest == points.first?.coordinate)
    #expect(bounds.northEast == points.last?.coordinate)
  }

  @Test("Always keeps the final point even when its index is not divisible by stride")
  func preservesNonAlignedFinalPointWhenDecimating() throws {
    let count = 30_002 // strideCount = 3; last index = 30_001 (30_001 % 3 != 0)
    let points = (0..<count).map { i in
      makePoint(
        lat: 46.0 + Double(i) * 0.00001,
        lon: -1.5,
        segmentIndex: i < 15_000 ? 0 : 1,
        timestampOffset: TimeInterval(i)
      )
    }

    let geometry = try #require(TrackGeometryBuilder.build(from: points))

    #expect(geometry.segments.count == 2)
    #expect(geometry.segments.first?.first == points.first?.coordinate)
    #expect(geometry.segments.last?.last == points.last?.coordinate)
    let totalSampled = geometry.segments.reduce(0) { $0 + $1.count }
    #expect(totalSampled == 10_002)
  }
}

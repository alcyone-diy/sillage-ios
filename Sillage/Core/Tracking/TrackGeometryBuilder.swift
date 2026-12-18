//
//  TrackGeometryBuilder.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Pure geometric representation of a decimated, segmented track ready for chart rendering and camera framing.
public struct TrackGeometry: Equatable, Sendable {
  /// Ordered polyline segments, each guaranteed to contain at least 2 coordinates.
  public let segments: [[CLLocationCoordinate2D]]

  /// Bounding box enclosing the sampled track, or `nil` when the track crosses the ±180° anti-meridian
  /// (camera framing falls back to centering on the first point rather than spanning the full globe).
  public let bounds: GeographicBoundingBox?

  public nonisolated init(segments: [[CLLocationCoordinate2D]], bounds: GeographicBoundingBox?) {
    self.segments = segments
    self.bounds = bounds
  }
}

/// Pure GIS builder that decimates raw `TrackPoint` series, splits them by recording segment,
/// and computes camera-framing bounds with anti-meridian detection.
public enum TrackGeometryBuilder: Sendable {
  /// Target upper bound for sampled points so long offshore passages stay smooth to render.
  public nonisolated static let defaultMaxPointCount: Int = 10_000

  /// Builds segmented polyline geometry and optional bounding box from raw track points.
  /// Always retains the exact first and last coordinate of every segment.
  ///
  /// - Parameters:
  ///   - points: Ordered raw track points from persistence or live recording.
  ///   - maxPointCount: Target maximum number of sampled points before stride decimation kicks in.
  /// - Returns: A `TrackGeometry` containing at least one valid segment (≥ 2 coordinates), or `nil` if fewer than 2 usable points exist.
  public nonisolated static func build(
    from points: [TrackPoint],
    maxPointCount: Int = defaultMaxPointCount
  ) -> TrackGeometry? {
    guard points.count >= 2 else { return nil }

    var builder = StreamingBuilder(totalPointCount: points.count, maxPointCount: maxPointCount)
    for point in points {
      builder.append(segmentIndex: point.segmentIndex, coordinate: point.coordinate)
    }
    return builder.finish()
  }

  /// Single-use incremental geometry builder for streaming database cursors without materializing `[TrackPoint]`.
  /// Always retains the exact first and last coordinate of every segment (preserving segment endpoints
  /// and preventing short segments from disappearing under heavy stride decimation), while still
  /// discarding truly isolated 1-point segments.
  public struct StreamingBuilder: Sendable, ~Copyable {
    private let strideCount: Int
    private var currentIndex: Int = 0
    private var segments: [[CLLocationCoordinate2D]] = []
    private var currentSegment: [CLLocationCoordinate2D] = []
    private var currentSegmentIndex: Int?
    /// Most recent coordinate skipped by stride in the active segment, flushed on segment end
    /// so every segment preserves its exact final point without duplicating stride-aligned endpoints.
    private var pendingTailCoordinate: CLLocationCoordinate2D?

    public nonisolated init(
      totalPointCount: Int,
      maxPointCount: Int = TrackGeometryBuilder.defaultMaxPointCount
    ) {
      let clampedMaxPoints = max(1, maxPointCount)
      self.strideCount = max(1, totalPointCount / clampedMaxPoints)
      if totalPointCount >= 2 {
        // Pre-allocate only the first segment (bounded by ~maxPointCount) so single-segment
        // passages avoid reallocations without causing quadratic allocations on multi-segment tracks.
        let expectedPoints = min(totalPointCount, (totalPointCount / self.strideCount) + 2)
        self.currentSegment.reserveCapacity(expectedPoints)
      }
    }

    public nonisolated mutating func append(segmentIndex: Int, coordinate: CLLocationCoordinate2D) {
      let index = currentIndex
      currentIndex += 1

      if let activeSegment = currentSegmentIndex {
        if activeSegment != segmentIndex {
          flushCurrentSegment()
          currentSegmentIndex = segmentIndex
          currentSegment.append(coordinate)
          pendingTailCoordinate = nil
          return
        }
      } else {
        currentSegmentIndex = segmentIndex
        currentSegment.append(coordinate)
        pendingTailCoordinate = nil
        return
      }

      if index % strideCount == 0 {
        currentSegment.append(coordinate)
        pendingTailCoordinate = nil
      } else {
        pendingTailCoordinate = coordinate
      }
    }

    public nonisolated consuming func finish() -> TrackGeometry? {
      flushCurrentSegment()
      return TrackGeometryBuilder.makeGeometry(from: segments)
    }

    private nonisolated mutating func flushCurrentSegment() {
      if let tail = pendingTailCoordinate {
        currentSegment.append(tail)
        pendingTailCoordinate = nil
      }
      if currentSegment.count >= 2 {
        segments.append(currentSegment)
      }
      currentSegment = []
      currentSegmentIndex = nil
    }
  }

  private nonisolated static func makeGeometry(from segments: [[CLLocationCoordinate2D]]) -> TrackGeometry? {
    guard !segments.isEmpty else { return nil }

    // Compute bounds and anti-meridian crossing strictly over retained segments so discarded
    // single-point segments never widen camera framing or trigger false anti-meridian detection.
    var minLat = 90.0, maxLat = -90.0
    var minLon = 180.0, maxLon = -180.0
    var lastLon: CLLocationDegrees?
    var crossesAntimeridian = false

    for segment in segments {
      for coord in segment {
        if coord.latitude < minLat { minLat = coord.latitude }
        if coord.latitude > maxLat { maxLat = coord.latitude }
        if coord.longitude < minLon { minLon = coord.longitude }
        if coord.longitude > maxLon { maxLon = coord.longitude }

        if let previousLon = lastLon, abs(coord.longitude - previousLon) > 180.0 {
          crossesAntimeridian = true
        }
        lastLon = coord.longitude
      }
    }

    let bounds: GeographicBoundingBox?
    if crossesAntimeridian {
      bounds = nil
    } else {
      bounds = GeographicBoundingBox(
        southWest: CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
        northEast: CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon)
      )
    }

    return TrackGeometry(segments: segments, bounds: bounds)
  }
}

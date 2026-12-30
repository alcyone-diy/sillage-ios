//
//  GeographicBoundingBoxTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-25.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
@testable import Sillage

@Suite("Geographic Bounding Box Tests")
struct GeographicBoundingBoxTests {

  @Test("Init with 4 coordinates")
  func testInitWithFourCoordinates() {
    let southWest = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    let northEast = CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    
    let box = GeographicBoundingBox(southWest: southWest, northEast: northEast)
    
    #expect(box.southWest.latitude == southWest.latitude)
    #expect(box.northEast.latitude == northEast.latitude)
    #expect(box.southWest.longitude == southWest.longitude)
    #expect(box.northEast.longitude == northEast.longitude)
  }

  @Test("Init with single coordinate")
  func testInitWithSingleCoordinate() {
    let coordinate = CLLocationCoordinate2D(latitude: 45.0, longitude: -5.0)
    
    let box = GeographicBoundingBox(coordinate: coordinate)
    
    #expect(box.southWest.latitude == coordinate.latitude)
    #expect(box.northEast.latitude == coordinate.latitude)
    #expect(box.southWest.longitude == coordinate.longitude)
    #expect(box.northEast.longitude == coordinate.longitude)
  }
  
  @Test("Expand North")
  func testExpandNorth() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 50.0, longitude: -10.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == newCoordinate.latitude)
    #expect(box.southWest.longitude == initialCoordinate.longitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }
  
  @Test("Expand South")
  func testExpandSouth() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 30.0, longitude: -10.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == newCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == initialCoordinate.longitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }
  
  @Test("Expand East")
  func testExpandEast() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: 10.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == initialCoordinate.longitude)
    #expect(box.northEast.longitude == newCoordinate.longitude)
  }
  
  @Test(
    "Expand ignores invalid coordinates and terminates on out-of-range longitudes",
    .timeLimit(.minutes(1)),
    arguments: [1e12, -1e12, Double.infinity, -Double.infinity, Double.nan]
  )
  func testExpandIgnoresInvalidLongitude(longitude: Double) {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)

    box.expand(toInclude: CLLocationCoordinate2D(latitude: 41.0, longitude: longitude))

    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == initialCoordinate.longitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }

  @Test("degreesDistance normalizes to [0, 360) across wraps", arguments: [
    (start: 10.0, end: 20.0, expected: 10.0),
    (start: 20.0, end: 10.0, expected: 350.0),
    (start: 170.0, end: -170.0, expected: 20.0),
    (start: -170.0, end: 170.0, expected: 340.0),
    (start: 0.0, end: 720.0, expected: 0.0),
    (start: 0.0, end: -370.0, expected: 350.0)
  ])
  func testDegreesDistanceNormalization(start: Double, end: Double, expected: Double) {
    let distance = GeographicBoundingBox.degreesDistance(from: start, to: end)
    #expect(abs(distance - expected) < 1e-9)
  }

  @Test("degreesDistance never returns 360 for a tiny negative difference")
  func testDegreesDistanceTinyNegativeMapsToZero() {
    // 360 - 1e-14 rounds to exactly 360.0 in Double precision, which must map to 0.
    let distance = GeographicBoundingBox.degreesDistance(from: 10.0, to: 10.0 - 1e-14)
    #expect(distance == 0.0)
  }

  @Test("degreesDistance stays bounded and terminates on extreme values", .timeLimit(.minutes(1)), arguments: [
    1e15, -1e15, 1e300, -1e300
  ])
  func testDegreesDistanceExtremeValues(end: Double) {
    // The former `while` loops needed ~1e12+ iterations here (hang); the bounded form returns at once.
    let distance = GeographicBoundingBox.degreesDistance(from: 0.0, to: end)
    #expect(distance >= 0.0 && distance < 360.0)
  }

  @Test("Expanding a box with a corrupted bound by a valid point terminates", .timeLimit(.minutes(1)))
  func testExpandBoxWithCorruptedBoundTerminates() {
    // The bound initializer does not validate, so a corrupted bound can reach the longitude math. The point lies
    // outside [1e15, 2e15], so `expand` must call `degreesDistance` (the former loop needed ~5e12 iterations).
    var box = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: 1e15),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 2e15)
    )

    box.expand(toInclude: CLLocationCoordinate2D(latitude: 45.0, longitude: 10.0))

    #expect(box.southWest.longitude == 10.0 || box.northEast.longitude == 10.0)
  }

  @Test("Expand ignores out-of-range latitudes", arguments: [91.0, -91.0, Double.nan])
  func testExpandIgnoresInvalidLatitude(latitude: Double) {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)

    box.expand(toInclude: CLLocationCoordinate2D(latitude: latitude, longitude: 0.0))

    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }

  @Test("Expand West")
  func testExpandWest() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: 10.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == newCoordinate.longitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }

  @Test("Expand Inside Bounds")
  func testExpandInsideBounds() {
    let southWest = CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0)
    let northEast = CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    
    var box = GeographicBoundingBox(southWest: southWest, northEast: northEast)
    
    let insideCoordinate = CLLocationCoordinate2D(latitude: 45.0, longitude: 0.0)
    
    box.expand(toInclude: insideCoordinate)
    
    #expect(box.southWest.latitude == southWest.latitude)
    #expect(box.northEast.latitude == northEast.latitude)
    #expect(box.southWest.longitude == southWest.longitude)
    #expect(box.northEast.longitude == northEast.longitude)
  }
  
  @Test("Cross Antimeridian (Eastbound)")
  func testCrossAntimeridianEastbound() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: 175.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -175.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == initialCoordinate.longitude)
    #expect(box.northEast.longitude == newCoordinate.longitude)
  }
  
  @Test("Cross Antimeridian (Westbound)")
  func testCrossAntimeridianWestbound() {
    let initialCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: -175.0)
    var box = GeographicBoundingBox(coordinate: initialCoordinate)
    
    let newCoordinate = CLLocationCoordinate2D(latitude: 40.0, longitude: 175.0)
    box.expand(toInclude: newCoordinate)
    
    #expect(box.southWest.latitude == initialCoordinate.latitude)
    #expect(box.northEast.latitude == initialCoordinate.latitude)
    #expect(box.southWest.longitude == newCoordinate.longitude)
    #expect(box.northEast.longitude == initialCoordinate.longitude)
  }
  
  @Test("Inside Bounds over Antimeridian")
  func testInsideBoundsOverAntimeridian() {
    let southWest = CLLocationCoordinate2D(latitude: 40.0, longitude: 170.0)
    let northEast = CLLocationCoordinate2D(latitude: 50.0, longitude: -170.0)
    
    var box = GeographicBoundingBox(southWest: southWest, northEast: northEast)
    
    // Test points that should be inside this box (e.g., 175, 180, -175)
    let insideCoordinate1 = CLLocationCoordinate2D(latitude: 45.0, longitude: 175.0)
    let insideCoordinate2 = CLLocationCoordinate2D(latitude: 45.0, longitude: -175.0)
    
    box.expand(toInclude: insideCoordinate1)
    box.expand(toInclude: insideCoordinate2)
    
    #expect(box.southWest.latitude == southWest.latitude)
    #expect(box.northEast.latitude == northEast.latitude)
    #expect(box.southWest.longitude == southWest.longitude)
    #expect(box.northEast.longitude == northEast.longitude)
  }
  
  // MARK: - Equivalence Tests (Epsilon)
  
  @Test("isApproximatelyEqual: Exact equality returns true")
  func testIsApproximatelyEqualExact() {
    let box1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    let box2 = box1
    
    #expect(box1.isApproximatelyEqual(to: box2))
  }
  
  @Test("isApproximatelyEqual: Slight variations below 1e-6 return true")
  func testIsApproximatelyEqualBelowTolerance() {
    let box1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    // Variation of 0.0000005 (5e-7), which is less than default 1e-6 tolerance
    let box2 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0 + 5e-7, longitude: -10.0 - 5e-7),
      northEast: CLLocationCoordinate2D(latitude: 50.0 - 5e-7, longitude: 10.0 + 5e-7)
    )
    
    #expect(box1.isApproximatelyEqual(to: box2))
  }
  
  @Test("isApproximatelyEqual: Variations above 1e-6 return false")
  func testIsApproximatelyEqualAboveTolerance() {
    let box1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    // Variation of 0.000002 (2e-6), which is strictly greater than default 1e-6 tolerance
    let box2 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0 + 2e-6, longitude: -10.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    
    #expect(!box1.isApproximatelyEqual(to: box2))
  }
  
  @Test("isApproximatelyEqual: Edge cases near anti-meridian and poles")
  func testIsApproximatelyEqualEdgeCases() {
    // Near poles (same coordinate, no wrap, just exact equivalence near pole)
    let polesBox1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -89.9999999, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 89.9999999, longitude: 0.0)
    )
    let polesBox2 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -90.0, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 90.0, longitude: 0.0)
    )
    #expect(polesBox1.isApproximatelyEqual(to: polesBox2))
    
    // Near anti-meridian (Wrap around 180 / -180)
    // 179.999999 and -179.999999 are ~0.000002 degrees apart across the anti-meridian
    let amBox1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 0.0, longitude: 179.999999),
      northEast: CLLocationCoordinate2D(latitude: 0.0, longitude: -179.999999)
    )
    let amBox2 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 0.0, longitude: -179.999999),
      northEast: CLLocationCoordinate2D(latitude: 0.0, longitude: 179.999999)
    )
    
    // An absolute delta would yield ~360, but shortest path is ~0.000002.
    // 0.000002 is smaller than the provided tolerance of 1e-5 (0.00001).
    #expect(amBox1.isApproximatelyEqual(to: amBox2, tolerance: 1e-5))
  }

  // MARK: - WKT & Polygon Tests

  @Test("WKT roundtrip serialization and parsing")
  func testWKTRoundtrip() {
    let original = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.12345, longitude: -1.56789),
      northEast: CLLocationCoordinate2D(latitude: 46.98765, longitude: -1.12345)
    )
    let wkt = original.toWKT()
    let parsed = GeographicBoundingBox.fromWKT(wkt)

    #expect(parsed != nil)
    if let parsed {
      #expect(parsed.isApproximatelyEqual(to: original, tolerance: 1e-5))
      #expect(parsed.southWest.latitude == original.southWest.latitude)
      #expect(parsed.southWest.longitude == original.southWest.longitude)
      #expect(parsed.northEast.latitude == original.northEast.latitude)
      #expect(parsed.northEast.longitude == original.northEast.longitude)
    }
  }

  @Test("WKT parsing with init(wkt:)")
  func testWKTFailableInit() {
    let validWKT = "POLYGON((-1.5 46.1, -1.1 46.1, -1.1 46.3, -1.5 46.3, -1.5 46.1))"
    let box = GeographicBoundingBox(wkt: validWKT)
    #expect(box != nil)
    #expect(box?.southWest.latitude == 46.1)
    #expect(box?.southWest.longitude == -1.5)
    #expect(box?.northEast.latitude == 46.3)
    #expect(box?.northEast.longitude == -1.1)

    let invalidWKT = "POINT(10 20)"
    let invalidBox = GeographicBoundingBox(wkt: invalidWKT)
    #expect(invalidBox == nil)
  }

  @Test("WKT parsing with irregular formatting and whitespace")
  func testWKTIrregularFormatting() {
    let wkt = "  polygon ( ( -1.500000   46.100000 ,  -1.100000   46.100000 , -1.100000  46.300000 , -1.500000  46.300000 , -1.500000  46.100000 ) ) "
    let box = GeographicBoundingBox.fromWKT(wkt)
    #expect(box != nil)
    #expect(box?.southWest.latitude == 46.1)
    #expect(box?.southWest.longitude == -1.5)
  }

  @Test("WKT parsing returns nil on out-of-range coordinates")
  func testWKTOutOfRange() {
    let invalidLat = "POLYGON((-1.5 95.0, -1.1 95.0, -1.1 96.0, -1.5 96.0, -1.5 95.0))"
    #expect(GeographicBoundingBox.fromWKT(invalidLat) == nil)

    let invalidLon = "POLYGON((-195.0 45.0, -190.0 45.0, -190.0 46.0, -195.0 46.0, -195.0 45.0))"
    #expect(GeographicBoundingBox.fromWKT(invalidLon) == nil)
  }

  @Test("polygonCoordinates returns 5 closed vertices in counter-clockwise/rectangular order")
  func testPolygonCoordinates() {
    let box = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: -10.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    let coords = box.polygonCoordinates

    #expect(coords.count == 5)
    // SW
    #expect(coords[0].latitude == 40.0 && coords[0].longitude == -10.0)
    // SE
    #expect(coords[1].latitude == 40.0 && coords[1].longitude == 10.0)
    // NE
    #expect(coords[2].latitude == 50.0 && coords[2].longitude == 10.0)
    // NW
    #expect(coords[3].latitude == 50.0 && coords[3].longitude == -10.0)
    // SW (closed)
    #expect(coords[4].latitude == 40.0 && coords[4].longitude == -10.0)
  }

  @Test("splitAtAntiMeridian splits crossing box into two valid segments")
  func testSplitAtAntiMeridian() {
    let normalBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 10.0, longitude: 20.0),
      northEast: CLLocationCoordinate2D(latitude: 30.0, longitude: 40.0)
    )
    #expect(!normalBox.crossesAntiMeridian)
    #expect(normalBox.splitAtAntiMeridian().count == 1)

    let crossingBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 10.0, longitude: 170.0),
      northEast: CLLocationCoordinate2D(latitude: 30.0, longitude: -160.0)
    )
    #expect(crossingBox.crossesAntiMeridian)
    let segments = crossingBox.splitAtAntiMeridian()
    #expect(segments.count == 2)
    #expect(segments[0].southWest.longitude == 170.0)
    #expect(segments[0].northEast.longitude == 180.0)
    #expect(segments[1].southWest.longitude == -180.0)
    #expect(segments[1].northEast.longitude == -160.0)
  }

  @Test("WKT parsing preserves anti-meridian crossing direction natively")
  func testWKTAntiMeridianPreserved() {
    let wkt = "POLYGON((170.0 40.0, -170.0 40.0, -170.0 50.0, 170.0 50.0, 170.0 40.0))"
    let box = GeographicBoundingBox.fromWKT(wkt)

    #expect(box != nil)
    if let box {
      #expect(box.crossesAntiMeridian)
      #expect(box.southWest.latitude == 40.0)
      #expect(box.southWest.longitude == 170.0)
      #expect(box.northEast.latitude == 50.0)
      #expect(box.northEast.longitude == -170.0)

      let split = box.splitAtAntiMeridian()
      #expect(split.count == 2)
      #expect(split[0].southWest.longitude == 170.0)
      #expect(split[0].northEast.longitude == 180.0)
      #expect(split[1].southWest.longitude == -180.0)
      #expect(split[1].northEast.longitude == -170.0)
    }
  }

  // MARK: - Intersection & Non-Intersecting Polygon Union Tests

  @Test("intersects correctly detects overlapping and non-overlapping boxes")
  func testIntersects() {
    let box1 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 10.0)
    )
    let boxOverlapping = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 45.0, longitude: 5.0),
      northEast: CLLocationCoordinate2D(latitude: 55.0, longitude: 15.0)
    )
    let boxDisjoint = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 60.0, longitude: 20.0),
      northEast: CLLocationCoordinate2D(latitude: 70.0, longitude: 30.0)
    )

    #expect(box1.intersects(boxOverlapping))
    #expect(boxOverlapping.intersects(box1))
    #expect(!box1.intersects(boxDisjoint))
    #expect(!boxDisjoint.intersects(box1))
  }

  @Test("mergeIntoNonIntersectingPolygons merges overlapping boxes into an exact orthogonal L-shaped polygon without over-masking")
  func testMergeIntoNonIntersectingPolygonsLShaped() {
    // Box A: Lat 0..10, Lon 0..10
    let boxA = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0)
    )
    // Box B: Lat 5..15, Lon 5..15 (overlaps with Box A)
    let boxB = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 5.0, longitude: 5.0),
      northEast: CLLocationCoordinate2D(latitude: 15.0, longitude: 15.0)
    )

    let polygons = GeographicBoundingBox.mergeIntoNonIntersectingPolygons([boxA, boxB])

    // Should merge into exactly 1 closed polygon
    #expect(polygons.count == 1)

    if let contour = polygons.first {
      // An orthogonal union of 2 overlapping squares has 8 distinct corners (+ 1 closed vertex = 9 coordinates)
      #expect(contour.count >= 8)
      // First and last coordinates must match (closed ring)
      #expect(contour.first?.latitude == contour.last?.latitude)
      #expect(contour.first?.longitude == contour.last?.longitude)

      // Ensure the corners of the L-shape exist
      let containsOrigin = contour.contains { $0.latitude == 0.0 && $0.longitude == 0.0 }
      let containsTopRight = contour.contains { $0.latitude == 15.0 && $0.longitude == 15.0 }
      #expect(containsOrigin)
      #expect(containsTopRight)

      // Crucial Safety Check: Verify that the non-downloaded corners (0, 15) and (15, 0) are NOT vertices
      let falselyContainsTopLeft = contour.contains { $0.latitude == 15.0 && $0.longitude == 0.0 }
      let falselyContainsBottomRight = contour.contains { $0.latitude == 0.0 && $0.longitude == 15.0 }
      #expect(!falselyContainsTopLeft)
      #expect(!falselyContainsBottomRight)
    }
  }

  @Test("mergeIntoNonIntersectingPolygons keeps disjoint boxes as separate polygon rings")
  func testMergeIntoNonIntersectingPolygonsDisjoint() {
    let boxA = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0)
    )
    let boxB = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 40.0, longitude: 40.0),
      northEast: CLLocationCoordinate2D(latitude: 50.0, longitude: 50.0)
    )

    let polygons = GeographicBoundingBox.mergeIntoNonIntersectingPolygons([boxA, boxB])

    #expect(polygons.count == 2)
    #expect(polygons[0].count == 5) // 4 corners + 1 closed
    #expect(polygons[1].count == 5)
  }

  @Test("Contains coordinate with standard and anti-meridian boxes")
  func testContainsCoordinate() {
    // 1. Standard box
    let standardBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0),
      northEast: CLLocationCoordinate2D(latitude: 20.0, longitude: 20.0)
    )
    #expect(standardBox.contains(CLLocationCoordinate2D(latitude: 15.0, longitude: 15.0)))
    #expect(standardBox.contains(CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0))) // on boundary
    #expect(!standardBox.contains(CLLocationCoordinate2D(latitude: 25.0, longitude: 15.0))) // outside north
    #expect(!standardBox.contains(CLLocationCoordinate2D(latitude: 15.0, longitude: 5.0))) // outside west

    // 2. Anti-meridian crossing box (e.g. 170°E to 170°W / -170°)
    let antiMeridianBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -10.0, longitude: 170.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: -170.0)
    )
    #expect(antiMeridianBox.contains(CLLocationCoordinate2D(latitude: 0.0, longitude: 175.0))) // in eastern half
    #expect(antiMeridianBox.contains(CLLocationCoordinate2D(latitude: 0.0, longitude: -175.0))) // in western half
    #expect(!antiMeridianBox.contains(CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0))) // outside
  }

  @Test("Estimated area handles 360° full globe and >180° spans accurately")
  func testEstimatedAreaFullGlobeAndWideSpan() {
    let fullGlobe = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -90.0, longitude: -180.0),
      northEast: CLLocationCoordinate2D(latitude: 90.0, longitude: 180.0)
    )
    // Exact sphere surface area: 4 * pi * R^2 ≈ 5.1006447e14 m^2
    let expectedEarthArea = 4.0 * .pi * 6_371_000.0 * 6_371_000.0
    #expect(abs(fullGlobe.estimatedArea.value - expectedEarthArea) < 1e9)

    let span200 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -10.0, longitude: -100.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: 100.0)
    )
    let span160 = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -10.0, longitude: -80.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: 80.0)
    )
    #expect(span200.estimatedArea.value > span160.estimatedArea.value)
  }

  @Test("Merge corner-touching boxes produces two separate rings without self-intersection")
  func testMergeCornerTouchingBoxes() {
    let swBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),
      northEast: CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0)
    )
    let neBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 10.0, longitude: 10.0),
      northEast: CLLocationCoordinate2D(latitude: 20.0, longitude: 20.0)
    )

    let polygons = GeographicBoundingBox.mergeIntoNonIntersectingPolygons([swBox, neBox])

    #expect(polygons.count == 2)
    #expect(polygons.allSatisfy { $0.count == 5 })
  }

  @Test("Enclosing two coordinates across anti-meridian picks shortest arc")
  func testEnclosingAcrossAntiMeridian() {
    let westOfDateLine = CLLocationCoordinate2D(latitude: 10.0, longitude: 179.0)
    let eastOfDateLine = CLLocationCoordinate2D(latitude: 20.0, longitude: -179.0)

    let bounds = GeographicBoundingBox.enclosing(westOfDateLine, eastOfDateLine)

    #expect(bounds.crossesAntiMeridian)
    #expect(bounds.southWest.longitude == 179.0)
    #expect(bounds.northEast.longitude == -179.0)
    #expect(bounds.southWest.latitude == 10.0)
    #expect(bounds.northEast.latitude == 20.0)
  }

  @Test("CrossTrackError returns nil when origin equals destination and clamps asin")
  func testCrossTrackErrorIndeterminateLeg() {
    let point = CLLocationCoordinate2D(latitude: 46.16, longitude: -1.15)
    let origin = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0)

    #expect(point.crossTrackError(from: origin, to: origin) == nil)
  }

  @Test("Haversine distance is finite at antipodes")
  func testAntipodalDistanceIsFinite() {
    let northPole = CLLocationCoordinate2D(latitude: 90.0, longitude: 0.0)
    let southPole = CLLocationCoordinate2D(latitude: -90.0, longitude: 0.0)

    let distance = northPole.distance(to: southPole)
    #expect(!distance.value.isNaN)
    #expect(distance.value > 20_000_000.0)
  }

  @Test("Cumulative expand around the globe preserves non-zero spherical zone area")
  func testCumulativeExpandAroundGlobeEstimatedArea() {
    var box = GeographicBoundingBox(coordinate: CLLocationCoordinate2D(latitude: -10.0, longitude: 10.0))
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 130.0))  // [10, 130] (120°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: -110.0)) // [-110, 130] (240°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: -150.0)) // [-150, 130] (280°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 170.0))  // [170, 130] (320°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 135.0))  // [170, 135] (325°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 150.0))  // [170, 150] (340°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 159.0))  // [170, 159] (349°)
    box.expand(toInclude: CLLocationCoordinate2D(latitude: 10.0, longitude: 164.0))  // [170, 164] (354°)

    // Covers almost the entire -10°..+10° tropical band (354° of longitude)
    let expectedFullBandArea = 2.0 * .pi * 6_371_000.0 * 6_371_000.0 * (sin(10.0 * .pi / 180.0) - sin(-10.0 * .pi / 180.0))
    #expect(box.estimatedArea.value > expectedFullBandArea * 0.95)
    #expect(box.estimatedArea.value <= expectedFullBandArea)
  }

  @Test("Strict bounding box containment handles interior, border, outside, and invalid boxes")
  func testContainsBoundingBoxStandard() {
    let outer = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -4.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0)
    )
    let interior = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.8),
      northEast: CLLocationCoordinate2D(latitude: 47.8, longitude: -3.2)
    )
    let straddlingWestBorder = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.2, longitude: -4.05),
      northEast: CLLocationCoordinate2D(latitude: 47.8, longitude: -3.95)
    )
    let outside = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.2, longitude: -2.9),
      northEast: CLLocationCoordinate2D(latitude: 47.8, longitude: -2.5)
    )
    let invertedLat = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 48.0, longitude: -4.0),
      northEast: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    )
    let otherInvertedLat = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.8, longitude: -3.8),
      northEast: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.2)
    )
    let otherNaN = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: .nan, longitude: -3.8),
      northEast: CLLocationCoordinate2D(latitude: 47.8, longitude: -3.2)
    )
    let otherOutOfRangeLat = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.8),
      northEast: CLLocationCoordinate2D(latitude: 95.0, longitude: -3.2)
    )
    let outerNaN = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: .nan, longitude: -4.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0)
    )
    let outerOutOfRangeLon = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.0, longitude: -4.0),
      northEast: CLLocationCoordinate2D(latitude: 48.0, longitude: 195.0)
    )

    #expect(outer.contains(interior))
    #expect(outer.contains(outer))
    #expect(!outer.contains(straddlingWestBorder))
    #expect(!outer.contains(outside))
    #expect(!invertedLat.contains(interior))
    #expect(!outer.contains(otherInvertedLat))
    #expect(!outer.contains(otherNaN))
    #expect(!outer.contains(otherOutOfRangeLat))
    #expect(!outerNaN.contains(interior))
    #expect(!outerOutOfRangeLon.contains(interior))
  }

  @Test("Strict bounding box containment across the ±180° anti-meridian")
  func testContainsBoundingBoxAntiMeridian() {
    let fijiPack = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -18.0, longitude: 179.0),
      northEast: CLLocationCoordinate2D(latitude: -16.0, longitude: -179.0)
    )
    let westOfDateLineTile = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -17.5, longitude: 179.5),
      northEast: CLLocationCoordinate2D(latitude: -16.5, longitude: 180.0)
    )
    let eastOfDateLineTile = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -17.5, longitude: -180.0),
      northEast: CLLocationCoordinate2D(latitude: -16.5, longitude: -179.5)
    )
    let crossingInterior = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -17.5, longitude: 179.5),
      northEast: CLLocationCoordinate2D(latitude: -16.5, longitude: -179.5)
    )
    let straddlingBorder = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -17.5, longitude: 178.9),
      northEast: CLLocationCoordinate2D(latitude: -16.5, longitude: 179.1)
    )
    let fullWorld = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -17.5, longitude: -180.0),
      northEast: CLLocationCoordinate2D(latitude: -16.5, longitude: 180.0)
    )

    #expect(fijiPack.contains(westOfDateLineTile))
    #expect(fijiPack.contains(eastOfDateLineTile))
    #expect(fijiPack.contains(crossingInterior))
    #expect(!fijiPack.contains(straddlingBorder))
    #expect(!fijiPack.contains(fullWorld))
  }
}


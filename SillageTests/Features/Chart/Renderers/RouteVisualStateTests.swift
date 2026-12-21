//
//  RouteVisualStateTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-28.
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
@Suite("Route Visual State & Feature Factory Tests")
struct RouteVisualStateTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)
  private static let ileDeRe = CLLocationCoordinate2D(latitude: 46.2031, longitude: -1.3670)
  private static let oleron = CLLocationCoordinate2D(latitude: 45.9325, longitude: -1.3090)

  private func makeRoute(id: String, isVisible: Bool = true) -> Route {
    Route(
      id: id,
      name: id,
      isVisible: isVisible,
      points: [
        RoutePoint(coordinate: Self.laRochelle),
        RoutePoint(coordinate: Self.ileDeRe),
        RoutePoint(coordinate: Self.oleron)
      ]
    )
  }

  @Test("Hidden routes are not drawn; the draft is appended with the distinct draft color")
  func makeStatesFiltersHiddenAndAppendsDraft() {
    let states = RouteVisualState.makeStates(
      routes: [makeRoute(id: "shown"), makeRoute(id: "hidden", isVisible: false)],
      draftPoints: [RoutePoint(coordinate: Self.laRochelle)]
    )

    #expect(states.map(\.id) == ["shown", RouteVisualState.draftID])
    #expect(states[0].colorHex == Route.defaultColorHex)
    #expect(states[0].coordinates.count == 3)
    #expect(states[1].isDraft)
    #expect(states[1].colorHex == RouteVisualState.draftColorHex)
  }

  @Test("The route being sailed is drawn even when hidden; other hidden routes stay hidden")
  func makeStatesDrawsHiddenActiveRoute() {
    let routes = [
      makeRoute(id: "active-hidden", isVisible: false),
      makeRoute(id: "other-hidden", isVisible: false),
      makeRoute(id: "shown")
    ]

    let sailing = RouteVisualState.makeStates(routes: routes, draftPoints: [], activeRouteID: "active-hidden")
    #expect(Set(sailing.map(\.id)) == ["active-hidden", "shown"])

    // Once the navigation stops, the saved preference applies again.
    let stopped = RouteVisualState.makeStates(routes: routes, draftPoints: [], activeRouteID: nil)
    #expect(stopped.map(\.id) == ["shown"])
  }

  @Test("No routes and no draft produce no visual state")
  func makeStatesEmpty() {
    #expect(RouteVisualState.makeStates(routes: [], draftPoints: []).isEmpty)
  }

  @Test("Lines need at least 2 coordinates; a single-point draft still gets its point badge")
  func featuresForSinglePointDraft() {
    let draft = RouteVisualState(
      id: RouteVisualState.draftID,
      colorHex: RouteVisualState.draftColorHex,
      coordinates: [Self.laRochelle],
      isDraft: true
    )

    #expect(MapLibreFeatureFactory.createRouteLinesFeature(from: [draft]) == nil)
    let points = MapLibreFeatureFactory.createRoutePointsFeature(from: [draft])
    #expect(points?.shapes.count == 1)
  }

  @Test("Each route vertex becomes a point carrying its 1-based ordinal badge in the route color")
  func pointFeaturesCarryOrdinalSprite() throws {
    let state = RouteVisualState(
      id: "route-1",
      colorHex: "#112233",
      coordinates: [Self.laRochelle, Self.ileDeRe, Self.oleron]
    )

    let collection = try #require(MapLibreFeatureFactory.createRoutePointsFeature(from: [state]))
    let features = try #require(collection.shapes as? [MLNPointFeature])
    #expect(features.count == 3)
    #expect(
      features[0].attributes[MapFeatureKey.icon.rawValue] as? String
        == MapSpriteIdentifier.routePointBadge(colorHex: "#112233", number: 1)
    )
    #expect(
      features[2].attributes[MapFeatureKey.icon.rawValue] as? String
        == MapSpriteIdentifier.routePointBadge(colorHex: "#112233", number: 3)
    )
    #expect(features[1].attributes[MapFeatureKey.color.rawValue] == nil)

    let lines = try #require(MapLibreFeatureFactory.createRouteLinesFeature(from: [state]))
    #expect(lines.shapes.count == 1)
    #expect(lines.shapes[0].attributes[MapFeatureKey.color.rawValue] as? String == "#112233")
  }

  @Test("A route crossing the anti-meridian is drawn as a multi-polyline split at ±180°")
  func lineCrossingAntiMeridianIsSplit() throws {
    let state = RouteVisualState(
      id: "pacific",
      colorHex: Route.defaultColorHex,
      coordinates: [
        CLLocationCoordinate2D(latitude: -17.0, longitude: 179.0),
        CLLocationCoordinate2D(latitude: -19.0, longitude: -179.0)
      ]
    )

    let collection = try #require(MapLibreFeatureFactory.createRouteLinesFeature(from: [state]))
    let feature = try #require(collection.shapes.first as? MLNMultiPolylineFeature)
    #expect(feature.polylines.count == 2)
    #expect(feature.attributes[MapFeatureKey.color.rawValue] as? String == Route.defaultColorHex)

    // Points are not split: both vertices keep their own badge.
    let points = try #require(MapLibreFeatureFactory.createRoutePointsFeature(from: [state]))
    #expect(points.shapes.count == 2)
  }

  @Test("Badge sprite names differ per route color and ordinal, and ignore hex spelling and whitespace")
  func badgeSpriteNames() {
    let name = MapSpriteIdentifier.routePointBadge(colorHex: "#11aa33", number: 2)
    #expect(name == MapSpriteIdentifier.routePointBadge(colorHex: "11AA33", number: 2))
    #expect(name == MapSpriteIdentifier.routePointBadge(colorHex: " #11aa33 \n", number: 2))
    #expect(name != MapSpriteIdentifier.routePointBadge(colorHex: "#11AA34", number: 2))
    #expect(name != MapSpriteIdentifier.routePointBadge(colorHex: "#11AA33", number: 3))
    #expect(MapSpriteIdentifier.routeBadgeColorToken(" #11aa33 ") == "11AA33")
    #expect(MapSpriteIdentifier.routeBadgeColorToken("11AA33") == "11AA33")
  }

  @Test("Lines and point badges share hex normalization and fall back to Route.defaultColorHex on invalid hex")
  func invalidAndUnnormalizedColorsFallBackConsistently() throws {
    let padded = RouteVisualState(
      id: "padded",
      colorHex: " 11aa33 ",
      coordinates: [Self.laRochelle, Self.ileDeRe]
    )
    let invalid = RouteVisualState(
      id: "invalid",
      colorHex: "not-a-color",
      coordinates: [Self.ileDeRe, Self.oleron]
    )

    let lines = try #require(MapLibreFeatureFactory.createRouteLinesFeature(from: [padded, invalid]))
    #expect(lines.shapes[0].attributes[MapFeatureKey.color.rawValue] as? String == "#11AA33")
    #expect(lines.shapes[1].attributes[MapFeatureKey.color.rawValue] as? String == Route.defaultColorHex)

    let points = try #require(MapLibreFeatureFactory.createRoutePointsFeature(from: [padded, invalid]))
    let pointFeatures = try #require(points.shapes as? [MLNPointFeature])
    #expect(
      pointFeatures[0].attributes[MapFeatureKey.icon.rawValue] as? String
        == MapSpriteIdentifier.routePointBadge(colorHex: "#11AA33", number: 1)
    )
    #expect(
      pointFeatures[2].attributes[MapFeatureKey.icon.rawValue] as? String
        == MapSpriteIdentifier.routePointBadge(colorHex: Route.defaultColorHex, number: 1)
    )
  }

  @Test("Close badges stack whole: lower ordinals on top within a route, later routes (draft) above earlier ones")
  func pointSortKeysStackBadges() throws {
    let saved = RouteVisualState(
      id: "saved",
      colorHex: "#112233",
      coordinates: [Self.laRochelle, Self.ileDeRe, Self.oleron]
    )
    let draft = RouteVisualState(
      id: RouteVisualState.draftID,
      colorHex: RouteVisualState.draftColorHex,
      coordinates: [Self.laRochelle, Self.ileDeRe],
      isDraft: true
    )

    let collection = try #require(
      MapLibreFeatureFactory.createRoutePointsFeature(from: [saved, draft])
    )
    let features = try #require(collection.shapes as? [MLNPointFeature])
    let keys = try features.map { try #require($0.attributes[MapFeatureKey.sortKey.rawValue] as? Double) }
    #expect(keys.count == 5)

    // MapLibre draws higher sort keys on top.
    #expect(keys[0] > keys[1])
    #expect(keys[1] > keys[2])
    #expect(keys[3] > keys[4])
    // Even the lowest draft badge covers the highest badge of the saved route before it.
    #expect(try #require(keys[3...].min()) > (try #require(keys[..<3].max())))
  }

  @Test("Sort keys stay distinct in 32-bit Float across many simultaneous routes")
  func pointSortKeysStayExactInFloat32AcrossManyRoutes() throws {
    let routes = (0..<25).map { index in
      RouteVisualState(
        id: "route-\(index)",
        colorHex: "#112233",
        coordinates: [Self.laRochelle, Self.ileDeRe, Self.oleron]
      )
    }

    let collection = try #require(
      MapLibreFeatureFactory.createRoutePointsFeature(from: routes)
    )
    let features = try #require(collection.shapes as? [MLNPointFeature])
    let floatKeys = try features.map {
      Float(try #require($0.attributes[MapFeatureKey.sortKey.rawValue] as? Double))
    }

    #expect(Set(floatKeys).count == 75)
    // Verify the 25th route's badges still preserve descending ordinal order after Float32 conversion.
    let lastRouteKeys = Array(floatKeys.suffix(3))
    #expect(lastRouteKeys[0] > lastRouteKeys[1])
    #expect(lastRouteKeys[1] > lastRouteKeys[2])
  }
}

//
//  OfflineMaskBuilderTests.swift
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

@Suite("Offline Mask Builder Tests")
struct OfflineMaskBuilderTests {

  private func makeWKT(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double) -> String {
    GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
      northEast: CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon)
    ).toWKT()
  }

  // MARK: - Target Layer Resolution

  @Test("Resolves target layer with precedence: activeLayerID > remoteGeoGarage > first available layer")
  func targetLayerResolutionPrecedence() {
    let available = [
      OfflineMaskBuilder.LayerDescriptor(id: "shom", displayName: "SHOM France"),
      OfflineMaskBuilder.LayerDescriptor(id: "ukho", displayName: "UKHO Admiralty")
    ]

    // 1. Explicit activeLayerID wins
    let explicit = OfflineMaskBuilder.resolveTargetLayer(
      activeLayerID: "ukho",
      currentChartSource: .remoteGeoGarage(clientID: "c", layerID: "shom"),
      availableLayers: available
    )
    #expect(explicit == "ukho")

    // 2. Whitespace-only activeLayerID falls back to remoteGeoGarage
    let fromChartSource = OfflineMaskBuilder.resolveTargetLayer(
      activeLayerID: "   ",
      currentChartSource: .remoteGeoGarage(clientID: "c", layerID: "ukho"),
      availableLayers: available
    )
    #expect(fromChartSource == "ukho")

    // 3. Non-GeoGarage source falls back to first available layer
    let fromAvailable = OfflineMaskBuilder.resolveTargetLayer(
      activeLayerID: nil,
      currentChartSource: .openSeaMap,
      availableLayers: available
    )
    #expect(fromAvailable == "shom")

    // 4. All absent returns nil
    let none = OfflineMaskBuilder.resolveTargetLayer(
      activeLayerID: nil,
      currentChartSource: .openSeaMap,
      availableLayers: []
    )
    #expect(none == nil)

    // 5. Trims surrounding whitespace and skips blank available layer entries
    #expect(
      OfflineMaskBuilder.resolveTargetLayer(
        activeLayerID: "  ukho \n",
        currentChartSource: .remoteGeoGarage(clientID: "c", layerID: "shom"),
        availableLayers: available
      ) == "ukho"
    )
    #expect(
      OfflineMaskBuilder.resolveTargetLayer(
        activeLayerID: nil,
        currentChartSource: .openSeaMap,
        availableLayers: [
          OfflineMaskBuilder.LayerDescriptor(id: "   ", displayName: "Blank"),
          OfflineMaskBuilder.LayerDescriptor(id: " shom ", displayName: "SHOM")
        ]
      ) == "shom"
    )
  }

  // MARK: - Layer Filtering

  @Test("Uses strict equality so layer1 never matches layer10")
  func strictLayerEqualityPreventsSubstringMatches() {
    let downloads = [
      OfflineMaskBuilder.DownloadDescriptor(
        id: "d1",
        layerID: "layer1",
        layerName: "Layer 1",
        boundsWKT: makeWKT(minLon: -5.0, minLat: 48.0, maxLon: -4.0, maxLat: 49.0)
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "d10",
        layerID: "layer10",
        layerName: "Layer 10",
        boundsWKT: makeWKT(minLon: -3.0, minLat: 47.0, maxLon: -2.0, maxLat: 48.0)
      )
    ]

    let result = OfflineMaskBuilder.build(
      targetLayer: "layer1",
      availableLayers: [],
      selectedBounds: nil,
      downloads: downloads
    )

    #expect(result.savedOfflinePolygons.count == 1)
    #expect(result.regionLabels.map(\.id) == ["d1"])
  }

  @Test("Resolves layer ID and display name aliases case-insensitively with trimming")
  func resolvesLayerAliasesFromCatalog() {
    let available = [
      OfflineMaskBuilder.LayerDescriptor(id: "shom", displayName: "SHOM France")
    ]
    let downloads = [
      OfflineMaskBuilder.DownloadDescriptor(
        id: "by-id",
        layerID: " SHOM ",
        layerName: "Legacy Name",
        boundsWKT: makeWKT(minLon: -5.0, minLat: 48.0, maxLon: -4.0, maxLat: 49.0)
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "by-brand",
        layerID: "legacy_id",
        layerName: "shom france",
        boundsWKT: makeWKT(minLon: -3.0, minLat: 47.0, maxLon: -2.0, maxLat: 48.0)
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "other",
        layerID: "ukho",
        layerName: "UKHO",
        boundsWKT: makeWKT(minLon: -1.0, minLat: 50.0, maxLon: 0.0, maxLat: 51.0)
      )
    ]

    // Querying by display name matches both ID-tagged and brand-tagged downloads
    let result = OfflineMaskBuilder.build(
      targetLayer: "  SHOM France ",
      availableLayers: available,
      selectedBounds: nil,
      downloads: downloads
    )

    #expect(result.savedOfflinePolygons.count == 2)
    #expect(Set(result.regionLabels.map(\.id)) == ["by-id", "by-brand"])
  }

  @Test("Blank layer displayName in catalog never matches downloads with empty identifiers")
  func blankCatalogDisplayNameDoesNotMatchEmptyDownloadIdentifiers() {
    let available = [
      OfflineMaskBuilder.LayerDescriptor(id: "shom", displayName: "   ")
    ]
    let downloads = [
      OfflineMaskBuilder.DownloadDescriptor(
        id: "matching",
        layerID: "shom",
        layerName: "SHOM",
        boundsWKT: makeWKT(minLon: -5.0, minLat: 48.0, maxLon: -4.0, maxLat: 49.0)
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "empty-meta",
        layerID: "",
        layerName: "   ",
        boundsWKT: makeWKT(minLon: -3.0, minLat: 47.0, maxLon: -2.0, maxLat: 48.0)
      )
    ]

    let result = OfflineMaskBuilder.build(
      targetLayer: "shom",
      availableLayers: available,
      selectedBounds: nil,
      downloads: downloads
    )

    #expect(result.savedOfflinePolygons.count == 1)
    #expect(result.regionLabels.map(\.id) == ["matching"])
  }

  @Test("Nil or empty target layer excludes all downloads while preserving active selection hole")
  func emptyTargetLayerKeepsSelectedBoundsHole() {
    let download = OfflineMaskBuilder.DownloadDescriptor(
      id: "d1",
      layerID: "shom",
      layerName: "SHOM",
      boundsWKT: makeWKT(minLon: -5.0, minLat: 48.0, maxLon: -4.0, maxLat: 49.0)
    )
    let selection = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.0, longitude: -2.0),
      northEast: CLLocationCoordinate2D(latitude: 47.0, longitude: -1.0)
    )

    let result = OfflineMaskBuilder.build(
      targetLayer: "   ",
      availableLayers: [],
      selectedBounds: selection,
      downloads: [download]
    )

    #expect(result.savedOfflinePolygons.isEmpty)
    #expect(result.regionLabels.isEmpty)
    #expect(result.maskHoles.count == 1)
    #expect(result.maskHoles[0] == selection.polygonCoordinates)
  }

  // MARK: - WKT Parsing & Labels

  @Test("Ignores malformed WKT and validates custom/fallback region labels")
  func validatesWKTAndLabels() throws {
    let downloads = [
      OfflineMaskBuilder.DownloadDescriptor(
        id: "custom",
        layerID: "shom",
        layerName: "SHOM France",
        boundsWKT: makeWKT(minLon: -5.0, minLat: 48.0, maxLon: -4.0, maxLat: 49.0),
        customName: "  Bretagne Sud  "
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "fallback",
        layerID: "shom",
        layerName: "  SHOM Atlantique  ",
        boundsWKT: makeWKT(minLon: -3.0, minLat: 47.0, maxLon: -2.0, maxLat: 48.0),
        customName: "   "
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "blank-name",
        layerID: "shom",
        layerName: "   ",
        boundsWKT: makeWKT(minLon: -1.0, minLat: 46.0, maxLon: 0.0, maxLat: 47.0),
        customName: nil
      ),
      OfflineMaskBuilder.DownloadDescriptor(
        id: "bad-wkt",
        layerID: "shom",
        layerName: "Corrupted",
        boundsWKT: "NOT_A_POLYGON",
        customName: "Invalid"
      )
    ]

    let result = OfflineMaskBuilder.build(
      targetLayer: "shom",
      availableLayers: [],
      selectedBounds: nil,
      downloads: downloads
    )

    // 3 valid WKT boxes (corrupted skipped)
    #expect(result.savedOfflinePolygons.count == 3)
    #expect(result.maskHoles.count == 3)

    // Only 2 non-empty labels ("blank-name" omitted, "bad-wkt" skipped)
    #expect(result.regionLabels.count == 2)

    let customLabel = try #require(result.regionLabels.first { $0.id == "custom" })
    #expect(customLabel.name == "Bretagne Sud")
    #expect(abs(customLabel.coordinate.latitude - 48.5) < 1e-6)
    #expect(abs(customLabel.coordinate.longitude - (-4.5)) < 1e-6)

    let fallbackLabel = try #require(result.regionLabels.first { $0.id == "fallback" })
    #expect(fallbackLabel.name == "SHOM Atlantique")
    #expect(abs(fallbackLabel.coordinate.latitude - 47.5) < 1e-6)
    #expect(abs(fallbackLabel.coordinate.longitude - (-2.5)) < 1e-6)
  }

  // MARK: - Topological Union Merging

  @Test("Merges overlapping saved region and active selection into one orthogonal L-shaped hole")
  func mergesOverlappingSavedAndSelectedBounds() {
    let savedDownload = OfflineMaskBuilder.DownloadDescriptor(
      id: "saved",
      layerID: "shom",
      layerName: "SHOM",
      boundsWKT: makeWKT(minLon: 0.0, minLat: 0.0, maxLon: 2.0, maxLat: 2.0)
    )
    let overlappingSelection = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 1.0, longitude: 1.0),
      northEast: CLLocationCoordinate2D(latitude: 3.0, longitude: 3.0)
    )

    let result = OfflineMaskBuilder.build(
      targetLayer: "shom",
      availableLayers: [],
      selectedBounds: overlappingSelection,
      downloads: [savedDownload]
    )

    // Saved outline keeps the 1 saved rectangle; maskHoles merges both into 1 orthogonal 8-corner polygon (9 closed pts)
    #expect(result.savedOfflinePolygons.count == 1)
    #expect(result.maskHoles.count == 1)
    #expect(result.maskHoles[0].count == 9)
    #expect(result.maskHoles[0].first == result.maskHoles[0].last)
  }

  @Test("Splits anti-meridian crossing WKT downloads into valid non-overlapping polygons and holes")
  func handlesAntimeridianCrossingWKT() {
    // SW (lat -18, lon 178) to NE (lat -16, lon -178) crosses ±180°
    let antimeridianWKT = makeWKT(minLon: 178.0, minLat: -18.0, maxLon: -178.0, maxLat: -16.0)
    let download = OfflineMaskBuilder.DownloadDescriptor(
      id: "fiji",
      layerID: "shom",
      layerName: "Fiji",
      boundsWKT: antimeridianWKT
    )

    let result = OfflineMaskBuilder.build(
      targetLayer: "shom",
      availableLayers: [],
      selectedBounds: nil,
      downloads: [download]
    )

    // Both savedOfflinePolygons and maskHoles split into 2 valid halves: [178..180] and [-180..-178]
    #expect(result.savedOfflinePolygons.count == 2)
    #expect(result.maskHoles.count == 2)
    for ring in result.savedOfflinePolygons + result.maskHoles {
      #expect(ring.first == ring.last)
      for coord in ring {
        #expect(CLLocationCoordinate2DIsValid(coord))
      }
    }
  }
}

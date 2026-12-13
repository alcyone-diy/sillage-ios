//
//  OfflineMaskBuilder.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Pure GIS builder that filters offline packages for the active chart layer, parses their WKT bounds,
/// validates region labels, and merges saved regions plus active selection bounds into non-intersecting mask holes.
public enum OfflineMaskBuilder: Sendable {

  /// Layer identifier and human-readable display name used to resolve equivalent layer aliases.
  public struct LayerDescriptor: Sendable, Equatable {
    public let id: String
    public let displayName: String

    public nonisolated init(id: String, displayName: String) {
      self.id = id
      self.displayName = displayName
    }
  }

  /// Minimal domain-agnostic projection of a downloaded offline package needed for mask topology.
  public struct DownloadDescriptor: Sendable, Equatable {
    public let id: String
    public let layerID: String
    public let layerName: String
    public let boundsWKT: String
    public let customName: String?

    public nonisolated init(
      id: String,
      layerID: String,
      layerName: String,
      boundsWKT: String,
      customName: String? = nil
    ) {
      self.id = id
      self.layerID = layerID
      self.layerName = layerName
      self.boundsWKT = boundsWKT
      self.customName = customName
    }
  }

  /// Validated geographic label positioned at the centroid of a saved offline region.
  public struct RegionLabel: Sendable, Equatable {
    public let id: String
    public let name: String
    public let coordinate: CLLocationCoordinate2D

    public nonisolated init(id: String, name: String, coordinate: CLLocationCoordinate2D) {
      self.id = id
      self.name = name
      self.coordinate = coordinate
    }
  }

  /// Topological output for offline mask rendering.
  public struct MaskGeometry: Sendable, Equatable {
    /// Non-overlapping closed polygon rings for saved regions unioned with the active selection area.
    public let maskHoles: [[CLLocationCoordinate2D]]

    /// Closed rectangular rings for each matched saved offline package (used for dashed region outlines).
    public let savedOfflinePolygons: [[CLLocationCoordinate2D]]

    /// Validated non-empty display labels positioned at each saved package's geographic center.
    public let regionLabels: [RegionLabel]

    public nonisolated init(
      maskHoles: [[CLLocationCoordinate2D]],
      savedOfflinePolygons: [[CLLocationCoordinate2D]],
      regionLabels: [RegionLabel]
    ) {
      self.maskHoles = maskHoles
      self.savedOfflinePolygons = savedOfflinePolygons
      self.regionLabels = regionLabels
    }
  }

  /// Resolves the target chart layer identifier using precedence:
  /// explicit `activeLayerID` > active remote GeoGarage source > first available layer.
  public nonisolated static func resolveTargetLayer(
    activeLayerID: String?,
    currentChartSource: ChartSource?,
    availableLayers: [LayerDescriptor]
  ) -> String? {
    if let trimmed = activeLayerID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
      return trimmed
    }
    if case .remoteGeoGarage(_, let layerID) = currentChartSource {
      let trimmed = layerID.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }
    for layer in availableLayers {
      let trimmed = layer.id.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }
    return nil
  }

  /// Filters downloads matching `targetLayer`, parses their WKT bounding boxes, validates labels,
  /// and computes the topologically merged mask holes including `selectedBounds`.
  public nonisolated static func build(
    targetLayer: String?,
    availableLayers: [LayerDescriptor],
    selectedBounds: GeographicBoundingBox?,
    downloads: [DownloadDescriptor]
  ) -> MaskGeometry {
    let matchingDownloads = filterDownloads(
      downloads,
      targetLayer: targetLayer,
      availableLayers: availableLayers
    )

    var regionLabels: [RegionLabel] = []
    var savedBoxes: [GeographicBoundingBox] = []
    savedBoxes.reserveCapacity(matchingDownloads.count)
    regionLabels.reserveCapacity(matchingDownloads.count)

    for download in matchingDownloads {
      guard let box = GeographicBoundingBox(wkt: download.boundsWKT) else {
        continue
      }
      savedBoxes.append(box)

      // Strict validation: reject empty or whitespace-only names to prevent dummy/blank labels.
      let effectiveName: String?
      if let custom = download.customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
        effectiveName = custom
      } else {
        let layerNameTrimmed = download.layerName.trimmingCharacters(in: .whitespacesAndNewlines)
        effectiveName = layerNameTrimmed.isEmpty ? nil : layerNameTrimmed
      }

      if let validName = effectiveName {
        regionLabels.append(
          RegionLabel(
            id: download.id,
            name: validName,
            coordinate: box.center
          )
        )
      }
    }

    // Split anti-meridian boxes into valid [-180, 180] halves so neither fills nor dashed borders
    // stretch inverted across the globe at ±180°.
    let savedPolygons = savedBoxes.flatMap { $0.splitAtAntiMeridian() }.map(\.polygonCoordinates)

    var allBoxes = savedBoxes
    if let selectedBounds {
      allBoxes.append(selectedBounds)
    }
    let maskHoles = GeographicBoundingBox.mergeIntoNonIntersectingPolygons(allBoxes)

    return MaskGeometry(
      maskHoles: maskHoles,
      savedOfflinePolygons: savedPolygons,
      regionLabels: regionLabels
    )
  }

  private nonisolated static func filterDownloads(
    _ downloads: [DownloadDescriptor],
    targetLayer: String?,
    availableLayers: [LayerDescriptor]
  ) -> [DownloadDescriptor] {
    guard let trimmedTarget = targetLayer?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmedTarget.isEmpty else {
      return []
    }

    let targetLower = trimmedTarget.lowercased()
    var validTargetIdentifiers: Set<String> = [targetLower]

    if let matchingLayer = availableLayers.first(where: {
      $0.id.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == targetLower ||
      $0.displayName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == targetLower
    }) {
      let normalizedID = matchingLayer.id.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
      let normalizedName = matchingLayer.displayName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
      if !normalizedID.isEmpty {
        validTargetIdentifiers.insert(normalizedID)
      }
      if !normalizedName.isEmpty {
        validTargetIdentifiers.insert(normalizedName)
      }
    }

    return downloads.filter { download in
      let downloadLayerID = download.layerID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
      let downloadLayerName = download.layerName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

      // Strict equality only: substring matching made "layer1" match "layer10".
      return validTargetIdentifiers.contains(downloadLayerID) || validTargetIdentifiers.contains(downloadLayerName)
    }
  }
}

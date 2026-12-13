//
//  GeoGarageLayerRepositoryProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Service-scoped repository contract managing cached GeoGarage chart layers.
@MainActor
protocol GeoGarageLayerRepositoryProtocol: AnyObject, Sendable {
  var layers: [GeoGarageLayer] { get }
  func loadCachedLayers() async -> [GeoGarageLayer]
  func saveLayers(_ layers: [GeoGarageLayer]) async
  func clearCache() async
}

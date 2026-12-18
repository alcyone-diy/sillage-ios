//
//  GeoGarageDownloadRepositoryProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Service-scoped repository contract managing locally downloaded GeoGarage CAAS MBTiles packages.
protocol GeoGarageDownloadRepositoryProtocol: AnyObject, Sendable {
  @MainActor var downloads: [OfflineChartDownload] { get }
  @MainActor var downloadsDidChangeStream: AsyncStream<Void> { get }
  @MainActor func load() async
  @MainActor func save(_ download: OfflineChartDownload) async throws
  @MainActor func save(_ downloads: [OfflineChartDownload]) async throws
  @MainActor func delete(id: UUID) async throws
  @MainActor func delete(ids: [UUID]) async throws
  @MainActor func lastDownloadDate(for layerID: String) -> Date?
  @MainActor func fetchLastDownloadDate(for layerID: String) async throws -> Date?
}

extension GeoGarageDownloadRepositoryProtocol {
  @MainActor
  func save(_ downloads: [OfflineChartDownload]) async throws {
    for download in downloads {
      try await save(download)
    }
  }

  @MainActor
  func delete(ids: [UUID]) async throws {
    for id in ids {
      try await delete(id: id)
    }
  }
}

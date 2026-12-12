//
//  ChartStorageServiceProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Service-scoped DI port abstracting local `.mbtiles` file discovery, import, header validation,
/// and SQLite metadata extraction off the `@MainActor`.
public protocol ChartStorageServiceProtocol: Sendable {
  func importChart(from sourceURL: URL) async throws -> URL
  func discoverMBTiles() async throws -> [MBTileFile]
  nonisolated func observeMBTilesDirectory() -> AsyncStream<[MBTileFile]>
  func resolveSavedMBTilesURL(named fileName: String) async -> URL?
  func extractMetadata(from url: URL) async -> MBTilesMetadata
}

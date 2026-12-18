//
//  GeoGarageOfflineTileProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import os

/// High-throughput, concurrent provider for offline GeoGarage MBTiles packages.
///
/// **Concurrency Architecture**:
/// - Reading tiles (`tile(layerID:z:x:y:)`) is completely nonisolated and executed concurrently across threads
///   without actor queuing bottlenecks.
/// - Synchronization of active packages (`reloadDownloads`, `close`) is thread-safe using `OSAllocatedUnfairLock`
///   to atomically update readers mapping without blocking read operations.
final class GeoGarageOfflineTileProvider: GeoGarageOfflineTileProviderProtocol, @unchecked Sendable {

  /// Reconciliation item emitted when an opened package resolved to a different SQLCipher
  /// compatibility mode than currently persisted in the download repository.
  nonisolated struct CompatibilityReconciliation: Equatable, Sendable {
    let downloadID: UUID
    let requiresV3Compatibility: Bool
  }

  private struct ReaderCacheKey: Hashable, Sendable {
    let layerID: String
    let downloadID: UUID
    let fileURL: URL
    let md5: String
    let encryptionKey: String
  }

  private struct ReaderEntry: Sendable {
    let instanceID: UUID
    let cacheKey: ReaderCacheKey
    let reader: any SQLCipherMBTilesReaderProtocol

    init(
      instanceID: UUID = UUID(),
      cacheKey: ReaderCacheKey,
      reader: any SQLCipherMBTilesReaderProtocol
    ) {
      self.instanceID = instanceID
      self.cacheKey = cacheKey
      self.reader = reader
    }
  }

  private struct RegistryState: Sendable {
    var generation: UInt64 = 0
    var readersByLayer: [String: [ReaderEntry]] = [:]
  }

  typealias CompatibilityReconciliationHandler = @Sendable ([CompatibilityReconciliation]) async -> Void
  typealias ReaderFactory = @Sendable (URL, String, Bool) async throws -> any SQLCipherMBTilesReaderProtocol

  /// Lock-protected registry mapping `layerID` to active package readers alongside a monotonic
  /// generation counter so concurrent `reloadDownloads` / `close` calls never resurrect closed
  /// readers or close readers reused by a newer reload.
  private let registryLock = OSAllocatedUnfairLock<RegistryState>(initialState: RegistryState())

  /// Optional handler invoked once per reload with all packages whose resolved compatibility mode
  /// differs from their persisted metadata.
  private let onCompatibilityMismatch: CompatibilityReconciliationHandler?

  /// Factory for creating MBTiles readers (injectable for deterministic unit tests).
  private let readerFactory: ReaderFactory

  // MARK: - Initializer

  init(
    onCompatibilityMismatch: CompatibilityReconciliationHandler? = nil,
    readerFactory: @escaping ReaderFactory = { fileURL, encryptionKey, requiresV3Compatibility in
      try SQLCipherMBTilesReader(
        fileURL: fileURL,
        encryptionKey: encryptionKey,
        requiresV3Compatibility: requiresV3Compatibility
      )
    }
  ) {
    self.onCompatibilityMismatch = onCompatibilityMismatch
    self.readerFactory = readerFactory
  }

  // MARK: - Tile Retrieval (Concurrent & Non-blocking)

  @concurrent
  func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data? {
    guard !layerID.isEmpty, z >= 0, x >= 0, y >= 0 else { return nil }

    let normalizedKey = layerID.lowercased()

    // Fast atomic snapshot of active readers for this layer
    let entries = registryLock.withLock { state in
      state.readersByLayer[normalizedKey] ?? []
    }

    guard !entries.isEmpty else { return nil }

    // Search across readers, skipping only packages whose exact SQLite index excludes (z, x, y).
    // Fail-open whenever `tileBounds` is nil so no valid offline tile can ever be masked.
    for entry in entries {
      guard !Task.isCancelled else { return nil }
      if let bounds = entry.reader.tileBounds, !bounds.mayContain(z: z, x: x, y: y) {
        continue
      }
      if let tileData = await entry.reader.tile(z: z, x: x, y: y), !tileData.isEmpty {
        return tileData
      }
    }

    return nil
  }

  // MARK: - Download Synchronization

  @concurrent
  func reloadDownloads(
    _ downloads: [OfflineChartDownload],
    sharedSecret: String,
    customerID: String
  ) async {
    guard !Task.isCancelled else { return }

    guard !sharedSecret.isEmpty, !customerID.isEmpty else {
      Logger.caas.warning("Cannot reload offline tile readers: missing sharedSecret or customerID.")
      await close()
      return
    }

    let encryptionKey = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: sharedSecret, customerID: customerID)

    // Group downloads by normalized layerID
    var targetDownloadsByLayer: [String: [OfflineChartDownload]] = [:]
    for download in downloads {
      targetDownloadsByLayer[download.layerID.lowercased(), default: []].append(download)
    }

    // Invariant 1: increment `generation` atomically at entry alongside the snapshot so any
    // older in-flight reload is immediately invalidated and cannot close readers reused here.
    let (myGeneration, currentRegistry) = registryLock.withLock { state -> (UInt64, [String: [ReaderEntry]]) in
      state.generation &+= 1
      return (state.generation, state.readersByLayer)
    }

    let existingEntriesByKey: [ReaderCacheKey: ReaderEntry] = Dictionary(
      currentRegistry.values.flatMap { $0 }.map { ($0.cacheKey, $0) },
      uniquingKeysWith: { first, _ in first }
    )

    var newRegistry: [String: [ReaderEntry]] = [:]
    var keptKeys: Set<ReaderCacheKey> = []
    // Invariant 2: track newly opened readers separately so an aborted/superseded reload closes
    // only what it created and never closes reused readers owned by a newer generation.
    var newlyOpenedReaders: [any SQLCipherMBTilesReaderProtocol] = []
    var reconciliations: [CompatibilityReconciliation] = []
    var aborted = false

    outerLoop: for (layerID, layerDownloads) in targetDownloadsByLayer {
      var layerEntries: [ReaderEntry] = []

      for download in layerDownloads {
        let isSuperseded = Task.isCancelled || registryLock.withLock { $0.generation != myGeneration }
        if isSuperseded {
          aborted = true
          break outerLoop
        }

        guard let fileURL = download.resolvedFileURL(),
              FileManager.default.fileExists(atPath: fileURL.path) else {
          Logger.caas.warning("Offline chart file not found for download \(download.id.uuidString, privacy: .public)")
          continue
        }

        let cacheKey = ReaderCacheKey(
          layerID: layerID,
          downloadID: download.id,
          fileURL: fileURL,
          md5: download.md5,
          encryptionKey: encryptionKey
        )

        // Guard against duplicate keys in caller input so the same reader is never opened twice.
        guard !keptKeys.contains(cacheKey) else { continue }

        // Reuse existing reader if already opened for this layer, download ID, file URL, md5, and key
        if let existing = existingEntriesByKey[cacheKey] {
          layerEntries.append(existing)
          keptKeys.insert(cacheKey)
        } else {
          do {
            let reader = try await readerFactory(
              fileURL,
              encryptionKey,
              download.requiresV3Compatibility
            )
            newlyOpenedReaders.append(reader)
            layerEntries.append(ReaderEntry(cacheKey: cacheKey, reader: reader))
            keptKeys.insert(cacheKey)
            Logger.caas.info("Opened offline reader for layer \(layerID, privacy: .public) [\(download.layerName, privacy: .public)]")

            if reader.effectiveRequiresV3Compatibility != download.requiresV3Compatibility {
              let resolvedMode = reader.effectiveRequiresV3Compatibility
              Logger.caas.notice("Detected SQLCipher version mismatch for package \(download.id.uuidString, privacy: .public): persisted requiresV3=\(download.requiresV3Compatibility, privacy: .public), actual=\(resolvedMode, privacy: .public). Queued for reconciliation.")
              reconciliations.append(
                CompatibilityReconciliation(
                  downloadID: download.id,
                  requiresV3Compatibility: resolvedMode
                )
              )
            }
          } catch {
            Logger.caas.error("Failed to open SQLCipher reader for \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
          }
        }
      }

      if !layerEntries.isEmpty {
        newRegistry[layerID] = layerEntries
      }
    }

    if aborted {
      for reader in newlyOpenedReaders {
        await reader.close()
      }
      return
    }

    // Invariant 3: atomically verify generation/cancellation and compute stale readers from the
    // live `state.readersByLayer` at commit time (by `instanceID`) to guarantee zero leaks and
    // zero double-closes.
    let finalRegistry = newRegistry
    let newlyOpenedSnapshot = newlyOpenedReaders
    let commitResult = registryLock.withLock { state -> (committed: Bool, readersToClose: [any SQLCipherMBTilesReaderProtocol]) in
      guard !Task.isCancelled, state.generation == myGeneration else {
        return (false, newlyOpenedSnapshot)
      }

      let retainedInstanceIDs = Set(finalRegistry.values.flatMap { $0 }.map(\.instanceID))
      let staleReaders = state.readersByLayer.values
        .flatMap { $0 }
        .filter { !retainedInstanceIDs.contains($0.instanceID) }
        .map(\.reader)

      state.readersByLayer = finalRegistry
      return (true, staleReaders)
    }

    // Close decommissioned (or aborted newly opened) readers asynchronously
    for reader in commitResult.readersToClose {
      await reader.close()
    }

    guard commitResult.committed else { return }

    // Reconcile all compatibility mismatches in a single batched callback
    if let onCompatibilityMismatch, !reconciliations.isEmpty, !Task.isCancelled {
      await onCompatibilityMismatch(reconciliations)
    }

    Logger.caas.info("Reloaded offline tile provider with \(finalRegistry.values.reduce(0, { $0 + $1.count }), privacy: .public) active package reader(s).")
  }

  // MARK: - Teardown

  func close() async {
    let readers = registryLock.withLock { state -> [ReaderEntry] in
      state.generation &+= 1
      let all = state.readersByLayer.values.flatMap { $0 }
      state.readersByLayer = [:]
      return all
    }

    for entry in readers {
      await entry.reader.close()
    }

    Logger.caas.info("All offline tile readers closed.")
  }
}

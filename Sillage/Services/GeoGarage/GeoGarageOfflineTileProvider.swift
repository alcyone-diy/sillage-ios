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
import Synchronization

/// High-throughput, concurrent provider for offline GeoGarage MBTiles packages.
///
/// **Concurrency Architecture**:
/// - Reading tiles (`tile(layerID:z:x:y:)`) is completely nonisolated and executed concurrently across threads
///   without actor queuing bottlenecks.
/// - Package readers are opened **lazily** on the first tile request targeting their layer (`LazyReaderSlot`),
///   coalescing concurrent first-tile requests so SQLCipher PBKDF2 runs once per needed package and unused layers
///   consume zero launch time, file descriptors, or page-cache RAM.
/// - Synchronization of active packages (`reloadDownloads`, `close`) is thread-safe using `Mutex`
///   to atomically update the slot registry without blocking read operations.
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
    let zoomMax: Int
    let coverageBounds: GeographicBoundingBox?
  }

  /// Lazily opens and caches a single package reader on first tile access, coalescing concurrent
  /// callers so SQLCipher key derivation runs once and ensuring clean teardown on `close()`.
  private final class LazyReaderSlot: Sendable {
    private enum SlotState: Sendable {
      case unopened
      case opening(
        task: Task<Void, Never>?,
        waiters: [UUID: CheckedContinuation<(any SQLCipherMBTilesReaderProtocol)?, Never>]
      )
      case opened(any SQLCipherMBTilesReaderProtocol)
      case failed
      case closed
    }

    let instanceID: UUID
    let cacheKey: ReaderCacheKey
    let layerName: String
    let expectedRequiresV3Compatibility: Bool
    var zoomMax: Int { cacheKey.zoomMax }
    var coverageBounds: GeographicBoundingBox? { cacheKey.coverageBounds }

    private let readerFactory: ReaderFactory
    private let stateLock = Mutex<SlotState>(.unopened)

    init(
      instanceID: UUID = UUID(),
      cacheKey: ReaderCacheKey,
      layerName: String,
      expectedRequiresV3Compatibility: Bool,
      readerFactory: @escaping ReaderFactory
    ) {
      self.instanceID = instanceID
      self.cacheKey = cacheKey
      self.layerName = layerName
      self.expectedRequiresV3Compatibility = expectedRequiresV3Compatibility
      self.readerFactory = readerFactory
    }

    var openedReader: (any SQLCipherMBTilesReaderProtocol)? {
      stateLock.withLock { state in
        if case .opened(let reader) = state {
          return reader
        }
        return nil
      }
    }

    /// Returns `false` for terminal `.failed` / `.closed` slots so a subsequent `reloadDownloads`
    /// replaces failed slots and retries opening instead of leaving an offline package permanently dead.
    var isReusable: Bool {
      stateLock.withLock { state in
        switch state {
        case .unopened, .opening, .opened:
          return true
        case .failed, .closed:
          return false
        }
      }
    }

    func openIfNeeded(
      onCompatibilityMismatch: CompatibilityReconciliationHandler?
    ) async -> (any SQLCipherMBTilesReaderProtocol)? {
      let fastPath = stateLock.withLock { state -> (done: Bool, reader: (any SQLCipherMBTilesReaderProtocol)?) in
        switch state {
        case .opened(let reader):
          return (true, reader)
        case .failed, .closed:
          return (true, nil)
        case .unopened, .opening:
          return (false, nil)
        }
      }
      if fastPath.done {
        return fastPath.reader
      }
      guard !Task.isCancelled else { return nil }

      let waiterID = UUID()
      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          let decision = stateLock.withLock { state -> (resolved: Bool, reader: (any SQLCipherMBTilesReaderProtocol)?, startTask: Bool) in
            if Task.isCancelled {
              return (true, nil, false)
            }
            switch state {
            case .opened(let reader):
              return (true, reader, false)
            case .failed, .closed:
              return (true, nil, false)
            case .opening(let task, var waiters):
              waiters[waiterID] = continuation
              state = .opening(task: task, waiters: waiters)
              return (false, nil, false)
            case .unopened:
              state = .opening(task: nil, waiters: [waiterID: continuation])
              return (false, nil, true)
            }
          }

          if decision.resolved {
            continuation.resume(returning: decision.reader)
            return
          }

          if decision.startTask {
            startOpenTask(onCompatibilityMismatch: onCompatibilityMismatch)
          }
        }
      } onCancel: { [weak self] in
        self?.cancelWaiter(id: waiterID)
      }
    }

    private func startOpenTask(
      onCompatibilityMismatch: CompatibilityReconciliationHandler?
    ) {
      let stillNeedsTask = stateLock.withLock { state -> Bool in
        if case .opening(nil, _) = state { return true }
        return false
      }
      guard stillNeedsTask else { return }

      let fileURL = cacheKey.fileURL
      let encryptionKey = cacheKey.encryptionKey
      let expectedV3 = expectedRequiresV3Compatibility
      let factory = readerFactory

      // Detached so cancelling a single MapLibre tile request does not abort an open shared by
      // sibling requests; `close()` is the sole lifecycle event that cancels this task.
      let task = Task.detached(priority: .userInitiated) { [weak self] in
        do {
          let reader = try await factory(fileURL, encryptionKey, expectedV3)
          guard let self else {
            await reader.close()
            return
          }
          await self.finishOpen(
            reader: reader,
            onCompatibilityMismatch: onCompatibilityMismatch
          )
        } catch {
          Logger.caas.error("Failed to open SQLCipher reader for \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
          self?.failOpen()
        }
      }

      let shouldCancelTask = stateLock.withLock { state -> Bool in
        switch state {
        case .opening(nil, let waiters):
          state = .opening(task: task, waiters: waiters)
          return false
        case .closed:
          return true
        case .opening, .opened, .failed, .unopened:
          return false
        }
      }
      if shouldCancelTask {
        task.cancel()
      }
    }

    private func finishOpen(
      reader: any SQLCipherMBTilesReaderProtocol,
      onCompatibilityMismatch: CompatibilityReconciliationHandler?
    ) async {
      let outcome = stateLock.withLock { state -> (accepted: Bool, waiters: [CheckedContinuation<(any SQLCipherMBTilesReaderProtocol)?, Never>]) in
        guard case .opening(_, let waiters) = state else {
          return (false, [])
        }
        state = .opened(reader)
        return (true, Array(waiters.values))
      }

      guard outcome.accepted else {
        await reader.close()
        return
      }

      Logger.caas.info("Opened offline reader lazily for layer \(self.cacheKey.layerID, privacy: .public) [\(self.layerName, privacy: .public)]")

      // Resume waiting tile callers immediately once `.opened(reader)` is published so they are
      // never delayed by the `@MainActor` + GRDB write in `onCompatibilityMismatch`.
      for continuation in outcome.waiters {
        continuation.resume(returning: reader)
      }

      if reader.effectiveRequiresV3Compatibility != expectedRequiresV3Compatibility {
        let resolvedMode = reader.effectiveRequiresV3Compatibility
        Logger.caas.notice("Detected SQLCipher version mismatch for package \(self.cacheKey.downloadID.uuidString, privacy: .public): persisted requiresV3=\(self.expectedRequiresV3Compatibility, privacy: .public), actual=\(resolvedMode, privacy: .public). Queued for reconciliation.")
        let isStillOpen = stateLock.withLock { state -> Bool in
          if case .opened = state { return true }
          return false
        }
        if let onCompatibilityMismatch, isStillOpen {
          await onCompatibilityMismatch([
            CompatibilityReconciliation(
              downloadID: cacheKey.downloadID,
              requiresV3Compatibility: resolvedMode
            )
          ])
        }
      }
    }

    private func failOpen() {
      let waitersToResume = stateLock.withLock { state -> [CheckedContinuation<(any SQLCipherMBTilesReaderProtocol)?, Never>] in
        guard case .opening(_, let waiters) = state else {
          return []
        }
        state = .failed
        return Array(waiters.values)
      }
      for continuation in waitersToResume {
        continuation.resume(returning: nil)
      }
    }

    private func cancelWaiter(id: UUID) {
      let continuation = stateLock.withLock { state -> CheckedContinuation<(any SQLCipherMBTilesReaderProtocol)?, Never>? in
        guard case .opening(let task, var waiters) = state else {
          return nil
        }
        let removed = waiters.removeValue(forKey: id)
        state = .opening(task: task, waiters: waiters)
        return removed
      }
      continuation?.resume(returning: nil)
    }

    func close() async {
      let teardown = stateLock.withLock { state -> (
        reader: (any SQLCipherMBTilesReaderProtocol)?,
        task: Task<Void, Never>?,
        waiters: [CheckedContinuation<(any SQLCipherMBTilesReaderProtocol)?, Never>]
      ) in
        switch state {
        case .unopened, .failed, .closed:
          state = .closed
          return (nil, nil, [])
        case .opening(let task, let waiters):
          state = .closed
          return (nil, task, Array(waiters.values))
        case .opened(let reader):
          state = .closed
          return (reader, nil, [])
        }
      }

      for continuation in teardown.waiters {
        continuation.resume(returning: nil)
      }
      teardown.task?.cancel()
      if let reader = teardown.reader {
        await reader.close()
      }
    }
  }

  private struct RegistryState: Sendable {
    var generation: UInt64 = 0
    var slotsByLayer: [String: [LazyReaderSlot]] = [:]
    var isInitialSyncPending: Bool = false
    var initialSyncWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  }

  typealias CompatibilityReconciliationHandler = @Sendable ([CompatibilityReconciliation]) async -> Void
  typealias ReaderFactory = @Sendable (URL, String, Bool) async throws -> any SQLCipherMBTilesReaderProtocol
  typealias FileExistsChecker = @Sendable (URL) async -> Bool

  /// Lock-protected registry mapping `layerID` to lazy package reader slots alongside a monotonic
  /// generation counter and startup sync gate.
  private let registryLock = Mutex<RegistryState>(RegistryState())

  /// Optional handler invoked when an opened package's resolved compatibility mode
  /// differs from its persisted metadata.
  private let onCompatibilityMismatch: CompatibilityReconciliationHandler?

  /// Factory for creating MBTiles readers (injectable for deterministic unit tests).
  private let readerFactory: ReaderFactory

  /// Checks whether a package file exists on disk (injectable for deterministic reload-race tests).
  private let fileExists: FileExistsChecker

  // MARK: - Initializer

  init(
    onCompatibilityMismatch: CompatibilityReconciliationHandler? = nil,
    readerFactory: @escaping ReaderFactory = { fileURL, encryptionKey, requiresV3Compatibility in
      try SQLCipherMBTilesReader(
        fileURL: fileURL,
        encryptionKey: encryptionKey,
        requiresV3Compatibility: requiresV3Compatibility
      )
    },
    fileExists: @escaping FileExistsChecker = { FileManager.default.fileExists(atPath: $0.path) }
  ) {
    self.onCompatibilityMismatch = onCompatibilityMismatch
    self.readerFactory = readerFactory
    self.fileExists = fileExists
  }

  // MARK: - Startup Sync Gate

  /// Number of tile requests currently suspended on the startup sync gate; exposed for deterministic tests.
  var initialSyncWaiterCount: Int {
    registryLock.withLock { $0.initialSyncWaiters.count }
  }

  func beginInitialSync() {
    registryLock.withLock { state in
      state.isInitialSyncPending = true
    }
  }

  func completeInitialSync() {
    let waiters = registryLock.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.isInitialSyncPending = false
      guard !state.initialSyncWaiters.isEmpty else { return [] }
      let pending = Array(state.initialSyncWaiters.values)
      state.initialSyncWaiters.removeAll()
      return pending
    }
    for continuation in waiters {
      continuation.resume()
    }
  }

  private func awaitInitialSyncIfNeeded() async {
    let isPending = registryLock.withLock { $0.isInitialSyncPending }
    guard isPending else { return }

    let waiterID = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let shouldResumeImmediately = registryLock.withLock { state -> Bool in
          if Task.isCancelled || !state.isInitialSyncPending {
            return true
          }
          state.initialSyncWaiters[waiterID] = continuation
          return false
        }
        if shouldResumeImmediately {
          continuation.resume()
        }
      }
    } onCancel: { [weak self] in
      self?.cancelInitialSyncWaiter(id: waiterID)
    }
  }

  private func cancelInitialSyncWaiter(id: UUID) {
    let continuation = registryLock.withLock { state -> CheckedContinuation<Void, Never>? in
      state.initialSyncWaiters.removeValue(forKey: id)
    }
    continuation?.resume()
  }

  // MARK: - Tile Retrieval (Concurrent & Non-blocking)

  @concurrent
  func hasPackages(forLayerID layerID: String) async -> Bool {
    guard !layerID.isEmpty else { return false }

    await awaitInitialSyncIfNeeded()
    guard !Task.isCancelled else { return false }

    let normalizedKey = layerID.lowercased()
    let slots = registryLock.withLock { state in
      state.slotsByLayer[normalizedKey] ?? []
    }
    return slots.contains(where: \.isReusable)
  }

  @concurrent
  func coversTile(layerID: String, z: Int, x: Int, y: Int) async -> Bool {
    guard !layerID.isEmpty,
          let tileBounds = MBTilesCoordinateMath.tileBounds(zoom: z, x: x, y: y) else {
      return false
    }

    await awaitInitialSyncIfNeeded()
    guard !Task.isCancelled else { return false }

    let normalizedKey = layerID.lowercased()
    let slots = registryLock.withLock { state in
      state.slotsByLayer[normalizedKey] ?? []
    }
    return slots.contains { slot in
      slot.isReusable
        && slot.zoomMax >= z
        && (slot.coverageBounds?.contains(tileBounds) ?? false)
    }
  }

  @concurrent
  func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data? {
    guard !layerID.isEmpty, z >= 0, x >= 0, y >= 0 else { return nil }

    await awaitInitialSyncIfNeeded()
    guard !Task.isCancelled else { return nil }

    let normalizedKey = layerID.lowercased()

    // Fast atomic snapshot of registered package slots for this layer
    let slots = registryLock.withLock { state in
      state.slotsByLayer[normalizedKey] ?? []
    }

    guard !slots.isEmpty else { return nil }

    // Search across package slots, opening unopened readers lazily only for this active layer
    // and skipping any opened reader whose exact SQLite index excludes (z, x, y).
    // Fail-open whenever `tileBounds` is nil so no valid offline tile can ever be masked.
    for slot in slots {
      guard !Task.isCancelled else { return nil }

      let reader: any SQLCipherMBTilesReaderProtocol
      if let opened = slot.openedReader {
        reader = opened
      } else {
        guard let opened = await slot.openIfNeeded(onCompatibilityMismatch: onCompatibilityMismatch) else {
          continue
        }
        guard !Task.isCancelled else { return nil }
        reader = opened
      }

      if let bounds = reader.tileBounds, !bounds.mayContain(z: z, x: x, y: y) {
        continue
      }
      if let tileData = await reader.tile(z: z, x: x, y: y), !tileData.isEmpty {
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

    // Capture a monotonic generation before disk checks so any newer `reloadDownloads` or `close()`
    // supersedes this reload and prevents resurrecting stale or closed slots.
    let myGeneration = registryLock.withLock { state -> UInt64 in
      state.generation &+= 1
      return state.generation
    }

    // Resolve local file URLs and deduplicate descriptors outside the lock (no SQLCipher open yet).
    struct CandidateDescriptor {
      let layerID: String
      let cacheKey: ReaderCacheKey
      let layerName: String
      let requiresV3Compatibility: Bool
    }

    var descriptorsByLayer: [String: [CandidateDescriptor]] = [:]
    var seenKeys: Set<ReaderCacheKey> = []

    for download in downloads {
      let isSuperseded = Task.isCancelled || registryLock.withLock { $0.generation != myGeneration }
      guard !isSuperseded else { return }

      let layerID = download.layerID.lowercased()
      guard let fileURL = download.resolvedFileURL(),
            await fileExists(fileURL) else {
        Logger.caas.warning("Offline chart file not found for download \(download.id.uuidString, privacy: .public)")
        continue
      }

      let cacheKey = ReaderCacheKey(
        layerID: layerID,
        downloadID: download.id,
        fileURL: fileURL,
        md5: download.md5,
        encryptionKey: encryptionKey,
        zoomMax: download.zoomMax,
        coverageBounds: download.geographicBounds
      )
      guard seenKeys.insert(cacheKey).inserted else { continue }

      descriptorsByLayer[layerID, default: []].append(
        CandidateDescriptor(
          layerID: layerID,
          cacheKey: cacheKey,
          layerName: download.layerName,
          requiresV3Compatibility: download.requiresV3Compatibility
        )
      )
    }

    let descriptorsSnapshot = descriptorsByLayer
    let factory = self.readerFactory
    let swapResult = registryLock.withLock { state -> (
      committed: Bool,
      totalRegistered: Int,
      staleSlots: [LazyReaderSlot],
      syncWaiters: [CheckedContinuation<Void, Never>]
    ) in
      guard !Task.isCancelled, state.generation == myGeneration else {
        return (false, 0, [], [])
      }

      let existingByKey: [ReaderCacheKey: LazyReaderSlot] = Dictionary(
        state.slotsByLayer.values.flatMap { $0 }.map { ($0.cacheKey, $0) },
        uniquingKeysWith: { first, _ in first }
      )

      var newRegistry: [String: [LazyReaderSlot]] = [:]
      var retainedInstanceIDs: Set<UUID> = []
      var totalCount = 0

      for (layerID, descriptors) in descriptorsSnapshot {
        var layerSlots: [LazyReaderSlot] = []
        layerSlots.reserveCapacity(descriptors.count)

        for descriptor in descriptors {
          if let existing = existingByKey[descriptor.cacheKey], existing.isReusable {
            layerSlots.append(existing)
            retainedInstanceIDs.insert(existing.instanceID)
          } else {
            let slot = LazyReaderSlot(
              cacheKey: descriptor.cacheKey,
              layerName: descriptor.layerName,
              expectedRequiresV3Compatibility: descriptor.requiresV3Compatibility,
              readerFactory: factory
            )
            layerSlots.append(slot)
            retainedInstanceIDs.insert(slot.instanceID)
          }
        }

        if !layerSlots.isEmpty {
          newRegistry[layerID] = layerSlots
          totalCount += layerSlots.count
        }
      }

      let staleSlots = state.slotsByLayer.values
        .flatMap { $0 }
        .filter { !retainedInstanceIDs.contains($0.instanceID) }

      state.slotsByLayer = newRegistry
      state.isInitialSyncPending = false
      let syncWaiters = Array(state.initialSyncWaiters.values)
      state.initialSyncWaiters.removeAll()

      return (true, totalCount, staleSlots, syncWaiters)
    }

    for continuation in swapResult.syncWaiters {
      continuation.resume()
    }

    guard swapResult.committed else { return }

    // Close decommissioned slots asynchronously (no-op for slots that were never opened).
    for slot in swapResult.staleSlots {
      await slot.close()
    }

    Logger.caas.info("Registered \(swapResult.totalRegistered, privacy: .public) lazy offline package reader slot(s).")
  }

  // MARK: - Teardown

  func close() async {
    let teardown = registryLock.withLock { state -> (
      slots: [LazyReaderSlot],
      syncWaiters: [CheckedContinuation<Void, Never>]
    ) in
      state.generation &+= 1
      let all = state.slotsByLayer.values.flatMap { $0 }
      state.slotsByLayer = [:]
      state.isInitialSyncPending = false
      let syncWaiters = Array(state.initialSyncWaiters.values)
      state.initialSyncWaiters.removeAll()
      return (all, syncWaiters)
    }

    for continuation in teardown.syncWaiters {
      continuation.resume()
    }

    for slot in teardown.slots {
      await slot.close()
    }

    Logger.caas.info("All offline tile readers closed.")
  }
}

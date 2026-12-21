//
//  OfflineMapManager.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-08.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@preconcurrency import MapLibre
import OSLog
import Observation
import Synchronization


enum MapConstants {
  static let ambientCacheSize: UInt64 = 524_288_000
}

extension MLNOfflinePackState {
  fileprivate var debugDescription: String {
    switch self {
    case .unknown: return "unknown"
    case .inactive: return "inactive"
    case .active: return "active"
    case .complete: return "complete"
    case .invalid: return "invalid"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

@Observable
@MainActor
public final class OfflineMapManager: OfflineMapManagerProtocol, @unchecked Sendable {
  
  var isDownloading: Bool = false
  var isDownloadComplete: Bool = false
  var isClearingCache: Bool = false
  var downloadProgress: Double? = nil
  var downloadError: Error? = nil

  @ObservationIgnored
  private let progressContinuationsLock = Mutex<[UUID: AsyncStream<Double?>.Continuation]>([:])

  @ObservationIgnored
  var onGlobalProgressChanged: ((Double?) -> Void)?

  var downloadedRegions: [OfflineRegionInfo] = [] {
    didSet {
      notifyProgressObservers()
    }
  }
  var downloadResourcesPerSecond: Double = 0.0
  
  var totalDownloadedSize: Int64 {
    downloadedRegions.reduce(0) { $0 + Int64($1.sizeInBytes) }
  }
  
  var activeDownloadIndex: Int? {
    downloadedRegions.firstIndex(where: { !$0.isComplete })
  }
  
  var totalPendingDownloads: Int {
    downloadedRegions.filter { !$0.isComplete }.count
  }
  
  var globalDownloadProgress: Double? {
    let incomplete = downloadedRegions.filter { !$0.isComplete }
    let expected = incomplete.reduce(0) { $0 + $1.expectedResources }
    let completed = incomplete.reduce(0) { $0 + $1.completedResources }
    guard expected > 0 else { return nil }
    return Double(completed) / Double(expected)
  }

  func downloadProgressStream() -> AsyncStream<Double?> {
    let id = UUID()
    let initialProgress = self.globalDownloadProgress
    return AsyncStream { [weak self] continuation in
      continuation.yield(initialProgress)
      guard let self else {
        continuation.finish()
        return
      }
      self.progressContinuationsLock.withLock {
        $0[id] = continuation
      }
      continuation.onTermination = { [weak self] _ in
        self?.progressContinuationsLock.withLock {
          _ = $0.removeValue(forKey: id)
        }
      }
    }
  }

  private func notifyProgressObservers() {
    let currentProgress = globalDownloadProgress
    onGlobalProgressChanged?(currentProgress)
    let continuations = progressContinuationsLock.withLock { Array($0.values) }
    for cont in continuations {
      cont.yield(currentProgress)
    }
  }
  
  var totalEstimatedTimeRemaining: TimeInterval? {
    guard downloadResourcesPerSecond > 0 else { return nil }
    let incomplete = downloadedRegions.filter { !$0.isComplete }
    let expected = incomplete.reduce(0) { $0 + $1.expectedResources }
    let completed = incomplete.reduce(0) { $0 + $1.completedResources }
    if expected > completed {
      return Double(expected - completed) / downloadResourcesPerSecond
    }
    return nil
  }
  
  private var progressObservationTask: Task<Void, Never>?
  private var progressObservationID: UUID?
  private var errorObservationTask: Task<Void, Never>?
  private var errorObservationID: UUID?
  private var activePack: MLNOfflinePack?
  private var activeWorker: MBTilesDownloadWorker?
  private var activeWorkerTask: Task<Void, Never>?
  private var packsObservation: NSKeyValueObservation?
  private let bindsToMapLibreStorage: Bool
  private(set) var isStarted: Bool = false

  @ObservationIgnored
  private var globalProgressNotificationTask: Task<Void, Never>?

  /// Held while a download is active so iOS does not suspend the process
  /// when the user backgrounds the app.
  private var backgroundTaskToken: BackgroundTaskToken?

  /// Shared decoder — allocated once, reused on the `@MainActor` for all
  /// JSON decoding (`loadExistingPacks`, `updateRegionSize`, `tryAutoResumeIfNeeded`).
  private let contextDecoder = JSONDecoder()

  /// Per-pack decoded `OfflinePackContext` cache keyed by pack identity, validated against raw
  /// `pack.context` bytes to stay immune to ARC address reuse across pack deletions.
  @ObservationIgnored
  private var packContextCache: [ObjectIdentifier: (rawContext: Data, decoded: OfflinePackContext)] = [:]

  private func cachedContext(for pack: MLNOfflinePack) -> OfflinePackContext? {
    let key = ObjectIdentifier(pack)
    let rawContext = pack.context
    if let cached = packContextCache[key], cached.rawContext == rawContext {
      return cached.decoded
    }
    guard let decoded = try? contextDecoder.decode(OfflinePackContext.self, from: rawContext) else {
      return nil
    }
    packContextCache[key] = (rawContext: rawContext, decoded: decoded)
    return decoded
  }

  init(bindsToMapLibreStorage: Bool = true) {
    self.bindsToMapLibreStorage = bindsToMapLibreStorage
  }

  /// Starts MapLibre offline storage configuration, KVO pack observation, and background progress notifications.
  /// Deferred from `init()` so allocating `OfflineMapManager` (e.g. in `AppEnvironment.init()` or unit tests)
  /// remains strictly pure without waking MapLibre's SQLite database or spawning background tasks prematurely.
  func start() {
    guard !isStarted else { return }
    isStarted = true
    guard bindsToMapLibreStorage else { return }

    MLNOfflineStorage.shared.setMaximumAllowedMapboxTiles(UInt64.max)
    // Explicit `@Sendable` prevents Swift 6 from inferring `@MainActor` isolation on ObjC MapLibre
    // completion/KVO blocks (which would trigger a runtime executor crash if invoked off the main thread).
    MLNOfflineStorage.shared.setMaximumAmbientCacheSize(UInt(MapConstants.ambientCacheSize), withCompletionHandler: { @Sendable error in
      if let error = error {
        Logger.offline.error("Failed to set maximum ambient cache size: \(error.localizedDescription, privacy: .public)")
      } else {
        let sizeMB = MapConstants.ambientCacheSize / 1024 / 1024
        Logger.offline.info("Successfully set maximum ambient cache size to \(sizeMB, privacy: .public)MB")
      }
    })
    
    // MLNOfflineStorage loads the database asynchronously on launch.
    // packs is nil initially, so we must observe it via KVO to know when it's ready.
    packsObservation = MLNOfflineStorage.shared.observe(\.packs, options: [.initial, .new]) { @Sendable [weak self] _, _ in
      Task { @MainActor [weak self] in
        self?.loadExistingPacks()
      }
    }
    
    // Globally observe progress changes to update sizes of completed packs
    // when requestProgress() is called. High-frequency background notifications are throttled
    // off MainActor (`Task.detached`) before hopping back, and auto-resume is only evaluated when no download is active.
    let notificationTask = Task.detached(priority: .utility) { [weak self] in
      var lastNotificationDate = Date.distantPast

      for await notification in NotificationCenter.default.notifications(named: NSNotification.Name.MLNOfflinePackProgressChanged) {
        guard !Task.isCancelled else { break }
        guard self != nil else { break }
        guard let pack = notification.object as? MLNOfflinePack else { continue }

        let now = Date()
        // Read pack state from MapLibre's immutable notification `userInfo` rather than accessing
        // ObjC `MLNOfflinePack` properties off `@MainActor`. Fall back to `true` if absent so
        // completion notifications are never dropped.
        let stateRaw = (notification.userInfo?[MLNOfflinePackUserInfoKey.state] as? NSNumber)?.intValue
        let isComplete: Bool
        if let stateRaw, let packState = MLNOfflinePackState(rawValue: stateRaw) {
          isComplete = packState == .complete
        } else {
          isComplete = true
        }
        // Throttle high-frequency progress notifications off MainActor before hopping back.
        guard isComplete || now.timeIntervalSince(lastNotificationDate) >= 0.5 else { continue }
        lastNotificationDate = now

        await MainActor.run { [weak self] in
          guard let self else { return }
          self.updateRegionSize(for: pack)
          if !self.isDownloading && self.activePack == nil {
            self.tryAutoResumeIfNeeded()
          }
        }
      }
    }

    globalProgressNotificationTask?.cancel()
    globalProgressNotificationTask = notificationTask
  }

  isolated deinit {
    // NSKeyValueObservation (`packsObservation`) invalidates itself automatically on ARC deallocation.
    globalProgressNotificationTask?.cancel()
    progressObservationTask?.cancel()
    errorObservationTask?.cancel()
    activeWorkerTask?.cancel()
    let continuations = progressContinuationsLock.withLock { state -> [AsyncStream<Double?>.Continuation] in
      let all = Array(state.values)
      state.removeAll()
      return all
    }
    for continuation in continuations {
      continuation.finish()
    }
  }
  
  @MainActor func loadExistingPacks() {
    guard let packs = MLNOfflineStorage.shared.packs else { return }
    let activePackIDs = Set(packs.map(ObjectIdentifier.init))
    packContextCache = packContextCache.filter { activePackIDs.contains($0.key) }

    var regions: [OfflineRegionInfo] = []
    var nextPackToResume: (pack: MLNOfflinePack, context: OfflinePackContext)? = nil

    for pack in packs {
      if let context = cachedContext(for: pack) {
        let size = pack.progress.countOfBytesCompleted
        let expected = pack.progress.countOfResourcesExpected
        let completed = pack.progress.countOfResourcesCompleted
        let state = pack.state
        let isComplete = state == .complete || (expected > 0 && completed >= expected)
        let progress = (!isComplete && expected > 0) ? Double(completed) / Double(expected) : nil

        regions.append(OfflineRegionInfo(id: context.id, name: context.regionName, sizeInBytes: size, isComplete: isComplete, progress: progress, expectedResources: expected, completedResources: completed, estimatedTimeRemaining: nil))

        if !isComplete {
          // Force MapLibre to recalculate the size from the database only for incomplete packs
          pack.requestProgress()

          if state != .unknown {
            // State is already known — evaluate immediately.
            let isVerifiablyIncomplete = (expected > 0 && completed < expected)
            let isResumable = isVerifiablyIncomplete || state == .inactive || state == .invalid
            if isResumable && nextPackToResume == nil {
              nextPackToResume = (pack, context)
            }
          }
        }
      } else {
        Logger.offline.error("loadExistingPacks: failed to decode OfflinePackContext")
      }
    }
    self.downloadedRegions = regions

    // Auto-resume the next pack in the queue if none is currently active
    if self.activePack == nil, let next = nextPackToResume {
      let expected = next.pack.progress.countOfResourcesExpected
      let completed = next.pack.progress.countOfResourcesCompleted
      let initialProgress = (expected > 0) ? Double(completed) / Double(expected) : nil

      Logger.offline.info("Auto-resuming pack from queue: \(next.context.regionName, privacy: .public)")
      self.activePack = next.pack
      self.isDownloading = true
      self.isDownloadComplete = false
      self.downloadProgress = initialProgress
      self.updateBackgroundTaskState()
      self.downloadResourcesPerSecond = 0.0
      self.startObservingProgress()
      next.pack.resume()
    }
  }
  
  /// Resumes the first incomplete pack if no download is active.
  /// Evaluated whenever MapLibre resolves pack states from its async DB load
  /// or when an active pack finishes downloading.
  @MainActor
  private func tryAutoResumeIfNeeded() {
    guard activePack == nil, !isDownloading else { return }
    guard let packs = MLNOfflineStorage.shared.packs else { return }

    for pack in packs {
      let expected = pack.progress.countOfResourcesExpected
      let completed = pack.progress.countOfResourcesCompleted
      let state = pack.state
      let isComplete = state == .complete || (expected > 0 && completed >= expected)
      guard !isComplete else { continue }

      let isVerifiablyIncomplete = (expected > 0 && completed < expected)
      let isResumable = isVerifiablyIncomplete || state == .inactive || state == .invalid
      guard isResumable else { continue }

      // Defer JSON decoding until the pack is verifiably resumable and selected
      guard let context = cachedContext(for: pack) else { continue }

      Logger.offline.info("Auto-resuming pack from queue: \(context.regionName, privacy: .public)")
      self.activePack = pack
      self.isDownloading = true
      self.isDownloadComplete = false
      self.downloadProgress = (expected > 0) ? Double(completed) / Double(expected) : nil
      self.updateBackgroundTaskState()
      self.downloadResourcesPerSecond = 0.0
      self.startObservingProgress()
      pack.resume()
      return
    }
  }
  
  private func updateRegionSize(for pack: MLNOfflinePack) {
    guard let context = cachedContext(for: pack),
          let index = downloadedRegions.firstIndex(where: { $0.id == context.id }) else { return }

    let newSize = pack.progress.countOfBytesCompleted
    let expected = pack.progress.countOfResourcesExpected
    let completed = pack.progress.countOfResourcesCompleted
    let isComplete = pack.state == .complete || (expected > 0 && completed >= expected)
    let progress = (!isComplete && expected > 0) ? Double(completed) / Double(expected) : nil

    let newRegion = OfflineRegionInfo(id: context.id, name: context.regionName, sizeInBytes: newSize, isComplete: isComplete, progress: progress, expectedResources: expected, completedResources: completed, estimatedTimeRemaining: downloadedRegions[index].estimatedTimeRemaining)

    if downloadedRegions[index] != newRegion {
      downloadedRegions[index] = newRegion
    }
  }
  
  @MainActor
  func deletePack(id: String) async throws {
    guard let packs = MLNOfflineStorage.shared.packs else {
      throw OfflineMapManagerError.packNotFound(id: id)
    }

    var packToRemove: MLNOfflinePack? = nil
    for pack in packs {
      if let context = cachedContext(for: pack),
         context.id == id {
        packToRemove = pack
        break
      }
    }

    guard let pack = packToRemove else {
      throw OfflineMapManagerError.packNotFound(id: id)
    }

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      MLNOfflineStorage.shared.removePack(pack) { @Sendable error in
        if let error = error {
          continuation.resume(throwing: OfflineMapManagerError.sdkError(error))
        } else {
          continuation.resume()
        }
      }
    }

    packContextCache.removeValue(forKey: ObjectIdentifier(pack))
    loadExistingPacks()
  }
  
  func deleteAllPacks() async throws {
    guard let packs = MLNOfflineStorage.shared.packs, !packs.isEmpty else {
      self.downloadedRegions = []
      try? await self.clearAmbientCache()
      return
    }
    var encounteredError: Error?
    
    for pack in packs {
      do {
        let _: Void = try await withTimeoutContinuation(timeoutSeconds: 2.0) { resume in
          MLNOfflineStorage.shared.removePack(pack) { @Sendable error in
            if let error = error {
              resume(.failure(error))
            } else {
              resume(.success(()))
            }
          }
        }
      } catch {
        Logger.offline.error("Failed to remove an offline pack during mass deletion: \(error.localizedDescription, privacy: .public)")
        if encounteredError == nil {
          encounteredError = error
        }
      }
    }
    
    if let error = encounteredError {
      self.loadExistingPacks()
      throw error
    } else {
      self.packContextCache.removeAll()
      self.downloadedRegions = []
    }
  }
  
  func downloadRegion(bounds: GeographicBoundingBox, styleURL: URL, regionName: String) {
    Logger.offline.info("downloadRegion requested for '\(regionName, privacy: .public)' (SW: \(bounds.southWest.latitude, privacy: .public),\(bounds.southWest.longitude, privacy: .public) NE: \(bounds.northEast.latitude, privacy: .public),\(bounds.northEast.longitude, privacy: .public)), styleURL: '\(styleURL.absoluteString, privacy: .public)'")
    isDownloading = true
    downloadError = nil
    
    let coordinateBounds = MLNCoordinateBounds(sw: bounds.southWest, ne: bounds.northEast)
    let region = MLNTilePyramidOfflineRegion(styleURL: styleURL, bounds: coordinateBounds, fromZoomLevel: AppConstants.Cartography.Zoom.offlineMinimum, toZoomLevel: AppConstants.Cartography.Zoom.offlineMaximum)
    
    let context = OfflinePackContext(id: UUID().uuidString, regionName: regionName)
    guard let contextData = try? JSONEncoder().encode(context) else {
      Logger.offline.error("Failed to encode offline region context for '\(regionName, privacy: .public)'")
      isDownloading = false
      downloadError = OfflineMapManagerError.encodingFailed
      return
    }
    
    Task { @MainActor [weak self] in
      do {
        let pack = try await MLNOfflineStorage.shared.addPack(for: region, withContext: contextData)
        self?.handlePackAdded(pack, regionName: regionName)
      } catch {
        Logger.offline.error("Failed to add offline pack for '\(regionName, privacy: .public)': \(error.localizedDescription, privacy: .public)")
        self?.isDownloading = false
        self?.downloadError = error
      }
    }
  }
  
  private func handlePackAdded(_ pack: MLNOfflinePack, regionName: String) {
    Logger.offline.info("Successfully added offline pack for region: \(regionName, privacy: .public), state: \(pack.state.debugDescription, privacy: .public)")
    
    if self.activePack != nil {
      Logger.offline.info("A download is already active, adding '\(regionName, privacy: .public)' to queue.")
      self.loadExistingPacks()
      return
    }
    
    self.activePack = pack
    self.isDownloadComplete = false
    self.downloadError = nil
    self.downloadResourcesPerSecond = 0.0
    self.updateBackgroundTaskState()
    Logger.offline.info("Resuming newly added pack: \(regionName, privacy: .public)")
    pack.resume()
    
    self.startObservingProgress()
  }
  
  func downloadOpenSeaMapRegion(
    bounds: GeographicBoundingBox,
    regionName: String,
    maxZoom: Int,
    replacingRegionID: String? = nil
  ) {
    Logger.offline.info("downloadOpenSeaMapRegion requested for '\(regionName, privacy: .public)' (SW: \(bounds.southWest.latitude, privacy: .public),\(bounds.southWest.longitude, privacy: .public) NE: \(bounds.northEast.latitude, privacy: .public),\(bounds.northEast.longitude, privacy: .public)), maxZoom: \(maxZoom, privacy: .public)")

    let cappedMaxZoom = min(maxZoom, 15)
    let minZoom = 0

    let sanitizedName = regionName
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
      .joined(separator: "_")
    let fileName = sanitizedName.isEmpty ? "openseamap_\(UUID().uuidString.prefix(8))" : "\(sanitizedName)_\(UUID().uuidString.prefix(8))"

    let worker = MBTilesDownloadWorker()
    self.activeWorker = worker
    self.isDownloading = true
    self.isDownloadComplete = false
    self.downloadProgress = 0.0
    self.downloadError = nil
    self.updateBackgroundTaskState()

    let pipeline = OpenSeaMapRasterFetchPipeline()

    // Why `Task.detached`: `OfflineMapManager` is `@MainActor`, so an inherited `Task` would run
    // directory preparation, replacement deletions, and `moveItem` on the main thread.
    self.activeWorkerTask = Task.detached(priority: .userInitiated) { [weak self, worker, pipeline] in
      defer {
        pipeline.finishAndInvalidateSession()
      }
      do {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
          throw OfflineMapManagerError.unknown
        }

        let chartsDirectory: URL
        do {
          chartsDirectory = try ChartStorageLocations.prepareChartsDirectory(in: documentsURL, fileManager: fileManager)
        } catch {
          Logger.offline.error("Failed to prepare Charts directory: \(error.localizedDescription, privacy: .public)")
          throw OfflineMapManagerError.unknown
        }

        let destinationURL = chartsDirectory.appendingPathComponent("\(fileName).mbtiles")
        let tempURL = chartsDirectory.appendingPathComponent(".\(UUID().uuidString).mbtiles.tmp")

        try await worker.executeDownload(
          bounds: bounds,
          minZoom: minZoom,
          maxZoom: cappedMaxZoom,
          destinationURL: tempURL,
          regionName: regionName,
          pipeline: pipeline
        ) { [weak self] progress in
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloadProgress = progress.percentage
            self.notifyProgressObservers()
          }
        }

        // 1. Remove replaced OpenSeaMap region only after the new MBTiles download succeeds
        if let replacingRegionID, replacingRegionID != destinationURL.lastPathComponent {
          let candidateNames = replacingRegionID.hasSuffix(".mbtiles")
            ? [replacingRegionID]
            : [replacingRegionID, "\(replacingRegionID).mbtiles"]
          for candidate in candidateNames {
            let oldURL = chartsDirectory.appendingPathComponent(candidate)
            for path in [oldURL.path, oldURL.path + "-wal", oldURL.path + "-shm"]
            where fileManager.fileExists(atPath: path) {
              try? fileManager.removeItem(atPath: path)
            }
          }
        }

        // 2. Atomically promote the hidden temporary MBTiles file to its final destination
        if fileManager.fileExists(atPath: destinationURL.path) {
          try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.moveItem(at: tempURL, to: destinationURL)
        for sidecar in [tempURL.path + "-wal", tempURL.path + "-shm"]
        where fileManager.fileExists(atPath: sidecar) {
          try? fileManager.removeItem(atPath: sidecar)
        }

        // Single safe file size inspection on download completion
        var finalSizeInBytes: UInt64 = 0
        if let attrs = try? fileManager.attributesOfItem(atPath: destinationURL.path),
           let fileSize = attrs[.size] as? NSNumber {
          finalSizeInBytes = fileSize.uint64Value
        }

        await MainActor.run { [weak self] in
          guard let self else { return }
          self.isDownloading = false
          self.isDownloadComplete = true
          self.activeWorker = nil
          self.activeWorkerTask = nil
          self.updateBackgroundTaskState()

          if let replacingRegionID {
            self.downloadedRegions.removeAll { $0.id == replacingRegionID }
          }

          let info = OfflineRegionInfo(
            id: destinationURL.lastPathComponent,
            name: regionName,
            sizeInBytes: finalSizeInBytes,
            isComplete: true,
            progress: 1.0,
            expectedResources: 0,
            completedResources: 0,
            estimatedTimeRemaining: nil
          )
          self.downloadedRegions.append(info)
        }
      } catch {
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.isDownloading = false
          self.isDownloadComplete = false
          self.downloadError = error
          self.activeWorker = nil
          self.activeWorkerTask = nil
          self.updateBackgroundTaskState()
          Logger.offline.error("MBTiles download failed: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }

  func cancelDownload() {
    Logger.offline.info("cancelDownload requested")
    progressObservationTask?.cancel()
    errorObservationTask?.cancel()
    progressObservationTask = nil
    errorObservationTask = nil

    activeWorkerTask?.cancel()
    activeWorkerTask = nil
    if let worker = activeWorker {
      Task {
        await worker.cancel()
      }
      activeWorker = nil
    }

    if let pack = activePack {
      Logger.offline.info("Suspending and removing active pack on cancellation")
      pack.suspend()
      packContextCache.removeValue(forKey: ObjectIdentifier(pack))

      isDownloading = false
      isDownloadComplete = false
      activePack = nil
      downloadProgress = nil
      downloadResourcesPerSecond = 0.0
      self.updateBackgroundTaskState()

      MLNOfflineStorage.shared.removePack(pack) { @Sendable [weak self] error in
        Task { @MainActor [weak self] in
          if let error = error {
            Logger.offline.error("Failed to remove offline pack: \(error.localizedDescription, privacy: .public)")
          }
          self?.loadExistingPacks()
        }
      }
    } else {
      isDownloading = false
      isDownloadComplete = false
      activePack = nil
      downloadProgress = nil
      downloadResourcesPerSecond = 0.0
      self.updateBackgroundTaskState()
      self.loadExistingPacks()
    }
  }

  func reset() {
    isDownloadComplete = false
    downloadError = nil
    downloadProgress = nil
  }

  private func updateBackgroundTaskState() {
    let isActive = (self.activePack != nil || self.activeWorker != nil)
    if isActive {
      if backgroundTaskToken == nil {
        backgroundTaskToken = BackgroundTaskRunner.acquireToken(name: "OfflineMapDownload")
      }
    } else {
      backgroundTaskToken?.invalidate()
      backgroundTaskToken = nil
    }
  }
  
  private func startObservingProgress() {
    progressObservationTask?.cancel()
    errorObservationTask?.cancel()

    let errorTaskID = UUID()
    errorObservationID = errorTaskID
    errorObservationTask = Task { [weak self] in
      for await notification in NotificationCenter.default.notifications(named: NSNotification.Name.MLNOfflinePackError) {
        guard !Task.isCancelled else { break }
        guard let self = self else { break }
        
        guard let pack = notification.object as? MLNOfflinePack,
              pack == self.activePack,
              self.activePack != nil else { continue }
        
        let error = notification.userInfo?[MLNOfflinePackUserInfoKey.error] as? Error
        Logger.offline.error("Offline pack error notification received: \(error?.localizedDescription ?? "unknown", privacy: .public)")
        pack.suspend()
        self.handlePackError(error)
        break
      }
      self?.clearErrorTask(id: errorTaskID)
    }

    let progressTaskID = UUID()
    progressObservationID = progressTaskID
    progressObservationTask = Task { @MainActor [weak self] in
      var lastProgress: Double = 0.0
      var lastDate = Date()
      var lastCompletedResources: UInt64? = nil
      
      for await notification in NotificationCenter.default.notifications(named: NSNotification.Name.MLNOfflinePackProgressChanged) {
        guard !Task.isCancelled else { break }
        
        guard let self = self else { break }
        
        guard let pack = notification.object as? MLNOfflinePack,
              pack == self.activePack,
              self.activePack != nil else {
          continue
        }
        
        if pack.state == .invalid {
          Logger.offline.error("Offline pack download invalidated due to network error.")
          pack.suspend()
          self.handlePackInvalid()
          break
        }
        
        if pack.state == .complete {
          Logger.offline.info("Offline pack download completed")
          self.handlePackComplete()
          break
        }
        
        let progress = pack.progress
        let expected = Double(progress.countOfResourcesExpected)
        let completedUInt = progress.countOfResourcesCompleted
        guard expected > 0 else { continue }
        
        if lastCompletedResources == nil {
          lastCompletedResources = completedUInt
          lastDate = Date()
        } else {
          let now = Date()
          let timeDelta = now.timeIntervalSince(lastDate)
          if timeDelta >= 1.0 {
            if let lastCompleted = lastCompletedResources {
              let delta = Double(completedUInt) - Double(lastCompleted)
              if delta >= 0 {
                let rps = delta / timeDelta
                if self.downloadResourcesPerSecond == 0 {
                  self.downloadResourcesPerSecond = rps
                } else {
                  self.downloadResourcesPerSecond = self.downloadResourcesPerSecond * 0.8 + rps * 0.2
                }
                self.recalculateETAs()
              }
            }
            lastCompletedResources = completedUInt
            lastDate = now
          }
        }
        
        let completed = Double(completedUInt)
        let currentProgress = completed / expected
        
        if currentProgress - lastProgress >= 0.01 {
          lastProgress = currentProgress
          self.updateProgress(currentProgress)
        }
      }
      
      self?.clearProgressTask(id: progressTaskID)
    }
  }
  
  private func handlePackError(_ error: Error?) {
    self.isDownloading = false
    self.downloadError = error ?? OfflineMapManagerError.unknown
    self.activePack = nil
    self.updateBackgroundTaskState()
    self.progressObservationTask?.cancel()
  }
  
  private func handlePackInvalid() {
    self.isDownloading = false
    self.downloadError = OfflineMapManagerError.downloadInterrupted
    self.activePack = nil
    self.updateBackgroundTaskState()
    self.errorObservationTask?.cancel()
  }
  
  private func handlePackComplete() {
    self.downloadProgress = 1.0
    self.isDownloadComplete = true
    self.activePack = nil
    self.errorObservationTask?.cancel()
    
    // This will automatically pick up the next pack in the queue if one exists
    self.loadExistingPacks()
    
    if self.activePack == nil {
      self.isDownloading = false
    }
    self.updateBackgroundTaskState()
  }
  
  private func updateProgress(_ currentProgress: Double) {
    self.downloadProgress = currentProgress
  }
  
  private func recalculateETAs() {
    guard downloadResourcesPerSecond > 0 else { return }
    
    var updatedRegions = downloadedRegions
    
    for i in 0..<updatedRegions.count {
      let region = updatedRegions[i]
      if region.isComplete {
        continue
      }
      
      let expected = region.expectedResources
      let completed = region.completedResources
      
      if expected > completed {
        let remaining = expected - completed
        let eta = Double(remaining) / downloadResourcesPerSecond
        updatedRegions[i] = OfflineRegionInfo(
          id: region.id,
          name: region.name,
          sizeInBytes: region.sizeInBytes,
          isComplete: region.isComplete,
          progress: region.progress,
          expectedResources: region.expectedResources,
          completedResources: region.completedResources,
          estimatedTimeRemaining: eta
        )
      }
    }
    self.downloadedRegions = updatedRegions
  }
  
  private func clearErrorTask(id: UUID) {
    guard errorObservationID == id else { return }
    self.errorObservationTask = nil
    self.errorObservationID = nil
  }
  
  private func clearProgressTask(id: UUID) {
    guard progressObservationID == id else { return }
    self.progressObservationTask = nil
    self.progressObservationID = nil
  }
  
  @MainActor
  func clearAmbientCache() async throws {
    guard !isClearingCache else { return }
    isClearingCache = true
    defer { isClearingCache = false }
    
    do {
      let _: Void = try await withTimeoutContinuation(timeoutSeconds: 2.0) { resume in
        MLNOfflineStorage.shared.clearAmbientCache { @Sendable error in
          if let error = error {
            resume(.failure(error))
          } else {
            resume(.success(()))
          }
        }
      }
      Logger.offline.info("Ambient cache cleared successfully.")
    } catch {
      Logger.offline.error("Failed to clear ambient cache: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }
}

/// A robust wrapper for `CheckedContinuation` specifically designed to mitigate a known flaw
/// in the MapLibre SDK where completion handlers are occasionally dropped silently.
/// 
/// MapLibre's C++ core can sometimes destroy a block without executing it (e.g., when the ambient 
/// cache is corrupted). If a Swift continuation is captured in that block and dropped, it triggers 
/// a fatal `SIGABRT` (leaked continuation crash).
///
/// **Why an `actor`?**
/// We use a Swift 6 `actor` (`ContinuationManager`) instead of a lock (`OSAllocatedUnfairLock`) 
/// to manage the continuation. When a lock (which is a struct) is captured in an escaping closure 
/// that goes into MapLibre's C++ boundary, Swift creates a copy of the struct. If the Swift task 
/// environment is abruptly cancelled or torn down while C++ still holds that closure, it can cause 
/// memory corruption (`EXC_BAD_ACCESS`). An `actor` provides native, safe memory isolation 
/// without struct copying, completely eliminating this class of crashes.
private actor ContinuationManager<T: Sendable> {
  private var continuation: CheckedContinuation<T, Error>?
  
  init(_ continuation: CheckedContinuation<T, Error>) {
    self.continuation = continuation
  }
  
  func resume(with result: Result<T, Error>) {
    if let cont = continuation {
      cont.resume(with: result)
      continuation = nil
    }
  }
}

private func withTimeoutContinuation<T: Sendable>(
  timeoutSeconds: TimeInterval,
  operation: @escaping @Sendable (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
) async throws -> T {
  try await withCheckedThrowingContinuation { continuation in
    let manager = ContinuationManager(continuation)

    let timeoutTask = Task {
      try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
      guard !Task.isCancelled else { return }
      Logger.offline.error("MapLibre C++ callback timed out after \(timeoutSeconds, privacy: .public) seconds. Forcing continuation resumption.")
      await manager.resume(with: .failure(NSError(
        domain: "OfflineMapManager",
        code: -998,
        userInfo: [NSLocalizedDescriptionKey: "MapLibre operation timed out without calling the completion handler."]
      )))
    }

    let resume: @Sendable (Result<T, Error>) -> Void = { result in
      timeoutTask.cancel()
      Task {
        await manager.resume(with: result)
      }
    }

    operation(resume)
  }
}

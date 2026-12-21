//
//  ChartStorageService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import Synchronization

public enum ChartStorageError: Error, LocalizedError, Sendable {
  case documentsDirectoryNotFound
  case securityAccessFailed
  case copyFailed(String)

  public var errorDescription: String? {
    switch self {
    case .documentsDirectoryNotFound:
      return String(localized: "Documents directory not found.")
    case .securityAccessFailed:
      return String(localized: "Failed to access the file securely.")
    case .copyFailed(let message):
      return String(localized: "Failed to copy the file: \(message)")
    }
  }
}

public actor ChartStorageService: ChartStorageServiceProtocol {
  private static let unencryptedSQLiteMagicHeader = Data("SQLite format 3\0".utf8)

  private struct HeaderValidationKey: Hashable, Sendable {
    let filename: String
    let fileSize: Int
    let modificationDate: Date
  }

  private struct DirectoryObserverState: @unchecked Sendable {
    var isTerminated = false
    var setupTask: Task<Void, Never>?
    var debounceTask: (id: UUID, task: Task<Void, Never>)?
    var dispatchSource: (any DispatchSourceFileSystemObject)?
    var hasEmittedDebouncedUpdate = false
  }

  private final class DirectoryObserverStateBox: Sendable {
    let lock = Mutex(DirectoryObserverState())
  }

  private let documentsDirectoryOverride: URL?
  private let debounceInterval: Duration
  private var headerValidationCache: [HeaderValidationKey: Bool] = [:]
  private let activeObserverFinishers = Mutex<[UUID: @Sendable () -> Void]>([:])

  var cachedHeaderValidationCount: Int {
    headerValidationCache.count
  }

  public init(
    documentsDirectory: URL? = nil,
    debounceInterval: Duration = .milliseconds(200)
  ) {
    self.documentsDirectoryOverride = documentsDirectory
    self.debounceInterval = debounceInterval
  }

  deinit {
    let finishers = activeObserverFinishers.withLock { map -> [@Sendable () -> Void] in
      let all = Array(map.values)
      map.removeAll()
      return all
    }
    for finish in finishers {
      finish()
    }
  }

  private nonisolated func resolveDocumentsDirectory(fileManager: FileManager = .default) -> URL? {
    documentsDirectoryOverride ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
  }

  private func resolveChartsDirectory(fileManager: FileManager = .default) throws -> (documents: URL, charts: URL) {
    guard let documentsDirectory = resolveDocumentsDirectory(fileManager: fileManager) else {
      throw ChartStorageError.documentsDirectoryNotFound
    }
    let chartsDirectory = try ChartStorageLocations.prepareChartsDirectory(in: documentsDirectory, fileManager: fileManager)
    return (documentsDirectory, chartsDirectory)
  }

  /// Imports an external `.mbtiles` file into `Documents/Charts/` by copying it safely.
  public func importChart(from sourceURL: URL) throws -> URL {
    let fileManager = FileManager.default
    let isSecurityScoped = sourceURL.startAccessingSecurityScopedResource()
    defer {
      if isSecurityScoped {
        sourceURL.stopAccessingSecurityScopedResource()
      }
    }

    // Security-scoped access is optional for local sandbox URLs, required for external file providers.
    if !isSecurityScoped && !fileManager.isReadableFile(atPath: sourceURL.path) {
      throw ChartStorageError.securityAccessFailed
    }

    let (_, chartsDirectory) = try resolveChartsDirectory(fileManager: fileManager)
    let destinationURL = ChartStorageLocations.uniqueDestinationURL(for: sourceURL, in: chartsDirectory, fileManager: fileManager)
    let tempURL = chartsDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")

    do {
      try fileManager.copyItem(at: sourceURL, to: tempURL)
      try fileManager.moveItem(at: tempURL, to: destinationURL)
      return destinationURL
    } catch {
      if fileManager.fileExists(atPath: tempURL.path) {
        try? fileManager.removeItem(at: tempURL)
      }
      throw ChartStorageError.copyFailed(error.localizedDescription)
    }
  }

  /// Discovers MBTiles files located in the app's Documents/Charts directory.
  /// Legacy root `.mbtiles` migration runs once during `AppBootstrapInfrastructure.setupFileSystem()`.
  /// - Returns: An array of `MBTileFile` containing file metadata.
  /// - Throws: An error if the documents directory cannot be accessed or if reading fails.
  public func discoverMBTiles() async throws -> [MBTileFile] {
    let fileManager = FileManager.default
    let (_, chartsDirectory) = try resolveChartsDirectory(fileManager: fileManager)

    // Pre-fetch file size and modification date to validate the SQLite header cache without opening unchanged files.
    let files = try fileManager.contentsOfDirectory(
      at: chartsDirectory,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
      options: .skipsHiddenFiles
    )

    var seenKeys: Set<HeaderValidationKey> = []
    seenKeys.reserveCapacity(files.count)
    var discovered: [MBTileFile] = []
    discovered.reserveCapacity(files.count)

    for fileURL in files {
      // Filter only .mbtiles files
      guard fileURL.pathExtension.lowercased() == "mbtiles" else { continue }

      let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      let fileSizeInBytes = resourceValues?.fileSize
      let modificationDate = resourceValues?.contentModificationDate

      // Validate standard unencrypted SQLite header (first 16 bytes: "SQLite format 3\0").
      // Encrypted SQLCipher files will not match this header and must not be loaded via mbtiles://.
      let isValidHeader: Bool
      if let fileSizeInBytes, let modificationDate {
        let cacheKey = HeaderValidationKey(
          filename: fileURL.lastPathComponent,
          fileSize: fileSizeInBytes,
          modificationDate: modificationDate
        )
        seenKeys.insert(cacheKey)
        if let cachedResult = headerValidationCache[cacheKey] {
          isValidHeader = cachedResult
        } else {
          let validated = isValidUnencryptedSQLiteFile(at: fileURL, fileManager: fileManager)
          headerValidationCache[cacheKey] = validated
          isValidHeader = validated
        }
      } else {
        isValidHeader = isValidUnencryptedSQLiteFile(at: fileURL, fileManager: fileManager)
      }

      guard isValidHeader else { continue }

      let fileSizeMeasurement = fileSizeInBytes.map {
        Measurement(value: Double($0), unit: UnitInformationStorage.bytes)
      }
      discovered.append(
        MBTileFile(filename: fileURL.lastPathComponent, fileURL: fileURL, fileSize: fileSizeMeasurement)
      )
    }

    // Prune entries for files that were removed or modified since the previous scan.
    headerValidationCache = headerValidationCache.filter { seenKeys.contains($0.key) }

    return discovered
  }

  /// Creates an asynchronous stream that emits the list of MBTiles files whenever the directory changes.
  /// Opens the `O_EVTONLY` descriptor off the caller's executor (avoiding `@MainActor` disk I/O) and
  /// debounces bursty `.write` kqueue events so multi-chunk copies settle before scanning.
  /// - Returns: An `AsyncStream` yielding arrays of `MBTileFile`.
  nonisolated public func observeMBTilesDirectory() -> AsyncStream<[MBTileFile]> {
    let debounceInterval = self.debounceInterval
    let observerID = UUID()
    return AsyncStream { continuation in
      let stateBox = DirectoryObserverStateBox()

      self.activeObserverFinishers.withLock {
        $0[observerID] = { continuation.finish() }
      }

      continuation.onTermination = { @Sendable [weak self] _ in
        self?.activeObserverFinishers.withLock {
          _ = $0.removeValue(forKey: observerID)
        }
        let (setupTask, debounceTask, dispatchSource) = stateBox.lock.withLock { state -> (Task<Void, Never>?, Task<Void, Never>?, (any DispatchSourceFileSystemObject)?) in
          state.isTerminated = true
          let setup = state.setupTask
          let debounce = state.debounceTask?.task
          let source = state.dispatchSource
          state.setupTask = nil
          state.debounceTask = nil
          state.dispatchSource = nil
          return (setup, debounce, source)
        }
        setupTask?.cancel()
        debounceTask?.cancel()
        dispatchSource?.cancel()
      }

      // Open directory and `O_EVTONLY` descriptor off `@MainActor`.
      let setupTask = Task.detached(priority: .utility) { [weak self] in
        defer {
          stateBox.lock.withLock { $0.setupTask = nil }
        }
        guard !Task.isCancelled else { return }
        guard !stateBox.lock.withLock({ $0.isTerminated }) else { return }

        guard let documentsDirectory = self?.resolveDocumentsDirectory() else {
          continuation.finish()
          return
        }

        let chartsDirectory = (try? ChartStorageLocations.prepareChartsDirectory(in: documentsDirectory))
          ?? documentsDirectory.appendingPathComponent(ChartStorageLocations.chartsFolderName, isDirectory: true)

        // Open a read-only file descriptor to monitor directory events.
        let fileDescriptor = open(chartsDirectory.path, O_EVTONLY)
        guard fileDescriptor != -1 else {
          continuation.finish()
          return
        }

        if Task.isCancelled || stateBox.lock.withLock({ $0.isTerminated }) {
          close(fileDescriptor)
          return
        }

        // Why: `DispatchSource.makeFileSystemObjectSource` is the only high-level Apple file-watch API (kqueue-backed) and requires a
        // DispatchQueue; Apple API boundary exception to the no-DispatchQueue rule.
        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
          fileDescriptor: fileDescriptor,
          eventMask: .write,
          queue: DispatchQueue.global(qos: .utility)
        )

        // IMPORTANT: Close the file descriptor when the observer is cancelled to prevent memory/resource leaks.
        dispatchSource.setCancelHandler {
          close(fileDescriptor)
        }

        // Debounce bursty directory `.write` events (~200 ms) so manual copies from the Files app
        // settle before scanning and do not trigger redundant `discoverMBTiles()` runs.
        dispatchSource.setEventHandler { [weak self] in
          let debounceID = UUID()
          let nextDebounceTask = Task.detached(priority: .utility) { [weak self] in
            defer {
              stateBox.lock.withLock { state in
                if state.debounceTask?.id == debounceID {
                  state.debounceTask = nil
                }
              }
            }
            try? await Task.sleep(for: debounceInterval)
            guard !Task.isCancelled else { return }
            guard let service = self else {
              continuation.finish()
              return
            }
            guard !stateBox.lock.withLock({ $0.isTerminated }) else { return }
            do {
              let updatedFiles = try await service.discoverMBTiles()
              guard !Task.isCancelled else { return }
              stateBox.lock.withLock { state in
                guard !state.isTerminated else { return }
                state.hasEmittedDebouncedUpdate = true
                continuation.yield(updatedFiles)
              }
            } catch {
              Logger.storage.error("Error reading files during observation: \(error.localizedDescription, privacy: .public)")
            }
          }
          let taskToCancel = stateBox.lock.withLock { state -> Task<Void, Never>? in
            guard !state.isTerminated else { return nextDebounceTask }
            let previous = state.debounceTask?.task
            state.debounceTask = (id: debounceID, task: nextDebounceTask)
            return previous
          }
          taskToCancel?.cancel()
        }

        let shouldResume = stateBox.lock.withLock { state -> Bool in
          guard !state.isTerminated else { return false }
          state.dispatchSource = dispatchSource
          return true
        }
        guard shouldResume else {
          // A `DispatchSource` must be cancelled and resumed so libdispatch invokes `cancelHandler`
          // (`close(fileDescriptor)`) without trapping on deallocation of a suspended source.
          dispatchSource.cancel()
          dispatchSource.resume()
          return
        }

        dispatchSource.resume()

        // Emit the initial state immediately unless a newer debounced directory event already yielded.
        guard !Task.isCancelled, !stateBox.lock.withLock({ $0.isTerminated }) else { return }
        guard let service = self else {
          continuation.finish()
          return
        }
        if let initialFiles = try? await service.discoverMBTiles() {
          guard !Task.isCancelled else { return }
          stateBox.lock.withLock { state in
            guard !state.isTerminated, !state.hasEmittedDebouncedUpdate else { return }
            continuation.yield(initialFiles)
          }
        }
      }

      let shouldCancelSetup = stateBox.lock.withLock { state -> Bool in
        if state.isTerminated {
          return true
        }
        state.setupTask = setupTask
        return false
      }
      if shouldCancelSetup {
        setupTask.cancel()
      }
    }
  }

  /// Resolves a previously saved `.mbtiles` file name by validating its unencrypted SQLite header
  /// off the `@MainActor`, falling back to a bundled `.mbtiles` resource when present.
  public func resolveSavedMBTilesURL(named fileName: String) async -> URL? {
    let fileManager = FileManager.default
    if let documentsDirectory = resolveDocumentsDirectory(fileManager: fileManager) {
      let chartURL = documentsDirectory
        .appendingPathComponent(ChartStorageLocations.chartsFolderName)
        .appendingPathComponent(fileName)
        .appendingPathExtension("mbtiles")

      if isValidUnencryptedSQLiteFile(at: chartURL, fileManager: fileManager) {
        return chartURL
      }
    }

    if let bundleURL = Bundle.main.url(forResource: fileName, withExtension: "mbtiles"),
       isValidUnencryptedSQLiteFile(at: bundleURL, fileManager: fileManager) {
      return bundleURL
    }

    return nil
  }

  /// Extracts `MBTilesMetadata` on the storage actor so SQLite queries never block `@MainActor`.
  public func extractMetadata(from url: URL) async -> MBTilesMetadata {
    MBTilesHelper.extractMetadata(from: url)
  }

  private func isValidUnencryptedSQLiteFile(at url: URL, fileManager: FileManager) -> Bool {
    guard fileManager.fileExists(atPath: url.path),
          let handle = try? FileHandle(forReadingFrom: url) else {
      return false
    }
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: 16) else {
      return false
    }
    return header == Self.unencryptedSQLiteMagicHeader
  }
}

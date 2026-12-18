//
//  ChartStorageServiceTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os
import Testing
@testable import Sillage

@Suite("ChartStorageService")
struct ChartStorageServiceTests {

  private static let sqliteMagicHeader = Data("SQLite format 3\0".utf8)

  private func makeIsolatedDocumentsDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ChartStorageServiceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeValidMBTilesData(totalBytes: Int = 64) -> Data {
    var data = Self.sqliteMagicHeader
    if totalBytes > data.count {
      data.append(Data(repeating: 0x00, count: totalBytes - data.count))
    }
    return data
  }

  @Test("discoverMBTiles validates SQLite headers, ignores encrypted/non-mbtiles files, and does not migrate root files")
  func discoverMBTilesFiltersAndSkipsRootMigration() async throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDocumentsDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let chartsDir = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    let validURL = chartsDir.appendingPathComponent("brittany.mbtiles")
    let encryptedURL = chartsDir.appendingPathComponent("encrypted.mbtiles")
    let nonChartURL = chartsDir.appendingPathComponent("notes.txt")
    let rootLegacyURL = docsDir.appendingPathComponent("legacy_root.mbtiles")

    try makeValidMBTilesData().write(to: validURL)
    try Data(repeating: 0xAB, count: 64).write(to: encryptedURL)
    try Data("readme".utf8).write(to: nonChartURL)
    try makeValidMBTilesData().write(to: rootLegacyURL)

    let service = ChartStorageService(documentsDirectory: docsDir)
    let discovered = try await service.discoverMBTiles()

    #expect(discovered.map(\.filename) == ["brittany.mbtiles"])
    // Legacy root migration belongs exclusively to one-time bootstrap, never repeated scans.
    #expect(fm.fileExists(atPath: rootLegacyURL.path))
    #expect(!fm.fileExists(atPath: chartsDir.appendingPathComponent("legacy_root.mbtiles").path))
  }

  @Test("discoverMBTiles caches SQLite header validation by (filename, size, mtime) and prunes removed entries")
  func discoverMBTilesCachesAndInvalidatesHeaderValidation() async throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDocumentsDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let chartsDir = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    let chartURL = chartsDir.appendingPathComponent("solent.mbtiles")
    let pinnedModDate = Date(timeIntervalSince1970: 1_700_000_000)
    try makeValidMBTilesData(totalBytes: 64).write(to: chartURL)
    try fm.setAttributes([.modificationDate: pinnedModDate], ofItemAtPath: chartURL.path)

    let service = ChartStorageService(documentsDirectory: docsDir)
    let firstScan = try await service.discoverMBTiles()
    #expect(firstScan.map(\.filename) == ["solent.mbtiles"])
    #expect(await service.cachedHeaderValidationCount == 1)

    // Overwrite with invalid header while keeping identical size and mtime: a cache hit skips re-reading the header.
    try Data(repeating: 0xFF, count: 64).write(to: chartURL)
    try fm.setAttributes([.modificationDate: pinnedModDate], ofItemAtPath: chartURL.path)

    let cachedScan = try await service.discoverMBTiles()
    #expect(cachedScan.map(\.filename) == ["solent.mbtiles"])

    // Advance mtime: cache key changes, forcing header re-validation and rejecting the invalid file.
    try fm.setAttributes(
      [.modificationDate: pinnedModDate.addingTimeInterval(10)],
      ofItemAtPath: chartURL.path
    )
    let invalidatedScan = try await service.discoverMBTiles()
    #expect(invalidatedScan.isEmpty)
    #expect(await service.cachedHeaderValidationCount == 1)

    // Removing the file prunes its cache entry on the next scan.
    try fm.removeItem(at: chartURL)
    let emptyScan = try await service.discoverMBTiles()
    #expect(emptyScan.isEmpty)
    #expect(await service.cachedHeaderValidationCount == 0)
  }

  private enum ObservationTimeoutError: Error {
    case timedOut
  }

  @Test("observeMBTilesDirectory emits initial state off MainActor and debounces burst writes")
  func observeMBTilesDirectoryDebouncesWrites() async throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDocumentsDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let chartsDir = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)
    let service = ChartStorageService(
      documentsDirectory: docsDir,
      debounceInterval: .milliseconds(120)
    )

    let stream = await MainActor.run {
      service.observeMBTilesDirectory()
    }

    let expectedNames: Set<String> = ["burst_1.mbtiles", "burst_2.mbtiles", "burst_3.mbtiles"]
    let (finalNames, emissionsAfterBurst) = try await withThrowingTaskGroup(
      of: (Set<String>, Int).self
    ) { group in
      group.addTask {
        var iterator = stream.makeAsyncIterator()

        // 1. Initial emission reflects the empty directory.
        let initial = try #require(await iterator.next())
        #expect(initial.isEmpty)

        // 2. Write three files in a tight burst well within the 120 ms debounce window.
        for index in 1...3 {
          let url = chartsDir.appendingPathComponent("burst_\(index).mbtiles")
          try makeValidMBTilesData().write(to: url)
        }

        // 3. Collect debounced emissions until all three files appear.
        var names: Set<String> = []
        var count = 0
        while let update = await iterator.next() {
          count += 1
          names = Set(update.map(\.filename))
          if names == expectedNames {
            break
          }
        }
        return (names, count)
      }

      group.addTask {
        try await Task.sleep(for: .seconds(3))
        throw ObservationTimeoutError.timedOut
      }

      guard let firstResult = try await group.next() else {
        throw ObservationTimeoutError.timedOut
      }
      group.cancelAll()
      return firstResult
    }

    // Hold `service` alive across the observation group so ARC does not deallocate it mid-test.
    _ = service
    #expect(finalNames == expectedNames)
    #expect(emissionsAfterBurst <= 2)
  }

  @Test("observeMBTilesDirectory stops cleanly on consumer cancellation and finishes when service deallocates")
  func observeMBTilesDirectoryTerminatesOnCancellationAndServiceDeallocation() async throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDocumentsDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    _ = try ChartStorageLocations.prepareChartsDirectory(in: docsDir, fileManager: fm)

    // 1. Explicit consumer cancellation must exit the `for await` loop cleanly.
    let cancelService = ChartStorageService(documentsDirectory: docsDir, debounceInterval: .milliseconds(50))
    let cancelStream = cancelService.observeMBTilesDirectory()
    let (initialReceivedStream, initialReceivedContinuation) = AsyncStream<Void>.makeStream()
    let consumerTask = Task {
      for await _ in cancelStream {
        initialReceivedContinuation.yield()
        initialReceivedContinuation.finish()
      }
    }
    var initialIterator = initialReceivedStream.makeAsyncIterator()
    _ = await initialIterator.next()
    consumerTask.cancel()
    await consumerTask.value
    _ = cancelService

    // 2. Dropping the service while observing must finish the stream immediately via `deinit` without hanging.
    var ephemeralService: ChartStorageService? = ChartStorageService(
      documentsDirectory: docsDir,
      debounceInterval: .milliseconds(50)
    )
    let streamForDealloc = try #require(ephemeralService).observeMBTilesDirectory()
    let (deallocInitialStream, deallocInitialContinuation) = AsyncStream<[MBTileFile]>.makeStream()

    let deallocConsumerTask = Task {
      var receivedFirst = false
      for await files in streamForDealloc {
        if !receivedFirst {
          receivedFirst = true
          deallocInitialContinuation.yield(files)
          deallocInitialContinuation.finish()
        }
      }
    }

    var deallocInitialIterator = deallocInitialStream.makeAsyncIterator()
    let first = try #require(await deallocInitialIterator.next())
    #expect(first.isEmpty)

    ephemeralService = nil

    let finishedCleanly = try await withThrowingTaskGroup(of: Bool.self) { group in
      group.addTask {
        await deallocConsumerTask.value
        return true
      }
      group.addTask {
        try await Task.sleep(for: .seconds(2))
        deallocConsumerTask.cancel()
        throw ObservationTimeoutError.timedOut
      }
      guard let result = try await group.next() else {
        throw ObservationTimeoutError.timedOut
      }
      group.cancelAll()
      return result
    }
    #expect(finishedCleanly)
  }

  @Test("ChartImportService.handleIncomingURL executes off the main thread when awaited from MainActor")
  @MainActor
  func chartImportServiceRunsOffMainThread() async throws {
    let fm = FileManager.default
    let docsDir = try makeIsolatedDocumentsDirectory()
    defer { try? fm.removeItem(at: docsDir) }

    let sourceURL = docsDir.appendingPathComponent("incoming.mbtiles")
    try makeValidMBTilesData().write(to: sourceURL)

    let spyStorage = ThreadSpyChartStorageService()
    let importService = ChartImportService(chartStorageService: spyStorage)

    try await importService.handleIncomingURL(sourceURL)

    #expect(spyStorage.importWasCalled)
    #expect(spyStorage.callerWasMainThread == false)
  }
}

/// Non-actor spy so `importChart` inherits the caller's executor under `SWIFT_APPROACHABLE_CONCURRENCY`,
/// directly proving `ChartImportService.handleIncomingURL` hopped off `@MainActor` via `@concurrent`.
private nonisolated final class ThreadSpyChartStorageService: ChartStorageServiceProtocol, Sendable {
  private struct State: Sendable {
    var importWasCalled = false
    var callerWasMainThread = true
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var importWasCalled: Bool {
    state.withLock { $0.importWasCalled }
  }

  var callerWasMainThread: Bool {
    state.withLock { $0.callerWasMainThread }
  }

  private static func isCurrentlyOnMainThread() -> Bool {
    Thread.isMainThread
  }

  func importChart(from sourceURL: URL) async throws -> URL {
    let onMain = Self.isCurrentlyOnMainThread()
    state.withLock {
      $0.importWasCalled = true
      $0.callerWasMainThread = onMain
    }
    return sourceURL
  }

  func discoverMBTiles() async throws -> [MBTileFile] { [] }

  nonisolated func observeMBTilesDirectory() -> AsyncStream<[MBTileFile]> {
    AsyncStream { $0.finish() }
  }

  func resolveSavedMBTilesURL(named fileName: String) async -> URL? { nil }

  func extractMetadata(from url: URL) async -> MBTilesMetadata { MBTilesMetadata() }
}

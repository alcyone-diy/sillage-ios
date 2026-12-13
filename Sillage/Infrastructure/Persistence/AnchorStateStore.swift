//
//  AnchorStateStore.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os

nonisolated public final class AnchorStateStore: AnchorStateStoreProtocol, Sendable {
  private enum PersistenceCommand: Sendable {
    case save(AnchorSessionData)
    case flush(CheckedContinuation<Void, Never>)
  }

  private let stateLock: OSAllocatedUnfairLock<AnchorSessionData>
  private let continuation: AsyncStream<PersistenceCommand>.Continuation
  private let persistenceTask: Task<Void, Never>

  /// Preloads the persisted anchor session on a detached background executor so callers on
  /// `@MainActor` (such as `AppEnvironment.bootstrap()`) never perform synchronous disk I/O.
  public static func load(directoryURL: URL? = nil) async -> AnchorStateStore {
    await Task.detached(priority: .userInitiated) {
      AnchorStateStore(directoryURL: directoryURL)
    }.value
  }

  /// Creates the store and loads any persisted session snapshot from disk.
  /// Kept `private` so callers cannot perform synchronous disk I/O on `@MainActor`;
  /// use `AnchorStateStore.load(directoryURL:)` instead.
  private init(fileManager: FileManager = FileManager(), directoryURL: URL? = nil) {
    let appSupportDir: URL
    if let directoryURL {
      appSupportDir = directoryURL
    } else {
      let urls = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      if let supportDir = urls.first {
        appSupportDir = supportDir.appendingPathComponent("Sillage", isDirectory: true)
      } else {
        Logger.anchor.fault("Application Support directory unavailable; falling back to temporary directory for anchor state persistence.")
        appSupportDir = fileManager.temporaryDirectory
      }
    }

    do {
      try fileManager.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
    } catch {
      Logger.anchor.fault("Failed to create anchor state directory: \(error.localizedDescription, privacy: .public)")
    }
    let url = appSupportDir.appendingPathComponent("anchor_session.json")

    var initialData = AnchorSessionData()
    do {
      let data = try Data(contentsOf: url)
      initialData = try JSONDecoder().decode(AnchorSessionData.self, from: data)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      // Expected on first launch before any anchor session has been persisted.
    } catch {
      Logger.anchor.error("Failed to load persisted anchor session state: \(error.localizedDescription, privacy: .public)")
    }
    self.stateLock = OSAllocatedUnfairLock(initialState: initialData)

    let (stream, continuation) = AsyncStream.makeStream(of: PersistenceCommand.self)
    self.continuation = continuation

    // Single FIFO background consumer guarantees chronological write ordering without blocking the caller.
    self.persistenceTask = Task.detached(priority: .medium) {
      let encoder = JSONEncoder()
      for await command in stream {
        switch command {
        case .save(let session):
          do {
            let data = try encoder.encode(session)
            try data.write(to: url, options: .atomic)
          } catch {
            Logger.anchor.error("Failed to persist anchor session state to disk: \(error.localizedDescription, privacy: .public)")
          }
        case .flush(let completion):
          completion.resume()
        }
      }
    }
  }

  deinit {
    continuation.finish()
  }

  public func loadSession() -> AnchorSessionData {
    stateLock.withLock { $0 }
  }

  public func saveSession(_ session: AnchorSessionData) {
    stateLock.withLock { $0 = session }
    continuation.yield(.save(session))
  }

  /// Suspends until all previously enqueued disk writes have completed.
  func flush() async {
    await withCheckedContinuation { completion in
      let yieldResult = continuation.yield(.flush(completion))
      if case .terminated = yieldResult {
        completion.resume()
      }
    }
  }
}

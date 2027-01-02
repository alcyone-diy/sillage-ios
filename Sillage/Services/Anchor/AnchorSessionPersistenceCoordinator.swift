//
//  AnchorSessionPersistenceCoordinator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Manages durable anchor watch session persistence: immediate writes on lifecycle transitions,
/// 5-minute debounced writes for high-frequency swing-trail and alarm-peak telemetry,
/// and synchronous/async flushes before OS suspension (`SAFETY_INVARIANTS.md` §1).
@MainActor
final class AnchorSessionPersistenceCoordinator {
  static let defaultDebounceInterval: Duration = .seconds(300)

  private let stateStore: any AnchorStateStoreProtocol
  private let clock: any Clock<Duration>
  private let debounceInterval: Duration
  private var debounceTask: Task<Void, Never>?

  init(
    stateStore: any AnchorStateStoreProtocol,
    clock: any Clock<Duration> = ContinuousClock(),
    debounceInterval: Duration = AnchorSessionPersistenceCoordinator.defaultDebounceInterval
  ) {
    self.stateStore = stateStore
    self.clock = clock
    self.debounceInterval = debounceInterval
  }

  isolated deinit {
    debounceTask?.cancel()
  }

  func loadSession() -> AnchorSessionData {
    stateStore.loadSession()
  }

  /// Cancels any pending debounced write and persists `session` immediately.
  func persistImmediately(_ session: AnchorSessionData) {
    debounceTask?.cancel()
    debounceTask = nil
    stateStore.saveSession(session)
  }

  /// Schedules a debounced disk write if one is not already pending, so high-frequency swing-point
  /// or peak updates flush deterministically after movement stops without saturating disk I/O.
  /// If `sessionProvider()` returns `nil` (owner already deallocated), the write is skipped cleanly
  /// rather than persisting a sentinel `.inactive` snapshot (`AGENTS.md` §4).
  func scheduleDebouncedPersist(sessionProvider: @escaping @MainActor () -> AnchorSessionData?) {
    guard debounceTask == nil else { return }
    let clock = self.clock
    let interval = self.debounceInterval

    debounceTask = Task { @MainActor [weak self] in
      try? await clock.sleep(for: interval)
      guard !Task.isCancelled, let self else { return }
      self.debounceTask = nil
      guard let session = sessionProvider() else { return }
      self.stateStore.saveSession(session)
    }
  }

  /// Immediately flushes any pending debounced write (e.g., on app backgrounding).
  func flushIfNeeded(sessionProvider: () -> AnchorSessionData) {
    guard debounceTask != nil else { return }
    persistImmediately(sessionProvider())
  }

  /// Flushes any pending debounced write and awaits the background disk writer before OS suspension.
  func emergencyFlushAsync(sessionProvider: () -> AnchorSessionData) async {
    flushIfNeeded(sessionProvider: sessionProvider)
    await stateStore.flush()
  }
}

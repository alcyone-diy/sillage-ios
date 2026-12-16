//
//  NetworkMonitorService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Network
import OSLog
import Observation

@Observable
@MainActor
final class NetworkMonitorService: NetworkMonitorServiceProtocol, @unchecked Sendable {
  // Why: cancelling this task ends the `NWPathMonitor` AsyncSequence iteration, which cancels the
  // monitor itself; `nonisolated(unsafe)` lets the nonisolated `deinit` cancel it.
  @ObservationIgnored
  nonisolated(unsafe) private var monitorTask: Task<Void, Never>?
  
  private(set) var isConnected: Bool = true
  
  @ObservationIgnored
  private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
  
  init() {
    // The monitor is created inside the task and iterated as an AsyncSequence (iOS 17+), so no
    // DispatchQueue is needed. `self` is re-acquired weakly on every path update and never held
    // across the `await`, so the service can deinit while the monitor is running.
    monitorTask = Task { @MainActor [weak self] in
      for await path in NWPathMonitor() {
        guard let self else { break }
        self.apply(connected: path.status == .satisfied)
      }
    }
  }

  private func apply(connected: Bool) {
    guard isConnected != connected else { return }
    isConnected = connected
    Logger.network.info("Network status changed. Is connected: \(connected, privacy: .public)")
    for continuation in continuations.values {
      continuation.yield(connected)
    }
  }
  
  func connectionStream() -> AsyncStream<Bool> {
    let id = UUID()
    return AsyncStream { [weak self] continuation in
      guard let self = self else {
        continuation.finish()
        return
      }
      continuation.yield(self.isConnected)
      self.continuations[id] = continuation
      continuation.onTermination = { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.continuations.removeValue(forKey: id)
        }
      }
    }
  }
  
  deinit {
    monitorTask?.cancel()
    for continuation in continuations.values {
      continuation.finish()
    }
    continuations.removeAll()
  }
}


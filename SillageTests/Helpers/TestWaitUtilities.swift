//
//  TestWaitUtilities.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-08.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing

enum TestWait {
  /// Wall-clock safety net for polling helpers, not a behavioural deadline: time-based logic is driven by mock
  /// clocks. Why 30 s: parallel test runs (several simulator clones) can starve the main actor for seconds, and
  /// the former 1–2 s timeouts failed healthy tests at random. A passing wait still returns as soon as it holds.
  static let safetyTimeout: Duration = .seconds(30)
}

struct TimeoutError: Error, CustomStringConvertible, Sendable {
  let timeout: Duration
  var description: String { "waitUntil timed out after \(timeout)" }
}

@MainActor
func waitUntil(
  _ condition: @escaping @MainActor () -> Bool,
  timeout: Duration = TestWait.safetyTimeout,
  pollInterval: Duration = .milliseconds(20)
) async throws {
  let start = ContinuousClock.now
  while !condition() {
    if ContinuousClock.now - start > timeout {
      throw TimeoutError(timeout: timeout)
    }
    try await Task.sleep(for: pollInterval)
  }
}

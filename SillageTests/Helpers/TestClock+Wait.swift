//
//  TestClock+Wait.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks

extension TestClock where Duration == Swift.Duration {

  /// Waits until at least one sleep is actively suspended on this clock, so advancing virtual time is deterministic.
  func waitForSuspension(timeout: Swift.Duration = TestWait.safetyTimeout) async throws {
    let start = ContinuousClock.now
    while true {
      do {
        try await checkSuspension()
      } catch is SuspensionError {
        return
      }
      if ContinuousClock.now - start > timeout {
        throw TimeoutError(timeout: timeout)
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  /// Waits until no sleep remains suspended on this clock (e.g. after cancelling a watchdog task).
  func waitForNoSuspension(timeout: Swift.Duration = TestWait.safetyTimeout) async throws {
    let start = ContinuousClock.now
    while true {
      do {
        try await checkSuspension()
        return
      } catch is SuspensionError {
        if ContinuousClock.now - start > timeout {
          throw TimeoutError(timeout: timeout)
        }
        try await Task.sleep(for: .milliseconds(10))
      }
    }
  }
}

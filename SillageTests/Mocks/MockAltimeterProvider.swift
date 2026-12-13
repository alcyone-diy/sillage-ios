//
//  MockAltimeterProvider.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

@MainActor
final class MockAltimeterProvider: AltimeterProvider {
  var isAvailable: Bool
  private(set) var startCallCount = 0
  private(set) var stopCallCount = 0
  private var handler: (@Sendable (AltimeterUpdate) -> Void)?
  private var lastHandler: (@Sendable (AltimeterUpdate) -> Void)?

  init(isAvailable: Bool = true) {
    self.isAvailable = isAvailable
  }

  func startUpdates(handler: @escaping @Sendable (AltimeterUpdate) -> Void) {
    startCallCount += 1
    self.handler = handler
    self.lastHandler = handler
  }

  func stopUpdates() {
    stopCallCount += 1
    handler = nil
  }

  func emit(_ update: AltimeterUpdate) {
    handler?(update)
  }

  /// Simulates an in-flight background callback arriving after `stopUpdates()`.
  func emitStale(_ update: AltimeterUpdate) {
    lastHandler?(update)
  }
}

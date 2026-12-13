//
//  SimulatedAltimeterProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation

/// Simulated `AltimeterProvider` for `-screenshot-mode` so the barometer works on the iOS Simulator
/// and displays a consistent pressure reading.
@MainActor
final class SimulatedAltimeterProvider: AltimeterProvider {
  private let scenario: ScreenshotScenario

  init(scenario: ScreenshotScenario) {
    self.scenario = scenario
  }

  var isAvailable: Bool {
    true
  }

  func startUpdates(handler: @escaping @Sendable (AltimeterUpdate) -> Void) {
    handler(.pressure(scenario.currentPressure))
  }

  func stopUpdates() {}
}
#endif

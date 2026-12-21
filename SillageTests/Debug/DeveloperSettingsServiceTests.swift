//
//  DeveloperSettingsServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Testing
import Foundation
@testable import Sillage

@MainActor
struct DeveloperSettingsServiceTests {

  private func makeTestDefaults() -> UserDefaults {
    makeIsolatedUserDefaults(prefix: "test.developersettings").defaults
  }

  @Test("Defaults are properly initialized")
  func testDefaultValues() {
    let defaults = makeTestDefaults()
    let service = DeveloperSettingsService(defaults: defaults)

    #expect(service.cogSogCalculationSource == .iOS)
    #expect(service.noiseMultiplier == 0.35)
    #expect(service.velocityWindowDuration == 4.0)
    #expect(service.cogDampingDuration == 2.0)
    #expect(service.pausesLocationUpdatesAutomatically == false)
  }

  @Test("Persisting values updates UserDefaults")
  func testPersistence() {
    let defaults = makeTestDefaults()
    let service = DeveloperSettingsService(defaults: defaults)

    service.cogSogCalculationSource = .sillage
    service.noiseMultiplier = 2.5
    service.velocityWindowDuration = 2.5
    service.cogDampingDuration = 0.0
    service.pausesLocationUpdatesAutomatically = true

    #expect(service.cogSogCalculationSource == .sillage)
    #expect(service.noiseMultiplier == 2.5)
    #expect(service.velocityWindowDuration == 2.5)
    #expect(service.cogDampingDuration == 0.0)
    #expect(service.pausesLocationUpdatesAutomatically == true)

    // Re-instantiate from same defaults
    let reloaded = DeveloperSettingsService(defaults: defaults)
    #expect(reloaded.cogSogCalculationSource == .sillage)
    #expect(reloaded.noiseMultiplier == 2.5)
    #expect(reloaded.velocityWindowDuration == 2.5)
    #expect(reloaded.cogDampingDuration == 0.0)
    #expect(reloaded.pausesLocationUpdatesAutomatically == true)
  }

  @Test("Reset restores default settings")
  func testResetAllToDefaults() {
    let defaults = makeTestDefaults()
    let service = DeveloperSettingsService(defaults: defaults)

    service.cogSogCalculationSource = .sillage
    service.noiseMultiplier = 3.0
    service.velocityWindowDuration = 8.0
    service.cogDampingDuration = 1.0
    service.pausesLocationUpdatesAutomatically = true

    service.resetAllToDefaults()

    #expect(service.cogSogCalculationSource == .iOS)
    #expect(service.noiseMultiplier == 0.35)
    #expect(service.velocityWindowDuration == 4.0)
    #expect(service.cogDampingDuration == 2.0)
    #expect(service.pausesLocationUpdatesAutomatically == false)
  }
}
#endif

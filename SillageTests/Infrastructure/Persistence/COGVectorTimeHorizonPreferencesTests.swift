//
//  COGVectorTimeHorizonPreferencesTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import Synchronization
import Testing
@testable import Sillage

@MainActor
@Suite("COG Vector Time Horizon Preferences")
struct COGVectorTimeHorizonPreferencesTests {

  @Test("Defaults to 3 hours when no saved preference exists")
  func defaultsToThreeHours() {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonDefault")
    defer { isolated.tearDown() }

    let service = PreferencesService(defaults: isolated.defaults)
    #expect(service.cogVectorTimeHorizon == .threeHours)
    #expect(service.cogVectorTimeHorizon.duration == Measurement(value: 3, unit: .hours))
    #expect(service.cogVectorTimeHorizon.duration.unit == .seconds)
  }

  @Test("Supported horizons from 1h to 12h persist across reload", arguments: COGVectorTimeHorizon.allCases)
  func supportedHorizonsRoundTrip(horizon: COGVectorTimeHorizon) {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonRoundTrip")
    defer { isolated.tearDown() }

    let service = PreferencesService(defaults: isolated.defaults)
    service.cogVectorTimeHorizon = horizon

    let reloaded = PreferencesService(defaults: isolated.defaults)
    #expect(reloaded.cogVectorTimeHorizon == horizon)
    #expect(reloaded.cogVectorTimeHorizon.duration.unit == .seconds)
  }

  @Test("Legacy sub-hour horizons snap to 1 hour on load without writing during init", arguments: [600.0, 1800.0])
  func legacyShortHorizonsSnapToOneHour(legacySeconds: Double) {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonLegacy")
    defer { isolated.tearDown() }

    isolated.defaults.set(legacySeconds, forKey: "cogVectorTimeHorizonSeconds")

    let service = PreferencesService(defaults: isolated.defaults)
    #expect(service.cogVectorTimeHorizon == .oneHour)
    #expect(isolated.defaults.double(forKey: "cogVectorTimeHorizonSeconds") == legacySeconds)
  }

  @Test("Out-of-range, equidistant, and invalid persisted values normalize cleanly")
  func invalidAndOutOfRangeValuesNormalize() {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonInvalid")
    defer { isolated.tearDown() }

    // Above 12h (including extreme finite values where 43200 falls below the ULP) snaps to 12h
    for large in [86400.0, Double.greatestFiniteMagnitude] {
      isolated.defaults.set(large, forKey: "cogVectorTimeHorizonSeconds")
      #expect(PreferencesService(defaults: isolated.defaults).cogVectorTimeHorizon == .twelveHours)
    }

    // Exact midpoint between 1h and 2h (1h30 = 5400s) snaps deterministically to the shorter option (1h)
    #expect(COGVectorTimeHorizon.nearest(to: Measurement(value: 90, unit: .minutes)) == .oneHour)

    // Zero, negative, NaN, and ±infinity fall back to default 3h
    for invalid in [0.0, -3600.0, Double.nan, Double.infinity, -Double.infinity] {
      isolated.defaults.set(invalid, forKey: "cogVectorTimeHorizonSeconds")
      #expect(PreferencesService(defaults: isolated.defaults).cogVectorTimeHorizon == .threeHours)
    }
  }

  @Test("clearAll removes corrupted persisted horizon key even when normalized value equals default")
  func clearAllRemovesCorruptedPersistedKey() {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonClearCorrupted")
    defer { isolated.tearDown() }

    isolated.defaults.set(-3600.0, forKey: "cogVectorTimeHorizonSeconds")
    let service = PreferencesService(defaults: isolated.defaults)
    #expect(service.cogVectorTimeHorizon == .default)

    service.clearAll()
    #expect(isolated.defaults.object(forKey: "cogVectorTimeHorizonSeconds") == nil)
    #expect(service.cogVectorTimeHorizon == .default)

    // Also verify clearAll removes a valid non-default persisted value without rewriting it
    service.cogVectorTimeHorizon = .twelveHours
    #expect(isolated.defaults.object(forKey: "cogVectorTimeHorizonSeconds") != nil)

    service.clearAll()
    #expect(isolated.defaults.object(forKey: "cogVectorTimeHorizonSeconds") == nil)
    #expect(service.cogVectorTimeHorizon == .default)
  }

  @Test("Re-assigning the same time horizon does not trigger observation")
  func sameValueWriteSkipsObservation() {
    let isolated = IsolatedUserDefaults(prefix: "COGHorizonEqualityGuard")
    defer { isolated.tearDown() }

    let service = PreferencesService(defaults: isolated.defaults)
    service.cogVectorTimeHorizon = .sixHours

    let sameFlag = Mutex(false)
    withObservationTracking {
      _ = service.cogVectorTimeHorizon
    } onChange: {
      sameFlag.withLock { $0 = true }
    }

    service.cogVectorTimeHorizon = .sixHours
    #expect(!sameFlag.withLock { $0 })

    service.cogVectorTimeHorizon = .twelveHours
    #expect(sameFlag.withLock { $0 })
  }
}

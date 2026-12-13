//
//  BarometricServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

private struct StubAltimeterError: Error, Sendable {}

@MainActor
@Suite("Barometric Service Tests", .serialized)
struct BarometricServiceTests {

  private func makeService(
    altimeter: MockAltimeterProvider,
    barometerOffset: Measurement<UnitPressure> = Measurement(value: 0, unit: .hectopascals),
    now: Date = Date(timeIntervalSince1970: 1_700_000_000)
  ) throws -> BarometricService {
    let dbManager = try DatabaseManager.inMemory()
    let store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: { now })
    let preferences = MockPreferencesService()
    preferences.barometerOffset = barometerOffset
    let notifications = MockNotificationService()
    let permissions = PermissionService(
      positioningService: MockPositioningService(),
      notificationService: notifications
    )
    return BarometricService(
      historyStore: store,
      preferencesService: preferences,
      notificationService: notifications,
      permissionService: permissions,
      altimeter: altimeter,
      dateProvider: { now }
    )
  }

  @Test("Unavailable altimeter transitions sensorState to .degraded without starting updates")
  func testUnavailableAltimeterSetsDegradedState() throws {
    let altimeter = MockAltimeterProvider(isAvailable: false)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()

    #expect(service.sensorState == .degraded)
    #expect(altimeter.startCallCount == 0)
  }

  @Test("Pressure update transitions sensorState from .calibrating to .active and updates currentPressure")
  func testPressureUpdateTransitionsToActiveAndUpdatesPressure() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    #expect(service.sensorState == .calibrating)
    #expect(altimeter.startCallCount == 1)

    altimeter.emit(.pressure(Measurement(value: 101.325, unit: .kilopascals)))
    try await waitUntil { service.sensorState == .active }

    let pressureHPa = try #require(service.currentPressure?.converted(to: .hectopascals).value)
    #expect(abs(pressureHPa - 1013.25) < 0.001)
  }

  @Test("Failure update transitions sensorState to .degraded")
  func testFailureUpdateTransitionsToDegraded() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    #expect(service.sensorState == .calibrating)

    altimeter.emit(.failure(StubAltimeterError()))
    try await waitUntil { service.sensorState == .degraded }

    #expect(service.currentPressure == nil)
  }

  @Test("Stale callbacks delivered after stopUpdates are ignored via activeSessionID")
  func testStaleCallbacksAfterStopAreIgnored() async throws {
    let altimeter = MockAltimeterProvider(isAvailable: true)
    let service = try makeService(altimeter: altimeter)

    service.startUpdates()
    altimeter.emit(.pressure(Measurement(value: 101.0, unit: .kilopascals)))
    try await waitUntil { service.sensorState == .active }
    let recordedPressure = try #require(service.currentPressure)

    service.stopUpdates()
    #expect(service.sensorState == .idle)
    #expect(altimeter.stopCallCount == 1)

    // Simulate in-flight background callbacks arriving after stopUpdates()
    altimeter.emitStale(.pressure(Measurement(value: 99.0, unit: .kilopascals)))
    altimeter.emitStale(.failure(StubAltimeterError()))

    // Allow any scheduled MainActor tasks to drain
    try await Task.sleep(for: .milliseconds(50))

    #expect(service.sensorState == .idle)
    #expect(service.currentPressure == recordedPressure)
  }
}

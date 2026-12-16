//
//  AlarmPermissionTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os
import Testing
import UserNotifications
@testable import Sillage

private nonisolated final class StubAlarmAuthorizationProvider: AlarmAuthorizationProviding, @unchecked Sendable {
  struct SimulatedError: Error {}

  private struct State {
    var status: AlarmAuthorizationStatus
    var requestResult: AlarmAuthorizationStatus
    var shouldThrowOnRequest: Bool
    var requestCallCount: Int = 0
    var continuations: [UUID: AsyncStream<AlarmAuthorizationStatus>.Continuation] = [:]
  }

  private let lock: OSAllocatedUnfairLock<State>

  init(
    initialStatus: AlarmAuthorizationStatus,
    requestResult: AlarmAuthorizationStatus? = nil,
    shouldThrowOnRequest: Bool = false
  ) {
    self.lock = OSAllocatedUnfairLock(initialState: State(
      status: initialStatus,
      requestResult: requestResult ?? initialStatus,
      shouldThrowOnRequest: shouldThrowOnRequest
    ))
  }

  var currentAuthorizationStatus: AlarmAuthorizationStatus {
    lock.withLock { $0.status }
  }

  var requestCallCount: Int {
    lock.withLock { $0.requestCallCount }
  }

  func yieldStatus(_ status: AlarmAuthorizationStatus) {
    let continuations: [AsyncStream<AlarmAuthorizationStatus>.Continuation] = lock.withLock { state in
      state.status = status
      return Array(state.continuations.values)
    }
    for continuation in continuations {
      continuation.yield(status)
    }
  }

  func authorizationUpdates() -> AsyncStream<AlarmAuthorizationStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: AlarmAuthorizationStatus.self)
    let id = UUID()
    lock.withLock { $0.continuations[id] = continuation }
    continuation.onTermination = { [weak self] _ in
      self?.lock.withLock { _ = $0.continuations.removeValue(forKey: id) }
    }
    return stream
  }

  func requestAuthorization() async throws -> AlarmAuthorizationStatus {
    let result: Result<AlarmAuthorizationStatus, Error> = lock.withLock { state in
      state.requestCallCount += 1
      if state.shouldThrowOnRequest {
        return .failure(SimulatedError())
      }
      state.status = state.requestResult
      return .success(state.requestResult)
    }
    return try result.get()
  }
}

private nonisolated struct StubNotificationAuthProvider: NotificationAuthorizationProviding {
  let snapshot: NotificationSettingsSnapshot

  func notificationSettings() async -> NotificationSettingsSnapshot {
    snapshot
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    true
  }
}

@Suite("AlarmKit Permission Tests")
@MainActor
struct AlarmPermissionTests {

  private func makeService(
    alarmProvider: any AlarmAuthorizationProviding
  ) -> PermissionService {
    let notifProvider = StubNotificationAuthProvider(
      snapshot: NotificationSettingsSnapshot(
        authorizationStatus: .authorized,
        criticalAlertSetting: .notSupported,
        timeSensitiveSetting: .enabled
      )
    )
    return PermissionService(
      positioningService: MockPositioningService(),
      notificationService: MockNotificationService(),
      authorizationProvider: notifProvider,
      alarmAuthorizationProvider: alarmProvider
    )
  }

  @Test("Initial alarmStatus reflects provider synchronously across all states")
  func initialStatusReflectsProviderSynchronously() {
    for expected: AlarmAuthorizationStatus in [.unsupported, .notDetermined, .authorized, .denied] {
      let provider = StubAlarmAuthorizationProvider(initialStatus: expected)
      let service = makeService(alarmProvider: provider)
      #expect(service.alarmStatus == expected)
    }
  }

  @Test("requestAlarmAuthorization prompts only when notDetermined and updates status on grant")
  func requestAlarmAuthorizationGrantsFromNotDetermined() async {
    let provider = StubAlarmAuthorizationProvider(
      initialStatus: .notDetermined,
      requestResult: .authorized
    )
    let service = makeService(alarmProvider: provider)

    let granted = await service.requestAlarmAuthorization()

    #expect(granted)
    #expect(service.alarmStatus == .authorized)
    #expect(provider.requestCallCount == 1)

    // Subsequent call when already authorized returns true without re-requesting.
    let secondGranted = await service.requestAlarmAuthorization()
    #expect(secondGranted)
    #expect(provider.requestCallCount == 1)
  }

  @Test("requestAlarmAuthorization returns false when user denies and does not re-prompt")
  func requestAlarmAuthorizationHandlesDenialWithoutRePrompting() async {
    let provider = StubAlarmAuthorizationProvider(
      initialStatus: .notDetermined,
      requestResult: .denied
    )
    let service = makeService(alarmProvider: provider)

    let first = await service.requestAlarmAuthorization()
    #expect(!first)
    #expect(service.alarmStatus == .denied)
    #expect(provider.requestCallCount == 1)

    let second = await service.requestAlarmAuthorization()
    #expect(!second)
    #expect(service.alarmStatus == .denied)
    #expect(provider.requestCallCount == 1)
  }

  @Test("requestAlarmAuthorization returns false without prompting when unsupported (iOS < 26)")
  func requestAlarmAuthorizationSkipsWhenUnsupported() async {
    let provider = StubAlarmAuthorizationProvider(initialStatus: .unsupported)
    let service = makeService(alarmProvider: provider)

    let granted = await service.requestAlarmAuthorization()

    #expect(!granted)
    #expect(service.alarmStatus == .unsupported)
    #expect(provider.requestCallCount == 0)
  }

  @Test("requestAlarmAuthorization returns false gracefully when provider throws")
  func requestAlarmAuthorizationHandlesErrorGracefully() async {
    let provider = StubAlarmAuthorizationProvider(
      initialStatus: .notDetermined,
      shouldThrowOnRequest: true
    )
    let service = makeService(alarmProvider: provider)

    let granted = await service.requestAlarmAuthorization()

    #expect(!granted)
    #expect(service.alarmStatus == .notDetermined)
    #expect(provider.requestCallCount == 1)
  }

  @Test("authorizationUpdates stream updates alarmStatus reactively")
  func authorizationUpdatesStreamRefreshesStatus() async throws {
    let provider = StubAlarmAuthorizationProvider(initialStatus: .denied)
    let service = makeService(alarmProvider: provider)
    #expect(service.alarmStatus == .denied)

    provider.yieldStatus(.authorized)

    for _ in 0..<50 {
      if service.alarmStatus == .authorized { break }
      await Task.yield()
    }
    #expect(service.alarmStatus == .authorized)
  }
}

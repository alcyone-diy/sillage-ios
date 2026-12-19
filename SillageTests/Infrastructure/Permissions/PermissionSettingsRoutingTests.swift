//
//  PermissionSettingsRoutingTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Sillage

private nonisolated struct SettingsRoutingNotificationAuthStub: NotificationAuthorizationProviding {
  let snapshot: NotificationSettingsSnapshot

  func notificationSettings() async -> NotificationSettingsSnapshot {
    snapshot
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    false
  }
}

private nonisolated struct SettingsRoutingAlarmAuthStub: AlarmAuthorizationProviding {
  let currentAuthorizationStatus: AlarmAuthorizationStatus = .unsupported

  func authorizationUpdates() -> AsyncStream<AlarmAuthorizationStatus> {
    AsyncStream { $0.finish() }
  }

  func requestAuthorization() async throws -> AlarmAuthorizationStatus {
    .unsupported
  }
}

@MainActor
private final class URLOpenerSpy {
  private let results: [Bool]
  private var callIndex = 0
  private(set) var openedURLs: [URL] = []
  private let stream: AsyncStream<URL>
  private let continuation: AsyncStream<URL>.Continuation

  init(results: [Bool] = [true]) {
    self.results = results
    let (stream, continuation) = AsyncStream.makeStream(of: URL.self)
    self.stream = stream
    self.continuation = continuation
  }

  func open(_ url: URL) async -> Bool {
    openedURLs.append(url)
    let result = callIndex < results.count ? results[callIndex] : true
    callIndex += 1
    continuation.yield(url)
    return result
  }

  func waitForCalls(count: Int) async -> [URL] {
    var collected: [URL] = []
    var iterator = stream.makeAsyncIterator()
    while collected.count < count, let url = await iterator.next() {
      collected.append(url)
    }
    return collected
  }
}

@Suite("Permission Settings Routing")
@MainActor
struct PermissionSettingsRoutingTests {

  private func makeService(
    locationStatus: PositioningAuthorizationStatus = .notDetermined,
    notificationStatus: UNAuthorizationStatus = .authorized,
    urlOpener: URLOpenerSpy
  ) -> PermissionService {
    let positioning = MockPositioningService()
    positioning.currentAuthorizationStatus = locationStatus
    let notifProvider = SettingsRoutingNotificationAuthStub(
      snapshot: NotificationSettingsSnapshot(
        authorizationStatus: notificationStatus,
        criticalAlertSetting: .disabled,
        timeSensitiveSetting: .disabled
      )
    )
    return PermissionService(
      positioningService: positioning,
      notificationService: MockNotificationService(),
      authorizationProvider: notifProvider,
      alarmAuthorizationProvider: SettingsRoutingAlarmAuthStub(),
      urlOpener: { url in
        await urlOpener.open(url)
      }
    )
  }

  @Test("openSystemSettings opens the app settings URL")
  func openSystemSettingsOpensAppSettingsURL() async throws {
    let spy = URLOpenerSpy(results: [true])
    let service = makeService(urlOpener: spy)

    service.openSystemSettings()
    let opened = await spy.waitForCalls(count: 1)

    let expected = try #require(URL(string: UIApplication.openSettingsURLString))
    #expect(opened == [expected])
  }

  @Test("openNotificationSettings opens notification settings without fallback on success")
  func openNotificationSettingsOpensDirectURLOnSuccess() async throws {
    let spy = URLOpenerSpy(results: [true])
    let service = makeService(urlOpener: spy)

    service.openNotificationSettings()
    let opened = await spy.waitForCalls(count: 1)
    await Task.yield()

    let expected = try #require(URL(string: UIApplication.openNotificationSettingsURLString))
    #expect(opened == [expected])
    #expect(spy.openedURLs == [expected])
  }

  @Test("openNotificationSettings falls back to app settings when notification URL open fails")
  func openNotificationSettingsFallsBackToAppSettingsOnFailure() async throws {
    let spy = URLOpenerSpy(results: [false, true])
    let service = makeService(urlOpener: spy)

    service.openNotificationSettings()
    let opened = await spy.waitForCalls(count: 2)

    let expectedNotif = try #require(URL(string: UIApplication.openNotificationSettingsURLString))
    let expectedApp = try #require(URL(string: UIApplication.openSettingsURLString))
    #expect(opened == [expectedNotif, expectedApp])
  }

  @Test("requestNotificationAuthorization opens notification settings when denied")
  func requestNotificationAuthorizationOpensNotificationSettingsWhenDenied() async throws {
    let spy = URLOpenerSpy(results: [true])
    let service = makeService(notificationStatus: .denied, urlOpener: spy)
    try await waitFor { service.notificationStatus == .denied }

    let granted = await service.requestNotificationAuthorization()
    let opened = await spy.waitForCalls(count: 1)

    let expected = try #require(URL(string: UIApplication.openNotificationSettingsURLString))
    #expect(!granted)
    #expect(opened == [expected])
  }

  @Test("requestCriticalNotificationAuthorization opens notification settings when denied")
  func requestCriticalNotificationAuthorizationOpensNotificationSettingsWhenDenied() async throws {
    let spy = URLOpenerSpy(results: [true])
    let service = makeService(notificationStatus: .denied, urlOpener: spy)

    let granted = await service.requestCriticalNotificationAuthorization()
    let opened = await spy.waitForCalls(count: 1)

    let expected = try #require(URL(string: UIApplication.openNotificationSettingsURLString))
    #expect(!granted)
    #expect(opened == [expected])
  }

  @Test("requestLocationAuthorization opens app settings when denied")
  func requestLocationAuthorizationOpensAppSettingsWhenDenied() async throws {
    let spy = URLOpenerSpy(results: [true])
    let service = makeService(locationStatus: .denied, urlOpener: spy)

    await service.requestLocationAuthorization()
    let opened = await spy.waitForCalls(count: 1)

    let expected = try #require(URL(string: UIApplication.openSettingsURLString))
    #expect(opened == [expected])
  }
}

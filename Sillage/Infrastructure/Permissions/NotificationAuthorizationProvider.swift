//
//  NotificationAuthorizationProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import UserNotifications

/// Thread-safe snapshot of `UNNotificationSettings` fields needed by `PermissionService` and its tests.
struct NotificationSettingsSnapshot: Sendable, Equatable {
  let authorizationStatus: UNAuthorizationStatus
  let criticalAlertSetting: UNNotificationSetting
  let timeSensitiveSetting: UNNotificationSetting

  init(
    authorizationStatus: UNAuthorizationStatus,
    criticalAlertSetting: UNNotificationSetting,
    timeSensitiveSetting: UNNotificationSetting
  ) {
    self.authorizationStatus = authorizationStatus
    self.criticalAlertSetting = criticalAlertSetting
    self.timeSensitiveSetting = timeSensitiveSetting
  }
}

/// Abstraction over `UNUserNotificationCenter` permission APIs so authorization flows remain testable without system XPC calls.
protocol NotificationAuthorizationProviding: Sendable {
  func notificationSettings() async -> NotificationSettingsSnapshot
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
}

struct SystemNotificationAuthorizationProvider: NotificationAuthorizationProviding {
  init() {}

  func notificationSettings() async -> NotificationSettingsSnapshot {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return NotificationSettingsSnapshot(
      authorizationStatus: settings.authorizationStatus,
      criticalAlertSetting: settings.criticalAlertSetting,
      timeSensitiveSetting: settings.timeSensitiveSetting
    )
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    try await UNUserNotificationCenter.current().requestAuthorization(options: options)
  }
}

//
//  MockPermissionService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

@MainActor
final class MockPermissionService: PermissionServiceProtocol {
  var locationStatus: PermissionStatus = .unknown
  var notificationStatus: PermissionStatus = .unknown
  var criticalAlertStatus: NotificationAlertCapabilityStatus = .unknown
  var timeSensitiveStatus: NotificationAlertCapabilityStatus = .unknown
  var alarmStatus: AlarmAuthorizationStatus = .unsupported
  var motionStatus: PermissionStatus = .unknown

  var requestLocationAuthorizationCalled = false
  func requestLocationAuthorization() async {
    requestLocationAuthorizationCalled = true
  }

  var requestNotificationAuthorizationResult = true
  func requestNotificationAuthorization() async -> Bool {
    return requestNotificationAuthorizationResult
  }

  var requestCriticalNotificationAuthorizationResult = true
  func requestCriticalNotificationAuthorization() async -> Bool {
    return requestCriticalNotificationAuthorizationResult
  }

  var requestAlarmAuthorizationCallCount = 0
  var requestAlarmAuthorizationResult = false
  func requestAlarmAuthorization() async -> Bool {
    requestAlarmAuthorizationCallCount += 1
    return requestAlarmAuthorizationResult
  }

  var openSystemSettingsCalled = false
  func openSystemSettings() {
    openSystemSettingsCalled = true
  }

  var openNotificationSettingsCalled = false
  func openNotificationSettings() {
    openNotificationSettingsCalled = true
  }

  var requestMotionAuthorizationCalled = false
  func requestMotionAuthorization() async {
    requestMotionAuthorizationCalled = true
  }
}

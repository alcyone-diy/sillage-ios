//
//  PermissionServiceProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Authorization state for a system permission exposed to the domain and UI layers.
public enum PermissionStatus: Sendable, Equatable {
  case unknown
  case notDetermined
  case authorized
  case denied
}

/// Availability of an individual system notification capability (such as Critical Alerts or Time Sensitive alerts).
public enum NotificationAlertCapabilityStatus: Sendable, Equatable {
  case unknown
  case notSupported
  case disabled
  case enabled
}

/// Authorization state for system full-screen alarms (`AlarmKit` on iOS 26+).
public enum AlarmAuthorizationStatus: Sendable, Equatable {
  case unsupported
  case notDetermined
  case authorized
  case denied
}

@MainActor
public protocol PermissionServiceProtocol: AnyObject {
  var locationStatus: PermissionStatus { get }
  var notificationStatus: PermissionStatus { get }
  var criticalAlertStatus: NotificationAlertCapabilityStatus { get }
  var timeSensitiveStatus: NotificationAlertCapabilityStatus { get }
  var alarmStatus: AlarmAuthorizationStatus { get }
  var motionStatus: PermissionStatus { get }

  func requestLocationAuthorization() async
  func requestNotificationAuthorization() async -> Bool
  func requestCriticalNotificationAuthorization() async -> Bool
  func requestAlarmAuthorization() async -> Bool
  func requestMotionAuthorization() async
  func openSystemSettings()
  func openNotificationSettings()
}

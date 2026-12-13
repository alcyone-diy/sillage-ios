//
//  DeviceBatteryServiceProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Domain representation of the device battery charging state, isolated from UIKit.
public enum DeviceBatteryState: Sendable, Equatable {
  case unknown
  case unplugged
  case charging
  case full
}

/// Cross-cutting hardware port defining device battery monitoring capabilities.
@MainActor
public protocol DeviceBatteryServiceProtocol: AnyObject, Sendable {
  var batteryLevel: Float? { get }
  var batteryState: DeviceBatteryState { get }
}

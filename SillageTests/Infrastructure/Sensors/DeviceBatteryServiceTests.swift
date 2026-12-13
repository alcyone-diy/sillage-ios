//
//  DeviceBatteryServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import UIKit
@testable import Sillage

@MainActor
@Suite("Device Battery Service Tests")
struct DeviceBatteryServiceTests {

  @Test("Maps all UIDevice.BatteryState values to pure domain DeviceBatteryState")
  func testBatteryStateMapping() {
    #expect(DeviceBatteryService.mapBatteryState(.unknown) == .unknown)
    #expect(DeviceBatteryService.mapBatteryState(.unplugged) == .unplugged)
    #expect(DeviceBatteryService.mapBatteryState(.charging) == .charging)
    #expect(DeviceBatteryService.mapBatteryState(.full) == .full)
  }
}

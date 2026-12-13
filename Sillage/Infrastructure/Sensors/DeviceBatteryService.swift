//
//  DeviceBatteryService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import UIKit
import Observation
import OSLog

/// Hardware service providing real-time device battery monitoring using Swift 6 Concurrency and NotificationCenter async sequences.
@Observable
@MainActor
public final class DeviceBatteryService: DeviceBatteryServiceProtocol {
  public private(set) var batteryLevel: Float?
  public private(set) var batteryState: DeviceBatteryState

  @ObservationIgnored
  nonisolated(unsafe) private var levelObservationTask: Task<Void, Never>?
  @ObservationIgnored
  nonisolated(unsafe) private var stateObservationTask: Task<Void, Never>?

  public init() {
    UIDevice.current.isBatteryMonitoringEnabled = true

    let rawLevel = UIDevice.current.batteryLevel
    let state = Self.mapBatteryState(UIDevice.current.batteryState)

    self.batteryState = state
    self.batteryLevel = (state == .unknown || rawLevel < 0) ? nil : rawLevel

    Logger.telemetry.debug("DeviceBatteryService initialized. State: \(String(describing: state), privacy: .public), level: \(rawLevel, privacy: .public)")

    setupNotificationObservations()
  }

  deinit {
    levelObservationTask?.cancel()
    stateObservationTask?.cancel()
  }

  private func setupNotificationObservations() {
    let levelSequence = NotificationCenter.default.notifications(named: UIDevice.batteryLevelDidChangeNotification)
    let stateSequence = NotificationCenter.default.notifications(named: UIDevice.batteryStateDidChangeNotification)

    levelObservationTask = Task { [weak self] in
      for await _ in levelSequence {
        guard !Task.isCancelled, let self else { break }
        self.updateBatteryStatus()
      }
    }

    stateObservationTask = Task { [weak self] in
      for await _ in stateSequence {
        guard !Task.isCancelled, let self else { break }
        self.updateBatteryStatus()
      }
    }
  }

  private func updateBatteryStatus() {
    let rawLevel = UIDevice.current.batteryLevel
    let state = Self.mapBatteryState(UIDevice.current.batteryState)

    self.batteryState = state
    self.batteryLevel = (state == .unknown || rawLevel < 0) ? nil : rawLevel

    Logger.telemetry.debug("Battery status updated. State: \(String(describing: state), privacy: .public), level: \(rawLevel, privacy: .public)")
  }

  /// Maps `UIDevice.BatteryState` to the pure domain `DeviceBatteryState` at the infrastructure boundary.
  static func mapBatteryState(_ uiState: UIDevice.BatteryState) -> DeviceBatteryState {
    switch uiState {
    case .unknown:
      return .unknown
    case .unplugged:
      return .unplugged
    case .charging:
      return .charging
    case .full:
      return .full
    @unknown default:
      return .unknown
    }
  }
}

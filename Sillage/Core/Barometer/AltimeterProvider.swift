//
//  AltimeterProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Domain event emitted by a barometric altimeter sensor.
public enum AltimeterUpdate: Sendable {
  case pressure(Measurement<UnitPressure>)
  case failure(any Error)
}

/// Cross-cutting hardware port providing barometric pressure updates, isolated from CoreMotion.
@MainActor
public protocol AltimeterProvider: AnyObject, Sendable {
  /// Indicates whether the device hardware supports barometric pressure readings.
  var isAvailable: Bool { get }

  /// Starts delivering barometric pressure updates to the given handler.
  /// Implementations may invoke the handler from a background queue.
  func startUpdates(handler: @escaping @Sendable (AltimeterUpdate) -> Void)

  /// Stops delivering barometric pressure updates.
  func stopUpdates()
}

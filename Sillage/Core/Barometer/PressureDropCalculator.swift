//
//  PressureDropCalculator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

public struct PressureDropCalculator {
  
  /// Calculates the absolute maximum pressure drop that occurred within the provided readings.
  /// This strictly compares the most recent reading against the highest peak observed in the dataset.
  ///
  /// - Parameter readings: Historical barometric readings.
  /// - Returns: A `Measurement<UnitPressure>` representing the drop (a negative value if the pressure has dropped), or nil if data is insufficient.
  public static func calculateMaxDrop(from readings: [BarometricReading]) -> Measurement<UnitPressure>? {
    guard readings.count >= 2, var currentReading = readings.first else { return nil }
    var peakReading = currentReading

    // Single-pass scan avoids allocating a sorted copy; `>=` preserves stability parity with
    // `sorted { $0.timestamp < $1.timestamp }.last` when multiple readings share the latest timestamp.
    for reading in readings.dropFirst() {
      if reading.timestamp >= currentReading.timestamp {
        currentReading = reading
      }
      if reading.pressure > peakReading.pressure {
        peakReading = reading
      }
    }

    // The drop is the difference between the current (latest) reading and the peak reading
    // If current is lower than peak, this value will be negative.
    // If current IS the peak, this value will be 0.
    return currentReading.pressure - peakReading.pressure
  }
}

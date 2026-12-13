//
//  CoreMotionAltimeterProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreMotion
import Foundation
import OSLog

/// CoreMotion adapter translating `CMAltimeter` pressure updates into domain `AltimeterUpdate` events.
@MainActor
public final class CoreMotionAltimeterProvider: AltimeterProvider {
  private let altimeter: CMAltimeter
  private let updatesQueue: OperationQueue

  public init() {
    self.altimeter = CMAltimeter()
    let queue = OperationQueue()
    queue.name = "com.alcyone.sillage.barometer.updates"
    queue.qualityOfService = .utility
    queue.maxConcurrentOperationCount = 1
    self.updatesQueue = queue
  }

  public var isAvailable: Bool {
    CMAltimeter.isRelativeAltitudeAvailable()
  }

  public func startUpdates(handler: @escaping @Sendable (AltimeterUpdate) -> Void) {
    // Explicit `@Sendable` prevents Swift 6 from inferring `@MainActor` isolation on ObjC `CMAltitudeHandler`
    // (which would trigger a runtime executor crash when CoreMotion delivers callbacks on `updatesQueue`).
    altimeter.startRelativeAltitudeUpdates(to: updatesQueue) { @Sendable data, error in
      if let error {
        handler(.failure(error))
        return
      }
      guard let data else {
        Logger.barometer.warning("CoreMotion altimeter invoked update handler with neither data nor error.")
        return
      }

      // CoreMotion provides raw pressure in kilopascals (kPa); wrap at the infrastructure boundary.
      let rawPressure = Measurement(value: data.pressure.doubleValue, unit: UnitPressure.kilopascals)
      handler(.pressure(rawPressure))
    }
  }

  public func stopUpdates() {
    altimeter.stopRelativeAltitudeUpdates()
  }
}

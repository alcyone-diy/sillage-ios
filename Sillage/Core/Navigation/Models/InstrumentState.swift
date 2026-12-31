//
//  InstrumentState.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

public enum CourseState: Sendable, Equatable {
  case active
  case stopped
  case invalid
}

public enum GPSState: Sendable, Equatable {
  case active
  case degraded
  case stale
  case lost
}

public struct InstrumentState: Sendable, Equatable {
  public let coordinate: CLLocationCoordinate2D?
  public let horizontalAccuracy: Measurement<UnitLength>?
  
  public let smoothedSOG: Measurement<UnitSpeed>?
  public let smoothedCOG: Measurement<UnitAngle>?
  
  public let courseState: CourseState
  public let gpsState: GPSState
  public let sensorTimestamp: Date
  public let systemDate: Date

  /// Returns `coordinate` strictly when `gpsState` is `.active` or `.degraded` and the coordinate is valid.
  /// Rejects `.lost` and `.stale` states so camera framing and bearing lines never anchor onto a dead cached position.
  public var liveCoordinate: CLLocationCoordinate2D? {
    guard gpsState == .active || gpsState == .degraded,
          let coordinate,
          CLLocationCoordinate2DIsValid(coordinate) else {
      return nil
    }
    return coordinate
  }

  /// Returns `smoothedSOG` strictly when `gpsState` is `.active` or `.degraded`.
  /// Rejects `.lost` and `.stale` states so HUDs and overlays never display a frozen speed as live.
  public var liveSpeedOverGround: Measurement<UnitSpeed>? {
    guard gpsState == .active || gpsState == .degraded else { return nil }
    return smoothedSOG
  }

  /// Returns `smoothedCOG` strictly when `gpsState` is `.active` or `.degraded` and `courseState == .active`.
  /// Rejects `.lost`, `.stale`, `.stopped`, and `.invalid` states so HUDs, Course-Up, and overlays never use a stale heading.
  public var liveCourseOverGround: Measurement<UnitAngle>? {
    guard (gpsState == .active || gpsState == .degraded),
          courseState == .active else {
      return nil
    }
    return smoothedCOG
  }
  
  public init(
    coordinate: CLLocationCoordinate2D?,
    horizontalAccuracy: Measurement<UnitLength>?,
    smoothedSOG: Measurement<UnitSpeed>?,
    smoothedCOG: Measurement<UnitAngle>?,
    courseState: CourseState,
    gpsState: GPSState,
    sensorTimestamp: Date,
    systemDate: Date
  ) {
    self.coordinate = coordinate
    self.horizontalAccuracy = horizontalAccuracy
    self.smoothedSOG = smoothedSOG
    self.smoothedCOG = smoothedCOG
    self.courseState = courseState
    self.gpsState = gpsState
    self.sensorTimestamp = sensorTimestamp
    self.systemDate = systemDate
  }
}

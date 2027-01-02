//
//  MockBackgroundMonitoringService.swift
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
final class MockBackgroundMonitoringToken: BackgroundMonitoringToken {
  var isInvalidated = false
  var distanceFilter: PositioningDistanceFilter
  private(set) var updatedFilters: [PositioningDistanceFilter] = []

  init(distanceFilter: PositioningDistanceFilter = .unfiltered) {
    self.distanceFilter = distanceFilter
  }

  func update(distanceFilter: PositioningDistanceFilter) {
    self.distanceFilter = distanceFilter
    updatedFilters.append(distanceFilter)
  }

  func invalidate() { isInvalidated = true }
}

@MainActor
final class MockBackgroundMonitoringService: BackgroundMonitoringService {
  var requestedToken: MockBackgroundMonitoringToken?
  private(set) var startCallCount = 0

  func startMonitoring(
    ownerIdentifier: String,
    distanceFilter: PositioningDistanceFilter
  ) -> any BackgroundMonitoringToken {
    startCallCount += 1
    let token = MockBackgroundMonitoringToken(distanceFilter: distanceFilter)
    requestedToken = token
    return token
  }
}

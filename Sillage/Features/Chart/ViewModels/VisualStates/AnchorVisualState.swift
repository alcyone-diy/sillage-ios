//
//  AnchorVisualState.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

enum AnchorVisualStatus: String, Equatable, Sendable {
  case setup
  case dropped
  case armed
  case dragging

  /// Whether the anchor has actually been dropped on the seabed (excluding pre-drop setup previews).
  var isDropped: Bool {
    switch self {
    case .setup:
      return false
    case .dropped, .armed, .dragging:
      return true
    }
  }
}

struct AnchorVisualState: Equatable, Sendable {
  let status: AnchorVisualStatus
  let pointCoordinate: CLLocationCoordinate2D
  let radius: Measurement<UnitLength>?
  let swingCoordinates: [CLLocationCoordinate2D]

  init(
    status: AnchorVisualStatus,
    pointCoordinate: CLLocationCoordinate2D,
    radius: Measurement<UnitLength>?,
    swingCoordinates: [CLLocationCoordinate2D] = []
  ) {
    self.status = status
    self.pointCoordinate = pointCoordinate
    self.radius = radius
    self.swingCoordinates = swingCoordinates
  }

  static func == (lhs: AnchorVisualState, rhs: AnchorVisualState) -> Bool {
    guard lhs.status == rhs.status,
          lhs.pointCoordinate == rhs.pointCoordinate,
          lhs.radius == rhs.radius,
          lhs.swingCoordinates.count == rhs.swingCoordinates.count else {
      return false
    }
    if lhs.swingCoordinates.isEmpty { return true }
    let sameBuffer = lhs.swingCoordinates.withUnsafeBufferPointer { l in
      rhs.swingCoordinates.withUnsafeBufferPointer { r in l.baseAddress == r.baseAddress }
    }
    return sameBuffer || lhs.swingCoordinates == rhs.swingCoordinates
  }
}


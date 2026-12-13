//
//  PositioningAuthorizationStatus.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Domain representation of positioning authorization state, isolating `Core/` and `Services/`
/// from Apple's `CLAuthorizationStatus`.
public enum PositioningAuthorizationStatus: Sendable, Equatable {
  case notDetermined
  case restricted
  case denied
  case authorizedWhenInUse
  case authorizedAlways
  case unknown

  public var isAuthorized: Bool {
    self == .authorizedWhenInUse || self == .authorizedAlways
  }
}

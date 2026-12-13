//
//  GPSAccuracyMode.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Available GPS accuracy levels. Mapped to `CLLocationAccuracy` exclusively
/// in the Infrastructure layer, keeping this type free of CoreLocation.
public enum GPSAccuracyMode: String, CaseIterable, Sendable {
  case bestForNavigation
  case best
  case tenMeters
  case hundredMeters
}

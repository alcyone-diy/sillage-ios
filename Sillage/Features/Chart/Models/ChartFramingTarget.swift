//
//  ChartFramingTarget.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation

/// Explicit camera framing instruction returned by chart data loaders (e.g. saved tracks)
/// so callers command the camera without coupling persistence or geometry building to `ChartViewModel`.
public enum ChartFramingTarget: Equatable, Sendable {
  case bounds(GeographicBoundingBox)
  case center(CLLocationCoordinate2D)
}

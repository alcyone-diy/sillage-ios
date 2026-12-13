//
//  ActiveNavigation.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// The single navigation currently active: either a point-to-point Go To leg or a multi-waypoint route.
/// Encoding exclusivity in one enum guarantees that a Go To and a route can never run at the same time.
public enum ActiveNavigation: Sendable, Equatable {
  case goTo(ActiveNavigationLeg)
  case route(ActiveRoute)
}

/// Emitted strictly on explicit user activation (never on cold-start restoration or passive updates)
/// so the chart camera can frame the vessel and the new destination.
public enum ActiveNavigationActivation: Sendable, Equatable {
  case goTo(Waypoint)
  case route(ResolvedActiveRoute)
}

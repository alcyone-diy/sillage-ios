//
//  AnchorLiveActivitySeverity.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

/// Visual urgency tier driving Live Activity night-OLED tokens across iPhone, StandBy, and Watch.
public enum AnchorLiveActivitySeverity: Equatable, Sendable {
  /// Anchor dropped with healthy GPS while the drag alarm is still off (neutral slate).
  case standby
  /// Alarm armed and vessel well inside the safety circle (sea cyan).
  case nominal
  case caution
  case critical

  /// Resolves the semantic urgency tier for a Live Activity snapshot.
  ///
  /// Safety invariant: `.dragging` always resolves to `.critical` even when the siren is muted
  /// or the display is stale so an active drag alarm can never be visually downgraded.
  public static func resolve(
    for state: AnchorLiveActivityAttributes.ContentState,
    isStale: Bool
  ) -> AnchorLiveActivitySeverity {
    if state.watchStatus.isDragging {
      return .critical
    }
    // Pending initial GPS lock always highlights in caution amber so the skipper immediately
    // sees why the anchor coordinate has not locked yet.
    if state.watchStatus == .droppedPendingPosition {
      return .caution
    }
    if isStale || state.signalHealth != .nominal || state.isApproachingLimit {
      return .caution
    }
    if state.watchStatus == .dropped {
      return .standby
    }
    return .nominal
  }
}

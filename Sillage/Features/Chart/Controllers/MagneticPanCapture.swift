//
//  MagneticPanCapture.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Foundation
import MapLibre
import UIKit

/// The part of target magnetism that is about *motion*, shared by every aiming crosshair (the chart callout and the
/// route point placement): letting the map's pan inertia carry the crosshair past a target is not allowed — once the
/// finger is off the screen, a target the crosshair comes within reach of captures it, and the map is centered on it.
///
/// The decision of *which* target attracts is `WaypointMagneticSnap`'s; this type only owns the pan/recenter state
/// machine around it, so both crosshairs behave identically by construction.
@MainActor
final class MagneticPanCapture {

  /// A user pan (finger down, then its deceleration) is in progress.
  private(set) var isUserPanMoveActive = false
  /// Target the crosshair was attached to when that pan began: a flick that starts on a target may leave it.
  private(set) var panStartTarget: MagneticSnapTarget?
  /// The map is being centered on a captured target (animation in flight).
  private(set) var isMagneticRecentering = false
  /// `true` only inside `performRecenter`: MapLibre synchronously calls back (`regionDidChange`) when a recenter cancels the
  /// running inertia, and that re-entrant callback must be ignored while the final arrival callback is processed.
  private(set) var isStartingMagneticRecenter = false

  /// Call from `regionWillChange`.
  func regionWillChange(reason: MLNCameraChangeReason, isZoom: Bool, attachedTarget: MagneticSnapTarget?) {
    if !reason.contains(.programmatic) {
      isMagneticRecentering = false
      isUserPanMoveActive = reason.contains(.gesturePan) && !isZoom
      panStartTarget = isUserPanMoveActive ? attachedTarget : nil
    } else {
      isUserPanMoveActive = false
      panStartTarget = nil
    }
  }

  /// Call from `regionDidChange`, once the move is over.
  func regionDidChange() {
    isUserPanMoveActive = false
    panStartTarget = nil
  }

  /// The crosshair left the target it was on when the pan began: the next target on the way may capture it.
  func forgetPanStartTarget() {
    panStartTarget = nil
  }

  /// A new gesture (e.g. a long press) starts from scratch.
  func reset() {
    isMagneticRecentering = false
  }

  /// Whether the pan's deceleration must be stopped on `snap` right now: the finger is off the screen, the crosshair has
  /// reached a target it was not already on when the pan began, and it is not on it exactly yet.
  func shouldCaptureInertia(
    on snap: WaypointSnapResult,
    in mapView: MLNMapView,
    excludingGestureRecognizer excluded: UIGestureRecognizer? = nil
  ) -> Bool {
    isUserPanMoveActive
      && !Self.hasActiveMapTouchGesture(in: mapView, excluding: excluded)
      && snap.target != panStartTarget
      && !snap.isAligned
  }

  /// At rest: whether the map must now be centered on `snap`. Latches `isMagneticRecentering` so the arrival callback of
  /// that very recenter does not trigger another one. With `allowsRecenter == false` (a crosshair that only recenters on a
  /// target acquired by a pan) nothing is recentered, and the latch is released like on any other refusal.
  func shouldRecenterAtRest(on snap: WaypointSnapResult?, allowsRecenter: Bool = true) -> Bool {
    guard allowsRecenter, let snap, !snap.isAligned, !isMagneticRecentering else {
      isMagneticRecentering = false
      return false
    }
    isMagneticRecentering = true
    return true
  }

  /// Runs a synchronous recenter onto a captured target, holding the re-entrancy guard across the stack frame.
  func performRecenter(_ synchronousCenterAction: () -> Void) {
    isMagneticRecentering = true
    isUserPanMoveActive = false
    panStartTarget = nil
    isStartingMagneticRecenter = true
    defer { isStartingMagneticRecenter = false }
    synchronousCenterAction()
  }

  /// Never block an active finger drag: only the inertia that follows it is stopped.
  static func hasActiveMapTouchGesture(
    in mapView: MLNMapView,
    excluding excludedGestureRecognizer: UIGestureRecognizer?
  ) -> Bool {
    guard let recognizers = mapView.gestureRecognizers else { return false }
    return recognizers.contains { recognizer in
      guard recognizer !== excludedGestureRecognizer else { return false }
      return recognizer.state == .began || recognizer.state == .changed
    }
  }
}

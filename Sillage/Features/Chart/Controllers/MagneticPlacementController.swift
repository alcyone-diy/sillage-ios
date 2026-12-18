//
//  MagneticPlacementController.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Foundation
import MapLibre
import UIKit

/// Magnetic attachment of the screen-centered placement crosshair (route creation, route point insertion) to waypoints.
///
/// It is the chart callout's magnetism applied to another crosshair, not a copy of it: the decision comes from
/// `WaypointMagneticSnap` (radii, hysteresis, closest wins) and the motion rules — pan inertia may not carry the crosshair
/// past a waypoint, the map is centered on a captured waypoint — from `MagneticPanCapture`, both shared with
/// `CalloutAimingController`. Only what is specific to placement lives here: the crosshair is at the viewport center,
/// and the attached waypoint is published on the `ChartViewModel` for the HUD.
///
/// One rule decides what may be attached: **a waypoint is acquired only by a user pan, or when the crosshair is already
/// exactly on it.** A zoom, a programmatic move and the start of a session only keep what is already attached. So a
/// session that opens on a computed position (the middle of a short leg) is never silently snapped onto a nearby
/// endpoint, and a zoom never makes the map jump onto a new waypoint.
@MainActor
final class MagneticPlacementController {

  private let cameraController: MapCameraController
  private let capture = MagneticPanCapture()
  private let snapFeedbackGenerator = UISelectionFeedbackGenerator()
  private var wasPlacementActive = false

  init(cameraController: MapCameraController) {
    self.cameraController = cameraController
  }

  /// At the start of a session the crosshair may already be exactly on a waypoint, without any camera move to report it.
  /// Cheap: it only evaluates when a session starts. Nothing to do when it ends: the attached waypoint is only exposed
  /// during a session and every session starts with nothing attached.
  ///
  /// Called from `updateUIView`, where an `@Observable` write is a SwiftUI "modifying state during view update" warning:
  /// the evaluation (which publishes the attached waypoint) is deferred to the next main-actor turn.
  func syncSession(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    snapSourceProvider: @escaping @MainActor () -> WaypointSnapSource
  ) {
    let isActive = chartViewModel.interactionState.isMagneticPlacementActive
    guard isActive != wasPlacementActive else { return }
    wasPlacementActive = isActive
    guard isActive else { return }

    Task { @MainActor [weak self, weak mapView, weak chartViewModel] in
      guard let self, let mapView, let chartViewModel else { return }
      _ = evaluate(
        in: mapView,
        chartViewModel: chartViewModel,
        theme: theme,
        acquires: false,
        snapSourceProvider: snapSourceProvider
      )
    }
  }

  func regionWillChange(in mapView: MLNMapView, reason: MLNCameraChangeReason, chartViewModel: ChartViewModel) {
    capture.regionWillChange(
      reason: reason,
      isZoom: MapCameraController.isZoomReason(reason),
      attachedTarget: chartViewModel.magneticAimWaypointID.map { .waypoint($0) }
    )
    if !reason.contains(.programmatic) {
      snapFeedbackGenerator.prepare()
    }
  }

  /// While the map moves: report the attached waypoint, and stop the pan's inertia on a waypoint it reaches.
  func regionIsChanging(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    guard let (snap, reticlePoint) = evaluate(
      in: mapView,
      chartViewModel: chartViewModel,
      theme: theme,
      acquires: capture.isUserPanMoveActive,
      snapSourceProvider: snapSourceProvider
    ) else {
      capture.forgetPanStartTarget()
      return
    }
    if capture.shouldCaptureInertia(on: snap, in: mapView) {
      capture.performRecenter { center(on: snap, at: reticlePoint, in: mapView) }
    }
  }

  /// At rest: center the map on the attached waypoint if the crosshair is not exactly on it yet.
  func regionDidChange(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    // Read before `regionDidChange()` clears it: only the end of a user pan may acquire a waypoint.
    let acquires = capture.isUserPanMoveActive
    capture.regionDidChange()
    // MapLibre calls back synchronously while a recenter cancels the running inertia; only the arrival one counts.
    guard !capture.isStartingMagneticRecenter else { return }

    let evaluated = evaluate(
      in: mapView,
      chartViewModel: chartViewModel,
      theme: theme,
      acquires: acquires,
      snapSourceProvider: snapSourceProvider
    )
    // Unlike the callout, a waypoint that was merely kept (after a zoom, a programmatic move) never pulls the map at rest:
    // a pinch to refine a position next to a waypoint must not end with the map jumping.
    // The arrival of our own recenter always releases the latch, however far a projection rounding leaves the crosshair.
    if capture.shouldRecenterAtRest(on: evaluated?.snap, allowsRecenter: acquires), let (snap, reticlePoint) = evaluated {
      center(on: snap, at: reticlePoint, in: mapView)
    }
  }

  private func center(on snap: WaypointSnapResult, at reticlePoint: CGPoint, in mapView: MLNMapView) {
    cameraController.centerCoordinate(
      snap.coordinate,
      atScreenPoint: reticlePoint,
      in: mapView,
      resetContentInset: false,
      animated: true
    )
  }

  /// Publishes the attached waypoint (with the callout's haptic tick) and returns the snap with the crosshair position.
  private func evaluate(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    acquires: Bool,
    snapSourceProvider: () -> WaypointSnapSource
  ) -> (snap: WaypointSnapResult, reticlePoint: CGPoint)? {
    guard chartViewModel.interactionState.isMagneticPlacementActive, mapView.bounds.width > 0, mapView.bounds.height > 0 else {
      if chartViewModel.magneticAimWaypointID != nil {
        chartViewModel.magneticAimWaypointID = nil
      }
      return nil
    }

    // The placement crosshair is drawn at the center of the viewport.
    let reticlePoint = CGPoint(x: mapView.bounds.midX, y: mapView.bounds.midY)
    let source = snapSourceProvider()
    let attachedTarget = chartViewModel.magneticAimWaypointID.map { MagneticSnapTarget.waypoint($0) }
    let rawSnap: WaypointSnapResult?
    if acquires {
      rawSnap = WaypointMagneticSnap.evaluate(
        reticlePoint: reticlePoint,
        source: source,
        currentlySnappedTarget: attachedTarget,
        isGloveMode: theme.isGloveMode,
        project: { mapView.convert($0, toPointTo: mapView) },
        unproject: { mapView.convert($0, toCoordinateFrom: mapView) }
      )
    } else {
      rawSnap = WaypointMagneticSnap.evaluateHolding(
        reticlePoint: reticlePoint,
        source: source,
        attachedTarget: attachedTarget,
        isGloveMode: theme.isGloveMode,
        project: { mapView.convert($0, toPointTo: mapView) },
        unproject: { mapView.convert($0, toCoordinateFrom: mapView) }
      )
    }

    // Route point placement links exclusively to saved waypoints; ignore any non-waypoint candidate
    // so inertia capture and recentering stay consistent with `magneticAimWaypointID`.
    let snap = rawSnap.flatMap { $0.resolvedWaypointID != nil ? $0 : nil }

    if snap?.resolvedWaypointID != chartViewModel.magneticAimWaypointID {
      if snap != nil {
        snapFeedbackGenerator.selectionChanged()
      }
      chartViewModel.magneticAimWaypointID = snap?.resolvedWaypointID
    }
    return snap.map { ($0, reticlePoint) }
  }
}

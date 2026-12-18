//
//  CalloutAimingController.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-26.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation
import Foundation
import MapLibre
import QuartzCore
import SwiftUI
import UIKit

/// Owns the marine contextual callout aiming reticle state machine:
/// long-press inspection, 6pt Glove Mode tremor tolerance, 120Hz waypoint magnetic pull,
/// pan deceleration inertia capture, and zero-flicker GPU-to-SwiftUI crosshair handoff.
/// Never mutates `MLNMapView` directly — delegates all camera positioning synchronously to `MapCameraController`.
@MainActor
final class CalloutAimingController {

  private let styleSynchronizer: MapStyleStateSynchronizer
  private let cameraController: MapCameraController

  private(set) var isLongPressActive: Bool = false
  private(set) var hasDraggedDuringLongPress: Bool = false
  private var longPressBeganPoint: CGPoint?

  /// Pan-inertia capture and recenter state, shared with the route point placement crosshair.
  private let capture = MagneticPanCapture()
  var isMagneticRecentering: Bool { capture.isMagneticRecentering }
  var isStartingMagneticRecenter: Bool { capture.isStartingMagneticRecenter }
  private(set) var isZoomMoveActive: Bool = false
  /// `true` only while `restoreCalloutTarget` triggers `setCenter(..., animated: true)`, ignoring
  /// MapLibre's synchronous inertia-cancellation `regionDidChangeWith` callback before the flight arrives.
  private(set) var isStartingCalloutRestore: Bool = false

  private let snapFeedbackGenerator = UISelectionFeedbackGenerator()
  private var lastLongPressUpdateTime: CFTimeInterval = 0
  private var lastTargetUpdateTime: CFTimeInterval = 0

  nonisolated static let longPressDragThreshold: CGFloat = 6.0
  private static let longPressThrottleInterval: CFTimeInterval = 0.016
  private static let emptyWaterTargetThrottleInterval: CFTimeInterval = 0.032

  init(
    styleSynchronizer: MapStyleStateSynchronizer,
    cameraController: MapCameraController
  ) {
    self.styleSynchronizer = styleSynchronizer
    self.cameraController = cameraController
  }

  var isInteracting: Bool {
    isLongPressActive
  }

  // MARK: - Pure Testable Geometry & State Invariants (No MLNMapView Dependency)

  /// Nominal screen position of the aiming crosshair (40% from top), or `nil` when viewport bounds are empty.
  nonisolated static func reticleScreenPoint(
    in bounds: CGRect,
    yFraction: CGFloat = AppConstants.Map.aimingCrosshairYFraction
  ) -> CGPoint? {
    guard bounds.width > 0, bounds.height > 0 else {
      return nil
    }
    return CGPoint(
      x: bounds.midX,
      y: bounds.height * yFraction
    )
  }

  /// Returns `true` once finger displacement exceeds the 6pt sub-threshold tremor guard,
  /// preventing Glove Mode target locks (30–33pt) from detaching prematurely on stationary holds.
  nonisolated static func hasExceededLongPressDragThreshold(
    from beganPoint: CGPoint,
    to currentPoint: CGPoint,
    threshold: CGFloat = longPressDragThreshold
  ) -> Bool {
    hypot(currentPoint.x - beganPoint.x, currentPoint.y - beganPoint.y) >= threshold
  }

  /// Suppresses opening a chart callout when a long-press touches the active draft waypoint being created
  /// and no other snap target is strictly closer to the user's finger (for instance when the draft sits
  /// directly on top of a free route point).
  nonisolated static func shouldSuppressCalloutForDraft(
    draftDistance: CGFloat?,
    hit: WaypointSnapResult?
  ) -> Bool {
    guard let draftDistance else { return false }
    guard let hit else { return true }
    let hitDistance = hypot(hit.visualOffset.width, hit.visualOffset.height)
    return draftDistance <= hitDistance
  }

  /// Begins a long-press session at `touchPoint` (testable state entry point).
  func beginLongPressSession(at touchPoint: CGPoint, now: CFTimeInterval = CACurrentMediaTime()) {
    isLongPressActive = true
    hasDraggedDuringLongPress = false
    longPressBeganPoint = touchPoint
    capture.reset()
    lastLongPressUpdateTime = now
  }

  /// Evaluates whether a `.changed` long-press sample should be ignored due to sub-threshold finger tremor.
  func acceptLongPressDragSample(at touchPoint: CGPoint) -> Bool {
    if !hasDraggedDuringLongPress {
      if let beganPoint = longPressBeganPoint,
         !Self.hasExceededLongPressDragThreshold(from: beganPoint, to: touchPoint) {
        return false
      }
      hasDraggedDuringLongPress = true
    }
    return true
  }

  /// Resets all long-press state and clears any active aiming preview on `.cancelled` / `.failed`.
  func cancelLongPressSession(calloutViewModel: MapCalloutViewModel, style: MLNStyle?) {
    isLongPressActive = false
    hasDraggedDuringLongPress = false
    longPressBeganPoint = nil
    if calloutViewModel.aimingCoordinate != nil {
      styleSynchronizer.updateAimingCoordinate(nil, in: style)
      calloutViewModel.cancelAimingPreview()
    }
  }

  /// Returns whether `regionDidChangeWith` should process reticle handoff / magnetic settle.
  /// Guarded by `!isStartingMagneticRecenter` so MapLibre's synchronous re-entrant inertia-cancellation
  /// callback during `performMagneticRecenter` is ignored while the subsequent arrival callback proceeds.
  func shouldProcessRegionDidChange(
    calloutViewModel: MapCalloutViewModel,
    isMeasureActive: Bool
  ) -> Bool {
    !capture.isStartingMagneticRecenter &&
    !isStartingCalloutRestore &&
    !isLongPressActive &&
    calloutViewModel.isCalloutVisible &&
    !isMeasureActive
  }

  /// Executes a synchronous camera recenter onto a magnetically captured waypoint while holding the
  /// `isStartingMagneticRecenter` re-entrancy guard across the stack frame.
  func performMagneticRecenter(_ synchronousCenterAction: () -> Void) {
    capture.performRecenter(synchronousCenterAction)
  }

  /// Runs a synchronous camera recenter when returning from Measure Distance to Callout while holding
  /// the `isStartingCalloutRestore` re-entrancy guard across the stack frame.
  func performCalloutRestore(_ synchronousCenterAction: () -> Void) {
    isStartingCalloutRestore = true
    defer { isStartingCalloutRestore = false }
    synchronousCenterAction()
  }

  /// Restores the callout aiming reticle onto its preserved target after returning from Measure Distance.
  /// Flies the camera back so the target lands under the 40% reticle if the chart moved while measuring,
  /// or restores the SwiftUI crosshair immediately when already centered within 1 pt.
  func restoreCalloutTarget(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel
  ) {
    let calloutVM = chartViewModel.calloutViewModel
    guard calloutVM.isCalloutVisible,
          !chartViewModel.measureToolViewModel.isActive,
          let targetCoordinate = calloutVM.targetCoordinate,
          CLLocationCoordinate2DIsValid(targetCoordinate),
          let targetScreenPoint = Self.reticleScreenPoint(in: mapView.bounds) else {
      return
    }

    let resolvedScreenPoint = mapView.convert(targetCoordinate, toPointTo: mapView)
    let isNearCenter = hypot(
      resolvedScreenPoint.x - targetScreenPoint.x,
      resolvedScreenPoint.y - targetScreenPoint.y
    ) < 1.0

    capture.reset()

    if !isNearCenter {
      styleSynchronizer.updateAimingCoordinate(targetCoordinate, in: mapView.style)
      calloutVM.beginAiming(
        at: targetCoordinate,
        snappedTarget: calloutVM.snappedTarget,
        needsCentering: true
      )
      performCalloutRestore {
        cameraController.centerCoordinate(
          targetCoordinate,
          atScreenPoint: targetScreenPoint,
          in: mapView,
          resetContentInset: chartViewModel.trackingMode != .courseUp,
          animated: true
        )
      }
    } else {
      styleSynchronizer.updateAimingCoordinate(nil, in: mapView.style)
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        calloutVM.beginAiming(
          at: targetCoordinate,
          snappedTarget: calloutVM.snappedTarget,
          needsCentering: false
        )
      }
    }
  }

  // MARK: - Viewport Resize Handling

  func handleViewportResize(
    in mapView: MLNMapView,
    calloutViewModel: MapCalloutViewModel
  ) {
    guard calloutViewModel.isCentering,
          let target = calloutViewModel.targetCoordinate,
          let style = mapView.style,
          let targetScreenPoint = Self.reticleScreenPoint(in: mapView.bounds) else {
      return
    }
    cameraController.centerCoordinate(
      target,
      atScreenPoint: targetScreenPoint,
      in: mapView,
      resetContentInset: false,
      animated: false
    )
    let snappedTarget = calloutViewModel.snappedTarget
    let resolvedCoord = snappedTarget != nil
      ? target
      : mapView.convert(targetScreenPoint, toCoordinateFrom: mapView)
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      calloutViewModel.interruptCentering(
        at: resolvedCoord,
        snappedTarget: snappedTarget
      )
    }
    styleSynchronizer.updateAimingCoordinate(nil, in: style)
  }

  // MARK: - Long-Press Gesture Handling

  func handleLongPress(
    _ sender: UILongPressGestureRecognizer,
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    draftWaypointID: String?,
    theme: MarineTheme,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    if sender.state == .ended || sender.state == .cancelled || sender.state == .failed {
      isLongPressActive = false
    }

    let calloutVM = chartViewModel.calloutViewModel
    let touchPoint = sender.location(in: mapView)

    switch sender.state {
    case .began:
      beginLongPressSession(at: touchPoint)
      snapFeedbackGenerator.prepare()
      chartViewModel.chartInteractedByUser()

      let feedbackGenerator = UIImpactFeedbackGenerator(style: .medium)
      feedbackGenerator.impactOccurred()

      // Respect Glove Mode touch target sizing (44pt standard, 66pt glove mode) for initial target hit-testing
      // across both visible waypoints and displayed route points.
      let hitSize = theme.minTouchTarget
      let halfHitSize = hitSize / 2.0
      let initialSnap = WaypointMagneticSnap.evaluate(
        reticlePoint: touchPoint,
        source: snapSourceProvider(),
        currentlySnappedTarget: nil,
        attachRadius: halfHitSize,
        detachHysteresis: 0,
        project: { mapView.convert($0, toPointTo: mapView) },
        unproject: { mapView.convert($0, toCoordinateFrom: mapView) }
      )
      let draftDistance = draftWaypointID.flatMap {
        draftWaypointDistance(draftID: $0, at: touchPoint, hitSize: hitSize, in: mapView)
      }

      if Self.shouldSuppressCalloutForDraft(draftDistance: draftDistance, hit: initialSnap) {
        // Interacting with the draft waypoint currently being created (including one placed on top of a route point):
        // ignore map callout presentation.
        break
      } else if let hit = initialSnap {
        styleSynchronizer.updateAimingCoordinate(hit.coordinate, in: mapView.style)
        calloutVM.startAimingPreview(
          at: hit.coordinate,
          snappedTarget: hit.target
        )
      } else {
        let targetCoordinate = mapView.convert(touchPoint, toCoordinateFrom: mapView)
        styleSynchronizer.updateAimingCoordinate(targetCoordinate, in: mapView.style)
        calloutVM.startAimingPreview(at: targetCoordinate, snappedTarget: nil)
      }

    case .changed:
      guard calloutVM.aimingCoordinate != nil else { break }
      let now = CACurrentMediaTime()
      guard now - lastLongPressUpdateTime >= Self.longPressThrottleInterval else { break }
      lastLongPressUpdateTime = now

      let currentTouchPoint = sender.location(in: mapView)
      guard acceptLongPressDragSample(at: currentTouchPoint) else { break }

      let previousSnap = calloutVM.snappedTarget
      let snap = evaluateSnap(
        at: currentTouchPoint,
        in: mapView,
        theme: theme,
        currentlySnappedTarget: previousSnap,
        snapSourceProvider: snapSourceProvider
      )

      let updatedCoordinate: CLLocationCoordinate2D
      let updatedSnappedTarget: MagneticSnapTarget?
      if let snap {
        updatedCoordinate = snap.coordinate
        updatedSnappedTarget = snap.target
        if snap.target != previousSnap {
          snapFeedbackGenerator.selectionChanged()
        }
      } else {
        updatedCoordinate = mapView.convert(currentTouchPoint, toCoordinateFrom: mapView)
        updatedSnappedTarget = nil
      }

      styleSynchronizer.updateAimingCoordinate(updatedCoordinate, in: mapView.style)
      calloutVM.updateAimingPreview(
        at: updatedCoordinate,
        snappedTarget: updatedSnappedTarget
      )

    case .ended:
      isLongPressActive = false
      longPressBeganPoint = nil
      if let currentAimingCoordinate = calloutVM.aimingCoordinate {
        let resolvedCoordinate: CLLocationCoordinate2D
        let resolvedSnappedTarget: MagneticSnapTarget?

        // Preserve initial Glove Mode touch-target lock if the user released without dragging,
        // since minTouchTarget/2 (33pt) intentionally exceeds the magnetic detach radius (30pt).
        if !hasDraggedDuringLongPress, let lockedTarget = calloutVM.snappedTarget {
          resolvedCoordinate = currentAimingCoordinate
          resolvedSnappedTarget = lockedTarget
        } else if let snap = evaluateSnap(
          at: touchPoint,
          in: mapView,
          theme: theme,
          currentlySnappedTarget: calloutVM.snappedTarget,
          snapSourceProvider: snapSourceProvider
        ) {
          resolvedCoordinate = snap.coordinate
          resolvedSnappedTarget = snap.target
        } else {
          resolvedCoordinate = mapView.convert(touchPoint, toCoordinateFrom: mapView)
          resolvedSnappedTarget = nil
        }

        styleSynchronizer.updateAimingCoordinate(resolvedCoordinate, in: mapView.style)

        let targetScreenPoint = CGPoint(
          x: mapView.bounds.midX,
          y: mapView.bounds.height * AppConstants.Map.aimingCrosshairYFraction
        )
        let resolvedScreenPoint = mapView.convert(resolvedCoordinate, toPointTo: mapView)
        let isNearCenter = hypot(
          resolvedScreenPoint.x - targetScreenPoint.x,
          resolvedScreenPoint.y - targetScreenPoint.y
        ) < 1.0

        if !isNearCenter {
          calloutVM.beginAiming(
            at: resolvedCoordinate,
            snappedTarget: resolvedSnappedTarget,
            needsCentering: true
          )
          cameraController.centerCoordinate(
            resolvedCoordinate,
            atScreenPoint: targetScreenPoint,
            in: mapView,
            resetContentInset: chartViewModel.trackingMode != .courseUp,
            animated: true
          )
        } else {
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) {
            calloutVM.beginAiming(
              at: resolvedCoordinate,
              snappedTarget: resolvedSnappedTarget,
              needsCentering: false
            )
          }
        }
      }

    case .cancelled, .failed:
      cancelLongPressSession(calloutViewModel: calloutVM, style: mapView.style)

    default:
      break
    }
  }

  // MARK: - Map Region Change Hooks (120Hz Reticle & Zero-Flicker Handoff)

  func regionWillChange(
    in mapView: MLNMapView,
    reason: MLNCameraChangeReason,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    let isZoom = !reason.contains(.programmatic) && MapCameraController.isZoomReason(reason)
    isZoomMoveActive = isZoom
    capture.regionWillChange(
      reason: reason,
      isZoom: isZoom,
      attachedTarget: chartViewModel.calloutViewModel.snappedTarget
    )

    if !reason.contains(.programmatic) {
      snapFeedbackGenerator.prepare()

      let calloutVM = chartViewModel.calloutViewModel
      if calloutVM.isCalloutVisible &&
         !chartViewModel.measureToolViewModel.isActive &&
         calloutVM.isCentering,
         let reticlePoint = Self.reticleScreenPoint(in: mapView.bounds) {
        let snap = evaluateSnap(
          at: reticlePoint,
          in: mapView,
          theme: theme,
          currentlySnappedTarget: calloutVM.snappedTarget,
          snapSourceProvider: snapSourceProvider
        )
        let resolvedCoord = snap?.coordinate ?? mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          calloutVM.interruptCentering(
            at: resolvedCoord,
            snappedTarget: snap?.target,
            visualOffset: snap?.visualOffset ?? .zero
          )
        }
      }
    }
  }

  func regionIsChanging(
    in mapView: MLNMapView,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    excludedGestureRecognizer: UIGestureRecognizer?,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    let calloutVM = chartViewModel.calloutViewModel
    guard calloutVM.isCalloutVisible,
          !chartViewModel.measureToolViewModel.isActive,
          !calloutVM.isCentering,
          calloutVM.aimingCoordinate == nil,
          let reticlePoint = Self.reticleScreenPoint(in: mapView.bounds) else {
      return
    }

    if isMagneticRecentering,
       calloutVM.snappedTarget != nil,
       let lockedCoord = calloutVM.targetCoordinate {
      let lockedPoint = mapView.convert(lockedCoord, toPointTo: mapView)
      let shrinkingOffset = CGSize(
        width: lockedPoint.x - reticlePoint.x,
        height: lockedPoint.y - reticlePoint.y
      )
      calloutVM.updateReticleVisualOffset(shrinkingOffset)
    } else if isZoomMoveActive {
      let now = CACurrentMediaTime()
      if let lockedTarget = calloutVM.snappedTarget, let lockedCoord = calloutVM.targetCoordinate {
        let targetPoint = mapView.convert(lockedCoord, toPointTo: mapView)
        if let retained = WaypointMagneticSnap.evaluateRetention(
          reticlePoint: reticlePoint,
          targetScreenPoint: targetPoint,
          target: lockedTarget,
          coordinate: lockedCoord,
          detachRadius: magneticDetachRadius(for: theme)
        ) {
          calloutVM.updateReticleVisualOffset(retained.visualOffset)
        } else {
          lastTargetUpdateTime = now
          let targetCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
          calloutVM.updateTarget(coordinate: targetCoord, snappedTarget: nil, visualOffset: .zero)
        }
      } else if now - lastTargetUpdateTime >= Self.emptyWaterTargetThrottleInterval {
        lastTargetUpdateTime = now
        let targetCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        calloutVM.updateTarget(coordinate: targetCoord, snappedTarget: nil, visualOffset: .zero)
      }
    } else {
      let previousSnap = calloutVM.snappedTarget
      let snap = evaluateSnap(
        at: reticlePoint,
        in: mapView,
        theme: theme,
        currentlySnappedTarget: previousSnap,
        snapSourceProvider: snapSourceProvider
      )

      let now = CACurrentMediaTime()
      if let snap {
        if snap.target != previousSnap {
          snapFeedbackGenerator.selectionChanged()
          lastTargetUpdateTime = now
          calloutVM.updateTarget(
            coordinate: snap.coordinate,
            snappedTarget: snap.target,
            visualOffset: snap.visualOffset
          )
        } else {
          calloutVM.updateReticleVisualOffset(snap.visualOffset)
        }

        // Stop pan deceleration inertia once the finger is off screen so the reticle catches
        // a target instead of coasting past it, while never blocking an active finger drag
        // or a short flick meant to leave the target already targeted when the pan began.
        if capture.shouldCaptureInertia(on: snap, in: mapView, excludingGestureRecognizer: excludedGestureRecognizer) {
          capture.performRecenter {
            cameraController.centerCoordinate(
              snap.coordinate,
              atScreenPoint: reticlePoint,
              in: mapView,
              resetContentInset: false,
              animated: true
            )
          }
        }
      } else if previousSnap != nil {
        capture.forgetPanStartTarget()
        lastTargetUpdateTime = now
        let targetCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        calloutVM.updateTarget(coordinate: targetCoord, snappedTarget: nil, visualOffset: .zero)
      } else if now - lastTargetUpdateTime >= Self.emptyWaterTargetThrottleInterval {
        lastTargetUpdateTime = now
        let targetCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        calloutVM.updateTarget(coordinate: targetCoord, snappedTarget: nil, visualOffset: .zero)
      }
    }
  }

  func regionDidChange(
    in mapView: MLNMapView,
    reason: MLNCameraChangeReason,
    chartViewModel: ChartViewModel,
    theme: MarineTheme,
    snapSourceProvider: () -> WaypointSnapSource
  ) {
    let wasZoomMove = isZoomMoveActive || MapCameraController.isZoomReason(reason)
    isZoomMoveActive = false
    capture.regionDidChange()

    let calloutVM = chartViewModel.calloutViewModel
    guard shouldProcessRegionDidChange(
      calloutViewModel: calloutVM,
      isMeasureActive: chartViewModel.measureToolViewModel.isActive
    ),
    let reticlePoint = Self.reticleScreenPoint(in: mapView.bounds) else {
      return
    }

    if calloutVM.isCentering {
      let resolvedCoord: CLLocationCoordinate2D
      let resolvedSnappedTarget: MagneticSnapTarget?
      if let lockedTarget = calloutVM.snappedTarget, let lockedCoord = calloutVM.targetCoordinate {
        resolvedCoord = lockedCoord
        resolvedSnappedTarget = lockedTarget
      } else if let snap = evaluateSnap(
        at: reticlePoint,
        in: mapView,
        theme: theme,
        currentlySnappedTarget: calloutVM.snappedTarget,
        snapSourceProvider: snapSourceProvider
      ) {
        resolvedCoord = snap.coordinate
        resolvedSnappedTarget = snap.target
      } else {
        resolvedCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        resolvedSnappedTarget = nil
      }

      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        calloutVM.completeCentering(
          at: resolvedCoord,
          snappedTarget: resolvedSnappedTarget
        )
      }
    } else {
      let snap: WaypointSnapResult?
      if wasZoomMove {
        if let lockedTarget = calloutVM.snappedTarget, let lockedCoord = calloutVM.targetCoordinate {
          let targetPoint = mapView.convert(lockedCoord, toPointTo: mapView)
          snap = WaypointMagneticSnap.evaluateRetention(
            reticlePoint: reticlePoint,
            targetScreenPoint: targetPoint,
            target: lockedTarget,
            coordinate: lockedCoord,
            detachRadius: magneticDetachRadius(for: theme)
          )
        } else {
          snap = nil
        }
      } else {
        snap = evaluateSnap(
          at: reticlePoint,
          in: mapView,
          theme: theme,
          currentlySnappedTarget: calloutVM.snappedTarget,
          snapSourceProvider: snapSourceProvider
        )
      }

      if let snap {
        if capture.shouldRecenterAtRest(on: snap) {
          calloutVM.updateTarget(
            coordinate: snap.coordinate,
            snappedTarget: snap.target,
            visualOffset: snap.visualOffset
          )
          cameraController.centerCoordinate(
            snap.coordinate,
            atScreenPoint: reticlePoint,
            in: mapView,
            resetContentInset: false,
            animated: true
          )
        } else {
          calloutVM.updateTarget(
            coordinate: snap.coordinate,
            snappedTarget: snap.target,
            visualOffset: .zero
          )
        }
      } else {
        capture.reset()
        let aimingCoord = mapView.convert(reticlePoint, toCoordinateFrom: mapView)
        calloutVM.updateTarget(coordinate: aimingCoord, snappedTarget: nil, visualOffset: .zero)
      }
    }
  }

  // MARK: - Private Helpers

  private func draftWaypointDistance(
    draftID: String,
    at touchPoint: CGPoint,
    hitSize: CGFloat,
    in mapView: MLNMapView
  ) -> CGFloat? {
    let halfHitSize = hitSize / 2.0
    let touchRect = CGRect(
      x: touchPoint.x - halfHitSize,
      y: touchPoint.y - halfHitSize,
      width: hitSize,
      height: hitSize
    )
    let features = mapView.visibleFeatures(
      in: touchRect,
      styleLayerIdentifiers: [
        MapLayerIdentifier.goToWaypoint.rawValue,
        MapLayerIdentifier.visibleWaypoints.rawValue
      ]
    )
    for case let feature as MLNPointFeature in features {
      guard feature.attributes[MapFeatureKey.id.rawValue] as? String == draftID else { continue }
      let pt = mapView.convert(feature.coordinate, toPointTo: mapView)
      return hypot(pt.x - touchPoint.x, pt.y - touchPoint.y)
    }
    return nil
  }

  private func magneticDetachRadius(for theme: MarineTheme) -> CGFloat {
    WaypointMagneticSnap.detachRadius(isGloveMode: theme.isGloveMode)
  }

  private func evaluateSnap(
    at point: CGPoint,
    in mapView: MLNMapView,
    theme: MarineTheme,
    currentlySnappedTarget: MagneticSnapTarget?,
    snapSourceProvider: () -> WaypointSnapSource
  ) -> WaypointSnapResult? {
    WaypointMagneticSnap.evaluate(
      reticlePoint: point,
      source: snapSourceProvider(),
      currentlySnappedTarget: currentlySnappedTarget,
      isGloveMode: theme.isGloveMode,
      project: { mapView.convert($0, toPointTo: mapView) },
      unproject: { mapView.convert($0, toCoordinateFrom: mapView) }
    )
  }
}

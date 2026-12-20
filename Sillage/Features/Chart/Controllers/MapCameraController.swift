//
//  MapCameraController.swift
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
import OSLog
import UIKit

/// Snapshot of the MapLibre camera captured prior to a forced style reload (e.g. network reconnection).
struct SavedMapCameraSnapshot: Equatable, Sendable {
  let center: CLLocationCoordinate2D
  let zoomLevel: Double
  let direction: CLLocationDirection
}

/// Exclusive owner of all `MLNMapView` camera mutations (`setCenter`, `setCamera`, `setVisibleCoordinateBounds`),
/// `contentInset` management, `cameraMoveStream` consumption, and rough-sea tracking tolerance margins.
@MainActor
final class MapCameraController {

  private var streamTask: TaskCancellable?

  private(set) var lastTrackingMode: ChartTrackingMode = .free
  private(set) var lastBounds: CGRect = .zero
  private(set) var hasAppliedInitialCamera: Bool = false
  private(set) var pendingReloadCamera: SavedMapCameraSnapshot?

  /// Technical Design Choice: Vessel Centering Gesture Tolerance Margin
  /// Tracks the initial anchor coordinate and screen point at the start of a manual drag gesture,
  /// allowing accidental touches, slips, and small vibrations to be tolerated without immediately breaking tracking mode.
  private(set) var initialPanCenterCoordinate: CLLocationCoordinate2D?
  private(set) var initialPanScreenPoint: CGPoint?
  private(set) var hasExceededTrackingMargin: Bool = false

  func cancelTasks() {
    streamTask?.cancel()
    streamTask = nil
  }

  // MARK: - Pure Testable Camera & Viewport Geometry (No MLNMapView Dependency)

  nonisolated static func isZoomReason(_ reason: MLNCameraChangeReason) -> Bool {
    reason.contains(.gesturePinch) ||
    reason.contains(.gestureZoomIn) ||
    reason.contains(.gestureZoomOut) ||
    reason.contains(.gestureOneFingerZoom)
  }

  nonisolated static func isUserGestureReason(_ reason: MLNCameraChangeReason) -> Bool {
    reason.contains(.gesturePan) ||
    reason.contains(.gesturePinch) ||
    reason.contains(.gestureRotate) ||
    reason.contains(.gestureZoomIn) ||
    reason.contains(.gestureZoomOut) ||
    reason.contains(.gestureOneFingerZoom) ||
    reason.contains(.gestureTilt) ||
    reason.contains(.resetNorth)
  }

  /// Auto-follow camera moves are programmatic updates while tracking is active (never user gestures),
  /// so their `UserDefaults` persistence is throttled instead of writing at 1 Hz.
  nonisolated static func shouldThrottleCameraSave(
    for reason: MLNCameraChangeReason,
    trackingMode: ChartTrackingMode
  ) -> Bool {
    trackingMode != .free && reason.contains(.programmatic) && !isUserGestureReason(reason)
  }

  /// Computes the shortest unsigned angular separation between two compass bearings, handling 0°/360° wrap-around.
  /// Returns `nil` when either input angle is non-finite.
  nonisolated static func shortestHeadingDelta(
    from currentHeading: Measurement<UnitAngle>,
    to targetHeading: Measurement<UnitAngle>
  ) -> Measurement<UnitAngle>? {
    let currentDeg = currentHeading.normalizedDegrees
    let targetDeg = targetHeading.normalizedDegrees
    guard currentDeg.isFinite, targetDeg.isFinite else {
      return nil
    }
    let rawDiff = abs(targetDeg - currentDeg)
    let shortestDeg = min(rawDiff, 360.0 - rawDiff)
    return Measurement(value: shortestDeg, unit: .degrees)
  }

  /// Returns `true` when an auto-follow `.center` move shifts the vessel by less than `0.5 pt` on screen
  /// and rotates the chart by less than `0.25°` (with no zoom change), allowing us to skip
  /// `setCenter(..., animated: true)` and avoid waking the Metal GPU every second while nearly stationary.
  nonisolated static func shouldSkipAutoFollowCenter(
    currentCenterScreenPoint: CGPoint,
    targetScreenPoint: CGPoint,
    currentHeading: Measurement<UnitAngle>,
    targetHeading: Measurement<UnitAngle>?,
    hasExplicitZoomChange: Bool
  ) -> Bool {
    guard !hasExplicitZoomChange else { return false }
    guard currentCenterScreenPoint.x.isFinite,
          currentCenterScreenPoint.y.isFinite,
          targetScreenPoint.x.isFinite,
          targetScreenPoint.y.isFinite else {
      return false
    }

    let screenOffset = hypot(
      targetScreenPoint.x - currentCenterScreenPoint.x,
      targetScreenPoint.y - currentCenterScreenPoint.y
    )
    guard screenOffset < AppConstants.Map.autoFollowCenterOffsetThreshold else {
      return false
    }

    if let targetHeading {
      guard let headingDelta = shortestHeadingDelta(from: currentHeading, to: targetHeading),
            headingDelta < AppConstants.Map.autoFollowHeadingDeltaThreshold else {
        return false
      }
    }

    return true
  }

  nonisolated static func shouldBreakTracking(for reason: MLNCameraChangeReason) -> Bool {
    let isZooming = isZoomReason(reason)
    let isPanningOrRotating = reason.contains(.gesturePan) || reason.contains(.gestureRotate)
    // Break tracking ONLY if panning/rotating and NOT zooming
    return isPanningOrRotating && !isZooming
  }

  nonisolated static func hasExceededTrackingBreakThreshold(
    from initialScreenPoint: CGPoint,
    to currentScreenPoint: CGPoint,
    isGloveMode: Bool
  ) -> Bool {
    let displacement = hypot(
      currentScreenPoint.x - initialScreenPoint.x,
      currentScreenPoint.y - initialScreenPoint.y
    )
    let threshold = isGloveMode
      ? AppConstants.Map.trackingBreakGloveThreshold
      : AppConstants.Map.trackingBreakThreshold
    return displacement >= threshold
  }

  /// Returns `true` when a buffered `.center(..., isAutoFollow: true)` camera event has gone stale
  /// before consumption (tracking broke to `.free`, a user gesture is active, or an aiming / offline
  /// selection mode suspended auto-follow) and must be dropped instead of pulling or rotating the chart.
  nonisolated static func shouldDropStaleAutoFollowCenter(
    trackingMode: ChartTrackingMode,
    isMapMoving: Bool,
    suspendsCameraAutoFollow: Bool
  ) -> Bool {
    trackingMode == .free || isMapMoving || suspendsCameraAutoFollow
  }

  /// Computes the look-ahead top `contentInset` for `.courseUp` tracking, returning `.zero` in all other modes,
  /// whenever an aiming or offline-selection mode suspends auto-follow, or on empty bounds.
  nonisolated static func courseUpContentInset(
    for bounds: CGRect,
    trackingMode: ChartTrackingMode,
    suspendsCameraAutoFollow: Bool = false
  ) -> UIEdgeInsets {
    guard trackingMode == .courseUp, !suspendsCameraAutoFollow, bounds.height > 0 else {
      return .zero
    }
    return UIEdgeInsets(top: bounds.height / 3.0, left: 0, bottom: 0, right: 0)
  }

  /// Pure screen-space offset math returning the new screen point where the current camera center must move
  /// so that a coordinate currently at `currentCoordScreenPoint` lands at `targetScreenPoint`.
  nonisolated static func centerScreenPointForTarget(
    _ currentCoordScreenPoint: CGPoint,
    toAppearAt targetScreenPoint: CGPoint,
    currentCenterScreenPoint: CGPoint
  ) -> CGPoint {
    let deltaX = currentCoordScreenPoint.x - targetScreenPoint.x
    let deltaY = currentCoordScreenPoint.y - targetScreenPoint.y
    return CGPoint(
      x: currentCenterScreenPoint.x + deltaX,
      y: currentCenterScreenPoint.y + deltaY
    )
  }

  /// Computes the unobstructed screen rectangle used by `isCoordinateVisible`.
  nonisolated static func visibleContentRect(
    in bounds: CGRect,
    topSafeAreaInset: CGFloat,
    sheetClearance: CGFloat = 240.0
  ) -> CGRect {
    CGRect(
      x: 0,
      y: topSafeAreaInset,
      width: bounds.width,
      height: max(50.0, bounds.height - sheetClearance - topSafeAreaInset)
    )
  }

  /// Pure screen-space vertical camera shift calculation fitting `[minY, maxY]` inside `visibleVerticalRange`.
  /// Accepts pre-resolved screen clearance bounds (`topClearance...bottomClearance`) rather than `sheetHeight`,
  /// keeping it independent of iPhone bottom sheets vs iPad lateral drawers.
  /// Returns `0` when the vertical shift is sub-point (`<= 1pt`).
  nonisolated static func verticalShiftToFitRange(
    minY: CGFloat,
    maxY: CGFloat,
    fallbackPointY: CGFloat?,
    fallbackBottomOffset: CGFloat,
    visibleVerticalRange: ClosedRange<CGFloat>
  ) -> CGFloat {
    let topClearance = visibleVerticalRange.lowerBound
    let targetBottomY = visibleVerticalRange.upperBound

    var deltaY: CGFloat = 0.0

    if maxY > targetBottomY {
      let neededShiftUp = maxY - targetBottomY
      if minY - neededShiftUp >= topClearance {
        deltaY = neededShiftUp
      } else if let fallbackY = fallbackPointY {
        let fallbackBottom = fallbackY + fallbackBottomOffset
        if fallbackBottom > targetBottomY {
          deltaY = fallbackBottom - targetBottomY
        } else if fallbackY < topClearance {
          deltaY = fallbackY - topClearance
        }
      }
    } else if minY < topClearance {
      let neededShiftDown = minY - topClearance
      if maxY - neededShiftDown <= targetBottomY {
        deltaY = neededShiftDown
      } else if let fallbackY = fallbackPointY {
        let fallbackBottom = fallbackY + fallbackBottomOffset
        if fallbackY < topClearance {
          deltaY = fallbackY - topClearance
        } else if fallbackBottom > targetBottomY {
          deltaY = fallbackBottom - targetBottomY
        }
      }
    }

    return abs(deltaY) > 1.0 ? deltaY : 0.0
  }

  // MARK: - Testable Reload & Tracking Tolerance State Transitions

  /// Records that the initial boot camera has been applied so subsequent style reloads preserve live camera state.
  func markInitialCameraApplied() {
    hasAppliedInitialCamera = true
  }

  /// Stores a pre-reload camera snapshot if the initial camera was already applied.
  func captureReloadCamera(_ snapshot: SavedMapCameraSnapshot) {
    guard hasAppliedInitialCamera else { return }
    pendingReloadCamera = snapshot
  }

  /// Atomically consumes and clears any saved pre-reload camera snapshot.
  func consumePendingReloadCamera() -> SavedMapCameraSnapshot? {
    let saved = pendingReloadCamera
    pendingReloadCamera = nil
    return saved
  }

  /// Updates `lastBounds` and returns `true` when the viewport size has changed.
  func consumeBoundsSizeChange(_ newBounds: CGRect) -> Bool {
    guard lastBounds.size != newBounds.size else { return false }
    lastBounds = newBounds
    return true
  }

  func beginTrackingPanEvaluation(coordinate: CLLocationCoordinate2D, screenPoint: CGPoint) {
    initialPanCenterCoordinate = coordinate
    initialPanScreenPoint = screenPoint
    hasExceededTrackingMargin = false
  }

  /// Evaluates whether the panned anchor point has crossed the rough-sea tolerance margin, latching `hasExceededTrackingMargin`.
  func evaluateTrackingDisplacement(currentScreenPoint: CGPoint, isGloveMode: Bool) -> Bool {
    guard !hasExceededTrackingMargin, let initialPoint = initialPanScreenPoint else {
      return false
    }
    if Self.hasExceededTrackingBreakThreshold(
      from: initialPoint,
      to: currentScreenPoint,
      isGloveMode: isGloveMode
    ) {
      hasExceededTrackingMargin = true
      return true
    }
    return false
  }

  func resetTrackingPanEvaluation() {
    initialPanCenterCoordinate = nil
    initialPanScreenPoint = nil
    hasExceededTrackingMargin = false
  }

  // MARK: - Centralized MLNMapView Camera Commands

  func applyInitialViewportCamera(from viewModel: ChartViewModel, in mapView: MLNMapView) {
    mapView.setCenter(
      viewModel.centerCoordinate,
      zoomLevel: viewModel.zoomLevel,
      direction: viewModel.chartDirection.converted(to: .degrees).value,
      animated: false
    )
  }

  func syncCameraAfterChartSourceSwitch(from viewModel: ChartViewModel, in mapView: MLNMapView) {
    applyInitialViewportCamera(from: viewModel, in: mapView)
  }

  /// Resets heading (`0°`) and pitch (`0°`) in a single non-animated camera transaction when deviated.
  func resetToNorthUpLevelIfNeeded(in mapView: MLNMapView) {
    guard mapView.direction != 0 || mapView.camera.pitch != 0 else { return }
    let camera = mapView.camera
    camera.heading = 0
    camera.pitch = 0
    mapView.setCamera(camera, animated: false)
  }

  /// Resets any Course-Up look-ahead `contentInset`, heading (`0°`), and pitch (`0°`) synchronously
  /// before North-Up screen-to-coordinate projections (such as computing the default offline crop box)
  /// so projected bounds match the final un-insetted viewport without shifting on the next `updateUIView`.
  func prepareForNorthUpProjection(in mapView: MLNMapView) {
    if mapView.contentInset != .zero {
      mapView.contentInset = .zero
    }
    resetToNorthUpLevelIfNeeded(in: mapView)
  }

  func syncOfflineSelectionRotationLock(isSelectionModeActive: Bool, in mapView: MLNMapView) {
    if isSelectionModeActive {
      mapView.isRotateEnabled = false
      // Restore North-Up orientation and level pitch immediately without animation.
      // Mathematical integrity: animated transitions cause mapView.convert() to project against
      // a transient tilted/rotated perspective, producing corrupted coordinates.
      resetToNorthUpLevelIfNeeded(in: mapView)
    } else {
      mapView.isRotateEnabled = true
    }
  }

  func syncTrackingModeAndContentInset(
    trackingMode: ChartTrackingMode,
    suspendsCameraAutoFollow: Bool,
    in mapView: MLNMapView,
    delegate: MLNMapViewDelegate
  ) {
    // Stop inertia cleanly when locking tracking mode without triggering delegate events
    if lastTrackingMode != trackingMode {
      if lastTrackingMode == .free && trackingMode != .free {
        mapView.delegate = nil
        mapView.setCamera(mapView.camera, animated: false)
        mapView.delegate = delegate
      }
      lastTrackingMode = trackingMode
    }

    if mapView.userTrackingMode != .none {
      mapView.userTrackingMode = .none
    }

    let newInset = Self.courseUpContentInset(
      for: mapView.bounds,
      trackingMode: trackingMode,
      suspendsCameraAutoFollow: suspendsCameraAutoFollow
    )
    if mapView.contentInset != newInset {
      // Clear look-ahead inset without animation when auto-follow is suspended (crosshair aiming or offline
      // selection) so `mapView.centerCoordinate` and viewport projections align immediately without racing camera moves.
      mapView.setContentInset(newInset, animated: !suspendsCameraAutoFollow, completionHandler: nil)
    }

    mapView.compassView.isUserInteractionEnabled = (trackingMode != .courseUp || suspendsCameraAutoFollow)
  }

  func enforceDisabledNativeUserTracking(on mapView: MLNMapView, mode: MLNUserTrackingMode) {
    guard mode != .none else { return }
    Task { @MainActor [weak mapView] in
      guard let mapView, mapView.userTrackingMode != .none else { return }
      mapView.userTrackingMode = .none
    }
  }

  func isCoordinateVisible(_ coordinate: CLLocationCoordinate2D, in mapView: MLNMapView) -> Bool {
    let pt = mapView.convert(coordinate, toPointTo: mapView)
    let visibleRect = Self.visibleContentRect(
      in: mapView.bounds,
      topSafeAreaInset: mapView.safeAreaInsets.top
    )
    return visibleRect.contains(pt)
  }

  /// Pure geometric projection computing the camera center coordinate required for `coordinate` to appear at `targetPoint` on screen.
  func centerCoordinateToPosition(
    _ coordinate: CLLocationCoordinate2D,
    at targetPoint: CGPoint,
    in mapView: MLNMapView
  ) -> CLLocationCoordinate2D {
    let currentCoordPoint = mapView.convert(coordinate, toPointTo: mapView)
    let currentCenterPoint = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
    let newCenterPoint = Self.centerScreenPointForTarget(
      currentCoordPoint,
      toAppearAt: targetPoint,
      currentCenterScreenPoint: currentCenterPoint
    )
    return mapView.convert(newCenterPoint, toCoordinateFrom: mapView)
  }

  /// Synchronously centers the map so `coordinate` lands at `targetPoint` on screen.
  /// Preserves delegate attachment so callers (such as `CalloutAimingController`) receive synchronous cancellation
  /// and completion `regionDidChangeWith` callbacks as expected.
  func centerCoordinate(
    _ coordinate: CLLocationCoordinate2D,
    atScreenPoint targetPoint: CGPoint,
    in mapView: MLNMapView,
    resetContentInset: Bool,
    animated: Bool
  ) {
    if resetContentInset && mapView.contentInset != .zero {
      mapView.contentInset = .zero
    }
    let newCenterCoordinate = centerCoordinateToPosition(coordinate, at: targetPoint, in: mapView)
    mapView.setCenter(newCenterCoordinate, animated: animated)
  }

  /// Shifts the map camera vertically so `[minY, maxY]` fits comfortably between the top HUD clearance and bottom sheet.
  func shiftToFitVerticalRange(
    minY: CGFloat,
    maxY: CGFloat,
    fallbackPoint: CGPoint?,
    fallbackBottomOffset: CGFloat? = nil,
    in mapView: MLNMapView,
    sheetHeight: CGFloat,
    isGloveMode: Bool
  ) {
    let safeBottom = mapView.safeAreaInsets.bottom
    let marginAboveSheet: CGFloat = 24.0
    let topClearance: CGFloat = max(mapView.safeAreaInsets.top + 80.0, MarineTheme.Metrics.topToolbarClearance)

    let effectiveSheetHeight = sheetHeight > 0 ? sheetHeight : (isGloveMode ? 260.0 : 220.0)
    let dialogTopY = mapView.bounds.height - effectiveSheetHeight - safeBottom
    let targetPinBottomY = max(topClearance, dialogTopY - marginAboveSheet)
    let effectiveFallbackOffset = fallbackBottomOffset ?? MarinePinGraphicsFactory.pinHeight

    let deltaY = Self.verticalShiftToFitRange(
      minY: minY,
      maxY: maxY,
      fallbackPointY: fallbackPoint?.y,
      fallbackBottomOffset: effectiveFallbackOffset,
      visibleVerticalRange: topClearance...targetPinBottomY
    )

    if deltaY != 0.0 {
      let currentCenterPoint = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
      let newCenterPoint = CGPoint(x: currentCenterPoint.x, y: currentCenterPoint.y + deltaY)
      let newCenterCoordinate = mapView.convert(newCenterPoint, toCoordinateFrom: mapView)
      mapView.setCenter(newCenterCoordinate, animated: true)
    }
  }

  // MARK: - Style Reload Camera Capture & Restoration

  func captureReloadCameraIfNeeded(from mapView: MLNMapView) {
    captureReloadCamera(
      SavedMapCameraSnapshot(
        center: mapView.centerCoordinate,
        zoomLevel: mapView.zoomLevel,
        direction: mapView.direction
      )
    )
  }

  func restoreCameraAfterStyleLoad(from viewModel: ChartViewModel, in mapView: MLNMapView) {
    if let savedCamera = consumePendingReloadCamera() {
      mapView.setCenter(
        savedCamera.center,
        zoomLevel: savedCamera.zoomLevel,
        direction: savedCamera.direction,
        animated: false
      )
    } else if !hasAppliedInitialCamera {
      markInitialCameraApplied()
      applyInitialViewportCamera(from: viewModel, in: mapView)
    }
  }

  // MARK: - Camera Stream Subscription

  func startCameraStreamSubscription(for mapView: MLNMapView, viewModel: ChartViewModel) {
    streamTask?.cancel()
    let stream = viewModel.cameraMoveStream
    streamTask = TaskCancellable(Task { @MainActor [weak self, weak mapView, weak viewModel] in
      for await event in stream {
        guard !Task.isCancelled, let self, let mapView, let viewModel else { break }
        self.applyCameraMoveEvent(event, in: mapView, viewModel: viewModel)
      }
    })
  }

  /// Synchronously dispatches a camera command to MapLibre so newer GPS / user camera events
  /// immediately interrupt in-flight animations instead of queueing behind suspended `await` frames.
  private func applyCameraMoveEvent(
    _ event: CameraMoveEvent,
    in mapView: MLNMapView,
    viewModel: ChartViewModel
  ) {
    switch event {
    case .fitBounds(let bounds, let padding, let animated):
      // Synchronously reset North-Up and/or Course-Up `contentInset` before framing so `setVisibleCoordinateBounds`
      // never computes zoom/center against a rotated or top-insetted viewport when the stream runs ahead of `updateUIView`.
      if viewModel.interactionState == .selectingOfflineRegion {
        prepareForNorthUpProjection(in: mapView)
      } else if viewModel.trackingMode != .courseUp || viewModel.interactionState.suspendsCameraAutoFollow,
                mapView.contentInset != .zero {
        mapView.contentInset = .zero
      }
      let mlnBounds = MLNCoordinateBounds(sw: bounds.southWest, ne: bounds.northEast)
      mapView.setVisibleCoordinateBounds(mlnBounds, edgePadding: padding, animated: animated, completionHandler: nil)
    case .center(let coordinate, let zoom, let heading, let isAutoFollow):
      if isAutoFollow,
         Self.shouldDropStaleAutoFollowCenter(
           trackingMode: viewModel.trackingMode,
           isMapMoving: viewModel.isMapMoving,
           suspendsCameraAutoFollow: viewModel.interactionState.suspendsCameraAutoFollow
         ) {
        break
      }
      // Synchronously clear any leftover Course-Up inset before centering when auto-follow is suspended
      // (crosshair aiming or offline selection) so `setCenter` never animates against a stale top inset.
      if viewModel.interactionState.suspendsCameraAutoFollow, mapView.contentInset != .zero {
        mapView.contentInset = .zero
      }
      let targetZoom = zoom ?? mapView.zoomLevel
      if isAutoFollow, mapView.bounds.width > 0, mapView.bounds.height > 0 {
        let currentCenterPoint = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
        let targetPoint = mapView.convert(coordinate, toPointTo: mapView)
        let hasExplicitZoomChange = zoom.map { abs($0 - mapView.zoomLevel) >= 1e-4 } ?? false
        if Self.shouldSkipAutoFollowCenter(
          currentCenterScreenPoint: currentCenterPoint,
          targetScreenPoint: targetPoint,
          currentHeading: Measurement(value: mapView.direction, unit: .degrees),
          targetHeading: heading,
          hasExplicitZoomChange: hasExplicitZoomChange
        ) {
          break
        }
      }
      if let heading {
        mapView.setCenter(
          coordinate,
          zoomLevel: targetZoom,
          direction: heading.converted(to: .degrees).value,
          animated: true,
          completionHandler: nil
        )
      } else {
        mapView.setCenter(coordinate, zoomLevel: targetZoom, animated: true)
      }
    case .positionAtScreenFraction(let coordinate, let yFraction, let xFraction):
      guard mapView.bounds.height > 0, mapView.bounds.width > 0 else {
        mapView.setCenter(coordinate, animated: true)
        break
      }
      let targetPoint = CGPoint(
        x: mapView.bounds.width * xFraction,
        y: mapView.bounds.height * yFraction
      )
      centerCoordinate(
        coordinate,
        atScreenPoint: targetPoint,
        in: mapView,
        resetContentInset: viewModel.trackingMode != .courseUp || viewModel.interactionState.suspendsCameraAutoFollow,
        animated: true
      )
    }
  }

  // MARK: - Region Change Lifecycle

  func regionWillChange(
    in mapView: MLNMapView,
    reason: MLNCameraChangeReason,
    viewModel: ChartViewModel
  ) {
    guard !reason.contains(.programmatic) else { return }
    if !viewModel.isMapMoving {
      viewModel.isMapMoving = true
    }

    guard viewModel.trackingMode != .free,
          !viewModel.interactionState.suspendsCameraAutoFollow else {
      return
    }

    if Self.shouldBreakTracking(for: reason) {
      beginTrackingPanEvaluation(
        coordinate: mapView.centerCoordinate,
        screenPoint: mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
      )
    } else {
      resetTrackingPanEvaluation()
    }
  }

  func regionIsChanging(
    in mapView: MLNMapView,
    viewModel: ChartViewModel,
    isGloveMode: Bool
  ) {
    let mpp = mapView.metersPerPoint(atLatitude: mapView.centerCoordinate.latitude)
    viewModel.throttledUpdateMapScaleAndZoom(metersPerPoint: mpp, zoomLevel: mapView.zoomLevel)
    viewModel.throttledUpdateCenterCoordinate(mapView.centerCoordinate)

    if viewModel.trackingMode != .free,
       !viewModel.interactionState.suspendsCameraAutoFollow,
       let initialCoord = initialPanCenterCoordinate {
      let currentPoint = mapView.convert(initialCoord, toPointTo: mapView)
      if evaluateTrackingDisplacement(currentScreenPoint: currentPoint, isGloveMode: isGloveMode) {
        viewModel.chartInteractedByUser()
      }
    }
  }

  func regionDidChange(
    in mapView: MLNMapView,
    reason: MLNCameraChangeReason,
    viewModel: ChartViewModel
  ) {
    if viewModel.isMapMoving {
      viewModel.isMapMoving = false
    }

    Task { @MainActor [weak self, weak mapView, weak viewModel] in
      guard let self, let mapView, let viewModel else { return }

      let mpp = mapView.metersPerPoint(atLatitude: mapView.centerCoordinate.latitude)
      viewModel.updateMapScaleAndZoomImmediately(metersPerPoint: mpp, zoomLevel: mapView.zoomLevel)
      viewModel.updateCenterCoordinateImmediately(mapView.centerCoordinate)
      viewModel.chartDirection = Measurement(value: mapView.direction, unit: UnitAngle.degrees)

      if Self.shouldThrottleCameraSave(for: reason, trackingMode: viewModel.trackingMode) {
        viewModel.scheduleThrottledCameraSave()
      } else {
        viewModel.saveCameraState()
      }

      let visibleBounds = mapView.visibleCoordinateBounds
      viewModel.currentVisibleBounds = GeographicBoundingBox(
        southWest: visibleBounds.sw,
        northEast: visibleBounds.ne
      )

      if viewModel.trackingMode != .free {
        if self.hasExceededTrackingMargin {
          viewModel.chartInteractedByUser()
        } else if Self.shouldBreakTracking(for: reason) {
          if !viewModel.interactionState.suspendsTrackingSnapBack {
            Logger.chart.info("Manual drag remained within tolerance margin; recentering on vessel.")
            viewModel.centerOnUserLocation()
          }
        }
      }

      self.resetTrackingPanEvaluation()
    }
  }
}

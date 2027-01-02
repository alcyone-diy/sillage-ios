//
//  AnchorLiveActivityContentBuilder.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import SillageLiveActivityShared

/// Pure mapper translating domain `AnchorState` snapshots into the `ActivityKit`
/// `AnchorLiveActivityAttributes.ContentState` serialization boundary.
///
/// All physical-unit scalar extractions (`.converted(to: .meters).value`) and geodesic
/// ENU projections happen strictly here at the Infrastructure boundary.
enum AnchorLiveActivityContentBuilder {
  /// Cap swing trail payload to 16 points so the serialized ActivityKit state stays
  /// well below the 4 KB system limit while preserving the vessel's swing arc shape.
  static let maxSwingTrailPoints = 16

  static func makeContentState(
    from state: AnchorState,
    startedAt: Date
  ) -> AnchorLiveActivityAttributes.ContentState? {
    guard let watchStatus = mapWatchStatus(status: state.status),
          let watch = state.activeWatch else {
      return nil
    }

    let radiusMeters = watch.radius.converted(to: .meters).value
    guard radiusMeters.isFinite, radiusMeters > 0 else {
      return nil
    }

    let distanceMeters = validNonNegativeMeters(state.currentDistance)
    let gpsAccuracyMeters = validNonNegativeMeters(state.gpsAccuracy)
    let signalHealth = mapSignalHealth(from: state)
    let expiresAt = startedAt.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit)

    let vesselPoint: AnchorLiveActivityAttributes.ContentState.RadarPoint?
    if let anchorCoordinate = watch.coordinate,
       let vesselCoordinate = state.latestFix?.coordinate {
      vesselPoint = projectToNormalizedENU(
        coordinate: vesselCoordinate,
        relativeTo: anchorCoordinate,
        radius: watch.radius,
        precomputedDistance: distanceMeters != nil ? state.currentDistance : nil
      )
    } else {
      vesselPoint = nil
    }

    let swingTrail: [AnchorLiveActivityAttributes.ContentState.RadarPoint]
    if let anchorCoordinate = watch.coordinate {
      swingTrail = makeSwingTrail(
        from: watch.swingHistory,
        anchorCoordinate: anchorCoordinate,
        radius: watch.radius
      )
    } else {
      swingTrail = []
    }

    return AnchorLiveActivityAttributes.ContentState(
      watchStatus: watchStatus,
      isMuted: state.isMuted,
      signalHealth: signalHealth,
      distanceMeters: distanceMeters,
      radiusMeters: radiusMeters,
      gpsAccuracyMeters: gpsAccuracyMeters,
      lastFixDate: state.latestFix?.timestamp,
      expiresAt: expiresAt,
      vesselEastRatio: vesselPoint?.eastRatio,
      vesselNorthRatio: vesselPoint?.northRatio,
      swingTrail: swingTrail
    )
  }

  /// Projects `coordinate` into normalized East-North-Up (ENU) coordinates relative to `anchor`
  /// and `radius` using geodesic distance and great-circle bearing (`NavigationMath`).
  ///
  /// Pass `precomputedDistance` when the caller already computed the exact geodesic distance
  /// (e.g. `AnchorState.currentDistance`) to avoid a redundant Vincenty calculation.
  static func projectToNormalizedENU(
    coordinate: CLLocationCoordinate2D,
    relativeTo anchor: CLLocationCoordinate2D,
    radius: Measurement<UnitLength>,
    precomputedDistance: Measurement<UnitLength>? = nil
  ) -> AnchorLiveActivityAttributes.ContentState.RadarPoint? {
    let radiusMeters = radius.converted(to: .meters).value
    guard radiusMeters.isFinite, radiusMeters > 0 else {
      return nil
    }
    guard CLLocationCoordinate2DIsValid(coordinate),
          CLLocationCoordinate2DIsValid(anchor) else {
      return nil
    }
    guard let distance = precomputedDistance ?? anchor.geodesicDistance(to: coordinate) else {
      return nil
    }
    let distanceMeters = distance.converted(to: .meters).value
    guard distanceMeters.isFinite, distanceMeters >= 0 else {
      return nil
    }
    if distanceMeters == 0 {
      return AnchorLiveActivityAttributes.ContentState.RadarPoint(eastRatio: 0, northRatio: 0)
    }

    guard let bearing = anchor.greatCircleBearing(to: coordinate) else {
      // Nil Over Defaults: `distanceMeters > 0` was already checked above, so an indeterminate
      // bearing must never plot the vessel falsely centered on the anchor.
      return nil
    }
    let bearingRadians = bearing.converted(to: .radians).value
    let normalizedDistance = distanceMeters / radiusMeters
    let eastRatio = normalizeZero(normalizedDistance * sin(bearingRadians))
    let northRatio = normalizeZero(normalizedDistance * cos(bearingRadians))
    guard eastRatio.isFinite, northRatio.isFinite else {
      return nil
    }
    return AnchorLiveActivityAttributes.ContentState.RadarPoint(
      eastRatio: eastRatio,
      northRatio: northRatio
    )
  }

  /// Sub-samples up to `maxSwingTrailPoints` points across `history` in chronological order,
  /// preserving both the earliest and most recent points whenever `history` exceeds the cap.
  static func makeSwingTrail(
    from history: [AnchorSwingPoint],
    anchorCoordinate: CLLocationCoordinate2D,
    radius: Measurement<UnitLength>,
    maxPoints: Int = maxSwingTrailPoints
  ) -> [AnchorLiveActivityAttributes.ContentState.RadarPoint] {
    guard !history.isEmpty, maxPoints > 0 else {
      return []
    }
    let sampledPoints: [AnchorSwingPoint]
    if history.count <= maxPoints {
      sampledPoints = history
    } else if maxPoints == 1 {
      sampledPoints = history.last.map { [$0] } ?? []
    } else {
      let lastIndex = history.count - 1
      let stepCount = maxPoints - 1
      var selected: [AnchorSwingPoint] = []
      selected.reserveCapacity(maxPoints)
      var previousIndex = -1
      for i in 0..<maxPoints {
        let index = Int((Double(i) * Double(lastIndex) / Double(stepCount)).rounded())
        let clampedIndex = min(max(index, 0), lastIndex)
        if clampedIndex != previousIndex {
          selected.append(history[clampedIndex])
          previousIndex = clampedIndex
        }
      }
      sampledPoints = selected
    }

    return sampledPoints.compactMap { point in
      projectToNormalizedENU(
        coordinate: point.coordinate,
        relativeTo: anchorCoordinate,
        radius: radius
      )
    }
  }

  static func mapWatchStatus(
    status: AnchorStatus
  ) -> AnchorLiveActivityAttributes.ContentState.WatchStatus? {
    switch status {
    case .droppedPendingPosition:
      return .droppedPendingPosition
    case .dropped:
      return .dropped
    case .armed:
      return .armed
    case .alarm(let reason):
      return .alarm(reason: mapAlarmReason(reason))
    case .inactive:
      return nil
    }
  }

  static func mapAlarmReason(
    _ reason: AnchorAlarmReason
  ) -> AnchorLiveActivityAttributes.ContentState.AlarmReason {
    switch reason {
    case .distanceExceeded:
      return .distanceExceeded
    case .poorAccuracy:
      return .poorAccuracy
    case .gpsSignalLost:
      return .gpsSignalLost
    case .debugSimulation:
      return .debugSimulation
    }
  }

  static func mapSignalHealth(
    from state: AnchorState
  ) -> AnchorLiveActivityAttributes.ContentState.SignalHealth {
    // Surface 10..59 s GNSS silence ahead of degraded-accuracy badges during `.armed`, `.poorAccuracy`,
    // or degraded `.drag` so the Lock Screen timestamp switches to a live relative elapsed counter
    // (`SAFETY_INVARIANTS.md` §0 & §1), while `.poorAccuracy` keeps its red title/accuracy via `watchStatus`.
    if state.isSignalUncertain, state.alarmReason?.kind != .gpsLost {
      return .uncertain
    }
    if state.isSensorDegraded {
      return .degraded
    }
    switch state.alarmReason {
    case .gpsSignalLost, .poorAccuracy:
      return .degraded
    case .distanceExceeded:
      // Mirror in-app `dragDegradedGpsDescription` when accuracy degrades into `radius / 2 < acc <= 50 m`
      // (`isSensorDegraded` is still false below CoreLocation's 50 m degraded stream threshold).
      if let watch = state.activeWatch,
         let accuracy = state.gpsAccuracy,
         !AnchorEvaluator.isAccurateEnough(accuracy, for: watch.radius) {
        return .degraded
      }
    case .debugSimulation, .none:
      break
    }
    // While dropped or awaiting initial GPS lock, `AnchorService` does not run the armed
    // silence watchdog or degraded-accuracy alarm; still surface missing or inaccurate fixes
    // so the Lock Screen / Dynamic Island clearly reflects GPS issues before arming.
    if state.status == .droppedPendingPosition {
      if let watch = state.activeWatch,
         let accuracy = state.gpsAccuracy,
         !AnchorEvaluator.isAccurateEnough(accuracy, for: watch.radius) {
        return .degraded
      }
      // Never report `.nominal` while the drop coordinate is still unlocked (e.g. a cached/stale
      // accurate fix rejected by `AnchorService.canResolvePendingDrop`).
      return .uncertain
    }
    if state.status == .dropped {
      guard state.latestFix != nil else {
        return .uncertain
      }
      if let watch = state.activeWatch,
         let accuracy = state.gpsAccuracy,
         !AnchorEvaluator.isAccurateEnough(accuracy, for: watch.radius) {
        return .degraded
      }
    }
    if state.isSignalUncertain {
      return .uncertain
    }
    return .nominal
  }

  private static func validNonNegativeMeters(_ measurement: Measurement<UnitLength>?) -> Double? {
    guard let measurement else { return nil }
    let meters = measurement.converted(to: .meters).value
    guard meters.isFinite, meters >= 0 else { return nil }
    return normalizeZero(meters)
  }

  private static func normalizeZero(_ value: Double) -> Double {
    value == 0 ? 0 : value
  }
}

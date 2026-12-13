//
//  ActiveLegEvaluator.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Snapshot of real-time active leg metrics, strictly typed with `Foundation.Measurement`.
public struct ActiveLegMetrics: Sendable, Equatable {
  public let bearingToWaypoint: Measurement<UnitAngle>?
  public let rangeToWaypoint: Measurement<UnitLength>?
  public let crossTrackError: Measurement<UnitLength>?
  /// Speed at which the boat closes in on the waypoint (can be negative when sailing away from it).
  public let velocityMadeGood: Measurement<UnitSpeed>?
  /// Time to reach the waypoint at the current VMG; `nil` when VMG is below the minimum closing threshold.
  public let timeToGo: Measurement<UnitDuration>?

  nonisolated public static let empty = ActiveLegMetrics(
    bearingToWaypoint: nil,
    rangeToWaypoint: nil,
    crossTrackError: nil,
    velocityMadeGood: nil,
    timeToGo: nil
  )

  nonisolated public init(
    bearingToWaypoint: Measurement<UnitAngle>?,
    rangeToWaypoint: Measurement<UnitLength>?,
    crossTrackError: Measurement<UnitLength>?,
    velocityMadeGood: Measurement<UnitSpeed>?,
    timeToGo: Measurement<UnitDuration>?
  ) {
    self.bearingToWaypoint = bearingToWaypoint
    self.rangeToWaypoint = rangeToWaypoint
    self.crossTrackError = crossTrackError
    self.velocityMadeGood = velocityMadeGood
    self.timeToGo = timeToGo
  }
}

/// Pure, stateless domain evaluator shared by every active leg (Go To and route).
/// Enforces deterministic origin locking, great-circle leg metrics, VMG/TTG, and arrival safety rules.
public enum ActiveLegEvaluator {

  /// Default arrival radius: the boat is "at" the waypoint once closer than this (0.1 nm).
  nonisolated public static let defaultArrivalRadius = Measurement<UnitLength>(value: 0.1, unit: .nauticalMiles)

  /// Below this VMG the boat is not really closing in (beam reach to the mark, drifting): a TTG would be
  /// meaningless, and a near-zero VMG would otherwise yield an absurdly large one.
  nonisolated public static let minimumVelocityMadeGoodForTimeToGo = Measurement<UnitSpeed>(value: 0.1, unit: .knots)

  /// Determines whether `state` qualifies to lock an unset direct-leg origin coordinate.
  ///
  /// Marine Safety Rule:
  /// - Only an `.active` GPS state may lock the leg origin (accepting stationary vessels within `distanceFilter`).
  /// - `.degraded`, `.stale`, and `.lost` states must never lock the origin onto an inaccurate or cached coordinate.
  nonisolated public static func eligibleOriginCoordinate(from state: InstrumentState?) -> CLLocationCoordinate2D? {
    guard let state,
          state.gpsState == .active,
          let coordinate = state.coordinate,
          CLLocationCoordinate2DIsValid(coordinate) else {
      return nil
    }
    return coordinate
  }

  /// Evaluates BTW, RNG, XTE, VMG and TTG according to the strict GPS state truth table:
  /// - `.active`: computes all available metrics (XTE when `origin` is known).
  /// - `.degraded`: computes metrics per No Silent Filtering; visual degradation is shown on the chart, never hidden.
  /// - `.stale` / `.lost` / `nil`: returns `.empty` so frozen values are never displayed as live in HUDs.
  nonisolated public static func evaluate(
    destination: CLLocationCoordinate2D,
    origin: CLLocationCoordinate2D?,
    state: InstrumentState?
  ) -> ActiveLegMetrics {
    guard let state else { return .empty }

    switch state.gpsState {
    case .stale, .lost:
      return .empty

    case .active, .degraded:
      guard let current = state.coordinate,
            CLLocationCoordinate2DIsValid(current),
            CLLocationCoordinate2DIsValid(destination) else {
        return .empty
      }
      let bearing = current.greatCircleBearing(to: destination)
      let range = current.geodesicDistance(to: destination)
      let validOrigin = origin.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }
      let crossTrack = validOrigin.flatMap { current.crossTrackError(from: $0, to: destination) }
      let vmg = velocityMadeGood(state: state, bearingToWaypoint: bearing)
      return ActiveLegMetrics(
        bearingToWaypoint: bearing,
        rangeToWaypoint: range,
        crossTrackError: crossTrack,
        velocityMadeGood: vmg,
        timeToGo: timeToGo(range: range, velocityMadeGood: vmg)
      )
    }
  }

  /// `SOG × cos(COG − BRG)`. Needs a valid course: a stopped or invalid course gives no VMG, never a made-up one.
  nonisolated public static func velocityMadeGood(
    state: InstrumentState,
    bearingToWaypoint: Measurement<UnitAngle>?
  ) -> Measurement<UnitSpeed>? {
    guard state.courseState == .active,
          let sog = state.smoothedSOG,
          let cog = state.smoothedCOG,
          let bearingToWaypoint else {
      return nil
    }
    let offCourse = (cog - bearingToWaypoint).converted(to: .radians)
    return sog * cos(offCourse.value)
  }

  /// TTG is derived from VMG, never from raw SOG: sailing away from the mark or tacking across it must not show a
  /// misleadingly short time. `nil` when VMG is below `minimumVelocityMadeGoodForTimeToGo`.
  nonisolated public static func timeToGo(
    range: Measurement<UnitLength>?,
    velocityMadeGood: Measurement<UnitSpeed>?
  ) -> Measurement<UnitDuration>? {
    guard let range, let velocityMadeGood, velocityMadeGood >= minimumVelocityMadeGoodForTimeToGo else {
      return nil
    }
    let metersPerSecond = velocityMadeGood.converted(to: .metersPerSecond).value
    // No `Measurement` operator divides a length by a speed; this is the only raw-value step.
    return Measurement(value: range.converted(to: .meters).value / metersPerSecond, unit: .seconds)
  }

  /// The boat has reached the waypoint. Only a healthy GPS may declare an arrival: a degraded or stale fix must never
  /// skip a waypoint (or finish the route) on a position that may be tens of metres off.
  nonisolated public static func hasArrived(
    range: Measurement<UnitLength>?,
    state: InstrumentState?,
    arrivalRadius: Measurement<UnitLength>
  ) -> Bool {
    guard let range, state?.gpsState == .active else { return false }
    return range <= arrivalRadius
  }
}

//
//  AnchorLiveActivityAttributes.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import ActivityKit
import Foundation

/// Shared `ActivityKit` contract for the anchor watch Live Activity, Dynamic Island,
/// StandBy, and Apple Watch Smart Stack.
///
/// The Live Activity is a passive display (iOS caps active duration at 8 hours).
/// `AnchorService`, background location, the siren, and local notifications remain
/// the sole source of truth for anchor monitoring and alarming.
public struct AnchorLiveActivityAttributes: ActivityAttributes, Sendable {
  /// Maximum active Live Activity lifetime enforced by iOS (8 hours).
  public static let activityDurationLimit: TimeInterval = 8 * 3600

  /// Default normalized display boundary (`1.5 × R`) beyond which the mini-radar
  /// clamps the vessel marker to the perimeter with a directional indicator.
  public static let defaultRadarClampRatio: Double = 1.5

  /// Distance-to-radius fraction (`75% R`) marking the caution zone before the drag limit.
  /// Aligned with `AnchorLiveActivityController.attentionEnterRadiusFraction`.
  public static let attentionRadiusFraction: Double = 0.75

  /// Identifier managed by the controller per anchor session; kept stable across
  /// drop/arm/disarm transitions, radius edits, and manual anchor adjustments.
  public let sessionId: UUID

  /// Timestamp when this Live Activity session started (used with `expiresAt`).
  public let startedAt: Date

  public init(sessionId: UUID, startedAt: Date) {
    self.sessionId = sessionId
    self.startedAt = startedAt
  }

  // MARK: - ContentState

  public struct ContentState: Codable, Hashable, Sendable {
    public enum AlarmReason: String, Codable, Hashable, Sendable {
      case distanceExceeded
      case poorAccuracy
      case gpsSignalLost
      case debugSimulation
    }

    /// Safety-critical watch status kept orthogonal to `isMuted` so silencing the
    /// siren never hides or downgrades an active anchor alarm.
    public enum WatchStatus: Codable, Hashable, Sendable {
      case droppedPendingPosition
      case dropped
      case armed
      case alarm(reason: AlarmReason)

      /// `true` only when the anchor alarm is actively watching (`.armed` or `.alarm`).
      public var isArmedOrAlarming: Bool {
        switch self {
        case .armed, .alarm:
          return true
        case .droppedPendingPosition, .dropped:
          return false
        }
      }

      public var isAlarm: Bool {
        if case .alarm = self {
          return true
        }
        return false
      }

      public var alarmReason: AlarmReason? {
        if case .alarm(let reason) = self {
          return reason
        }
        return nil
      }

      private enum CodingKeys: String, CodingKey {
        case droppedPendingPosition
        case dropped
        case armed
        case alarm
        case dragging // Legacy ActivityKit payload compatibility across app updates.
      }

      private enum ReasonCodingKeys: String, CodingKey {
        case reason
      }

      public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.droppedPendingPosition) {
          self = .droppedPendingPosition
        } else if container.contains(.dropped) {
          self = .dropped
        } else if container.contains(.armed) {
          self = .armed
        } else if container.contains(.alarm) {
          let nested = try container.nestedContainer(keyedBy: ReasonCodingKeys.self, forKey: .alarm)
          let reason = try nested.decode(AlarmReason.self, forKey: .reason)
          self = .alarm(reason: reason)
        } else if container.contains(.dragging) {
          let nested = try container.nestedContainer(keyedBy: ReasonCodingKeys.self, forKey: .dragging)
          let reason = try nested.decode(AlarmReason.self, forKey: .reason)
          self = .alarm(reason: reason)
        } else {
          throw DecodingError.dataCorrupted(
            DecodingError.Context(
              codingPath: decoder.codingPath,
              debugDescription: "Unknown WatchStatus case"
            )
          )
        }
      }

      private enum EmptyCodingKeys: CodingKey {}

      public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .droppedPendingPosition:
          _ = container.nestedContainer(keyedBy: EmptyCodingKeys.self, forKey: .droppedPendingPosition)
        case .dropped:
          _ = container.nestedContainer(keyedBy: EmptyCodingKeys.self, forKey: .dropped)
        case .armed:
          _ = container.nestedContainer(keyedBy: EmptyCodingKeys.self, forKey: .armed)
        case .alarm(let reason):
          var nested = container.nestedContainer(keyedBy: ReasonCodingKeys.self, forKey: .alarm)
          try nested.encode(reason, forKey: .reason)
        }
      }
    }

    public enum SignalHealth: String, Codable, Hashable, Sendable {
      case nominal
      case uncertain
      case degraded
    }

    /// Position in normalized East-North-Up (ENU) coordinates relative to `radiusMeters`
    /// (`+eastRatio` = East, `+northRatio` = North, magnitude `1.0` = on the swing circle).
    public struct RadarPoint: Codable, Hashable, Sendable {
      public let eastRatio: Double
      public let northRatio: Double

      public init(eastRatio: Double, northRatio: Double) {
        self.eastRatio = eastRatio
        self.northRatio = northRatio
      }

      // Short keys keep serialized swing trails well within ActivityKit's 4 KB payload cap.
      private enum CodingKeys: String, CodingKey {
        case eastRatio = "e"
        case northRatio = "n"
      }

      /// Clamped position result used by the mini-radar renderer to keep the vessel
      /// visible at the perimeter during severe dragging (`d > maxRadiusRatio * R`).
      public struct ClampedPosition: Equatable, Hashable, Sendable {
        public let point: RadarPoint
        public let isClamped: Bool
        /// Unit vector pointing from the anchor center toward the vessel (`nil` at origin).
        public let unitDirection: RadarPoint?

        public init(point: RadarPoint, isClamped: Bool, unitDirection: RadarPoint?) {
          self.point = point
          self.isClamped = isClamped
          self.unitDirection = unitDirection
        }
      }

      /// Clamps this ENU point radially to `maxRadiusRatio` while preserving direction.
      /// Returns `nil` when coordinates or `maxRadiusRatio` are invalid so the renderer
      /// hides the marker instead of falsely plotting the vessel centered on the anchor.
      public func clamped(
        maxRadiusRatio: Double = AnchorLiveActivityAttributes.defaultRadarClampRatio
      ) -> ClampedPosition? {
        guard eastRatio.isFinite,
              northRatio.isFinite,
              maxRadiusRatio.isFinite,
              maxRadiusRatio > 0 else {
          return nil
        }
        let magnitude = hypot(eastRatio, northRatio)
        guard magnitude.isFinite else {
          return nil
        }
        guard magnitude > 0 else {
          return ClampedPosition(
            point: RadarPoint(eastRatio: 0, northRatio: 0),
            isClamped: false,
            unitDirection: nil
          )
        }
        let direction = RadarPoint(
          eastRatio: eastRatio / magnitude,
          northRatio: northRatio / magnitude
        )
        if magnitude > maxRadiusRatio {
          let edgePoint = RadarPoint(
            eastRatio: direction.eastRatio * maxRadiusRatio,
            northRatio: direction.northRatio * maxRadiusRatio
          )
          return ClampedPosition(point: edgePoint, isClamped: true, unitDirection: direction)
        }
        return ClampedPosition(point: self, isClamped: false, unitDirection: direction)
      }
    }

    public let watchStatus: WatchStatus
    public let isMuted: Bool
    public let signalHealth: SignalHealth

    // Raw meter scalars strictly at the ActivityKit Codable boundary;
    // consumers should use the `Measurement<UnitLength>` computed accessors below.
    public let distanceMeters: Double?
    public let radiusMeters: Double
    public let gpsAccuracyMeters: Double?

    /// Timestamp of the last valid GNSS fix.
    /// Display as static `HH:mm` during nominal watch; use a relative timer only when
    /// `signalHealth == .uncertain` to avoid waking Always-On displays every second.
    public let lastFixDate: Date?

    /// Expected iOS Live Activity expiration timestamp (`startedAt + 8 h`).
    public let expiresAt: Date

    /// Vessel East/North coordinates normalized by `radiusMeters` (computed via geodesic math).
    public let vesselEastRatio: Double?
    public let vesselNorthRatio: Double?

    /// Sub-sampled recent swing history (typically 12–16 points) in normalized ENU coordinates.
    public let swingTrail: [RadarPoint]

    public init(
      watchStatus: WatchStatus,
      isMuted: Bool,
      signalHealth: SignalHealth,
      distanceMeters: Double?,
      radiusMeters: Double,
      gpsAccuracyMeters: Double?,
      lastFixDate: Date?,
      expiresAt: Date,
      vesselEastRatio: Double? = nil,
      vesselNorthRatio: Double? = nil,
      swingTrail: [RadarPoint] = []
    ) {
      self.watchStatus = watchStatus
      self.isMuted = isMuted
      self.signalHealth = signalHealth
      self.distanceMeters = distanceMeters
      self.radiusMeters = radiusMeters
      self.gpsAccuracyMeters = gpsAccuracyMeters
      self.lastFixDate = lastFixDate
      self.expiresAt = expiresAt
      self.vesselEastRatio = vesselEastRatio
      self.vesselNorthRatio = vesselNorthRatio
      self.swingTrail = swingTrail
    }

    // MARK: - Typed Physical Measurements & Helpers

    public var distance: Measurement<UnitLength>? {
      guard let distanceMeters, distanceMeters.isFinite, distanceMeters >= 0 else {
        return nil
      }
      return Measurement(value: distanceMeters == 0 ? 0 : distanceMeters, unit: .meters)
    }

    public var radius: Measurement<UnitLength>? {
      guard radiusMeters.isFinite, radiusMeters > 0 else {
        return nil
      }
      return Measurement(value: radiusMeters, unit: .meters)
    }

    public var gpsAccuracy: Measurement<UnitLength>? {
      guard let gpsAccuracyMeters, gpsAccuracyMeters.isFinite, gpsAccuracyMeters >= 0 else {
        return nil
      }
      return Measurement(value: gpsAccuracyMeters == 0 ? 0 : gpsAccuracyMeters, unit: .meters)
    }

    /// Distance normalized by `radiusMeters` (`distance / radius`) for progress rings and
    /// attention-zone styling. Computed on read so UI layers never extract raw `.value` scalars
    /// and the ActivityKit payload stays compact.
    public var distanceRadiusRatio: Double? {
      guard let distanceMeters,
            distanceMeters.isFinite,
            distanceMeters >= 0,
            radiusMeters.isFinite,
            radiusMeters > 0 else {
        return nil
      }
      let ratio = (distanceMeters == 0 ? 0 : distanceMeters) / radiusMeters
      return ratio.isFinite ? ratio : nil
    }

    /// Returns `true` when the vessel is actively armed (not dropped or alarming) and within
    /// the outer caution band (`>= 75%` of the swing radius).
    public var isApproachingLimit: Bool {
      guard case .armed = watchStatus, let ratio = distanceRadiusRatio else {
        return false
      }
      return ratio >= AnchorLiveActivityAttributes.attentionRadiusFraction
    }

    /// GPS horizontal accuracy normalized by `radiusMeters` (`gpsAccuracy / radius`) for the
    /// uncertainty halo. Computed on read to keep the ActivityKit payload compact and consistent.
    public var accuracyRadiusRatio: Double? {
      guard let gpsAccuracyMeters,
            gpsAccuracyMeters.isFinite,
            gpsAccuracyMeters >= 0,
            radiusMeters.isFinite,
            radiusMeters > 0 else {
        return nil
      }
      let ratio = (gpsAccuracyMeters == 0 ? 0 : gpsAccuracyMeters) / radiusMeters
      return ratio.isFinite ? ratio : nil
    }

    /// Vessel position in normalized ENU space, if both axes are available and finite.
    public var vesselPoint: RadarPoint? {
      guard let vesselEastRatio,
            let vesselNorthRatio,
            vesselEastRatio.isFinite,
            vesselNorthRatio.isFinite else {
        return nil
      }
      return RadarPoint(eastRatio: vesselEastRatio, northRatio: vesselNorthRatio)
    }

    /// Only show the interactive Silence button while an alarm is active and not yet muted.
    public var canSilenceAlarm: Bool {
      watchStatus.isAlarm && !isMuted
    }

    /// `true` when the active alarm was triggered by exceeding the safety radius
    /// (physical drag or debug simulation), as opposed to a GPS sensor alarm.
    public var isDistanceAlert: Bool {
      switch watchStatus {
      case .alarm(let reason):
        return reason == .distanceExceeded || reason == .debugSimulation
      case .droppedPendingPosition, .dropped, .armed:
        return false
      }
    }

    /// `true` when the active alarm was triggered specifically by poor GPS accuracy.
    public var isAccuracyAlert: Bool {
      if case .alarm(let reason) = watchStatus {
        return reason == .poorAccuracy
      }
      return false
    }
  }
}

//
//  AnchorWatch.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

/// Pure domain data model representing an anchor watch session.
/// Stores the anchor location, radius, creation date, and initial GPS accuracy.
nonisolated public struct AnchorWatch: Codable, Sendable, Equatable {
  // Serializable internal storage (optional for pending drops before GPS lock)
  private let storedCoordinate: CodableCoordinate?
  public let radius: Measurement<UnitLength>
  public let createdAt: Date

  /// The initial GPS horizontal accuracy when the anchor drop was performed.
  /// Persisted as a `Measurement<UnitLength>` to allow UI warning badges without losing precision telemetry.
  public let initialAccuracy: Measurement<UnitLength>?

  /// Historical vessel swing samples recorded during this anchor watch session.
  /// Used to render the anchorage swing trail on the chart.
  public private(set) var swingHistory: [AnchorSwingPoint]

  // Public accessor for the domain
  public var coordinate: CLLocationCoordinate2D? {
    storedCoordinate?.coordinate
  }

  public init(
    coordinate: CLLocationCoordinate2D? = nil,
    radius: Measurement<UnitLength>,
    initialAccuracy: Measurement<UnitLength>? = nil,
    createdAt: Date = Date(),
    swingHistory: [AnchorSwingPoint] = []
  ) {
    if let coord = coordinate {
      self.storedCoordinate = CodableCoordinate(coord)
    } else {
      self.storedCoordinate = nil
    }
    self.radius = radius
    self.initialAccuracy = initialAccuracy
    self.createdAt = createdAt
    self.swingHistory = swingHistory
  }

  /// Returns a copy with an updated guard radius while preserving coordinate, accuracy, timestamp, and swing history.
  public func withRadius(_ newRadius: Measurement<UnitLength>) -> AnchorWatch {
    AnchorWatch(
      coordinate: coordinate,
      radius: newRadius,
      initialAccuracy: initialAccuracy,
      createdAt: createdAt,
      swingHistory: swingHistory
    )
  }

  /// Returns a copy after manual anchor repositioning, clearing `initialAccuracy` since skipper confirmation
  /// guarantees position validity.
  public func withManualCoordinate(_ newCoordinate: CLLocationCoordinate2D) -> AnchorWatch {
    AnchorWatch(
      coordinate: newCoordinate,
      radius: radius,
      initialAccuracy: nil,
      createdAt: createdAt,
      swingHistory: swingHistory
    )
  }

  /// Returns a copy with `initialAccuracy` cleared (e.g., on arming or disarming a legacy session).
  public func clearingInitialAccuracy() -> AnchorWatch {
    AnchorWatch(
      coordinate: coordinate,
      radius: radius,
      initialAccuracy: nil,
      createdAt: createdAt,
      swingHistory: swingHistory
    )
  }

  /// Returns a copy locking in the first trustworthy live coordinate for a `.droppedPendingPosition` watch.
  public func resolvingPendingPosition(
    coordinate newCoordinate: CLLocationCoordinate2D,
    initialAccuracy accuracy: Measurement<UnitLength>
  ) -> AnchorWatch {
    AnchorWatch(
      coordinate: newCoordinate,
      radius: radius,
      initialAccuracy: accuracy,
      createdAt: createdAt,
      swingHistory: swingHistory
    )
  }

  /// Minimum spatial displacement between recorded swing-trail samples so stationary vessels do not
  /// exhaust the circular buffer over long anchorage periods.
  public static let defaultMinSwingDistance = Measurement(value: 2.0, unit: UnitLength.meters)

  /// Appends a new swing sample only when the vessel has moved at least `minDistance` from the previous
  /// sample (or when `swingHistory` is empty). Returns `true` if a new sample was recorded.
  @discardableResult
  public mutating func recordSwingPointIfMoved(
    coordinate: CLLocationCoordinate2D,
    timestamp: Date,
    minDistance: Measurement<UnitLength> = defaultMinSwingDistance,
    maxAge: TimeInterval = 24 * 3600,
    maxPoints: Int = 1000
  ) -> Bool {
    if let lastCoordinate = swingHistory.last?.coordinate {
      // Purely spatial filter: strictly require moving >= `minDistance` with valid geodesic coordinates.
      guard let deltaDistance = lastCoordinate.geodesicDistance(to: coordinate),
            deltaDistance >= minDistance else {
        return false
      }
    }

    appendSwingPoint(
      AnchorSwingPoint(coordinate: coordinate, timestamp: timestamp),
      maxAge: maxAge,
      maxPoints: maxPoints
    )
    return true
  }

  /// Appends a new swing sample while purging points older than `maxAge` (default 24 hours)
  /// and bounding maximum array capacity to `maxPoints` (default 1000) to ensure memory safety.
  /// Technical Design Choice: Purely spatial sampling ensures that stationary vessels do not
  /// flood the circular buffer over long anchorage periods. Mutates `swingHistory` in place
  /// in a single pass (`removeAll(where:)`, safe even under backwards clock jumps) and trims
  /// to `maxPoints - 1` before appending so the buffer never grows past `maxPoints`.
  public mutating func appendSwingPoint(
    _ point: AnchorSwingPoint,
    maxAge: TimeInterval = 24 * 3600,
    maxPoints: Int = 1000
  ) {
    guard maxPoints > 0 else {
      swingHistory.removeAll(keepingCapacity: true)
      return
    }

    let cutoff = point.timestamp.addingTimeInterval(-maxAge)
    swingHistory.removeAll { $0.timestamp < cutoff }

    let capacityDropCount = swingHistory.count + 1 - maxPoints
    if capacityDropCount >= swingHistory.count {
      swingHistory.removeAll(keepingCapacity: true)
    } else if capacityDropCount > 0 {
      swingHistory.removeFirst(capacityDropCount)
    }

    swingHistory.append(point)
  }

  private enum CodingKeys: String, CodingKey {
    case storedCoordinate = "coordinate"
    case radius
    case createdAt
    case initialAccuracy
    case swingHistory
  }

  private enum LegacyCodingKeys: String, CodingKey {
    case evitementHistory
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.storedCoordinate = try container.decodeIfPresent(CodableCoordinate.self, forKey: .storedCoordinate)
    self.radius = try container.decode(Measurement<UnitLength>.self, forKey: .radius)
    self.createdAt = try container.decode(Date.self, forKey: .createdAt)
    self.initialAccuracy = try container.decodeIfPresent(Measurement<UnitLength>.self, forKey: .initialAccuracy)
    // Preserve seamless decoding of persisted sessions saved prior to the `evitementHistory` -> `swingHistory` rename.
    if let history = try container.decodeIfPresent([AnchorSwingPoint].self, forKey: .swingHistory) {
      self.swingHistory = history
    } else {
      let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
      self.swingHistory = try legacyContainer.decodeIfPresent([AnchorSwingPoint].self, forKey: .evitementHistory) ?? []
    }
  }
}

//
//  DefaultBackgroundMonitoringService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os

@MainActor
final class DefaultBackgroundMonitoringService: BackgroundMonitoringService {
  private let positioningService: PositioningService
  private var activeSessions: [UUID: SessionState] = [:]

  private struct SessionState {
    let ownerIdentifier: String
    var distanceFilter: PositioningDistanceFilter
    let backgroundLocationToken: any BackgroundLocationToken
    let locationUpdateToken: any LocationUpdateToken
  }

  init(positioningService: PositioningService) {
    self.positioningService = positioningService
  }

  func startMonitoring(
    ownerIdentifier: String,
    distanceFilter: PositioningDistanceFilter
  ) -> any BackgroundMonitoringToken {
    let tokenID = UUID()
    let bgToken = positioningService.requestBackgroundLocation()
    let updateToken = positioningService.requestLocationUpdates()

    activeSessions[tokenID] = SessionState(
      ownerIdentifier: ownerIdentifier,
      distanceFilter: distanceFilter,
      backgroundLocationToken: bgToken,
      locationUpdateToken: updateToken
    )
    reconcileDistanceFilter(for: ownerIdentifier)

    return MonitoringToken(
      id: tokenID,
      onUpdate: { [weak self] id, filter in
        self?.updateFilter(id: id, filter: filter)
      },
      onInvalidate: { [weak self] id in
        self?.invalidateToken(id: id)
      }
    )
  }

  private func updateFilter(id: UUID, filter: PositioningDistanceFilter) {
    guard var session = activeSessions[id] else { return }
    session.distanceFilter = filter
    activeSessions[id] = session
    reconcileDistanceFilter(for: session.ownerIdentifier)
  }

  private func invalidateToken(id: UUID) {
    guard let session = activeSessions.removeValue(forKey: id) else { return }

    session.backgroundLocationToken.invalidate()
    session.locationUpdateToken.invalidate()
    // Reconcile instead of unconditionally removing: another active session under the same
    // ownerIdentifier (e.g. a fast re-arm before an async deinit runs) must keep its filter.
    reconcileDistanceFilter(for: session.ownerIdentifier)
  }

  private func reconcileDistanceFilter(for ownerIdentifier: String) {
    var finest: PositioningDistanceFilter?
    for session in activeSessions.values where session.ownerIdentifier == ownerIdentifier {
      if let current = finest {
        if session.distanceFilter.isFiner(than: current) {
          finest = session.distanceFilter
        }
      } else {
        finest = session.distanceFilter
      }
    }

    if let finest {
      positioningService.requestDistanceFilter(finest, for: ownerIdentifier)
    } else {
      positioningService.removeDistanceFilter(for: ownerIdentifier)
    }
  }
}

@MainActor
private final class MonitoringToken: BackgroundMonitoringToken {
  private let id: UUID
  private let onUpdate: @MainActor (UUID, PositioningDistanceFilter) -> Void
  private let onInvalidate: @MainActor @Sendable (UUID) -> Void
  private let invalidatedLock = OSAllocatedUnfairLock(initialState: false)

  init(
    id: UUID,
    onUpdate: @escaping @MainActor (UUID, PositioningDistanceFilter) -> Void,
    onInvalidate: @escaping @MainActor @Sendable (UUID) -> Void
  ) {
    self.id = id
    self.onUpdate = onUpdate
    self.onInvalidate = onInvalidate
  }

  func update(distanceFilter: PositioningDistanceFilter) {
    let isInvalidated = invalidatedLock.withLock { $0 }
    guard !isInvalidated else { return }
    onUpdate(id, distanceFilter)
  }

  func invalidate() {
    let shouldInvalidate = invalidatedLock.withLock { isInvalidated -> Bool in
      guard !isInvalidated else { return false }
      isInvalidated = true
      return true
    }
    guard shouldInvalidate else { return }
    // Run synchronously on @MainActor so releasing a session takes effect immediately before any
    // subsequent startMonitoring for the same ownerIdentifier.
    onInvalidate(id)
  }

  // Swift 6: deinit on an actor-isolated class is always nonisolated.
  // The lock ensures deterministic single-shot cleanup across invalidate() and deinit.
  nonisolated deinit {
    let shouldInvalidate = invalidatedLock.withLock { isInvalidated -> Bool in
      guard !isInvalidated else { return false }
      isInvalidated = true
      return true
    }
    guard shouldInvalidate else { return }
    let id = self.id
    let callback = self.onInvalidate
    Task { @MainActor in
      callback(id)
    }
  }
}

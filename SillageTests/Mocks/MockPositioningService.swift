//
//  MockPositioningService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
@testable import Sillage

@MainActor
final class MockBackgroundLocationToken: BackgroundLocationToken {
  var isInvalidated = false
  func invalidate() { isInvalidated = true }
}

@MainActor
final class MockPositioningService: PositioningService {
  struct LocationContinuationWrapper: Sendable {
    weak var service: MockPositioningService?

    @discardableResult
    @MainActor
    func yield(_ value: PositioningState) -> AsyncStream<PositioningState>.Continuation.YieldResult {
      service?.yieldLocation(value)
      return .enqueued(remaining: 0)
    }

    @MainActor
    func finish() {
      service?.finishLocationStreams()
    }
  }

  struct AuthContinuationWrapper: Sendable {
    weak var service: MockPositioningService?

    @discardableResult
    @MainActor
    func yield(_ value: PositioningAuthorizationStatus) -> AsyncStream<PositioningAuthorizationStatus>.Continuation.YieldResult {
      service?.yieldAuth(value)
      return .enqueued(remaining: 0)
    }
  }

  private var locationContinuations: [UUID: AsyncStream<PositioningState>.Continuation] = [:]
  private var authContinuations: [UUID: AsyncStream<PositioningAuthorizationStatus>.Continuation] = [:]

  private(set) var locationUpdatesAccessCount = 0

  private var bufferedStates: [PositioningState] = []

  var isSubscribed: Bool {
    !locationContinuations.isEmpty
  }

  var locationUpdates: AsyncStream<PositioningState> {
    locationUpdatesAccessCount += 1
    let (stream, continuation) = AsyncStream.makeStream(of: PositioningState.self)
    let id = UUID()
    locationContinuations[id] = continuation
    for state in bufferedStates {
      continuation.yield(state)
    }
    bufferedStates.removeAll()
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.locationContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  var authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
    let id = UUID()
    authContinuations[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.authContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  var locationContinuation: LocationContinuationWrapper?
  var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 10, unit: .meters))

  var currentAuthorizationStatus: PositioningAuthorizationStatus = .notDetermined

  var authContinuation: AuthContinuationWrapper?

  var lastKnownLocation: NavigationFix?

  init() {
    self.locationContinuation = LocationContinuationWrapper(service: self)
    self.authContinuation = AuthContinuationWrapper(service: self)
  }

  func yieldLocation(_ state: PositioningState) {
    if locationContinuations.isEmpty {
      bufferedStates.append(state)
    } else {
      for continuation in locationContinuations.values {
        continuation.yield(state)
      }
    }
  }

  func yieldAuth(_ status: PositioningAuthorizationStatus) {
    self.currentAuthorizationStatus = status
    for continuation in authContinuations.values {
      continuation.yield(status)
    }
  }

  func finishLocationStreams() {
    bufferedStates.removeAll()
    for continuation in locationContinuations.values {
      continuation.finish()
    }
    locationContinuations.removeAll()
  }

  func requestAuthorization() {}

  final class MockLocationUpdateToken: LocationUpdateToken {
    private(set) var invalidateCallCount = 0
    func invalidate() {
      invalidateCallCount += 1
    }
  }

  private(set) var requestLocationUpdatesCallCount = 0
  private(set) var lastUpdateToken: MockLocationUpdateToken?

  func requestLocationUpdates() -> any LocationUpdateToken {
    requestLocationUpdatesCallCount += 1
    let token = MockLocationUpdateToken()
    lastUpdateToken = token
    return token
  }

  func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {}
  func removeDistanceFilter(for identifier: String) {}

  var requestedToken: MockBackgroundLocationToken?
  func requestBackgroundLocation() -> any BackgroundLocationToken {
    let token = MockBackgroundLocationToken()
    requestedToken = token
    return token
  }

  func simulateFix(_ fix: NavigationFix) {
    lastKnownLocation = fix
    locationContinuation?.yield(.active(fix))
  }
}

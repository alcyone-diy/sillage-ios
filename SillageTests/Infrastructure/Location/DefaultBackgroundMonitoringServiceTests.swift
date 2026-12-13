//
//  DefaultBackgroundMonitoringServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

@MainActor
final class DefaultBackgroundMonitoringServiceTests: XCTestCase {

  private final class MockLocationUpdateToken: LocationUpdateToken {
    var invalidateCallCount = 0
    func invalidate() { invalidateCallCount += 1 }
  }

  private final class MockBackgroundLocationToken: BackgroundLocationToken {
    var invalidateCallCount = 0
    func invalidate() { invalidateCallCount += 1 }
  }

  private final class MockPositioningService: PositioningService {
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .authorizedAlways
    var locationContinuation: AsyncStream<PositioningState>.Continuation?
    var locationUpdates: AsyncStream<PositioningState>
    var authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus>
    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 10, unit: .meters))
    var lastKnownLocation: NavigationFix?

    var requestLocationUpdatesCallCount = 0
    var requestBackgroundLocationCallCount = 0
    var lastUpdateToken: MockLocationUpdateToken?
    var lastBackgroundToken: MockBackgroundLocationToken?

    init() {
      let (locStream, locCont) = AsyncStream.makeStream(of: PositioningState.self)
      self.locationUpdates = locStream
      self.locationContinuation = locCont

      let (authStream, _) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
      self.authorizationStatusStream = authStream
    }

    func requestAuthorization() {}
    var requestedFilters: [String: PositioningDistanceFilter] = [:]
    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {
      requestedFilters[identifier] = filter
    }
    func removeDistanceFilter(for identifier: String) {
      requestedFilters.removeValue(forKey: identifier)
    }

    func requestBackgroundLocation() -> any BackgroundLocationToken {
      requestBackgroundLocationCallCount += 1
      let token = MockBackgroundLocationToken()
      lastBackgroundToken = token
      return token
    }

    func requestLocationUpdates() -> any LocationUpdateToken {
      requestLocationUpdatesCallCount += 1
      let token = MockLocationUpdateToken()
      lastUpdateToken = token
      return token
    }
  }

  func testStartMonitoring_requestsTokens() {
    let mockPositioning = MockPositioningService()
    let service = DefaultBackgroundMonitoringService(positioningService: mockPositioning)

    // Act
    let token = service.startMonitoring(
      ownerIdentifier: "test",
      distanceFilter: .distance(Measurement(value: 1, unit: .meters))
    )

    // Assert
    XCTAssertEqual(mockPositioning.requestBackgroundLocationCallCount, 1)
    XCTAssertEqual(mockPositioning.requestLocationUpdatesCallCount, 1)
    XCTAssertNotNil(token)

    // Invalidate (must take effect synchronously on @MainActor)
    token.invalidate()

    // Assert Cleanup
    XCTAssertEqual(mockPositioning.lastBackgroundToken?.invalidateCallCount, 1)
    XCTAssertEqual(mockPositioning.lastUpdateToken?.invalidateCallCount, 1)
  }

  func testUpdateDistanceFilter_replacesOwnerRequestAndIsReleasedOnInvalidate() {
    let mockPositioning = MockPositioningService()
    let service = DefaultBackgroundMonitoringService(positioningService: mockPositioning)

    let token = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .distance(Measurement(value: 1, unit: .meters))
    )
    XCTAssertEqual(mockPositioning.requestedFilters["AnchorWatch"], .distance(Measurement(value: 1, unit: .meters)))

    // Arming switches the same session to an unfiltered stream without restarting background tokens.
    token.update(distanceFilter: .unfiltered)
    XCTAssertEqual(mockPositioning.requestedFilters["AnchorWatch"], PositioningDistanceFilter.unfiltered)
    XCTAssertEqual(mockPositioning.requestBackgroundLocationCallCount, 1)

    token.invalidate()
    XCTAssertNil(mockPositioning.requestedFilters["AnchorWatch"])

    // An invalidated session must not re-request a filter.
    token.update(distanceFilter: .unfiltered)
    XCTAssertNil(mockPositioning.requestedFilters["AnchorWatch"])
  }

  func testRapidInvalidateAndRestart_sameOwner_preservesNewSessionFilter() async {
    let mockPositioning = MockPositioningService()
    let service = DefaultBackgroundMonitoringService(positioningService: mockPositioning)

    var firstToken: (any BackgroundMonitoringToken)? = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .unfiltered
    )
    let firstBackgroundToken = mockPositioning.lastBackgroundToken
    let firstUpdateToken = mockPositioning.lastUpdateToken

    // Simulate immediate disarm followed by re-arm on the same MainActor turn.
    firstToken?.invalidate()
    firstToken = nil

    let secondToken = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .unfiltered
    )
    let secondBackgroundToken = mockPositioning.lastBackgroundToken
    let secondUpdateToken = mockPositioning.lastUpdateToken

    // Drain any deferred MainActor tasks that could have been queued by deinit.
    await Task.yield()

    XCTAssertEqual(firstBackgroundToken?.invalidateCallCount, 1)
    XCTAssertEqual(firstUpdateToken?.invalidateCallCount, 1)
    XCTAssertEqual(secondBackgroundToken?.invalidateCallCount, 0)
    XCTAssertEqual(secondUpdateToken?.invalidateCallCount, 0)
    XCTAssertEqual(mockPositioning.requestedFilters["AnchorWatch"], .unfiltered)

    secondToken.invalidate()
    XCTAssertNil(mockPositioning.requestedFilters["AnchorWatch"])
  }

  func testDeinitWithoutInvalidate_afterRestartWithSameOwner_preservesNewSessionFilter() async throws {
    let mockPositioning = MockPositioningService()
    let service = DefaultBackgroundMonitoringService(positioningService: mockPositioning)

    var firstToken: (any BackgroundMonitoringToken)? = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .distance(Measurement(value: 1, unit: .meters))
    )
    let firstBackgroundToken = mockPositioning.lastBackgroundToken
    let firstUpdateToken = mockPositioning.lastUpdateToken
    XCTAssertNotNil(firstToken)

    // Drop the old token without calling invalidate(), triggering its async deinit cleanup,
    // and immediately start a new session under the same ownerIdentifier.
    firstToken = nil
    let secondToken = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .unfiltered
    )
    let secondBackgroundToken = mockPositioning.lastBackgroundToken
    let secondUpdateToken = mockPositioning.lastUpdateToken

    // Wait for the dropped token's async deinit task to run.
    try await waitFor {
      firstBackgroundToken?.invalidateCallCount == 1 &&
      firstUpdateToken?.invalidateCallCount == 1
    }

    // The deferred deinit of the old token must NOT clear the active session's filter or tokens.
    XCTAssertEqual(mockPositioning.requestedFilters["AnchorWatch"], .unfiltered)
    XCTAssertEqual(secondBackgroundToken?.invalidateCallCount, 0)
    XCTAssertEqual(secondUpdateToken?.invalidateCallCount, 0)

    secondToken.invalidate()
    XCTAssertNil(mockPositioning.requestedFilters["AnchorWatch"])
  }

  func testOverlappingSessionsSameOwner_reconcilesToFinestRemainingFilter() {
    let mockPositioning = MockPositioningService()
    let service = DefaultBackgroundMonitoringService(positioningService: mockPositioning)

    let unfilteredToken = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .unfiltered
    )
    let coarseToken = service.startMonitoring(
      ownerIdentifier: "AnchorWatch",
      distanceFilter: .distance(Measurement(value: 5, unit: .meters))
    )
    XCTAssertEqual(mockPositioning.requestedFilters["AnchorWatch"], .unfiltered)

    // Loosening the finest session must reconcile to the finest remaining session (5 m), not 10 m.
    unfilteredToken.update(distanceFilter: .distance(Measurement(value: 10, unit: .meters)))
    XCTAssertEqual(
      mockPositioning.requestedFilters["AnchorWatch"],
      .distance(Measurement(value: 5, unit: .meters))
    )

    coarseToken.invalidate()
    XCTAssertEqual(
      mockPositioning.requestedFilters["AnchorWatch"],
      .distance(Measurement(value: 10, unit: .meters))
    )

    unfilteredToken.invalidate()
    XCTAssertNil(mockPositioning.requestedFilters["AnchorWatch"])
  }
}

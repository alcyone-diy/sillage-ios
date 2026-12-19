//
//  ActiveRouteAlertViewModelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
@testable import Sillage

@Suite("ActiveRouteAlertViewModel")
@MainActor
struct ActiveRouteAlertViewModelTests {

  private final class FeedbackSpy: RouteAlertFeedbackProviding {
    var waypointReachedCount = 0
    var routeCompletedCount = 0
    func waypointReached() { waypointReachedCount += 1 }
    func routeCompleted() { routeCompletedCount += 1 }
  }

  // Generous: the suites run in parallel and the main actor can be busy for seconds under full-suite load.
  // A passing wait returns immediately, so the long bound costs nothing.
  private func waitUntil(timeout: Duration = TestWait.safetyTimeout, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Condition not met in time")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private static func point(_ name: String?) -> RoutePoint {
    RoutePoint(name: name, coordinate: CLLocationCoordinate2D(latitude: 46, longitude: -1))
  }

  @Test("A passage raises feedback and a banner naming the reached and the next waypoint")
  func passage() {
    let spy = FeedbackSpy()
    let sut = ActiveRouteAlertViewModel(feedback: spy)

    sut.handle(.waypointReached(
      reached: Self.point("Chauveau"), reachedPosition: 1,
      next: Self.point(nil), nextPosition: 2, pointCount: 3
    ))

    #expect(spy.waypointReachedCount == 1)
    #expect(spy.routeCompletedCount == 0)
    #expect(sut.banner?.title.contains("Chauveau") == true)
    #expect(sut.banner?.detail.contains("2") == true)
    #expect(sut.banner?.isFinal == false)
  }

  @Test("The arrival raises its own feedback and a final banner")
  func completion() {
    let spy = FeedbackSpy()
    let sut = ActiveRouteAlertViewModel(feedback: spy)

    sut.handle(.routeCompleted(routeName: "Coastal"))

    #expect(spy.routeCompletedCount == 1)
    #expect(spy.waypointReachedCount == 0)
    #expect(sut.banner?.detail == "Coastal")
    #expect(sut.banner?.isFinal == true)
  }

  @Test("The banner dismisses itself, and a stale timer never hides a newer banner")
  func autoDismissal() async throws {
    let sut = ActiveRouteAlertViewModel(
      feedback: FeedbackSpy(),
      passageDisplayDuration: .milliseconds(80),
      finalDisplayDuration: .seconds(30)
    )
    sut.handle(.waypointReached(
      reached: Self.point("A"), reachedPosition: 1, next: Self.point("B"), nextPosition: 2, pointCount: 3
    ))
    try await Task.sleep(for: .milliseconds(40))
    sut.handle(.routeCompleted(routeName: "Coastal"))

    // The first banner's timer fires at ~80 ms but must leave the final banner alone.
    try await Task.sleep(for: .milliseconds(120))
    #expect(sut.banner?.isFinal == true)

    sut.dismiss()
    #expect(sut.banner == nil)
  }

  @Test("Events are consumed from start() until stop(), whatever views are on screen")
  func lifecycle() async throws {
    let spy = FeedbackSpy()
    let sut = ActiveRouteAlertViewModel(feedback: spy)
    let (stream, continuation) = AsyncStream<ActiveRouteEvent>.makeStream()

    sut.start(events: stream)
    continuation.yield(.routeCompleted(routeName: "Coastal"))
    try await waitUntil { spy.routeCompletedCount == 1 }
    #expect(sut.banner?.detail == "Coastal")

    sut.stop()
    #expect(sut.banner == nil)
    continuation.yield(.routeCompleted(routeName: "Ignored"))
    try await Task.sleep(for: .milliseconds(80))
    #expect(spy.routeCompletedCount == 1)
    #expect(sut.banner == nil)
  }

  @Test("Starting again replaces the previous subscription instead of doubling alerts")
  func restart() async throws {
    let spy = FeedbackSpy()
    let sut = ActiveRouteAlertViewModel(feedback: spy)
    let (first, firstContinuation) = AsyncStream<ActiveRouteEvent>.makeStream()
    let (second, secondContinuation) = AsyncStream<ActiveRouteEvent>.makeStream()

    sut.start(events: first)
    sut.start(events: second)
    firstContinuation.yield(.routeCompleted(routeName: "Old"))
    secondContinuation.yield(.routeCompleted(routeName: "New"))
    try await waitUntil { spy.routeCompletedCount >= 1 }
    try await Task.sleep(for: .milliseconds(50))

    #expect(spy.routeCompletedCount == 1)
    #expect(sut.banner?.detail == "New")
  }

  @Test("Time to go is formatted as 2m 05s under an hour, 2h 05m beyond, and withheld when meaningless")
  func timeToGoFormatting() {
    #expect(Measurement<UnitDuration>(value: 125, unit: .seconds).marineTimeToGoFormatted == "2m 05s")
    #expect(Measurement<UnitDuration>(value: 2, unit: .hours).marineTimeToGoFormatted == "2h 00m")
    #expect(Measurement<UnitDuration>(value: 3_900, unit: .seconds).marineTimeToGoFormatted == "1h 05m")
    #expect(Measurement<UnitDuration>(value: 59.4, unit: .seconds).marineTimeToGoFormatted == "0m 59s")
    #expect(Measurement<UnitDuration>(value: 200, unit: .hours).marineTimeToGoFormatted == "9d")
    #expect(Measurement<UnitDuration>(value: -5, unit: .seconds).marineTimeToGoFormatted == "---")
    // Just under the 100 h bound before rounding, on it after: must not show "100h 00m".
    #expect(Measurement<UnitDuration>(value: 359_999.4, unit: .seconds).marineTimeToGoFormatted == "99h 59m")
    #expect(Measurement<UnitDuration>(value: 359_999.6, unit: .seconds).marineTimeToGoFormatted == "5d")
    // Must not trap on `Int(_:)`: far beyond `Int.max`.
    #expect(Measurement<UnitDuration>(value: 1e20, unit: .seconds).marineTimeToGoFormatted == "---")
    #expect(Measurement<UnitDuration>(value: .infinity, unit: .seconds).marineTimeToGoFormatted == "---")
    #expect(Measurement<UnitDuration>(value: .nan, unit: .seconds).marineTimeToGoFormatted == "---")
  }
}

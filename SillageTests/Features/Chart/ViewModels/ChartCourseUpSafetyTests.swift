//
//  ChartCourseUpSafetyTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-31.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Chart Course-Up Safety Tests")
struct ChartCourseUpSafetyTests {

  private enum SimulatedError: Error { case lost }

  private final class EventCollector {
    var headings: [Double?] = []
  }

  private struct Fixture {
    let viewModel: ChartViewModel
    let positioningService: MockPositioningService
    let dampingService: InstrumentDampingService<TestClock<Duration>>
    let clock: TestClock<Duration>
    let referenceDate: Date
  }

  private func makeFixture() -> Fixture {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    preferencesService.savedTrackingMode = .courseUp
    preferencesService.lastMapTrackingMode = .courseUp

    let clock = TestClock<Duration>()
    let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
    let dampingService = InstrumentDampingService(
      positioningService: positioningService,
      clock: clock,
      dateProvider: { referenceDate }
    )

    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: DefaultBackgroundMonitoringService(positioningService: positioningService),
      stateStore: MockAnchorStateStore()
    )

    let viewModel = ChartViewModel(
      instrumentDampingService: dampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      clock: clock
    )

    return Fixture(
      viewModel: viewModel,
      positioningService: positioningService,
      dampingService: dampingService,
      clock: clock,
      referenceDate: referenceDate
    )
  }

  private func makeFix(
    coordinate: CLLocationCoordinate2D,
    cogDegrees: Double?,
    sogKnots: Double?,
    age: TimeInterval = 0,
    referenceDate: Date
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: cogDegrees.map { Measurement(value: $0, unit: .degrees) },
      courseOverGroundAccuracy: nil,
      speedOverGround: sogKnots.map { Measurement(value: $0, unit: .knots) },
      speedOverGroundAccuracy: nil,
      timestamp: referenceDate.addingTimeInterval(-age)
    )
  }

  @Test("Course-Up suppresses chart rotation on stopped hysteresis, stationary timeout, stale fix, and GPS loss")
  func courseUpNeverRotatesToStaleHeading() async throws {
    let fixture = makeFixture()
    fixture.positioningService.currentDistanceFilter = .unfiltered
    fixture.dampingService.start()
    defer {
      fixture.dampingService.stop()
      fixture.viewModel.stop()
    }
    try await waitUntil { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    let collector = EventCollector()
    let stream = fixture.viewModel.cameraMoveStream
    let task = Task { @MainActor in
      for await event in stream {
        if case .center(_, _, let heading, _) = event {
          collector.headings.append(heading?.converted(to: .degrees).value)
        }
      }
    }
    defer { task.cancel() }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)

    // 1. Moving vessel: Course-Up rotates to live COG (245°).
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 245, sogKnots: 6.0, referenceDate: fixture.referenceDate
    )))
    try await waitUntil { collector.headings.count >= 1 }
    let liveHeading = try #require(collector.headings.last ?? nil)
    #expect(abs(liveHeading - 245.0) < 0.1)

    // 2. Speed drops below 0.5 kt (active -> stopped): auto-follow and centerOnUserLocation
    //    must emit `heading == nil` so Course-Up never rotates to the stale 245° heading.
    await fixture.clock.advance(by: .seconds(1.5))
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 245, sogKnots: 0.3, referenceDate: fixture.referenceDate
    )))
    try await waitUntil { fixture.dampingService.state?.courseState == .stopped && collector.headings.count >= 2 }
    #expect(collector.headings.last == Optional<Double>.none)

    let countBeforeCenter = collector.headings.count
    fixture.viewModel.centerOnUserLocation()
    try await waitUntil { collector.headings.count > countBeforeCenter }
    #expect(collector.headings.last == Optional<Double>.none)

    // 3. Resume moving then let the unfiltered stationary timeout (4 s) fire: must emit `heading == nil`.
    await fixture.clock.advance(by: .seconds(1.5))
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 180, sogKnots: 5.0, referenceDate: fixture.referenceDate
    )))
    try await waitUntil {
      fixture.dampingService.state?.courseState == .active
        && (collector.headings.last ?? nil).map { abs($0 - 180.0) < 0.1 } == true
    }
    try await fixture.clock.waitForSuspension()

    let countBeforeStationary = collector.headings.count
    await fixture.clock.advance(by: .seconds(4.5))
    try await waitUntil { fixture.dampingService.state?.courseState == .stopped && collector.headings.count > countBeforeStationary }
    #expect(collector.headings.last == Optional<Double>.none)

    // 4. Resume moving then receive an outdated cached fix (`.stale`): must emit `heading == nil`.
    await fixture.clock.advance(by: .seconds(1.5))
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 135, sogKnots: 5.0, referenceDate: fixture.referenceDate
    )))
    try await waitUntil {
      fixture.dampingService.state?.courseState == .active
        && (collector.headings.last ?? nil).map { abs($0 - 135.0) < 0.1 } == true
    }

    let countBeforeStale = collector.headings.count
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 135, sogKnots: 5.0, age: 60, referenceDate: fixture.referenceDate
    )))
    try await waitUntil { fixture.dampingService.state?.gpsState == .stale && collector.headings.count > countBeforeStale }
    #expect(collector.headings.last == Optional<Double>.none)

    // 5. Resume moving then lose GPS signal: auto-follow and re-entering Course-Up must emit `heading == nil`.
    await fixture.clock.advance(by: .seconds(1.5))
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 90, sogKnots: 5.0, referenceDate: fixture.referenceDate
    )))
    try await waitUntil {
      fixture.dampingService.state?.courseState == .active
        && (collector.headings.last ?? nil).map { abs($0 - 90.0) < 0.1 } == true
    }

    let countBeforeLost = collector.headings.count
    fixture.positioningService.yieldLocation(.lost(SimulatedError.lost))
    try await waitUntil { fixture.dampingService.state?.gpsState == .lost && collector.headings.count > countBeforeLost }
    #expect(collector.headings.last == Optional<Double>.none)

    // Toggle Free -> Course-Up while GPS is lost: must still not emit a stale heading.
    fixture.viewModel.chartInteractedByUser()
    #expect(fixture.viewModel.trackingMode == .free)
    let countBeforeToggle = collector.headings.count
    fixture.viewModel.toggleTrackingMode()
    #expect(fixture.viewModel.trackingMode == .courseUp)
    try await waitUntil { collector.headings.count > countBeforeToggle }
    #expect(collector.headings.last == Optional<Double>.none)
  }

  @Test("Course-Up keeps chartDirection untouched on unmounted viewport when vessel stops or GPS is lost")
  func courseUpUnmountedViewportDoesNotRotateToStaleHeading() async throws {
    let fixture = makeFixture()
    fixture.dampingService.start()
    defer {
      fixture.dampingService.stop()
      fixture.viewModel.stop()
    }
    try await waitUntil { fixture.positioningService.locationUpdatesAccessCount >= 1 }

    // No `cameraMoveStream` subscriber mounted (`cameraMoveContinuations.isEmpty == true`).
    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: coord, cogDegrees: 210, sogKnots: 5.0, referenceDate: fixture.referenceDate
    )))
    try await waitUntil { abs(fixture.viewModel.chartDirection.converted(to: .degrees).value - 210.0) < 0.1 }

    // Move slightly while stopped with a different raw COG (045°): `chartDirection` must stay at 210°, never 045°.
    await fixture.clock.advance(by: .seconds(1.5))
    let stoppedCoord = CLLocationCoordinate2D(latitude: 46.1502, longitude: -1.16)
    fixture.positioningService.yieldLocation(.active(makeFix(
      coordinate: stoppedCoord, cogDegrees: 45, sogKnots: 0.2, referenceDate: fixture.referenceDate
    )))
    try await waitUntil { abs(fixture.viewModel.centerCoordinate.latitude - stoppedCoord.latitude) < 1e-6 }
    #expect(abs(fixture.viewModel.chartDirection.converted(to: .degrees).value - 210.0) < 0.1)
  }
}

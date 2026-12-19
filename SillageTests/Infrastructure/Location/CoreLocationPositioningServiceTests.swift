//
//  CoreLocationPositioningServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-22.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
@testable import Sillage

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CoreLocationPositioningServiceTests {

  /// Creates the service and awaits the authorization callback the real `CLLocationManager` delivers right after
  /// creation. Why: on a test simulator where location is denied, that late callback clears `lastKnownLocation`
  /// (and may emit `.lost`) in the middle of a test; settling it first keeps async tests deterministic.
  private func makeSettledService() async -> CoreLocationPositioningService {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)
    var authorizationIterator = service.authorizationStatusStream.makeAsyncIterator()
    _ = await authorizationIterator.next()
    return service
  }

  @Test("CoreLocationPositioningService initializes with default pausesLocationUpdatesAutomatically")
  func testDefaultPausesLocationUpdatesAutomatically() {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)
    #expect(service.pausesLocationUpdatesAutomatically == false)
  }

  @Test("CoreLocationPositioningService initializes and updates pausesLocationUpdatesAutomatically")
  func testCoreLocationPositioningServicePausesUpdates() {
    let service = CoreLocationPositioningService(
      initialAccuracyMode: .best,
      initialPausesLocationUpdatesAutomatically: true
    )
    #expect(service.pausesLocationUpdatesAutomatically == true)

    service.setPausesLocationUpdatesAutomatically(false)
    #expect(service.pausesLocationUpdatesAutomatically == false)

    service.setPausesLocationUpdatesAutomatically(true)
    #expect(service.pausesLocationUpdatesAutomatically == true)
  }

  @Test("CoreLocationPositioningService activityType is configured according to iOS version")
  func testActivityTypeAccordingToIOSVersion() {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)
    if #available(iOS 27.0, *) {
      #expect(service.activityType == .maritime)
    } else {
      #expect(service.activityType == .otherNavigation)
    }
  }

  @Test("Sentinel -1 speed does not leak when speedAccuracy is non-negative")
  func testNegativeSpeedSentinelMappedToNil() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    let location = makeLocation(
      horizontalAccuracy: 5.0,
      course: 120.0,
      courseAccuracy: 4.0,
      speed: -1.0,
      speedAccuracy: 0.5
    )
    service.processLocation(location)

    let state = await iterator.next()
    guard case .active(let fix) = state else {
      Issue.record("Expected .active state, got \(String(describing: state))")
      return
    }
    #expect(fix.speedOverGround == nil)
    #expect(fix.speedOverGroundAccuracy == nil)
    #expect(fix.courseOverGround == Measurement(value: 120.0, unit: .degrees))
    #expect(fix.courseOverGroundAccuracy == Measurement(value: 4.0, unit: .degrees))
  }

  @Test("Valid speed with negative speedAccuracy maps both to nil")
  func testNegativeSpeedAccuracyCouplesBothToNil() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    let location = makeLocation(
      horizontalAccuracy: 5.0,
      course: 120.0,
      courseAccuracy: 4.0,
      speed: 3.5,
      speedAccuracy: -1.0
    )
    service.processLocation(location)

    let state = await iterator.next()
    guard case .active(let fix) = state else {
      Issue.record("Expected .active state, got \(String(describing: state))")
      return
    }
    #expect(fix.speedOverGround == nil)
    #expect(fix.speedOverGroundAccuracy == nil)
  }

  @Test("Course and courseOverGroundAccuracy are strictly coupled (both valid or none)")
  func testCourseAndCourseAccuracyCoupling() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    // Invalid course (-1.0) with non-negative courseAccuracy must yield nil for BOTH
    service.processLocation(makeLocation(
      horizontalAccuracy: 8.0,
      course: -1.0,
      courseAccuracy: 6.0,
      speed: 2.0,
      speedAccuracy: 0.2
    ))
    guard case .active(let fixInvalidCourse) = await iterator.next() else {
      Issue.record("Expected .active state for fixInvalidCourse")
      return
    }
    #expect(fixInvalidCourse.courseOverGround == nil)
    #expect(fixInvalidCourse.courseOverGroundAccuracy == nil)

    // Valid course with invalid courseAccuracy (-1.0) must yield nil for BOTH
    service.processLocation(makeLocation(
      horizontalAccuracy: 8.0,
      course: 90.0,
      courseAccuracy: -1.0,
      speed: 2.0,
      speedAccuracy: 0.2
    ))
    guard case .active(let fixInvalidAccuracy) = await iterator.next() else {
      Issue.record("Expected .active state for fixInvalidAccuracy")
      return
    }
    #expect(fixInvalidAccuracy.courseOverGround == nil)
    #expect(fixInvalidAccuracy.courseOverGroundAccuracy == nil)

    // Boundary course 360.0 normalizes to 0.0 to satisfy < 360 invariant
    service.processLocation(makeLocation(
      horizontalAccuracy: 8.0,
      course: 360.0,
      courseAccuracy: 3.0,
      speed: 2.0,
      speedAccuracy: 0.2
    ))
    guard case .active(let fixNormalized) = await iterator.next() else {
      Issue.record("Expected .active state for fixNormalized")
      return
    }
    #expect(fixNormalized.courseOverGround == Measurement(value: 0.0, unit: .degrees))
    #expect(fixNormalized.courseOverGroundAccuracy == Measurement(value: 3.0, unit: .degrees))
  }

  @Test("Degraded accuracy (> 50m) emits .degraded; transient invalid fixes are dropped without emitting .lost")
  func testDegradedAndInvalidLocationStates() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    // 1. Degraded (> 50m)
    service.processLocation(makeLocation(horizontalAccuracy: 51.0))
    guard case .degraded(let degradedFix) = await iterator.next() else {
      Issue.record("Expected .degraded state")
      return
    }
    #expect(degradedFix.horizontalAccuracy == Measurement(value: 51.0, unit: .meters))
    #expect(service.lastKnownLocation == degradedFix)

    // 2. Negative/non-finite horizontalAccuracy and invalid coordinate are dropped without emitting .lost
    service.processLocation(makeLocation(horizontalAccuracy: -1.0))
    service.processLocation(makeLocation(horizontalAccuracy: .nan))
    let invalidCoordLocation = CLLocation(
      coordinate: kCLLocationCoordinate2DInvalid,
      altitude: 0,
      horizontalAccuracy: 10.0,
      verticalAccuracy: -1.0,
      course: -1.0,
      courseAccuracy: -1.0,
      speed: -1.0,
      speedAccuracy: -1.0,
      timestamp: Date(timeIntervalSince1970: 1_700_000_010)
    )
    service.processLocation(invalidCoordLocation)
    #expect(service.lastKnownLocation == degradedFix)

    // 3. The very next stream event must be the subsequent valid fix (proving no .lost was emitted)
    let followUpTime = Date(timeIntervalSince1970: 1_700_000_020)
    service.processLocation(makeLocation(horizontalAccuracy: 8.0, timestamp: followUpTime))
    guard case .active(let followUpFix) = await iterator.next() else {
      Issue.record("Expected .active follow-up fix with no intervening .lost state")
      return
    }
    #expect(followUpFix.timestamp == followUpTime)
    #expect(service.lastKnownLocation == followUpFix)
  }

  @Test("Terminal didFailWithError (.denied) emits .lost immediately")
  func testDelegateDidFailWithDeniedEmitsLost() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    service.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))

    guard case .lost(let error) = await iterator.next() else {
      Issue.record("Expected .lost state when a terminal error is reported")
      return
    }
    #expect((error as? CLError)?.code == .denied)
  }

  @Test("Revoked authorization emits .lost immediately while a consumer holds an update token", arguments: [
    PositioningAuthorizationStatus.denied, .restricted
  ])
  func testRevokedAuthorizationEmitsLost(status: PositioningAuthorizationStatus) async {
    let service = await makeSettledService()
    let token = service.requestLocationUpdates()
    defer { token.invalidate() }
    var iterator = service.locationUpdates.makeAsyncIterator()

    service.handleAuthorizationChange(status)

    guard case .lost(let error) = await iterator.next() else {
      Issue.record("Expected .lost so an armed anchor alarms now instead of after the silence watchdog")
      return
    }
    #expect((error as? CLError)?.code == .denied)
  }

  @Test("Revoked authorization clears lastKnownLocation, with or without an update token", arguments: [
    PositioningAuthorizationStatus.denied, .restricted
  ], [true, false])
  func testRevokedAuthorizationClearsLastKnownLocation(status: PositioningAuthorizationStatus, holdsToken: Bool) {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)
    let token = holdsToken ? service.requestLocationUpdates() : nil
    defer { token?.invalidate() }
    service.processLocation(makeLocation(horizontalAccuracy: 5.0))
    #expect(service.lastKnownLocation != nil)

    service.handleAuthorizationChange(status)

    // A pre-revocation fix must not remain available to place an anchor during its freshness window.
    #expect(service.lastKnownLocation == nil)
  }

  @Test("Terminal didFailWithError clears lastKnownLocation before emitting .lost")
  func testTerminalFailureClearsLastKnownLocation() async {
    let service = await makeSettledService()
    service.processLocation(makeLocation(horizontalAccuracy: 5.0))
    var iterator = service.locationUpdates.makeAsyncIterator()

    service.locationManager(CLLocationManager(), didFailWithError: CLError(.denied))

    guard case .lost = await iterator.next() else {
      Issue.record("Expected .lost state when a terminal error is reported")
      return
    }
    #expect(service.lastKnownLocation == nil)
  }

  @Test("Authorization changes keep lastKnownLocation when granted or undetermined")
  func testNonRevokingAuthorizationKeepsLastKnownLocation() {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)
    service.processLocation(makeLocation(horizontalAccuracy: 5.0))

    service.handleAuthorizationChange(.notDetermined)
    service.handleAuthorizationChange(.unknown)
    service.handleAuthorizationChange(.authorizedWhenInUse)

    #expect(service.lastKnownLocation != nil)
  }

  @Test("Authorization changes never emit .lost when granted, undetermined, or nobody needs location")
  func testAuthorizationChangeWithoutLost() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    // No consumer holds an update token: a denial has nobody to warn.
    service.handleAuthorizationChange(.denied)

    let token = service.requestLocationUpdates()
    defer { token.invalidate() }
    service.handleAuthorizationChange(.notDetermined)
    service.handleAuthorizationChange(.unknown)
    service.handleAuthorizationChange(.authorizedWhenInUse)

    service.processLocation(makeLocation(horizontalAccuracy: 5.0))
    guard case .active = await iterator.next() else {
      Issue.record("Expected .active fix with no intervening .lost state")
      return
    }
  }

  @Test("Authorization changes are forwarded on authorizationStatusStream")
  func testAuthorizationChangeIsForwarded() async {
    let service = await makeSettledService()
    var iterator = service.authorizationStatusStream.makeAsyncIterator()

    service.handleAuthorizationChange(.denied)
    service.handleAuthorizationChange(.authorizedAlways)

    #expect(await iterator.next() == .denied)
    #expect(await iterator.next() == .authorizedAlways)
  }

  @Test("Transient and unrelated didFailWithError errors never emit .lost")
  func testTransientAndUnrelatedErrorsDoNotEmitLost() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    // locationUnknown/network are transient; headingFailure and region monitoring are not about the position fix.
    for code in [CLError.Code.locationUnknown, .network, .headingFailure, .regionMonitoringFailure, .regionMonitoringDenied] {
      service.locationManager(CLLocationManager(), didFailWithError: CLError(code))
    }

    // The next stream event must be the following valid fix, proving no .lost was emitted in between.
    let fix = makeLocation(horizontalAccuracy: 5.0)
    service.processLocation(fix)
    guard case .active = await iterator.next() else {
      Issue.record("Expected .active fix with no intervening .lost state")
      return
    }
  }

  @Test("Failure disposition table")
  func testFailureDisposition() {
    typealias Service = CoreLocationPositioningService
    #expect(Service.disposition(for: CLError(.locationUnknown)) == .transient)
    #expect(Service.disposition(for: CLError(.network)) == .transient)
    #expect(Service.disposition(for: CLError(.denied)) == .terminal)
    #expect(Service.disposition(for: CLError(.headingFailure)) == .unrelated)
    #expect(Service.disposition(for: CLError(.regionMonitoringSetupDelayed)) == .unrelated)
    #expect(Service.disposition(for: NSError(domain: "other", code: 1)) == .unrelated)
  }

  @Test("Delegate didUpdateLocations funnels chronological fixes through single CLLocationManager stream")
  func testDelegateDidUpdateLocationsFunnel() async {
    let service = await makeSettledService()
    var iterator = service.locationUpdates.makeAsyncIterator()

    let t1 = Date(timeIntervalSince1970: 1_700_000_001)
    let t2 = Date(timeIntervalSince1970: 1_700_000_002)
    let loc1 = makeLocation(latitude: 48.1, longitude: -4.1, horizontalAccuracy: 6.0, speed: 3.0, speedAccuracy: 0.1, timestamp: t1)
    let loc2 = makeLocation(latitude: 48.2, longitude: -4.2, horizontalAccuracy: 7.0, speed: 4.0, speedAccuracy: 0.1, timestamp: t2)

    service.locationManager(CLLocationManager(), didUpdateLocations: [loc1, loc2])

    guard case .active(let first) = await iterator.next(),
          case .active(let second) = await iterator.next() else {
      Issue.record("Expected two sequential .active fixes from didUpdateLocations funnel")
      return
    }
    #expect(first.timestamp == t1)
    #expect(first.coordinate.latitude == 48.1)
    #expect(second.timestamp == t2)
    #expect(second.coordinate.latitude == 48.2)
  }

  @Test("Background tokens dynamically manage allowsBackgroundLocationUpdates and showsBackgroundLocationIndicator")
  func testBackgroundTokensConfigureLocationManager() async throws {
    let service = await makeSettledService()

    #expect(service.allowsBackgroundLocationUpdates == false)
    #expect(service.showsBackgroundLocationIndicator == false)

    let token1 = service.requestBackgroundLocation()
    let token2 = service.requestBackgroundLocation()
    #expect(service.allowsBackgroundLocationUpdates == true)
    #expect(service.showsBackgroundLocationIndicator == true)

    token1.invalidate()
    #expect(service.allowsBackgroundLocationUpdates == true)
    #expect(service.showsBackgroundLocationIndicator == true)

    token2.invalidate()
    #expect(service.allowsBackgroundLocationUpdates == false)
    #expect(service.showsBackgroundLocationIndicator == false)

    // Verify RAII fallback cleanup on deinit when invalidate() is not explicitly called
    withExtendedLifetime(service.requestBackgroundLocation()) {
      #expect(service.allowsBackgroundLocationUpdates == true)
      #expect(service.showsBackgroundLocationIndicator == true)
    }
    try await waitUntil {
      !service.allowsBackgroundLocationUpdates && !service.showsBackgroundLocationIndicator
    }
    #expect(service.allowsBackgroundLocationUpdates == false)
    #expect(service.showsBackgroundLocationIndicator == false)
  }

  @Test("Distance filter arbitration and desiredAccuracy update underlying CLLocationManager")
  func testDistanceFilterAndDesiredAccuracy() {
    let service = CoreLocationPositioningService(initialAccuracyMode: .bestForNavigation)
    #expect(service.desiredAccuracy == kCLLocationAccuracyBestForNavigation)
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 10.0, unit: .meters)))

    service.setDesiredAccuracy(.hundredMeters)
    #expect(service.desiredAccuracy == kCLLocationAccuracyHundredMeters)

    // Invalid <= 0m filter is ignored
    service.requestDistanceFilter(Measurement(value: 0, unit: .meters), for: "Invalid")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 10.0, unit: .meters)))

    service.requestDistanceFilter(Measurement(value: 5.0, unit: .meters), for: "TrackRecording")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 5.0, unit: .meters)))

    service.requestDistanceFilter(Measurement(value: 1.0, unit: .meters), for: "AnchorWatch")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 1.0, unit: .meters)))

    service.removeDistanceFilter(for: "AnchorWatch")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 5.0, unit: .meters)))

    service.removeDistanceFilter(for: "TrackRecording")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 10.0, unit: .meters)))
  }

  @Test("An explicit .unfiltered request wins over positive filters, maps to kCLDistanceFilterNone and is released")
  func testUnfilteredDistanceFilterArbitration() {
    let service = CoreLocationPositioningService(initialAccuracyMode: .best)

    service.requestDistanceFilter(Measurement(value: 5.0, unit: .meters), for: "TrackRecording")
    service.requestDistanceFilter(.unfiltered, for: "AnchorWatch")
    #expect(service.currentDistanceFilter == .unfiltered)

    // A second owner asking for a finite filter does not override the unfiltered stream.
    service.requestDistanceFilter(Measurement(value: 1.0, unit: .meters), for: "Other")
    #expect(service.currentDistanceFilter == .unfiltered)

    // Releasing the anchor restores the finest remaining positive filter.
    service.removeDistanceFilter(for: "AnchorWatch")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 1.0, unit: .meters)))

    service.removeDistanceFilter(for: "Other")
    service.removeDistanceFilter(for: "TrackRecording")
    #expect(service.currentDistanceFilter == .distance(Measurement(value: 10.0, unit: .meters)))
  }

  @Test("CLAuthorizationStatus maps cleanly to domain PositioningAuthorizationStatus")
  func testAuthorizationStatusMapping() {
    #expect(CoreLocationPositioningService.authorizationStatus(for: .notDetermined) == .notDetermined)
    #expect(CoreLocationPositioningService.authorizationStatus(for: .restricted) == .restricted)
    #expect(CoreLocationPositioningService.authorizationStatus(for: .denied) == .denied)
    #expect(CoreLocationPositioningService.authorizationStatus(for: .authorizedWhenInUse) == .authorizedWhenInUse)
    #expect(CoreLocationPositioningService.authorizationStatus(for: .authorizedAlways) == .authorizedAlways)

    #expect(PositioningAuthorizationStatus.notDetermined.isAuthorized == false)
    #expect(PositioningAuthorizationStatus.restricted.isAuthorized == false)
    #expect(PositioningAuthorizationStatus.denied.isAuthorized == false)
    #expect(PositioningAuthorizationStatus.unknown.isAuthorized == false)
    #expect(PositioningAuthorizationStatus.authorizedWhenInUse.isAuthorized == true)
    #expect(PositioningAuthorizationStatus.authorizedAlways.isAuthorized == true)
  }

  // MARK: - Helpers

  private func makeLocation(
    latitude: CLLocationDegrees = 48.3904,
    longitude: CLLocationDegrees = -4.4861,
    horizontalAccuracy: CLLocationAccuracy = 5.0,
    course: CLLocationDirection = 180.0,
    courseAccuracy: CLLocationDirectionAccuracy = 5.0,
    speed: CLLocationSpeed = 2.5,
    speedAccuracy: CLLocationSpeedAccuracy = 0.2,
    timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)
  ) -> CLLocation {
    CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      altitude: 0,
      horizontalAccuracy: horizontalAccuracy,
      verticalAccuracy: -1.0,
      course: course,
      courseAccuracy: courseAccuracy,
      speed: speed,
      speedAccuracy: speedAccuracy,
      timestamp: timestamp
    )
  }
}

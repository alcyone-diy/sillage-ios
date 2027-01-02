//
//  AnchorServiceDropAndFreshnessTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("AnchorService Drop, Freshness & Pending Resolution Tests")
struct AnchorServiceDropAndFreshnessTests {

  // MARK: - bestAvailableFix TTL & Freshness

  @Test("bestAvailableFix enforces the 15 s freshness TTL")
  func bestAvailableFix_enforces15sTTL() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0)

    // 1. A fix older than `maxDropFixAge` is rejected (120 s)
    fixture.gps.lastKnownLocation = fixture.makeFix(
      coordinate: coord,
      horizontalAccuracyMeters: 10,
      ageSeconds: 120
    )
    #expect(fixture.service.bestAvailableFix == nil)

    // 2. 30 s used to be accepted by the former 60 s TTL; it is now too old to place an anchor
    fixture.gps.lastKnownLocation = fixture.makeFix(
      coordinate: coord,
      horizontalAccuracyMeters: 10,
      ageSeconds: 30
    )
    #expect(fixture.service.bestAvailableFix == nil)

    // 3. A fix within the TTL is accepted
    fixture.gps.lastKnownLocation = fixture.makeFix(
      coordinate: coord,
      horizontalAccuracyMeters: 10,
      ageSeconds: 10
    )
    #expect(fixture.service.bestAvailableFix?.coordinate.latitude == 47.0)
  }

  @Test("Dropping with only a stale latestFix falls back to droppedPendingPosition")
  func drop_withStaleLatestFix_fallsBackToPendingPosition() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.service.startSetupLocationUpdates()
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    fixture.gps.lastKnownLocation = nil

    #expect(fixture.service.bestAvailableFix == nil)
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    #expect(fixture.service.status == .droppedPendingPosition)
    #expect(fixture.service.activeWatch?.coordinate == nil)
  }

  @Test("bestAvailableFix prefers a fresh lastKnownLocation over a stale latestFix")
  func bestAvailableFix_prefersFreshLastKnownLocationOverStaleLatestFix() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.service.startSetupLocationUpdates()
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    fixture.gps.lastKnownLocation = fixture.makeClockedFix(latitude: 11.0, ageSeconds: 5)

    #expect(fixture.service.bestAvailableFix?.coordinate.latitude == 11.0)
  }

  @Test("A future-dated latestFix does not mask a fresh lastKnownLocation")
  func bestAvailableFix_futureLatestFixDoesNotMaskFreshLastKnownLocation() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.service.startSetupLocationUpdates()
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: -600))
    fixture.gps.lastKnownLocation = fixture.makeClockedFix(latitude: 11.0, ageSeconds: 2)

    #expect(fixture.service.bestAvailableFix?.coordinate.latitude == 11.0)
  }

  @Test("bestAvailableFix rejects future timestamps")
  func bestAvailableFix_rejectsFutureTimestamp() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = fixture.makeClockedFix(latitude: 10.0, ageSeconds: -60)

    #expect(fixture.service.bestAvailableFix == nil)
  }

  // MARK: - Pending Drop Resolution & Clock Skew

  @Test("Pending drop rejects a buffered stale burst and stays pending")
  func pendingDrop_bufferedStaleBatch_staysPending() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // CoreLocation buffered batch: increasing measurement times delivered within milliseconds.
    fixture.gps.simulateFix(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    fixture.gps.simulateFix(fixture.makeClockedFix(latitude: 11.0, ageSeconds: 299))
    fixture.gps.simulateFix(fixture.makeClockedFix(latitude: 12.0, ageSeconds: 298))
    try await waitUntil { fixture.service.latestFix?.coordinate.latitude == 12.0 }

    #expect(fixture.service.status == .droppedPendingPosition)
    #expect(fixture.service.activeWatch?.coordinate == nil)
  }

  @Test("Pending drop ignores a cached stale fix and anchors on the subsequent fresh fix")
  func pendingDrop_cachedFixThenFreshFix_anchorsOnFreshFix() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    #expect(fixture.service.status == .droppedPendingPosition)

    await fixture.advance(by: .seconds(1))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 11.0, ageSeconds: 0))

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 11.0)
  }

  @Test("Pending drop on an offset system clock anchors once two live fixes advance at real pace")
  func pendingDrop_offsetClockWithLiveStream_anchorsOnSecondFix() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // System clock 5 min ahead of GNSS time: every fix looks stale, but time advances at the real pace.
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    #expect(fixture.service.status == .droppedPendingPosition)

    await fixture.advance(by: .seconds(1))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 11.0, ageSeconds: 300))

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 11.0)
  }

  @Test("Pending drop after a stale jump re-baselines and anchors on the third live fix")
  func pendingDrop_staleBatchThenOffsetClockLiveStream_anchorsOnThirdFix() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 600))

    // Timestamp jump after the stale fix: rejected, but it becomes the new baseline.
    await fixture.advance(by: .seconds(1))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 11.0, ageSeconds: 300))
    #expect(fixture.service.status == .droppedPendingPosition)

    await fixture.advance(by: .seconds(1))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 12.0, ageSeconds: 300))

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 12.0)
  }

  @Test("Pending drop rejects duplicated stale timestamps")
  func pendingDrop_duplicatedStaleFix_staysPending() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    let timestamp = fixture.clock.date.addingTimeInterval(-300)
    try await fixture.deliver(
      AnchorServiceTestSupport.makeFix(
        coordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: -2.0),
        horizontalAccuracyMeters: 5,
        timestamp: timestamp
      )
    )
    await fixture.advance(by: .seconds(1))
    try await fixture.deliver(
      AnchorServiceTestSupport.makeFix(
        coordinate: CLLocationCoordinate2D(latitude: 11.0, longitude: -2.0),
        horizontalAccuracyMeters: 5,
        timestamp: timestamp
      )
    )

    #expect(fixture.service.status == .droppedPendingPosition)
  }

  @Test("High-rate offset-clock stream does not starve the pending drop baseline")
  func pendingDrop_highRateOffsetClockStream_doesNotStarveBaseline() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // 2 Hz receiver on an offset clock: the 0.5 s fix must not overwrite the baseline.
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 300))
    await fixture.advance(by: .milliseconds(500))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 11.0, ageSeconds: 300))
    #expect(fixture.service.status == .droppedPendingPosition)

    await fixture.advance(by: .milliseconds(500))
    try await fixture.deliver(fixture.makeClockedFix(latitude: 12.0, ageSeconds: 300))

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 12.0)
  }

  @Test("Dropping without any GPS fix enters droppedPendingPosition and fulfills on first fix")
  func dropWithoutFix_transitionsToDroppedPendingPosition_andFulfillsOnFirstFix() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    #expect(fixture.service.status == .droppedPendingPosition)
    #expect(fixture.service.activeWatch?.coordinate == nil)

    let firstFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0),
      horizontalAccuracyMeters: 18.0
    )
    fixture.gps.simulateFix(firstFix)
    try await waitUntil { fixture.service.status == .dropped }

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 48.0)
    #expect(fixture.service.activeWatch?.initialAccuracy?.value == 18.0)
  }

  @Test("Pending drop rejects fixes worse than radius / 2 until an accurate fix arrives")
  func pendingDrop_inaccurateFix_staysPendingUntilAccurateFix() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    fixture.gps.lastKnownLocation = nil
    // Radius 40 m -> fixes worse than 20 m must not place the anchor.
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    let inaccurateFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0),
      horizontalAccuracyMeters: 80.0
    )
    fixture.gps.simulateFix(inaccurateFix)
    try await waitUntil { fixture.service.gpsAccuracy?.value == 80.0 }
    #expect(fixture.service.status == .droppedPendingPosition)
    #expect(fixture.service.activeWatch?.coordinate == nil)

    let accurateFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.001, longitude: -3.0),
      horizontalAccuracyMeters: 8.0
    )
    fixture.gps.simulateFix(accurateFix)
    try await waitUntil { fixture.service.status == .dropped }
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 48.001)
  }

  @Test("Dropping with degraded accuracy persists initialAccuracy directly and from bestAvailableFix")
  func dropWithDegradedAccuracy_persistsInitialAccuracy() async throws {
    let fixture = AnchorServiceTestSupport.makeFixture()
    defer { fixture.cleanup() }

    let degradedFix = AnchorServiceTestSupport.makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 49.0, longitude: -4.0),
      horizontalAccuracyMeters: 65.0
    )

    fixture.service.drop(
      coordinate: degradedFix.coordinate,
      radius: Measurement(value: 50, unit: .meters),
      initialAccuracy: degradedFix.horizontalAccuracy
    )

    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.coordinate?.latitude == 49.0)
    #expect(fixture.service.activeWatch?.initialAccuracy == Measurement(value: 65.0, unit: .meters))

    // Also verify nil coordinate resolves initialAccuracy from bestAvailableFix
    fixture.service.clear()
    fixture.gps.lastKnownLocation = degradedFix
    fixture.service.drop(coordinate: nil, radius: Measurement(value: 50, unit: .meters))
    #expect(fixture.service.status == .dropped)
    #expect(fixture.service.activeWatch?.initialAccuracy == Measurement(value: 65.0, unit: .meters))
  }

  // MARK: - Cached Fix Invalidation

  @Test("GPS .lost state discards latestFix and gpsAccuracy")
  func lost_discardsLatestFix() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    fixture.service.startSetupLocationUpdates()
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 0))
    #expect(fixture.service.gpsAccuracy != nil)

    fixture.gps.locationContinuation?.yield(.lost(AnchorServiceTestSupport.GPSTestError()))
    try await waitUntil { fixture.service.latestFix == nil }

    #expect(fixture.service.gpsAccuracy == nil)
    #expect(fixture.service.currentState.latestFix == nil)
  }

  @Test("clear() discards latestFix only once the GPS stream actually stops")
  func clear_discardsLatestFixOnlyWhenStreamStops() async throws {
    let fixture = AnchorServiceTestSupport.makeClockedFixture()
    defer { fixture.cleanup() }

    // 1. Setup updates active: the live fix survives `clear()`.
    fixture.service.startSetupLocationUpdates()
    try await fixture.deliver(fixture.makeClockedFix(latitude: 10.0, ageSeconds: 0))
    fixture.service.clear()
    #expect(fixture.service.latestFix != nil)

    // 2. Stream really stops: the cached fix is discarded.
    fixture.service.stopSetupLocationUpdates()
    try await waitUntil { fixture.service.latestFix == nil }
    #expect(fixture.service.gpsAccuracy == nil)
  }
}

//
//  ActiveLegEvaluatorTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
@testable import Sillage

@Suite("Active leg evaluator")
struct ActiveLegEvaluatorTests {

  private static let date = Date(timeIntervalSince1970: 1_700_000_000)

  private static func state(
    coordinate: CLLocationCoordinate2D? = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.35),
    sog: Measurement<UnitSpeed>? = Measurement(value: 5, unit: .knots),
    cog: Measurement<UnitAngle>? = Measurement(value: 90, unit: .degrees),
    course: CourseState = .active,
    gps: GPSState = .active
  ) -> InstrumentState {
    InstrumentState(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: 5, unit: .meters),
      smoothedSOG: sog,
      smoothedCOG: cog,
      courseState: course,
      gpsState: gps,
      sensorTimestamp: date,
      systemDate: date
    )
  }

  // MARK: - VMG & TTG

  @Test("VMG is the speed projected on the bearing to the waypoint")
  func velocityMadeGood() throws {
    let bearing = Measurement<UnitAngle>(value: 90, unit: .degrees)

    let onTrack = try #require(ActiveLegEvaluator.velocityMadeGood(state: Self.state(), bearingToWaypoint: bearing))
    #expect(abs(onTrack.converted(to: .knots).value - 5) < 0.001)

    let sixtyOff = Self.state(cog: Measurement(value: 30, unit: .degrees))
    let projected = try #require(ActiveLegEvaluator.velocityMadeGood(state: sixtyOff, bearingToWaypoint: bearing))
    #expect(abs(projected.converted(to: .knots).value - 2.5) < 0.001)

    let away = Self.state(cog: Measurement(value: 270, unit: .degrees))
    let negative = try #require(ActiveLegEvaluator.velocityMadeGood(state: away, bearingToWaypoint: bearing))
    #expect(negative.converted(to: .knots).value < 0)
  }

  @Test("No VMG without a valid course, speed or bearing")
  func velocityMadeGoodNeedsInputs() {
    let bearing = Measurement<UnitAngle>(value: 90, unit: .degrees)
    #expect(ActiveLegEvaluator.velocityMadeGood(state: Self.state(course: .stopped), bearingToWaypoint: bearing) == nil)
    #expect(ActiveLegEvaluator.velocityMadeGood(state: Self.state(course: .invalid), bearingToWaypoint: bearing) == nil)
    #expect(ActiveLegEvaluator.velocityMadeGood(state: Self.state(sog: nil), bearingToWaypoint: bearing) == nil)
    #expect(ActiveLegEvaluator.velocityMadeGood(state: Self.state(cog: nil), bearingToWaypoint: bearing) == nil)
    #expect(ActiveLegEvaluator.velocityMadeGood(state: Self.state(), bearingToWaypoint: nil) == nil)
  }

  @Test("TTG comes from VMG, and is nil when the boat is not closing in")
  func timeToGo() throws {
    let range = Measurement<UnitLength>(value: 10, unit: .nauticalMiles)
    let ttg = try #require(
      ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: Measurement(value: 5, unit: .knots))
    )
    #expect(abs(ttg.converted(to: .hours).value - 2) < 0.001)

    #expect(ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: Measurement(value: 0, unit: .knots)) == nil)
    // Just under the threshold: no TTG; at the threshold: one.
    #expect(ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: Measurement(value: 0.099, unit: .knots)) == nil)
    #expect(ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: Measurement(value: 0.1, unit: .knots)) != nil)
    #expect(ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: Measurement(value: -2, unit: .knots)) == nil)
    #expect(ActiveLegEvaluator.timeToGo(range: nil, velocityMadeGood: Measurement(value: 5, unit: .knots)) == nil)
  }

  @Test("A boat at 90° to the mark makes no meaningful VMG: no TTG, instead of an astronomical one")
  func beamOnToTheMarkHasNoTimeToGo() throws {
    // COG − BRG = 90°: cos(π/2) is ~6e-17 in floating point, not 0, so VMG is a tiny positive number.
    let bearing = Measurement<UnitAngle>(value: 0, unit: .degrees)
    let beam = Self.state(cog: Measurement(value: 90, unit: .degrees))
    let vmg = try #require(ActiveLegEvaluator.velocityMadeGood(state: beam, bearingToWaypoint: bearing))
    #expect(vmg < ActiveLegEvaluator.minimumVelocityMadeGoodForTimeToGo)

    let range = Measurement<UnitLength>(value: 10, unit: .nauticalMiles)
    #expect(ActiveLegEvaluator.timeToGo(range: range, velocityMadeGood: vmg) == nil)
  }

  // MARK: - GPS Truth Table & Origin Locking

  @Test("Evaluator truth table and origin locking across .active, .degraded, .stale, .lost, and nil states")
  func metricsAndOriginTruthTable() throws {
    let origin = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.20)
    let destination = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.00)
    // Displaced north of the E-W leg -> non-zero XTE
    let current = CLLocationCoordinate2D(latitude: 46.02, longitude: -1.10)

    // 1. .active with origin -> eligible to lock origin; BTW, RNG, XTE, VMG, and TTG all non-nil
    let activeState = Self.state(coordinate: current, gps: .active)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: activeState) == current)
    let activeMetrics = ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: activeState)
    #expect(activeMetrics.bearingToWaypoint != nil)
    #expect(activeMetrics.rangeToWaypoint != nil)
    #expect(activeMetrics.velocityMadeGood != nil)
    #expect(activeMetrics.timeToGo != nil)
    let xteMeters = try #require(activeMetrics.crossTrackError?.converted(to: .meters).value)
    #expect(abs(xteMeters) > 1000.0)

    // 2. .active without origin -> BTW, RNG, VMG, TTG computed; XTE strictly nil (never dummy 0)
    let noOriginMetrics = ActiveLegEvaluator.evaluate(destination: destination, origin: nil, state: activeState)
    #expect(noOriginMetrics.bearingToWaypoint != nil)
    #expect(noOriginMetrics.rangeToWaypoint != nil)
    #expect(noOriginMetrics.crossTrackError == nil)

    // 3. .degraded -> NOT eligible to lock origin, but computes metrics (No Silent Filtering)
    let degradedState = Self.state(coordinate: current, gps: .degraded)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: degradedState) == nil)
    let degradedMetrics = ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: degradedState)
    #expect(degradedMetrics == activeMetrics)

    let degradedNoOriginMetrics = ActiveLegEvaluator.evaluate(destination: destination, origin: nil, state: degradedState)
    #expect(degradedNoOriginMetrics.bearingToWaypoint != nil)
    #expect(degradedNoOriginMetrics.rangeToWaypoint != nil)
    #expect(degradedNoOriginMetrics.crossTrackError == nil)

    // 4. .stale -> NOT eligible to lock origin, all metrics strictly nil
    let staleState = Self.state(coordinate: current, gps: .stale)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: staleState) == nil)
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: staleState) == .empty)

    // 5. .lost -> NOT eligible to lock origin, all metrics strictly nil even if cached coordinate is retained
    let lostState = Self.state(coordinate: current, gps: .lost)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: lostState) == nil)
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: lostState) == .empty)

    // 6. nil state -> NOT eligible, strictly empty
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: nil) == nil)
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: nil) == .empty)
  }

  @Test("Missing or invalid coordinates yield nil origin and safe empty/nil metrics")
  func invalidCoordinatesAreRejected() {
    let origin = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.20)
    let destination = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.00)
    let current = CLLocationCoordinate2D(latitude: 46.02, longitude: -1.10)
    let outOfBounds = CLLocationCoordinate2D(latitude: 95.0, longitude: 0.0)

    let nilCoordinateState = Self.state(coordinate: nil, gps: .active)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: nilCoordinateState) == nil)
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: nilCoordinateState) == .empty)

    let invalidCurrentState = Self.state(coordinate: kCLLocationCoordinate2DInvalid, gps: .active)
    #expect(ActiveLegEvaluator.eligibleOriginCoordinate(from: invalidCurrentState) == nil)
    #expect(ActiveLegEvaluator.evaluate(destination: destination, origin: origin, state: invalidCurrentState) == .empty)

    let validState = Self.state(coordinate: current, gps: .active)
    #expect(ActiveLegEvaluator.evaluate(destination: kCLLocationCoordinate2DInvalid, origin: origin, state: validState) == .empty)
    #expect(ActiveLegEvaluator.evaluate(destination: outOfBounds, origin: origin, state: validState) == .empty)

    let invalidOriginMetrics = ActiveLegEvaluator.evaluate(
      destination: destination,
      origin: kCLLocationCoordinate2DInvalid,
      state: validState
    )
    #expect(invalidOriginMetrics.bearingToWaypoint != nil)
    #expect(invalidOriginMetrics.rangeToWaypoint != nil)
    #expect(invalidOriginMetrics.crossTrackError == nil)
  }

  // MARK: - Geodesic Accuracy & XTE Sign

  @Test("Exact geodesic BTW, RNG, TTG, and port vs starboard XTE sign inversion")
  func exactGeodesicValuesAndPortStarboardSignInversion() throws {
    // 1° Eastbound leg along the equator: (0°N, 0°E) -> (0°N, 1°E)
    let origin = CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0)
    let destination = CLLocationCoordinate2D(latitude: 0.0, longitude: 1.0)

    // A. On-track at origin: BTW == 90.0°, RNG ≈ 60.11 NM (111,319.5 m), XTE == 0.0 m
    let atOriginMetrics = ActiveLegEvaluator.evaluate(
      destination: destination,
      origin: origin,
      state: Self.state(coordinate: origin, gps: .active)
    )
    let btwDeg = try #require(atOriginMetrics.bearingToWaypoint?.converted(to: .degrees).value)
    let rngNM = try #require(atOriginMetrics.rangeToWaypoint?.converted(to: .marineNauticalMiles).value)
    let rngMeters = try #require(atOriginMetrics.rangeToWaypoint?.converted(to: .meters).value)
    let onTrackXTE = try #require(atOriginMetrics.crossTrackError?.converted(to: .meters).value)

    #expect(abs(btwDeg - 90.0) < 0.05)
    #expect(abs(rngNM - 60.107) < 0.1)
    #expect(abs(rngMeters - 111_319.5) < 150.0)
    #expect(abs(onTrackXTE) < 0.01)
    // Heading straight at the mark at 5 kn: TTG == 111,319.5 m / 2.572 m/s ≈ 43,279 s
    let ttgSeconds = try #require(atOriginMetrics.timeToGo?.converted(to: .seconds).value)
    #expect(abs(ttgSeconds - 43_279) < 100)

    // B. Displaced 0.01° North (Port side of an 090° Eastbound leg) at midpoint (0.01°N, 0.5°E)
    let portPosition = CLLocationCoordinate2D(latitude: 0.01, longitude: 0.5)
    let portMetrics = ActiveLegEvaluator.evaluate(
      destination: destination,
      origin: origin,
      state: Self.state(coordinate: portPosition, gps: .active)
    )
    let portXTEMeters = try #require(portMetrics.crossTrackError?.converted(to: .meters).value)

    // C. Symmetrically displaced 0.01° South (Starboard side of an 090° Eastbound leg) at (-0.01°S, 0.5°E)
    let starboardPosition = CLLocationCoordinate2D(latitude: -0.01, longitude: 0.5)
    let starboardMetrics = ActiveLegEvaluator.evaluate(
      destination: destination,
      origin: origin,
      state: Self.state(coordinate: starboardPosition, gps: .active)
    )
    let starboardXTEMeters = try #require(starboardMetrics.crossTrackError?.converted(to: .meters).value)

    // 0.01° of latitude ≈ 1,105.7 m — verify magnitude, symmetry, and strict opposite signs
    #expect(abs(abs(portXTEMeters) - 1_111.9) < 15.0)
    #expect(abs(abs(starboardXTEMeters) - 1_111.9) < 15.0)
    #expect(portXTEMeters * starboardXTEMeters < 0.0, "Port and starboard XTE must have opposite signs")
    #expect(portXTEMeters < 0.0, "Port of course is negative XTE")
    #expect(starboardXTEMeters > 0.0, "Starboard of course is positive XTE")
    #expect(abs(portXTEMeters + starboardXTEMeters) < 0.1)
  }

  // MARK: - Arrival

  @Test("Only a healthy GPS can declare an arrival, and only inside the radius")
  func arrival() {
    let radius = ActiveLegEvaluator.defaultArrivalRadius
    let inside = Measurement<UnitLength>(value: 50, unit: .meters)
    let outside = Measurement<UnitLength>(value: 500, unit: .meters)

    #expect(ActiveLegEvaluator.hasArrived(range: inside, state: Self.state(), arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: outside, state: Self.state(), arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: inside, state: Self.state(gps: .degraded), arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: inside, state: Self.state(gps: .stale), arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: inside, state: Self.state(gps: .lost), arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: inside, state: nil, arrivalRadius: radius))
    #expect(!ActiveLegEvaluator.hasArrived(range: nil, state: Self.state(), arrivalRadius: radius))
  }
}

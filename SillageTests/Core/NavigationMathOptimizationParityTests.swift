//
//  NavigationMathOptimizationParityTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
import Clocks
@testable import Sillage

@Suite("Geodesic, Kinematics & Magnetism Parity")
struct NavigationMathOptimizationParityTests {

  // MARK: - NavigationMath Exact Parity & Guards

  @Test("circularPolygon hoisted trig matches 64 individual greatCircleCoordinate calls within 1e-13°")
  func circularPolygonMatchesGreatCircleReference() throws {
    let centers: [CLLocationCoordinate2D] = [
      CLLocationCoordinate2D(latitude: 46.1472, longitude: -1.1684), // La Rochelle
      CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),         // Equator
      CLLocationCoordinate2D(latitude: -54.8019, longitude: -68.3030), // Ushuaia
      CLLocationCoordinate2D(latitude: 78.2232, longitude: 15.6267), // Svalbard
      CLLocationCoordinate2D(latitude: -16.8000, longitude: 179.9990) // Anti-meridian
    ]
    let radii: [Measurement<UnitLength>] = [
      Measurement(value: 35.0, unit: .meters),
      Measurement(value: 0.25, unit: .nauticalMiles)
    ]

    for center in centers {
      for radius in radii {
        let polygon = try #require(center.circularPolygon(radius: radius))
        #expect(polygon.count == 65)
        #expect(polygon.first == polygon.last)

        let step = 360.0 / 64.0
        for index in 0..<64 {
          let bearing = Measurement<UnitAngle>(value: Double(index) * step, unit: .degrees)
          let expected = try #require(center.greatCircleCoordinate(atDistance: radius, bearing: bearing))
          let actual = polygon[index]
          #expect(abs(actual.latitude - expected.latitude) < 1e-13)
          #expect(abs(actual.longitude - expected.longitude) < 1e-13)
        }
      }
    }

    // Near-pole clamping prevents floating-point overshoot > 1.0 in `asin` from dropping vertices
    let northPole = CLLocationCoordinate2D(latitude: 90.0, longitude: 0.0)
    let polarRing = try #require(northPole.circularPolygon(radius: Measurement(value: 100.0, unit: .meters)))
    #expect(polarRing.count == 65)
    #expect(polarRing.allSatisfy { $0.latitude.isFinite && $0.longitude.isFinite })

    let zeroDistanceAtPole = try #require(
      northPole.greatCircleCoordinate(
        atDistance: Measurement(value: 0.0, unit: .meters),
        bearing: Measurement(value: 0.0, unit: .degrees)
      )
    )
    #expect(abs(zeroDistanceAtPole.latitude - 90.0) < 1e-12)

    // Non-finite center keeps safe empty-ring behavior
    let nanCenter = CLLocationCoordinate2D(latitude: .nan, longitude: -1.0)
    #expect(nanCenter.circularPolygon(radius: Measurement(value: 50.0, unit: .meters)) == [])
  }

  @Test("crossTrackError with precomputed legBearing matches origin-to-destination overload")
  func crossTrackErrorPrecomputedBearingMatchesDirect() throws {
    let cases: [(origin: CLLocationCoordinate2D, dest: CLLocationCoordinate2D, pos: CLLocationCoordinate2D)] = [
      (
        CLLocationCoordinate2D(latitude: 46.1472, longitude: -1.1684),
        CLLocationCoordinate2D(latitude: 46.7258, longitude: -2.3489),
        CLLocationCoordinate2D(latitude: 46.4500, longitude: -1.7200)
      ),
      (
        CLLocationCoordinate2D(latitude: -16.8000, longitude: 179.5000),
        CLLocationCoordinate2D(latitude: -16.8500, longitude: -179.5000),
        CLLocationCoordinate2D(latitude: -16.8100, longitude: 179.9500)
      )
    ]

    for entry in cases {
      let bearing = try #require(entry.origin.greatCircleBearing(to: entry.dest))
      let direct = try #require(entry.pos.crossTrackError(from: entry.origin, to: entry.dest))
      let cached = try #require(entry.pos.crossTrackError(from: entry.origin, legBearing: bearing))
      #expect(abs(direct.converted(to: .meters).value - cached.converted(to: .meters).value) < 1e-15)
    }
  }

  // MARK: - PositionBasedVelocityCalculator Anti-Meridian & Non-Finite Guards

  #if DEBUG
  @Test("PositionBasedVelocityCalculator wraps longitude across ±180° and rejects invalid or huge coordinates")
  func velocityCalculatorAntiMeridianAndNonFinite() async throws {
    let calculator = PositionBasedVelocityCalculator()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let accuracy = Measurement<UnitLength>(value: 1.0, unit: .meters)

    // Non-finite and out-of-range coordinates (including huge finite floats) return nil without hanging or polluting history
    let invalidCoordinates: [CLLocationCoordinate2D] = [
      CLLocationCoordinate2D(latitude: 0.0, longitude: .infinity),
      CLLocationCoordinate2D(latitude: 0.0, longitude: 1e20),
      CLLocationCoordinate2D(latitude: 95.0, longitude: 0.0)
    ]
    for (offset, coord) in invalidCoordinates.enumerated() {
      let estimate = await calculator.calculate(
        coordinate: coord,
        horizontalAccuracy: accuracy,
        timestamp: t0.addingTimeInterval(Double(offset) * 0.1),
        noiseMultiplier: 1.0
      )
      #expect(estimate.speedOverGround == nil)
      #expect(estimate.courseOverGround == nil)
    }

    // Eastbound crossing from +179.9999°E to -179.9999°W along the equator (~22.24 m East in 2 s -> ~11.12 m/s, COG ~90°)
    _ = await calculator.calculate(
      coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 179.9999),
      horizontalAccuracy: accuracy,
      timestamp: t0.addingTimeInterval(1.0),
      noiseMultiplier: 1.0
    )
    let eastbound = await calculator.calculate(
      coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: -179.9999),
      horizontalAccuracy: accuracy,
      timestamp: t0.addingTimeInterval(3.0),
      noiseMultiplier: 1.0
    )
    let eastSOG = try #require(eastbound.speedOverGround?.converted(to: .metersPerSecond).value)
    let eastCOG = try #require(eastbound.courseOverGround?.converted(to: .degrees).value)
    #expect(abs(eastSOG - 11.12) < 0.2)
    #expect(abs(eastCOG - 90.0) < 0.5)

    // Westbound crossing from -179.9999°W to +179.9999°E (~22.24 m West in 2 s -> ~11.12 m/s, COG ~270°)
    await calculator.reset()
    _ = await calculator.calculate(
      coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: -179.9999),
      horizontalAccuracy: accuracy,
      timestamp: t0.addingTimeInterval(10.0),
      noiseMultiplier: 1.0
    )
    let westbound = await calculator.calculate(
      coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 179.9999),
      horizontalAccuracy: accuracy,
      timestamp: t0.addingTimeInterval(12.0),
      noiseMultiplier: 1.0
    )
    let westSOG = try #require(westbound.speedOverGround?.converted(to: .metersPerSecond).value)
    let westCOG = try #require(westbound.courseOverGround?.converted(to: .degrees).value)
    #expect(abs(westSOG - 11.12) < 0.2)
    #expect(abs(westCOG - 270.0) < 0.5)
  }
  #endif

  // MARK: - HeadingVectorPredictor Hoisted Rhumb Parity

  @Test("HeadingVectorPredictor hoisted rhumb projection matches per-tick rhumbCoordinate exactly")
  func headingVectorPredictorMatchesDirectRhumbProjection() throws {
    let start = CLLocationCoordinate2D(latitude: 46.1472, longitude: -1.1684)
    let sog = Measurement<UnitSpeed>(value: 6.5, unit: .knots).converted(to: .metersPerSecond)
    let cog = Measurement<UnitAngle>(value: 237.4, unit: .degrees)

    // Short horizon (<= 3600s: 10m intervals, 30m major) and multi-hour horizons (> 3600s: 30m intervals, 60m major)
    for horizon in [3600.0, 21600.0, 43200.0] {
      let result = try #require(
        HeadingVectorPredictor.predict(
          startCoordinate: start,
          sog: sog,
          cog: cog,
          timeHorizonSeconds: horizon,
          generateTicks: true
        )
      )
      let speedMps = sog.value
      let expectedEnd = try #require(
        start.rhumbCoordinate(
          atDistance: Measurement(value: speedMps * horizon, unit: .meters),
          bearing: cog
        )
      )
      #expect(result.lineCoordinates.count == 2)
      #expect(result.lineCoordinates[0] == start)
      #expect(abs(result.lineCoordinates[1].latitude - expectedEnd.latitude) < 1e-15)
      #expect(abs(result.lineCoordinates[1].longitude - expectedEnd.longitude) < 1e-15)

      let interval: Double = horizon <= 3600 ? 600 : 1800
      let majorInterval: Double = horizon <= 3600 ? 1800 : 3600
      var expectedMajor: [CLLocationCoordinate2D] = []
      var expectedMinor: [CLLocationCoordinate2D] = []
      var t = interval
      while t < horizon {
        let coord = try #require(
          start.rhumbCoordinate(
            atDistance: Measurement(value: speedMps * t, unit: .meters),
            bearing: cog
          )
        )
        if t.truncatingRemainder(dividingBy: majorInterval) == 0 {
          expectedMajor.append(coord)
        } else {
          expectedMinor.append(coord)
        }
        t += interval
      }
      expectedMajor.append(expectedEnd)

      #expect(result.majorTickCoordinates.count == expectedMajor.count)
      #expect(result.minorTickCoordinates.count == expectedMinor.count)
      for (actual, expected) in zip(result.majorTickCoordinates, expectedMajor) {
        #expect(abs(actual.latitude - expected.latitude) < 1e-15)
        #expect(abs(actual.longitude - expected.longitude) < 1e-15)
      }
      for (actual, expected) in zip(result.minorTickCoordinates, expectedMinor) {
        #expect(abs(actual.latitude - expected.latitude) < 1e-15)
        #expect(abs(actual.longitude - expected.longitude) < 1e-15)
      }
    }

    // Threshold check below 0.5 kn returns nil in both m/s and knots
    let slowMps = Measurement<UnitSpeed>(value: 0.49, unit: .knots).converted(to: .metersPerSecond)
    #expect(HeadingVectorPredictor.predict(
      startCoordinate: start,
      sog: slowMps,
      cog: cog,
      timeHorizonSeconds: 3600,
      generateTicks: true
    ) == nil)
  }

  // MARK: - Precomputed Thresholds, ActiveRoute O(1) Resolution & Unified Degrees COG

  @Test("ActiveLegEvaluator thresholds are precomputed in base units and internal overload respects nil bearing")
  func activeLegEvaluatorPrecomputedBaseUnitsAndInternalOverload() {
    #expect(ActiveLegEvaluator.defaultArrivalRadius.unit == .meters)
    #expect(abs(ActiveLegEvaluator.defaultArrivalRadius.converted(to: .nauticalMiles).value - 0.1) < 1e-15)
    #expect(ActiveLegEvaluator.minimumVelocityMadeGoodForTimeToGo.unit == .metersPerSecond)
    #expect(abs(ActiveLegEvaluator.minimumVelocityMadeGoodForTimeToGo.converted(to: .knots).value - 0.1) < 1e-15)

    // When `precomputedOriginToDestinationBearing` is explicitly `nil` (e.g. origin == destination),
    // the internal overload must return `nil` XTE without falling back to recomputing.
    let origin = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.2)
    let destination = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0)
    let current = CLLocationCoordinate2D(latitude: 46.02, longitude: -1.1)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let state = InstrumentState(
      coordinate: current,
      horizontalAccuracy: Measurement(value: 3.0, unit: .meters),
      smoothedSOG: Measurement(value: 2.5, unit: .metersPerSecond),
      smoothedCOG: Measurement(value: 90.0, unit: .degrees),
      courseState: .active,
      gpsState: .active,
      sensorTimestamp: now,
      systemDate: now
    )
    let metricsWithNilBearing = ActiveLegEvaluator.evaluate(
      destination: destination,
      origin: origin,
      precomputedOriginToDestinationBearing: nil,
      state: state
    )
    #expect(metricsWithNilBearing.crossTrackError == nil)
    #expect(metricsWithNilBearing.bearingToWaypoint != nil)
    #expect(metricsWithNilBearing.rangeToWaypoint != nil)
  }

  @Test("ActiveRoute.resolvedLegEndpoints matches resolved(in:) in O(1) across forward and backward legs")
  func activeRouteResolvedLegEndpointsParity() throws {
    let p0 = RoutePoint(name: "A", coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.4))
    let p1 = RoutePoint(name: "B", coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: -1.3))
    let p2 = RoutePoint(name: "C", coordinate: CLLocationCoordinate2D(latitude: 46.2, longitude: -1.2))
    let route = Route(id: "r-1", name: "Test", points: [p0, p1, p2], createdAt: Date())
    let boatOrigin = CLLocationCoordinate2D(latitude: 45.95, longitude: -1.45)

    for direction in RouteDirection.allCases {
      for targetIndex in -1...3 {
        for origin in [ActiveRouteLegOrigin.plannedPreviousPoint, .boat(nil), .boat(boatOrigin)] {
          let progress = ActiveRoute(
            routeID: route.id,
            direction: direction,
            targetIndex: targetIndex,
            origin: origin,
            activatedAt: Date()
          )
          let full = progress.resolved(in: route)
          let fast = progress.resolvedLegEndpoints(in: route)
          if let full {
            let endpoints = try #require(fast)
            #expect(endpoints.target == full.target)
            #expect(endpoints.originCoordinate == full.originCoordinate)
          } else {
            #expect(fast == nil)
          }
        }
      }
    }
  }

  @Test("ActiveNavigationService refreshes cached leg bearing on route transitions and Go To switches")
  @MainActor
  func activeNavigationServiceCacheFreshnessAndInvalidation() async throws {
    let db = try DatabaseManager.inMemory()
    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    defer { routeService.stop() }

    let waypointService = WaypointService(databaseManager: db)
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    let linkedWpt = Waypoint(
      id: "wpt-linked",
      name: "Mark 2",
      coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 1.0)
    )
    try await waypointService.saveWaypoint(linkedWpt)
    let secondGoToWpt = Waypoint(
      id: "wpt-second",
      name: "Mark 3",
      coordinate: CLLocationCoordinate2D(latitude: -0.02, longitude: 1.0)
    )
    try await waypointService.saveWaypoint(secondGoToWpt)

    let route = try await routeService.createRoute(
      name: "Equatorial",
      points: [
        RoutePoint(name: "Start", coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0)),
        RoutePoint(linkedTo: linkedWpt),
        RoutePoint(name: "End", coordinate: CLLocationCoordinate2D(latitude: 0.0, longitude: 2.0))
      ]
    )

    let (stream, continuation) = AsyncStream.makeStream(of: InstrumentState.self)
    var currentState: InstrumentState?
    let navService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { currentState },
      observeInstrumentState: { stream }
    )
    await navService.start()
    defer {
      continuation.finish()
      navService.stop()
    }

    func emitPosition(_ coord: CLLocationCoordinate2D) {
      let state = InstrumentState(
        coordinate: coord,
        horizontalAccuracy: Measurement(value: 3.0, unit: .meters),
        smoothedSOG: Measurement(value: 2.5, unit: .metersPerSecond),
        smoothedCOG: Measurement(value: 90.0, unit: .degrees),
        courseState: .active,
        gpsState: .active,
        sensorTimestamp: baseDate,
        systemDate: baseDate
      )
      currentState = state
      continuation.yield(state)
    }

    // 1. Start route at index 1 with no fix yet, then lock boat origin on first fix (0.0, 0.0)
    try await navService.startRoute(routeID: route.id, direction: .forward, startIndex: 1)
    emitPosition(CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0))
    try await waitUntil { navService.activeRoute?.origin == .boat(CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0)) }

    // 2. Move north of E-W leg -> negative XTE (~ -1,111 m)
    let boatPos = CLLocationCoordinate2D(latitude: 0.01, longitude: 0.5)
    emitPosition(boatPos)
    try await waitUntil { (navService.crossTrackError?.converted(to: .meters).value ?? 0) < -500 }
    let initialXTE = try #require(navService.crossTrackError?.converted(to: .meters).value)
    #expect(initialXTE < -1_000)

    // 3. Moving a linked waypoint while the route is active is rejected (SAFETY_INVARIANTS.md §4).
    //    After stopping, moving it north to (0.02, 1.0) and restarting the route must refresh O(1) endpoints + cache.
    let movedWpt = Waypoint(
      id: linkedWpt.id,
      name: linkedWpt.name,
      coordinate: CLLocationCoordinate2D(latitude: 0.02, longitude: 1.0)
    )
    await #expect(throws: WaypointError.linkedToActiveRoute) {
      try await waypointService.saveWaypoint(movedWpt)
    }
    try await navService.stopRoute()
    try await waypointService.saveWaypoint(movedWpt)
    try await waitUntil {
      routeService.route(id: route.id)?.points[1].coordinate == movedWpt.coordinate
    }
    emitPosition(CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0))
    try await navService.startRoute(routeID: route.id, direction: .forward, startIndex: 1)
    emitPosition(boatPos)
    // Boat at (0.01, 0.5) now lies right on the leg (0.0, 0.0) -> (0.02, 1.0) -> XTE collapses near 0 m!
    try await waitUntil { abs(navService.crossTrackError?.converted(to: .meters).value ?? 9_999) < 25 }

    // 4. Route transitions (`nextWaypoint`, `reverse`, `directTo`) invalidate and match direct evaluator
    #expect(navService.nextWaypoint())
    let directEvalNext = ActiveLegEvaluator.evaluate(
      destination: CLLocationCoordinate2D(latitude: 0.0, longitude: 2.0),
      origin: movedWpt.coordinate,
      state: currentState
    )
    #expect(navService.metrics == directEvalNext)

    #expect(navService.reverse())
    let reversedPos = CLLocationCoordinate2D(latitude: 0.01, longitude: 1.5)
    emitPosition(reversedPos)
    let reversedResolved = try #require(navService.resolvedRoute)
    let directEvalReverse = ActiveLegEvaluator.evaluate(
      destination: reversedResolved.target.coordinate,
      origin: reversedResolved.originCoordinate,
      state: currentState
    )
    try await waitUntil { navService.metrics == directEvalReverse }

    #expect(navService.directTo(index: 2))
    let directToPos = CLLocationCoordinate2D(latitude: 0.02, longitude: 0.5)
    emitPosition(directToPos)
    let directToResolved = try #require(navService.resolvedRoute)
    let directEvalDirectTo = ActiveLegEvaluator.evaluate(
      destination: directToResolved.target.coordinate,
      origin: directToResolved.originCoordinate,
      state: currentState
    )
    try await waitUntil { navService.metrics == directEvalDirectTo }

    // 5. Switch to Go To: moving the active target is rejected, and replacing with another waypoint refreshes XTE.
    try await navService.setDestination(waypointID: linkedWpt.id, replacingActiveNavigation: true)
    emitPosition(CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0))
    try await waitUntil { navService.goToWaypointID == linkedWpt.id && (navService.rangeToWaypoint?.converted(to: .meters).value ?? 0) > 100_000 }

    let shiftedGoTo = Waypoint(
      id: linkedWpt.id,
      name: linkedWpt.name,
      coordinate: CLLocationCoordinate2D(latitude: -0.02, longitude: 1.0)
    )
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.saveWaypoint(shiftedGoTo)
    }

    try await navService.setDestination(waypointID: secondGoToWpt.id, replacingActiveNavigation: true)
    try await waitUntil { navService.activeLeg?.waypoint.coordinate == secondGoToWpt.coordinate }
    emitPosition(CLLocationCoordinate2D(latitude: 0.01, longitude: 0.5))
    let directEvalGoTo = ActiveLegEvaluator.evaluate(
      destination: secondGoToWpt.coordinate,
      origin: navService.activeLeg?.originCoordinate,
      state: currentState
    )
    try await waitUntil { navService.metrics == directEvalGoTo }

    await navService.flushPersistence()
  }

  @Test("InstrumentDampingService emits smoothedCOG strictly in .degrees with or without damping")
  @MainActor
  func instrumentDampingServiceUnifiesSmoothedCOGInDegrees() async throws {
    let positioning = MockPositioningService()
    let clock = TestClock()
    let service = InstrumentDampingService(
      positioningService: positioning,
      clock: clock,
      dateProvider: { Date(timeIntervalSince1970: 1_700_000_000) }
    )
    service.start()
    defer { service.stop() }
    try await waitUntil { positioning.isSubscribed }

    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    // 1. With damping active: smoothedCOG is normalized in `.degrees`
    positioning.yieldLocation(.active(NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      horizontalAccuracy: Measurement(value: 3.0, unit: .meters),
      courseOverGround: Measurement(value: 350.0, unit: .degrees),
      courseOverGroundAccuracy: Measurement(value: 2.0, unit: .degrees),
      speedOverGround: Measurement(value: 3.0, unit: .metersPerSecond),
      speedOverGroundAccuracy: Measurement(value: 0.2, unit: .metersPerSecond),
      timestamp: baseDate
    )))
    try await waitUntil { service.state?.smoothedCOG != nil }
    let dampedCOG = try #require(service.state?.smoothedCOG)
    #expect(dampedCOG.unit == .degrees)
    #expect(abs(dampedCOG.value - 350.0) < 1e-9)

    // 2. With damping disabled and incoming fix in `.radians`: still normalized to `.degrees`
    service.cogDampingDuration = 0
    await clock.advance(by: .seconds(2))
    let rawRadians = Measurement(value: 90.0, unit: UnitAngle.degrees).converted(to: .radians)
    positioning.yieldLocation(.active(NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.14),
      horizontalAccuracy: Measurement(value: 3.0, unit: .meters),
      courseOverGround: rawRadians,
      courseOverGroundAccuracy: Measurement(value: 2.0, unit: .degrees),
      speedOverGround: Measurement(value: 3.0, unit: .metersPerSecond),
      speedOverGroundAccuracy: Measurement(value: 0.2, unit: .metersPerSecond),
      timestamp: baseDate
    )))
    try await waitUntil { abs((service.state?.smoothedCOG?.value ?? 0) - 90.0) < 1e-6 }
    let undampedCOG = try #require(service.state?.smoothedCOG)
    #expect(undampedCOG.unit == .degrees)
    #expect(abs(undampedCOG.value - 90.0) < 1e-9)
  }

  // MARK: - WorldMagneticModel Exact Parity

  @Test("WorldMagneticModel precomputed Schmidt table and trig hoist match naive reference within 1e-12°")
  func worldMagneticModelMatchesUnoptimizedReference() throws {
    let wmmURL = try #require(Self.locateWMMFile())
    let content = try String(contentsOf: wmmURL, encoding: .utf8)
    let model = try WorldMagneticModel.parse(content: content)

    // Parse coefficients independently to run an unoptimized reference implementation
    let ref = try NaiveWMMReference(content: content)

    let testPoints: [(lat: Double, lon: Double, alt: Double, year: Double)] = [
      (46.1472, -1.1684, 0.0, 2026.5),       // La Rochelle
      (43.0, 93.0, 65_000.0, 2025.0),        // NOAA WMM-2025 benchmark
      (0.0, 0.0, 0.0, 2025.0),               // Equator / Prime Meridian
      (-54.8019, -68.3030, 0.0, 2027.25),    // Ushuaia
      (78.2232, 15.6267, 100.0, 2028.0),     // Svalbard (high latitude)
      (-16.8, 179.9, 0.0, 2026.0),           // Pacific anti-meridian
      (89.99, -120.0, 0.0, 2026.0)           // Near North Pole
    ]

    for pt in testPoints {
      let optimized = try #require(
        model.calculateDeclination(
          latitudeDegrees: pt.lat,
          longitudeDegrees: pt.lon,
          altitudeMeters: pt.alt,
          decimalYear: pt.year
        )
      )
      let reference = try #require(
        ref.calculateDeclination(
          latitudeDegrees: pt.lat,
          longitudeDegrees: pt.lon,
          altitudeMeters: pt.alt,
          decimalYear: pt.year
        )
      )
      #expect(abs(optimized - reference) < 1e-12)
    }
  }

  // MARK: - Shared MagneticDeclinationService Injection

  @Test("AppEnvironment injects the same shared MagneticDeclinationService into ChartViewModel and AppViewModel")
  @MainActor
  func appEnvironmentSharesSingleMagneticDeclinationService() async throws {
    // Build a synthetic dipole model whose declination differs noticeably from real WMM.COF at La Rochelle
    let syntheticContent = """
        2025.0            TEST-WMM        01/01/2025
      1   0   -20000.0       0.0       0.0       0.0
      1   1    15000.0   15000.0       0.0       0.0
    99999999999999999999999999999999999999999999999999
    """
    let syntheticModel = try WorldMagneticModel.parse(content: syntheticContent)
    let sharedService = MagneticDeclinationService(model: syntheticModel)
    let coord = CLLocationCoordinate2D(latitude: 46.1472, longitude: -1.1684)
    let expectedDeclination = try #require(await sharedService.calculateDeclination(for: coord))

    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let prefs = MockPreferencesService()
    let appVM = AppViewModel(
      preferencesService: prefs,
      magneticDeclinationService: sharedService
    )
    let draftVM = appVM.prepareWaypointDraftViewModel(
      for: CoordinateWrapper(coordinate: coord, defaultName: "Test"),
      waypointService: waypointService
    )
    await draftVM.loadPointInformation()
    let draftDeclination = try #require(draftVM.magneticDeclination)
    #expect(abs(draftDeclination.converted(to: .degrees).value - expectedDeclination.converted(to: .degrees).value) < 0.05)

    // Verify ChartViewModel passes the injected service into calloutViewModel
    let positioning = MockPositioningService()
    let damping = InstrumentDampingService(positioningService: positioning)
    let chartCatalog = ChartCatalogService(
      preferencesService: prefs,
      configuration: AppConfiguration(geoGarageClientID: "test_client_id")
    )
    let anchorService = AnchorService(
      positioningService: positioning,
      preferencesService: prefs,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: DefaultBackgroundMonitoringService(positioningService: positioning),
      stateStore: MockAnchorStateStore()
    )
    let routeService = RouteService(databaseManager: db)
    let activeNav = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: damping
    )
    let chartVM = ChartViewModel(
      instrumentDampingService: damping,
      preferencesService: prefs,
      chartCatalogService: chartCatalog,
      anchorService: anchorService,
      waypointService: waypointService,
      activeNavigationService: activeNav,
      magneticDeclinationService: sharedService
    )
    chartVM.calloutViewModel.startAimingPreview(at: coord)
    chartVM.calloutViewModel.isPointInfoPresented = true
    chartVM.calloutViewModel.fetchPointInformation(immediate: true)
    try await waitUntil { chartVM.calloutViewModel.magneticDeclination != nil }
    let calloutDeclination = try #require(chartVM.calloutViewModel.magneticDeclination)
    #expect(abs(calloutDeclination.converted(to: .degrees).value - expectedDeclination.converted(to: .degrees).value) < 0.05)

    // Verify AppEnvironment retains the single shared instance from Overrides
    var overrides = AppEnvironment.Overrides()
    overrides.magneticDeclinationService = sharedService
    let appEnvironment = AppEnvironment(overrides: overrides)
    #expect(appEnvironment.magneticDeclinationService === sharedService)
  }

  // MARK: - Helpers

  private static func locateWMMFile() -> URL? {
    if let url = Bundle.main.url(forResource: "WMM", withExtension: "COF") {
      return url
    }
    let sourcePath = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // Core
      .deletingLastPathComponent() // SillageTests
      .deletingLastPathComponent() // repo root
      .appendingPathComponent("Sillage/Resources/WMM.COF")
    return FileManager.default.fileExists(atPath: sourcePath.path) ? sourcePath : nil
  }

  /// Independent naive WMM implementation mirroring the pre-optimization algorithm for exact parity verification.
  private struct NaiveWMMReference {
    let epoch: Double
    let g: [Double]
    let h: [Double]
    let dg: [Double]
    let dh: [Double]

    init(content: String) throws {
      let lines = content.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      guard let header = lines.first,
            let epoch = Double(header.split(whereSeparator: { $0.isWhitespace })[0]) else {
        throw WorldMagneticModel.ParseError.invalidHeader
      }
      self.epoch = epoch
      let total = 13 * 14 / 2
      var g = [Double](repeating: 0, count: total)
      var h = [Double](repeating: 0, count: total)
      var dg = [Double](repeating: 0, count: total)
      var dh = [Double](repeating: 0, count: total)
      for line in lines.dropFirst() {
        if line.hasPrefix("9999") { break }
        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 6,
              let n = Int(tokens[0]), let m = Int(tokens[1]),
              let gv = Double(tokens[2]), let hv = Double(tokens[3]),
              let dgv = Double(tokens[4]), let dhv = Double(tokens[5]),
              n >= 1, n <= 12, m >= 0, m <= n else { continue }
        let idx = n * (n + 1) / 2 + m
        g[idx] = gv
        h[idx] = hv
        dg[idx] = dgv
        dh[idx] = dhv
      }
      self.g = g
      self.h = h
      self.dg = dg
      self.dh = dh
    }

    func calculateDeclination(
      latitudeDegrees: Double,
      longitudeDegrees: Double,
      altitudeMeters: Double,
      decimalYear: Double
    ) -> Double? {
      let a = 6378.137
      let fla = 1.0 / 298.257223563
      let epssq = fla * (2.0 - fla)
      let re = 6371.2

      let phiRad = Measurement(value: latitudeDegrees, unit: UnitAngle.degrees).converted(to: .radians).value
      let cosLat = cos(phiRad)
      let sinLat = sin(phiRad)
      let altKm = Measurement(value: altitudeMeters, unit: UnitLength.meters).converted(to: .kilometers).value

      let rc = a / sqrt(1.0 - epssq * sinLat * sinLat)
      let xp = (rc + altKm) * cosLat
      let zp = (rc * (1.0 - epssq) + altKm) * sinLat
      let r = sqrt(xp * xp + zp * zp)
      guard r > 0 else { return nil }

      let sinPhig = zp / r
      let phigRad = asin(max(-1.0, min(1.0, sinPhig)))
      let dt = decimalYear - epoch

      let numTerms = 13 * 14 / 2
      var pcup = [Double](repeating: 0, count: numTerms)
      var dpcup = [Double](repeating: 0, count: numTerms)
      var schmidt = [Double](repeating: 0, count: numTerms)
      pcup[0] = 1.0
      let z = sqrt(max(0.0, (1.0 - sinPhig) * (1.0 + sinPhig)))
      for n in 1...12 {
        for m in 0...n {
          let idx = n * (n + 1) / 2 + m
          if n == m {
            let prev = (n - 1) * n / 2 + m - 1
            pcup[idx] = z * pcup[prev]
            dpcup[idx] = z * dpcup[prev] + sinPhig * pcup[prev]
          } else if n == 1 && m == 0 {
            let prev = (n - 1) * n / 2 + m
            pcup[idx] = sinPhig * pcup[prev]
            dpcup[idx] = sinPhig * dpcup[prev] - z * pcup[prev]
          } else {
            let idx1 = (n - 2) * (n - 1) / 2 + m
            let idx2 = (n - 1) * n / 2 + m
            if m > n - 2 {
              pcup[idx] = sinPhig * pcup[idx2]
              dpcup[idx] = sinPhig * dpcup[idx2] - z * pcup[idx2]
            } else {
              let k = Double((n - 1) * (n - 1) - m * m) / Double((2 * n - 1) * (2 * n - 3))
              pcup[idx] = sinPhig * pcup[idx2] - k * pcup[idx1]
              dpcup[idx] = sinPhig * dpcup[idx2] - z * pcup[idx2] - k * dpcup[idx1]
            }
          }
        }
      }
      schmidt[0] = 1.0
      for n in 1...12 {
        let idx = n * (n + 1) / 2
        schmidt[idx] = schmidt[(n - 1) * n / 2] * Double(2 * n - 1) / Double(n)
        for m in 1...n {
          let i = idx + m
          schmidt[i] = schmidt[i - 1] * sqrt(Double((n - m + 1) * (m == 1 ? 2 : 1)) / Double(n + m))
        }
      }
      for n in 1...12 {
        for m in 0...n {
          let idx = n * (n + 1) / 2 + m
          pcup[idx] *= schmidt[idx]
          dpcup[idx] = -dpcup[idx] * schmidt[idx]
        }
      }

      var relRadiusPower = [Double](repeating: 0, count: 13)
      let ratio = re / r
      relRadiusPower[0] = ratio * ratio
      for n in 1...12 { relRadiusPower[n] = relRadiusPower[n - 1] * ratio }

      let lonRad = Measurement(value: longitudeDegrees, unit: UnitAngle.degrees).converted(to: .radians).value
      var bxSph = 0.0
      var bySph = 0.0
      var bzSph = 0.0
      for n in 1...12 {
        for m in 0...n {
          let idx = n * (n + 1) / 2 + m
          let gnm = g[idx] + dt * dg[idx]
          let hnm = h[idx] + dt * dh[idx]
          let c = cos(Double(m) * lonRad)
          let s = sin(Double(m) * lonRad)
          bzSph -= relRadiusPower[n] * (gnm * c + hnm * s) * Double(n + 1) * pcup[idx]
          bySph += relRadiusPower[n] * (gnm * s - hnm * c) * Double(m) * pcup[idx]
          bxSph -= relRadiusPower[n] * (gnm * c + hnm * s) * dpcup[idx]
        }
      }
      let cosPhig = cos(phigRad)
      if abs(cosPhig) > 1e-10 { bySph /= cosPhig }
      let psi = phigRad - phiRad
      let bx = bxSph * cos(psi) - bzSph * sin(psi)
      return Measurement(value: atan2(bySph, bx), unit: UnitAngle.radians).converted(to: .degrees).value
    }
  }
}

//
//  TelemetryItemFactoryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
private final class FactoryMockBatteryService: DeviceBatteryServiceProtocol {
  var batteryLevel: Float?
  var batteryState: DeviceBatteryState

  init(batteryLevel: Float?, batteryState: DeviceBatteryState) {
    self.batteryLevel = batteryLevel
    self.batteryState = batteryState
  }
}

@MainActor
@Suite("Telemetry Item Factory & Equality Tests")
struct TelemetryItemFactoryTests {

  @Test("MarineTelemetryItem Equatable distinguishes values, placeholders, displayValues, and steer directions")
  func marineTelemetryItemEquatable() {
    let display = TelemetryDisplayValue(segments: [.init(text: "6.4", isUnit: false), .init(text: "kts", isUnit: true)])
    let a = MarineTelemetryItem(
      id: "sog",
      label: "SOG",
      value: "6.4 kts",
      isPlaceholder: false,
      displayValue: display
    )
    let b = MarineTelemetryItem(
      id: "sog",
      label: "SOG",
      value: "6.4 kts",
      isPlaceholder: false,
      displayValue: display
    )
    let differentValue = MarineTelemetryItem(
      id: "sog",
      label: "SOG",
      value: "6.5 kts",
      isPlaceholder: false,
      displayValue: TelemetryDisplayValue(segments: [.init(text: "6.5", isUnit: false), .init(text: "kts", isUnit: true)])
    )
    let xtePort = MarineTelemetryItem(
      id: "xte",
      label: "XTE",
      value: "◀ 0.05 NM",
      isPlaceholder: false,
      showsSteerDirection: true,
      steerDirection: .port
    )
    let xteStarboard = MarineTelemetryItem(
      id: "xte",
      label: "XTE",
      value: "▶ 0.05 NM",
      isPlaceholder: false,
      showsSteerDirection: true,
      steerDirection: .starboard
    )

    #expect(a == b)
    #expect(a != differentValue)
    #expect(xtePort != xteStarboard)
  }

  @Test("SecondaryTelemetryViewModel exposes batteryItem matching items array directly")
  func secondaryTelemetryBatteryItemMatchesItems() {
    let charged = SecondaryTelemetryViewModel(
      batteryService: FactoryMockBatteryService(batteryLevel: 0.72, batteryState: .unplugged)
    )
    #expect(charged.batteryItem.id == "BATTERY")
    #expect(charged.batteryItem.value == "72%")
    #expect(!charged.batteryItem.isPlaceholder)
    #expect(charged.batteryItem == charged.items.first)

    let unknown = SecondaryTelemetryViewModel(
      batteryService: FactoryMockBatteryService(batteryLevel: 0.72, batteryState: .unknown)
    )
    #expect(unknown.batteryItem.value == "---")
    #expect(unknown.batteryItem.isPlaceholder)
    #expect(unknown.batteryItem == unknown.items.first)
  }

  @Test("TelemetryItemFactory derives battery item directly from SecondaryTelemetryViewModel")
  func factoryBatteryItem() {
    let secondary = SecondaryTelemetryViewModel(
      batteryService: FactoryMockBatteryService(batteryLevel: 0.85, batteryState: .charging)
    )
    let factory = TelemetryItemFactory(
      instrumentDampingService: nil,
      activeNavigationService: nil,
      secondaryViewModel: secondary,
      locale: Locale(identifier: "en_US")
    )

    let item = factory.item(for: .battery)
    #expect(item.id == TelemetryMetric.battery.id)
    #expect(item.value == "85%")
    #expect(!item.isPlaceholder)
  }

  @Test("TelemetryItemFactory single-pass formatting preserves SOG, COG, RNG, XTE, TTG, and WPT text parity")
  func factorySinglePassFormattingParity() async throws {
    let positioning = MockPositioningService()
    let dampingService = InstrumentDampingService(positioningService: positioning)
    dampingService.start()
    defer { dampingService.stop() }

    let db = try DatabaseManager.inMemory()
    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    defer { routeService.stop() }

    let route = try await routeService.createRoute(
      name: "Parity Route",
      points: [
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20))
      ]
    )

    let activeNav = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: dampingService
    )
    await activeNav.start()
    defer { activeNav.stop() }

    // Start on leg 1->2 (`startIndex: 1`) so XTE is defined relative to the route leg and COG 315° gives positive VMG for TTG.
    try await activeNav.startRoute(routeID: route.id, direction: .forward, startIndex: 1)

    // Emit a valid fix slightly starboard of leg 1->2 heading NW toward point 2 so SOG, COG, BTW, RNG, XTE, and TTG all populate.
    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 46.16, longitude: -1.14),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 315.0, unit: .degrees),
      courseOverGroundAccuracy: Measurement(value: 5.0, unit: .degrees),
      speedOverGround: Measurement(value: 6.4, unit: .marineKnots),
      speedOverGroundAccuracy: Measurement(value: 0.2, unit: .metersPerSecond),
      timestamp: Date()
    )
    positioning.yieldLocation(.active(fix))
    try await waitUntil {
      dampingService.state?.smoothedSOG != nil
        && dampingService.state?.smoothedCOG != nil
        && activeNav.bearingToWaypoint != nil
        && activeNav.rangeToWaypoint != nil
        && activeNav.crossTrackError != nil
        && activeNav.timeToGo != nil
    }

    for identifier in ["en_US", "fr_FR"] {
      let locale = Locale(identifier: identifier)
      let factory = TelemetryItemFactory(
        instrumentDampingService: dampingService,
        activeNavigationService: activeNav,
        secondaryViewModel: nil,
        locale: locale
      )

      let sogItem = factory.item(for: .sog)
      let expectedSOG = try #require(dampingService.state?.smoothedSOG).marineFormatted(locale: locale)
      #expect(sogItem.value.replacingOccurrences(of: "\u{00A0}", with: " ") == expectedSOG.replacingOccurrences(of: "\u{00A0}", with: " "))
      #expect(!sogItem.isPlaceholder)

      let cogItem = factory.item(for: .cog)
      let expectedCOG = try #require(dampingService.state?.smoothedCOG).marineBearingFormatted
      #expect(cogItem.value == expectedCOG)
      #expect(!cogItem.isPlaceholder)

      let btwItem = factory.item(for: .btw)
      let btw = try #require(activeNav.bearingToWaypoint)
      #expect(btwItem.value == btw.marineBearingFormatted)
      #expect(!btwItem.isPlaceholder)

      let rngItem = factory.item(for: .rng)
      let rng = try #require(activeNav.rangeToWaypoint)
      let expectedRNG = rng.marineContextualDistanceFormatted(locale: locale)
      #expect(rngItem.value.replacingOccurrences(of: "\u{00A0}", with: " ") == expectedRNG.replacingOccurrences(of: "\u{00A0}", with: " "))
      #expect(!rngItem.isPlaceholder)

      let xteItem = factory.item(for: .xte)
      let xte = try #require(activeNav.crossTrackError)
      let expectedXTE = xte.marineCrossTrackFormatted(locale: locale)
      #expect(xteItem.value.replacingOccurrences(of: "\u{00A0}", with: " ") == expectedXTE.replacingOccurrences(of: "\u{00A0}", with: " "))
      #expect(xteItem.showsSteerDirection)
      #expect(!xteItem.isPlaceholder)

      let ttgItem = factory.item(for: .ttg)
      let ttg = try #require(activeNav.timeToGo)
      #expect(ttgItem.value == ttg.marineTimeToGoFormatted)
      #expect(!ttgItem.isPlaceholder)

      let wptItem = factory.item(for: .wpt)
      #expect(wptItem.value == "2/2")
      #expect(!wptItem.isPlaceholder)
    }
  }

  @Test("TTG and long-range distance text stay aligned with HUD display rules across all thresholds")
  func factoryHUDAlignedThresholds() throws {
    // < 1h: minutes + seconds with space
    let underOneHour = try #require(Measurement<UnitDuration>(value: 125, unit: .seconds).marineTimeToGoDisplayValue)
    #expect(TelemetryItemFactory.timeToGoText(from: underOneHour) == "2m 05s")

    // 1h ..< 10h: hours + minutes with space
    let underTenHours = try #require(Measurement<UnitDuration>(value: 3_900, unit: .seconds).marineTimeToGoDisplayValue)
    #expect(TelemetryItemFactory.timeToGoText(from: underTenHours) == "1h 05m")

    // >= 10h: safety-rounded-up whole hours matching the HUD cell
    let overTenHours = try #require(Measurement<UnitDuration>(value: 12 * 3600 + 34 * 60, unit: .seconds).marineTimeToGoDisplayValue)
    #expect(TelemetryItemFactory.timeToGoText(from: overTenHours) == "13h")

    // Rounding up to 100h switches to safety-rounded-up days matching the HUD cell
    let edgeHundredHours = try #require(Measurement<UnitDuration>(value: 99 * 3600 + 59 * 60, unit: .seconds).marineTimeToGoDisplayValue)
    #expect(TelemetryItemFactory.timeToGoText(from: edgeHundredHours) == "5d")

    // >= 100h: days rounded up
    let multiDay = try #require(Measurement<UnitDuration>(value: 200, unit: .hours).marineTimeToGoDisplayValue)
    #expect(TelemetryItemFactory.timeToGoText(from: multiDay) == "9d")

    // >= 1000 NM: abbreviated thousands matching the HUD cell in en_US and fr_FR
    let farUS = Measurement<UnitLength>(value: 1234, unit: .marineNauticalMiles)
      .marineContextualDistanceDisplayValue(locale: Locale(identifier: "en_US"))
    #expect(TelemetryItemFactory.spacedText(from: farUS) == "1.2k NM")

    let farFR = Measurement<UnitLength>(value: 1234, unit: .marineNauticalMiles)
      .marineContextualDistanceDisplayValue(locale: Locale(identifier: "fr_FR"))
    #expect(TelemetryItemFactory.spacedText(from: farFR) == "1,2k NM")
  }

  @Test("InstrumentState live telemetry guards reject stale, lost, stopped, and invalid COG/SOG defensively")
  func instrumentStateLiveTelemetryGuards() {
    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let sog = Measurement<UnitSpeed>(value: 5.0, unit: .knots)
    let cog = Measurement<UnitAngle>(value: 245.0, unit: .degrees)
    let now = Date()

    let activeMoving = InstrumentState(
      coordinate: coord, horizontalAccuracy: Measurement(value: 5, unit: .meters),
      smoothedSOG: sog, smoothedCOG: cog, courseState: .active, gpsState: .active,
      sensorTimestamp: now, systemDate: now
    )
    #expect(activeMoving.liveSpeedOverGround == sog)
    #expect(activeMoving.liveCourseOverGround == cog)

    let degradedMoving = InstrumentState(
      coordinate: coord, horizontalAccuracy: Measurement(value: 80, unit: .meters),
      smoothedSOG: sog, smoothedCOG: cog, courseState: .active, gpsState: .degraded,
      sensorTimestamp: now, systemDate: now
    )
    #expect(degradedMoving.liveSpeedOverGround == sog)
    #expect(degradedMoving.liveCourseOverGround == cog)

    let stopped = InstrumentState(
      coordinate: coord, horizontalAccuracy: Measurement(value: 5, unit: .meters),
      smoothedSOG: sog, smoothedCOG: cog, courseState: .stopped, gpsState: .active,
      sensorTimestamp: now, systemDate: now
    )
    #expect(stopped.liveSpeedOverGround == sog)
    #expect(stopped.liveCourseOverGround == nil)

    let invalidCourse = InstrumentState(
      coordinate: coord, horizontalAccuracy: Measurement(value: 5, unit: .meters),
      smoothedSOG: sog, smoothedCOG: cog, courseState: .invalid, gpsState: .active,
      sensorTimestamp: now, systemDate: now
    )
    #expect(invalidCourse.liveCourseOverGround == nil)

    for gpsState in [GPSState.stale, .lost] {
      let degradedState = InstrumentState(
        coordinate: coord, horizontalAccuracy: Measurement(value: 5, unit: .meters),
        smoothedSOG: sog, smoothedCOG: cog, courseState: .active, gpsState: gpsState,
        sensorTimestamp: now, systemDate: now
      )
      #expect(degradedState.liveSpeedOverGround == nil)
      #expect(degradedState.liveCourseOverGround == nil)
    }
  }

  @Test("TelemetryItemFactory renders COG placeholder on stopped hysteresis, stale fix, and GPS loss")
  func factoryCOGPlaceholderAcrossInvalidatingPaths() async throws {
    let positioning = MockPositioningService()
    let dampingService = InstrumentDampingService(positioningService: positioning)
    dampingService.start()
    defer { dampingService.stop() }

    let factory = TelemetryItemFactory(
      instrumentDampingService: dampingService,
      activeNavigationService: nil,
      secondaryViewModel: nil,
      locale: Locale(identifier: "en_US")
    )

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    let movingFix = NavigationFix(
      coordinate: coord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 245.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    positioning.yieldLocation(.active(movingFix))
    try await waitUntil { dampingService.state?.courseState == .active }

    let liveCOG = factory.item(for: .cog)
    #expect(liveCOG.value == "245°")
    #expect(!liveCOG.isPlaceholder)

    // 1. Speed drops below 0.5 kt hysteresis cutoff -> stopped: COG becomes "---" (placeholder).
    let slowFix = NavigationFix(
      coordinate: coord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 245.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 0.3, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    positioning.yieldLocation(.active(slowFix))
    try await waitUntil { dampingService.state?.courseState == .stopped }

    let stoppedCOG = factory.item(for: .cog)
    #expect(stoppedCOG.value == "---")
    #expect(stoppedCOG.isPlaceholder)

    // 2. Resume moving, then replay an outdated cached fix -> .stale: both SOG and COG become "---".
    positioning.yieldLocation(.active(movingFix))
    try await waitUntil { dampingService.state?.courseState == .active }

    let staleFix = NavigationFix(
      coordinate: coord,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: Measurement(value: 245.0, unit: .degrees),
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: 5.0, unit: .knots),
      speedOverGroundAccuracy: nil,
      timestamp: Date().addingTimeInterval(-60)
    )
    positioning.yieldLocation(.active(staleFix))
    try await waitUntil { dampingService.state?.gpsState == .stale }

    let staleCOG = factory.item(for: .cog)
    #expect(staleCOG.value == "---")
    #expect(staleCOG.isPlaceholder)

    let staleSOG = factory.item(for: .sog)
    #expect(staleSOG.value == "---")
    #expect(staleSOG.isPlaceholder)

    // 3. Resume moving, then lose GPS signal -> both SOG and COG become "---".
    positioning.yieldLocation(.active(movingFix))
    try await waitUntil { dampingService.state?.courseState == .active }

    enum SimulatedError: Error { case lost }
    positioning.yieldLocation(.lost(SimulatedError.lost))
    try await waitUntil { dampingService.state?.gpsState == .lost }

    let lostCOG = factory.item(for: .cog)
    #expect(lostCOG.value == "---")
    #expect(lostCOG.isPlaceholder)

    let lostSOG = factory.item(for: .sog)
    #expect(lostSOG.value == "---")
    #expect(lostSOG.isPlaceholder)
  }
}

//
//  MapCalloutViewModelTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
@testable import Sillage

@MainActor
final class MapCalloutViewModelTests: XCTestCase {

  func testPresentAndDismissCallout() {
    let viewModel = MapCalloutViewModel()
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.targetCoordinate)
    
    let targetCoord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
    
    viewModel.beginAiming(at: targetCoord, waypointID: "wp-123", needsCentering: false)
    
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, targetCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.longitude, targetCoord.longitude)
    XCTAssertEqual(viewModel.targetWaypointID, "wp-123")
    
    viewModel.dismiss()
    
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.targetWaypointID)
  }

  func testActiveErrorPreservesCalloutUntilDismissed() {
    let viewModel = MapCalloutViewModel()
    let targetCoord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    viewModel.beginAiming(at: targetCoord, waypointID: "wp-missing", needsCentering: false)

    viewModel.activeError = WaypointError.notFound
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNotNil(viewModel.activeError)

    viewModel.dismiss()
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.activeError)
  }
  
  func testPointInfoPresentationLifecycle() {
    let viewModel = MapCalloutViewModel()
    XCTAssertFalse(viewModel.isPointInfoPresented)
    
    let targetCoord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
    viewModel.beginAiming(at: targetCoord, needsCentering: false)
    XCTAssertFalse(viewModel.isPointInfoPresented)
    
    viewModel.presentPointInfo()
    XCTAssertTrue(viewModel.isPointInfoPresented)
    
    viewModel.dismissPointInfo()
    XCTAssertFalse(viewModel.isPointInfoPresented)
    
    viewModel.presentPointInfo()
    XCTAssertTrue(viewModel.isPointInfoPresented)

    // Selecting a point or waypoint while point information is open keeps it presented
    viewModel.beginAiming(at: targetCoord, waypointID: "wp-preserve", needsCentering: false)
    XCTAssertTrue(viewModel.isPointInfoPresented)

    viewModel.dismissPointInfo()
    XCTAssertFalse(viewModel.isPointInfoPresented)

    viewModel.presentPointInfo()
    XCTAssertTrue(viewModel.isPointInfoPresented)

    viewModel.dismiss()
    XCTAssertFalse(viewModel.isPointInfoPresented)
    XCTAssertFalse(viewModel.isCalloutVisible)
  }
  
  func testBearingAndDistanceCalculation() {
    let viewModel = MapCalloutViewModel()
    let vesselCoord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621) // Nantes
    let targetCoord = CLLocationCoordinate2D(latitude: 48.856614, longitude: 2.352222)   // Paris
    
    viewModel.beginAiming(at: targetCoord, needsCentering: false)
    
    let bearing = viewModel.bearing(from: vesselCoord)
    let distance = viewModel.distance(from: vesselCoord)
    
    XCTAssertNotNil(bearing)
    XCTAssertNotNil(distance)
    
    if let bearing = bearing, let distance = distance {
      // Nantes to Paris is approximately 53° bearing and ~340 km (185 NM)
      XCTAssertGreaterThan(bearing.converted(to: .degrees).value, 40)
      XCTAssertLessThan(bearing.converted(to: .degrees).value, 70)
      
      XCTAssertGreaterThan(distance.converted(to: .meters).value, 300_000)
    }
  }
  
  func testShortDistanceAndCompassCardinalBearings() {
    let viewModel = MapCalloutViewModel()
    let vessel = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    
    // Target ~100m North
    let targetNorth = CLLocationCoordinate2D(latitude: 47.0009, longitude: -3.0)
    viewModel.beginAiming(at: targetNorth, needsCentering: false)
    
    let bearingNorth = viewModel.bearing(from: vessel)
    let distanceNorth = viewModel.distance(from: vessel)
    
    XCTAssertNotNil(bearingNorth)
    XCTAssertNotNil(distanceNorth)
    
    if let brg = bearingNorth, let dist = distanceNorth {
      // True North is ~0° (or 360°)
      let degrees = brg.converted(to: .degrees).value
      XCTAssertTrue(degrees < 5.0 || degrees > 355.0, "Bearing to North should be ~0°, got \(degrees)°")
      
      // Short distance should be ~100 meters (< 185.2m / 0.1 NM threshold)
      XCTAssertGreaterThan(dist.converted(to: .meters).value, 50)
      XCTAssertLessThan(dist.converted(to: .meters).value, 200)
    }
    
    // Target East
    let targetEast = CLLocationCoordinate2D(latitude: 47.0, longitude: -2.99)
    viewModel.beginAiming(at: targetEast, needsCentering: false)
    if let brgEast = viewModel.bearing(from: vessel) {
      let degrees = brgEast.converted(to: .degrees).value
      XCTAssertGreaterThan(degrees, 80)
      XCTAssertLessThan(degrees, 100)
    }
  }
  
  func testSameLocationBearingAndDistance() {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
    
    viewModel.beginAiming(at: coord, needsCentering: false)
    
    let distance = viewModel.distance(from: coord)
    XCTAssertNotNil(distance)
    if let distance = distance {
      XCTAssertEqual(distance.converted(to: .meters).value, 0.0, accuracy: 0.001)
    }
  }
  
  func testNilTelemetryHandling() {
    let viewModel = MapCalloutViewModel()
    
    // Without presenting callout (targetCoordinate is nil)
    XCTAssertNil(viewModel.bearing(from: CLLocationCoordinate2D(latitude: 47.0, longitude: -1.0)))
    XCTAssertNil(viewModel.distance(from: CLLocationCoordinate2D(latitude: 47.0, longitude: -1.0)))
    
    // With target set but nil vessel coordinate
    viewModel.beginAiming(at: CLLocationCoordinate2D(latitude: 48.0, longitude: 2.0), needsCentering: false)
    XCTAssertNil(viewModel.bearing(from: nil))
    XCTAssertNil(viewModel.distance(from: nil))
  }
  
  func testTargetSelectionSwitchesBetweenWaypointAndEmptyWater() {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    
    // 1. Selecting an existing waypoint via unified aiming flow
    viewModel.beginAiming(at: coord, waypointID: "existing-wp-1", needsCentering: false)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.targetWaypointID, "existing-wp-1")
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, coord.latitude)
    
    // 2. Selecting empty map space
    viewModel.beginAiming(at: coord, waypointID: nil, needsCentering: false)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.targetWaypointID)
  }
  
  func testDismissClearsCalloutState() {
    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0), waypointID: "target-1", needsCentering: false)
    
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.targetWaypointID, "target-1")
    
    viewModel.dismiss()
    
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.targetWaypointID)
  }

  func testFormattedCoordinate() {
    let viewModel = MapCalloutViewModel()
    XCTAssertNil(viewModel.formattedCoordinate)
    
    let coord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
    viewModel.beginAiming(at: coord, needsCentering: false)
    
    let formatted = viewModel.formattedCoordinate
    XCTAssertNotNil(formatted)
    XCTAssertTrue(formatted?.contains("47°") == true)
  }

  func testUpdateTarget() {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.beginAiming(at: initialCoord, needsCentering: false)

    let newCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -2.95)
    viewModel.updateTarget(coordinate: newCoord)

    XCTAssertEqual(viewModel.targetCoordinate?.latitude, newCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.longitude, newCoord.longitude)

    viewModel.dismiss()
    XCTAssertFalse(viewModel.isCalloutVisible)
  }

  func testBeginAimingWithNeedsCentering() {
    let viewModel = MapCalloutViewModel()
    let touchCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let centerCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -2.95)

    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)

    viewModel.beginAiming(at: touchCoord, needsCentering: true)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, touchCoord.latitude)
    XCTAssertEqual(viewModel.aimingCoordinate?.longitude, touchCoord.longitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, touchCoord.latitude)

    viewModel.completeCentering(at: centerCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, centerCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.longitude, centerCoord.longitude)

    viewModel.dismiss()
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)
  }

  func testBeginAimingWithoutNeedsCentering() {
    let viewModel = MapCalloutViewModel()
    let centerCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)

    viewModel.beginAiming(at: centerCoord, needsCentering: false)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, centerCoord.latitude)
  }

  func testInterruptCenteringSnapsToCenter() {
    let viewModel = MapCalloutViewModel()
    let touchCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let panCenterCoord = CLLocationCoordinate2D(latitude: 47.02, longitude: -2.98)

    viewModel.beginAiming(at: touchCoord, needsCentering: true)
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertNotNil(viewModel.aimingCoordinate)

    viewModel.interruptCentering(at: panCenterCoord)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, panCenterCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.longitude, panCenterCoord.longitude)
  }

  func testAimingPreviewLifecycle() {
    let viewModel = MapCalloutViewModel()
    let touchCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let dragCoord = CLLocationCoordinate2D(latitude: 47.01, longitude: -3.02)

    viewModel.startAimingPreview(at: touchCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, touchCoord.latitude)
    XCTAssertEqual(viewModel.aimingCoordinate?.longitude, touchCoord.longitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, touchCoord.latitude)

    viewModel.updateAimingPreview(at: dragCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, dragCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, dragCoord.latitude)

    viewModel.cancelAimingPreview()
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertNil(viewModel.targetCoordinate)
  }

  func testAimingPreviewThenBeginAiming() {
    let viewModel = MapCalloutViewModel()
    let touchCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)

    viewModel.startAimingPreview(at: touchCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNotNil(viewModel.aimingCoordinate)

    viewModel.beginAiming(at: touchCoord, needsCentering: true)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, touchCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, touchCoord.latitude)
  }

  func testAimingPreviewWhileCalloutAlreadyOpenPreservesVisibilityAndUpdatesTarget() {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let secondTouchCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -2.95)
    let secondDragCoord = CLLocationCoordinate2D(latitude: 47.06, longitude: -2.94)

    // First callout is already open
    viewModel.beginAiming(at: initialCoord, needsCentering: false)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.aimingCoordinate)

    // User long-presses elsewhere while callout is open
    viewModel.startAimingPreview(at: secondTouchCoord)
    XCTAssertTrue(viewModel.isCalloutVisible, "Callout must remain open during subsequent long press elsewhere")
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, secondTouchCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, secondTouchCoord.latitude)

    // User drags finger
    viewModel.updateAimingPreview(at: secondDragCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, secondDragCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, secondDragCoord.latitude)

    // User releases finger
    viewModel.beginAiming(at: secondDragCoord, needsCentering: true)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, secondDragCoord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, secondDragCoord.latitude)
  }

  // MARK: - Point Information (Ephemeris & Magnetism) Tests

  func testPointInformationDefaultState() {
    let viewModel = MapCalloutViewModel()
    XCTAssertNil(viewModel.sunEphemeris)
    XCTAssertNil(viewModel.magneticDeclination)
    XCTAssertFalse(viewModel.isPointInfoLoading)
  }

  func testPresentPointInfoFetchesEphemerisAndDeclination() async {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621) // Nantes

    let calendar = Calendar(identifier: .gregorian)
    var components = DateComponents()
    components.year = 2026
    components.month = 1
    components.day = 1
    components.hour = 12
    components.minute = 0
    components.timeZone = TimeZone(identifier: "UTC")
    guard let fixedDate = calendar.date(from: components) else {
      XCTFail("Failed to construct deterministic test date")
      return
    }

    viewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.presentPointInfo(for: fixedDate)
    XCTAssertTrue(viewModel.isPointInfoPresented)

    let deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }

    XCTAssertFalse(viewModel.isPointInfoLoading)
    XCTAssertNotNil(viewModel.sunEphemeris)
    if case let .cycle(sunrise, sunset) = viewModel.sunEphemeris?.daylight {
      XCTAssertLessThan(sunrise, sunset)
    } else {
      XCTFail("Expected .cycle daylight for Nantes, got \(String(describing: viewModel.sunEphemeris?.daylight))")
    }
    XCTAssertNotNil(viewModel.magneticDeclination)
    if let decl = viewModel.magneticDeclination {
      // Nantes (47.218° N, -1.554° W) in NOAA WMM-2025 at epoch 2026.0 has declination ~ +0.91° E.
      // Verified against official NOAA WMM2025 algorithm within tightened accuracy margin 0.05°.
      XCTAssertEqual(decl.converted(to: .degrees).value, 0.91, accuracy: 0.05)
    }
  }

  func testUpdateTargetRefetchesPointInformationWhenPointInfoPresented() async {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.beginAiming(at: initialCoord, needsCentering: false)
    viewModel.presentPointInfo()

    var deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)

    let initialDaylight = viewModel.sunEphemeris?.daylight
    let newCoord = CLLocationCoordinate2D(latitude: 12.0, longitude: 45.0)
    viewModel.updateTarget(coordinate: newCoord)

    deadline = Date().addingTimeInterval(2.0)
    while viewModel.sunEphemeris?.daylight == initialDaylight && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)
    XCTAssertNotNil(viewModel.magneticDeclination)
    XCTAssertNotEqual(viewModel.sunEphemeris?.daylight, initialDaylight)
  }

  func testDismissPointInfoClearsEphemerisAndDeclination() async {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.presentPointInfo()

    let deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)
    XCTAssertNotNil(viewModel.magneticDeclination)

    viewModel.dismissPointInfo()
    XCTAssertFalse(viewModel.isPointInfoPresented)
    XCTAssertNil(viewModel.sunEphemeris)
    XCTAssertNil(viewModel.magneticDeclination)
    XCTAssertFalse(viewModel.isPointInfoLoading)
  }

  func testDismissClearsPointInformationState() async {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    viewModel.beginAiming(at: coord, needsCentering: false)
    viewModel.presentPointInfo()

    let deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)

    viewModel.dismiss()
    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertFalse(viewModel.isPointInfoPresented)
    XCTAssertNil(viewModel.sunEphemeris)
    XCTAssertNil(viewModel.magneticDeclination)
    XCTAssertFalse(viewModel.isPointInfoLoading)
  }

  func testLongPressSelectionWhilePointInfoOpenPreservesPresentation() async {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let secondCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -2.95)

    viewModel.beginAiming(at: initialCoord, needsCentering: false)
    viewModel.presentPointInfo()
    XCTAssertTrue(viewModel.isPointInfoPresented)

    // Wait for initial point information to load
    var deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)
    XCTAssertNotNil(viewModel.magneticDeclination)
    let initialDaylight = viewModel.sunEphemeris?.daylight
    let initialDeclination = viewModel.magneticDeclination?.converted(to: .degrees).value

    // User long presses elsewhere on the map: finger touch-down preserves existing point info to prevent skeleton flashing
    viewModel.startAimingPreview(at: secondCoord)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertTrue(viewModel.isPointInfoPresented, "Point info must remain open when user starts long-press selection")
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, secondCoord.latitude)
    XCTAssertNotNil(viewModel.sunEphemeris, "Existing ephemeris must be preserved to prevent skeleton flashing")
    XCTAssertNotNil(viewModel.magneticDeclination, "Existing declination must be preserved to prevent skeleton flashing")

    // User drags finger: existing values remain displayed to prevent skeleton flashing
    let dragCoord = CLLocationCoordinate2D(latitude: 25.0, longitude: -71.0)
    viewModel.updateAimingPreview(at: dragCoord)
    XCTAssertTrue(viewModel.isPointInfoPresented)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, dragCoord.latitude)
    XCTAssertNotNil(viewModel.sunEphemeris, "Existing ephemeris must remain preserved during aiming preview drag")
    XCTAssertNotNil(viewModel.magneticDeclination, "Existing declination must remain preserved during aiming preview drag")

    // User releases finger: needsCentering == true preserves values while flight is in progress
    viewModel.beginAiming(at: dragCoord, needsCentering: true)
    XCTAssertTrue(viewModel.isPointInfoPresented, "Point info must remain open after long press completes")
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertNotNil(viewModel.sunEphemeris, "Point info remains preserved while centering camera flight is in progress")
    XCTAssertNotNil(viewModel.magneticDeclination, "Point info remains preserved while centering camera flight is in progress")

    // Centering flight completes: triggers actual fetch for the final target coordinate
    viewModel.completeCentering(at: dragCoord)
    XCTAssertTrue(viewModel.isPointInfoPresented, "Point info must remain open after camera centering completes")
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, dragCoord.latitude)

    // Point information for the new coordinate must be recalculated and populated
    deadline = Date().addingTimeInterval(2.0)
    while viewModel.sunEphemeris?.daylight == initialDaylight && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(viewModel.isPointInfoLoading)
    XCTAssertNotNil(viewModel.sunEphemeris, "Ephemeris must be populated for new coordinate")
    XCTAssertNotNil(viewModel.magneticDeclination, "Magnetic declination must be populated for new coordinate")
    XCTAssertNotEqual(viewModel.sunEphemeris?.daylight, initialDaylight, "Ephemeris must reflect the new coordinate")
    XCTAssertNotEqual(viewModel.magneticDeclination?.converted(to: .degrees).value, initialDeclination, "Declination must reflect the new coordinate")
  }

  func testWaypointSelectionWhilePointInfoOpenPreservesPresentation() async {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let waypointCoord = CLLocationCoordinate2D(latitude: 43.2965, longitude: 5.3698) // Marseille

    viewModel.beginAiming(at: initialCoord, needsCentering: false)
    viewModel.presentPointInfo()
    XCTAssertTrue(viewModel.isPointInfoPresented)

    // Wait for initial point information to load
    var deadline = Date().addingTimeInterval(2.0)
    while viewModel.isPointInfoLoading && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(viewModel.sunEphemeris)
    XCTAssertNotNil(viewModel.magneticDeclination)
    let initialDaylight = viewModel.sunEphemeris?.daylight
    let initialDeclination = viewModel.magneticDeclination?.converted(to: .degrees).value

    // User long presses on an existing waypoint via unified aiming flow
    viewModel.beginAiming(at: waypointCoord, waypointID: "wp-99", needsCentering: false)
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertTrue(viewModel.isPointInfoPresented, "Point info must remain open when user selects a waypoint")
    XCTAssertEqual(viewModel.targetWaypointID, "wp-99")
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, waypointCoord.latitude)

    // Point information for the waypoint must be recalculated and populated
    deadline = Date().addingTimeInterval(2.0)
    while viewModel.sunEphemeris?.daylight == initialDaylight && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(viewModel.isPointInfoLoading)
    XCTAssertNotNil(viewModel.sunEphemeris, "Ephemeris must be populated for waypoint")
    XCTAssertNotNil(viewModel.magneticDeclination, "Declination must be populated for waypoint")
    XCTAssertNotEqual(viewModel.sunEphemeris?.daylight, initialDaylight, "Ephemeris must reflect the waypoint's location")
    XCTAssertNotEqual(viewModel.magneticDeclination?.converted(to: .degrees).value, initialDeclination, "Declination must reflect the waypoint's location")
  }

  func testSelectionWhilePointInfoClosedDoesNotOpenPointInfo() {
    let viewModel = MapCalloutViewModel()
    let initialCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let secondCoord = CLLocationCoordinate2D(latitude: 47.05, longitude: -2.95)

    viewModel.beginAiming(at: initialCoord, needsCentering: false)
    XCTAssertFalse(viewModel.isPointInfoPresented)

    viewModel.startAimingPreview(at: secondCoord)
    XCTAssertFalse(viewModel.isPointInfoPresented)

    viewModel.beginAiming(at: secondCoord, needsCentering: false)
    XCTAssertFalse(viewModel.isPointInfoPresented)

    viewModel.beginAiming(at: secondCoord, waypointID: "wp-100", needsCentering: false)
    XCTAssertFalse(viewModel.isPointInfoPresented)
  }

  func testMagneticDeclinationFooterText() {
    let viewModel = MapCalloutViewModel()

    XCTAssertNil(viewModel.magneticDeclinationFooterText)

    viewModel.magneticDeclination = Measurement<UnitAngle>(value: 1.2, unit: .degrees)
    XCTAssertEqual(
      viewModel.magneticDeclinationFooterText,
      "True to Magnetic: subtract 1.2° • Magnetic to True: add 1.2°"
    )

    viewModel.magneticDeclination = Measurement<UnitAngle>(value: -2.5, unit: .degrees)
    XCTAssertEqual(
      viewModel.magneticDeclinationFooterText,
      "True to Magnetic: add 2.5° • Magnetic to True: subtract 2.5°"
    )

    viewModel.magneticDeclination = Measurement<UnitAngle>(value: 0.0, unit: .degrees)
    XCTAssertEqual(
      viewModel.magneticDeclinationFooterText,
      "No significant variation between True and Magnetic bearings."
    )

    viewModel.magneticDeclination = Measurement<UnitAngle>(value: 0.04, unit: .degrees)
    XCTAssertEqual(
      viewModel.magneticDeclinationFooterText,
      "No significant variation between True and Magnetic bearings."
    )

    viewModel.magneticDeclination = nil
    XCTAssertNil(viewModel.magneticDeclinationFooterText)
  }

  func testUnifiedReticleWaypointLifecycleAndDetach() {
    let viewModel = MapCalloutViewModel()
    let wpCoord = CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)
    let openWaterCoord = CLLocationCoordinate2D(latitude: 47.02, longitude: -3.02)

    // 1. Long-press on waypoint starts aiming preview with waypoint lock
    viewModel.startAimingPreview(at: wpCoord, waypointID: "wp-7")
    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.targetWaypointID, "wp-7")
    XCTAssertEqual(viewModel.aimingCoordinate?.latitude, wpCoord.latitude)
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)

    // 2. Release begins centering flight preserving waypoint lock
    viewModel.beginAiming(at: wpCoord, waypointID: "wp-7", needsCentering: true)
    XCTAssertTrue(viewModel.isCentering)
    XCTAssertEqual(viewModel.targetWaypointID, "wp-7")

    // 3. Centering completes onto the waypoint
    viewModel.completeCentering(at: wpCoord, waypointID: "wp-7")
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertEqual(viewModel.targetWaypointID, "wp-7")
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)

    // 4. Magnetic visual pull updates while locked on waypoint, then resets to .zero on detach
    viewModel.updateReticleVisualOffset(CGSize(width: 12, height: -4))
    XCTAssertEqual(viewModel.reticleVisualOffset, CGSize(width: 12, height: -4))

    viewModel.updateTarget(coordinate: openWaterCoord, waypointID: nil, visualOffset: CGSize(width: 12, height: -4))
    XCTAssertNil(viewModel.targetWaypointID)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, openWaterCoord.latitude)
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero, "Detaching to empty water must force reticleVisualOffset back to .zero")

    // Updating visual offset while no waypoint is targeted must stay .zero
    viewModel.updateReticleVisualOffset(CGSize(width: 8, height: 8))
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)

    // 5. Dismiss resets visual offset
    viewModel.dismiss()
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)
  }

  // MARK: - Go To & Waypoint Draft Actions

  @MainActor
  private struct NavigationHarness {
    let db: DatabaseManager
    let waypointService: WaypointService
    let routeService: RouteService
    let activeNavigationService: ActiveNavigationService

    static func make() async throws -> NavigationHarness {
      let db = try DatabaseManager.inMemory()
      let waypointService = WaypointService(databaseManager: db)
      let routeService = RouteService(databaseManager: db)
      await routeService.start()
      let activeNavigationService = ActiveNavigationService(
        databaseManager: db,
        routeService: routeService,
        currentInstrumentState: { nil },
        observeInstrumentState: { AsyncStream { $0.finish() } }
      )
      await activeNavigationService.start()
      return NavigationHarness(
        db: db,
        waypointService: waypointService,
        routeService: routeService,
        activeNavigationService: activeNavigationService
      )
    }

    func tearDown() async {
      await activeNavigationService.flushPersistence()
      activeNavigationService.stop()
      routeService.stop()
    }
  }

  func testRequestDestinationToggleStartsGoToDirectlyWhenIdle() async throws {
    let harness = try await NavigationHarness.make()
    let waypoint = Waypoint(
      id: "wp-direct",
      name: "Belle-Ile",
      coordinate: CLLocationCoordinate2D(latitude: 47.33, longitude: -3.17)
    )
    try await harness.waypointService.saveWaypoint(waypoint)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: waypoint.coordinate, waypointID: waypoint.id, needsCentering: false)

    await viewModel.requestDestinationToggle(
      waypointID: waypoint.id,
      isCurrentTarget: false,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, waypoint.id)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testRequestDestinationToggleStagesConfirmationWhenAnotherGoToIsActive() async throws {
    let harness = try await NavigationHarness.make()
    let wp1 = Waypoint(
      id: "wp-1",
      name: "Quiberon",
      coordinate: CLLocationCoordinate2D(latitude: 47.48, longitude: -3.12)
    )
    let wp2 = Waypoint(
      id: "wp-2",
      name: "Houat",
      coordinate: CLLocationCoordinate2D(latitude: 47.39, longitude: -2.96)
    )
    try await harness.waypointService.saveWaypoint(wp1)
    try await harness.waypointService.saveWaypoint(wp2)
    try await harness.activeNavigationService.setDestination(waypointID: wp1.id)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: wp2.coordinate, waypointID: wp2.id, needsCentering: false)

    await viewModel.requestDestinationToggle(
      waypointID: wp2.id,
      isCurrentTarget: false,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertEqual(viewModel.pendingGoToWaypointID, wp2.id)
    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, wp1.id)
    XCTAssertTrue(viewModel.isCalloutVisible)

    await viewModel.confirmReplaceDestination(
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, wp2.id)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testRequestDestinationToggleStagesConfirmationWhenRouteIsActiveAndConfirmReplacesIt() async throws {
    let harness = try await NavigationHarness.make()
    let route = try await harness.routeService.createRoute(
      name: "Coastal",
      points: [
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.2))
      ]
    )
    try await harness.activeNavigationService.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    let waypoint = Waypoint(
      id: "wp-override",
      name: "Groix",
      coordinate: CLLocationCoordinate2D(latitude: 47.64, longitude: -3.45)
    )
    try await harness.waypointService.saveWaypoint(waypoint)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: waypoint.coordinate, waypointID: waypoint.id, needsCentering: false)

    await viewModel.requestDestinationToggle(
      waypointID: waypoint.id,
      isCurrentTarget: false,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertEqual(viewModel.pendingGoToWaypointID, waypoint.id)
    XCTAssertNotNil(harness.activeNavigationService.activeRoute)
    XCTAssertNil(harness.activeNavigationService.goToWaypointID)
    XCTAssertTrue(viewModel.isCalloutVisible)

    await viewModel.confirmReplaceDestination(
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertNil(harness.activeNavigationService.activeRoute)
    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, waypoint.id)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testRequestDestinationToggleStopsCurrentTargetWithoutConfirmation() async throws {
    let harness = try await NavigationHarness.make()
    let waypoint = Waypoint(
      id: "wp-stop",
      name: "Hoedic",
      coordinate: CLLocationCoordinate2D(latitude: 47.34, longitude: -2.88)
    )
    try await harness.waypointService.saveWaypoint(waypoint)
    try await harness.activeNavigationService.setDestination(waypointID: waypoint.id)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: waypoint.coordinate, waypointID: waypoint.id, needsCentering: false)

    await viewModel.requestDestinationToggle(
      waypointID: waypoint.id,
      isCurrentTarget: true,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertNil(harness.activeNavigationService.goToWaypointID)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testClearActiveDestinationStopsGoToAndDismissesCallout() async throws {
    let harness = try await NavigationHarness.make()
    let waypoint = Waypoint(
      id: "wp-clear",
      name: "Glenan",
      coordinate: CLLocationCoordinate2D(latitude: 47.72, longitude: -4.00)
    )
    try await harness.waypointService.saveWaypoint(waypoint)
    try await harness.activeNavigationService.setDestination(waypointID: waypoint.id)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: CLLocationCoordinate2D(latitude: 47.6, longitude: -3.9), needsCentering: false)

    await viewModel.clearActiveDestination(activeNavigationService: harness.activeNavigationService)

    XCTAssertNil(harness.activeNavigationService.goToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testDestinationToggleErrorSetsActiveErrorWithoutDismissingCallout() async throws {
    let harness = try await NavigationHarness.make()
    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(
      at: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.1),
      waypointID: "wp-missing",
      needsCentering: false
    )

    await viewModel.requestDestinationToggle(
      waypointID: "wp-missing",
      isCurrentTarget: false,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(harness.activeNavigationService.goToWaypointID)
    if let error = viewModel.activeError as? WaypointError {
      XCTAssertEqual(error, .notFound)
    } else {
      XCTFail("Expected WaypointError.notFound, got \(String(describing: viewModel.activeError))")
    }

    await harness.tearDown()
  }

  func testConfirmReplaceDestinationErrorPreservesCalloutAndClearsPendingID() async throws {
    let harness = try await NavigationHarness.make()
    let existing = Waypoint(
      id: "wp-existing",
      name: "Port-Haliguen",
      coordinate: CLLocationCoordinate2D(latitude: 47.49, longitude: -3.10)
    )
    try await harness.waypointService.saveWaypoint(existing)
    try await harness.activeNavigationService.setDestination(waypointID: existing.id)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(
      at: CLLocationCoordinate2D(latitude: 47.50, longitude: -3.11),
      waypointID: "wp-deleted",
      needsCentering: false
    )

    await viewModel.requestDestinationToggle(
      waypointID: "wp-deleted",
      isCurrentTarget: false,
      activeNavigationService: harness.activeNavigationService
    )
    XCTAssertEqual(viewModel.pendingGoToWaypointID, "wp-deleted")

    await viewModel.confirmReplaceDestination(
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, existing.id)
    if let error = viewModel.activeError as? WaypointError {
      XCTAssertEqual(error, .notFound)
    } else {
      XCTFail("Expected WaypointError.notFound, got \(String(describing: viewModel.activeError))")
    }

    await harness.tearDown()
  }

  func testConfirmReplaceDestinationWithExplicitWaypointIDAfterAlertClearsPendingState() async throws {
    let harness = try await NavigationHarness.make()
    let route = try await harness.routeService.createRoute(
      name: "Passage",
      points: [
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -3.0)),
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 47.2, longitude: -3.2))
      ]
    )
    try await harness.activeNavigationService.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    let waypoint = Waypoint(
      id: "wp-alert-captured",
      name: "Yeu",
      coordinate: CLLocationCoordinate2D(latitude: 46.71, longitude: -2.35)
    )
    try await harness.waypointService.saveWaypoint(waypoint)

    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(at: waypoint.coordinate, waypointID: waypoint.id, needsCentering: false)

    // When both explicit waypointID and pendingGoToWaypointID are nil, confirm is a no-op and keeps the active route.
    await viewModel.confirmReplaceDestination(
      activeNavigationService: harness.activeNavigationService
    )
    XCTAssertNotNil(harness.activeNavigationService.activeRoute)
    XCTAssertNil(harness.activeNavigationService.goToWaypointID)
    XCTAssertTrue(viewModel.isCalloutVisible)

    // Mirrors SwiftUI `.alert(isPresented:presenting:)` clearing `pendingGoToWaypointID` before the button Task runs.
    viewModel.pendingGoToWaypointID = nil
    await viewModel.confirmReplaceDestination(
      waypointID: waypoint.id,
      activeNavigationService: harness.activeNavigationService
    )

    XCTAssertNil(harness.activeNavigationService.activeRoute)
    XCTAssertEqual(harness.activeNavigationService.goToWaypointID, waypoint.id)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isCalloutVisible)

    await harness.tearDown()
  }

  func testDismissAndCancelAimingPreviewClearPendingGoToWaypointID() {
    let viewModel = MapCalloutViewModel()
    viewModel.beginAiming(
      at: CLLocationCoordinate2D(latitude: 47.1, longitude: -3.0),
      waypointID: "wp-pending",
      needsCentering: false
    )
    viewModel.pendingGoToWaypointID = "wp-pending"

    viewModel.dismiss()

    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.pendingGoToWaypointID)

    viewModel.startAimingPreview(
      at: CLLocationCoordinate2D(latitude: 47.1, longitude: -3.0),
      waypointID: "wp-pending-preview"
    )
    viewModel.pendingGoToWaypointID = "wp-pending-preview"

    viewModel.cancelAimingPreview()

    XCTAssertFalse(viewModel.isCalloutVisible)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
  }

  func testMakeWaypointDraftReturnsNilWithoutValidTargetAndGeneratesDefaultNameWithTarget() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let viewModel = MapCalloutViewModel()

    let emptyDraft = await viewModel.makeWaypointDraft(using: waypointService)
    XCTAssertNil(emptyDraft)

    viewModel.beginAiming(at: kCLLocationCoordinate2DInvalid, needsCentering: false)
    let invalidDraft = await viewModel.makeWaypointDraft(using: waypointService)
    XCTAssertNil(invalidDraft)

    let coord = CLLocationCoordinate2D(latitude: 47.25, longitude: -3.15)
    viewModel.beginAiming(at: coord, needsCentering: false)

    let draft = await viewModel.makeWaypointDraft(using: waypointService)
    XCTAssertNotNil(draft)
    XCTAssertEqual(draft?.coordinate.latitude, coord.latitude)
    XCTAssertEqual(draft?.coordinate.longitude, coord.longitude)
    XCTAssertEqual(draft?.defaultName, "\(String(localized: "Waypoint")) 1")
  }

  func testSuspendForMeasure_preservesCalloutTargetAndClearsTransientState() {
    let viewModel = MapCalloutViewModel()
    let coord = CLLocationCoordinate2D(latitude: 47.25, longitude: -3.15)

    viewModel.beginAiming(at: coord, waypointID: "wp-measure", needsCentering: true)
    viewModel.updateReticleVisualOffset(CGSize(width: 8, height: -4))
    viewModel.pendingGoToWaypointID = "wp-measure"
    viewModel.presentPointInfo()

    viewModel.suspendForMeasure()

    XCTAssertTrue(viewModel.isCalloutVisible)
    XCTAssertEqual(viewModel.targetCoordinate?.latitude, coord.latitude)
    XCTAssertEqual(viewModel.targetCoordinate?.longitude, coord.longitude)
    XCTAssertEqual(viewModel.targetWaypointID, "wp-measure")
    XCTAssertEqual(viewModel.snappedTarget, .waypoint("wp-measure"))
    XCTAssertNil(viewModel.aimingCoordinate)
    XCTAssertFalse(viewModel.isCentering)
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)
    XCTAssertNil(viewModel.pendingGoToWaypointID)
    XCTAssertNil(viewModel.activeError)
    XCTAssertFalse(viewModel.isPointInfoPresented)
  }

  func testRoutePointSnapPreservesReticlePullOffsetWhileKeepingTargetWaypointIDNil() {
    let viewModel = MapCalloutViewModel()
    let routePointCoord = CLLocationCoordinate2D(latitude: 47.30, longitude: -3.20)
    let openWaterCoord = CLLocationCoordinate2D(latitude: 47.35, longitude: -3.25)
    let routeTarget = MagneticSnapTarget.routePoint("rp-42")

    // 1. Snapping to a displayed route point sets `snappedTarget` without setting `targetWaypointID`
    viewModel.updateTarget(
      coordinate: routePointCoord,
      snappedTarget: routeTarget,
      visualOffset: CGSize(width: 9, height: -5)
    )
    XCTAssertNil(viewModel.targetWaypointID)
    XCTAssertEqual(viewModel.snappedTarget, routeTarget)
    XCTAssertEqual(viewModel.reticleVisualOffset, CGSize(width: 9, height: -5))

    // 2. 120Hz visual offset updates continue while snapped to the route point
    viewModel.updateReticleVisualOffset(CGSize(width: 4, height: -2))
    XCTAssertEqual(viewModel.reticleVisualOffset, CGSize(width: 4, height: -2))

    // 3. Suspending for Measure Distance preserves `snappedTarget` while clearing transient offset
    viewModel.beginAiming(
      at: routePointCoord,
      snappedTarget: routeTarget,
      needsCentering: false
    )
    viewModel.suspendForMeasure()
    XCTAssertNil(viewModel.targetWaypointID)
    XCTAssertEqual(viewModel.snappedTarget, routeTarget)
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)

    // 4. Detaching onto open water clears `snappedTarget` and resets visual offset
    viewModel.updateTarget(
      coordinate: openWaterCoord,
      snappedTarget: nil,
      visualOffset: CGSize(width: 6, height: 6)
    )
    XCTAssertNil(viewModel.targetWaypointID)
    XCTAssertNil(viewModel.snappedTarget)
    XCTAssertEqual(viewModel.reticleVisualOffset, .zero)

    // 5. Dismiss clears `snappedTarget`
    viewModel.startAimingPreview(at: routePointCoord, snappedTarget: routeTarget)
    XCTAssertEqual(viewModel.snappedTarget, routeTarget)
    viewModel.dismiss()
    XCTAssertNil(viewModel.snappedTarget)
    XCTAssertNil(viewModel.targetWaypointID)
  }
}

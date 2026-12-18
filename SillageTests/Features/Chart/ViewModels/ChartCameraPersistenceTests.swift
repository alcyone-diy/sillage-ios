//
//  ChartCameraPersistenceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Observation
import Testing
@testable import Sillage

@MainActor
@Suite("Chart Camera Persistence & Equality Guards Tests")
struct ChartCameraPersistenceTests {

  private struct Fixture {
    let chartVM: ChartViewModel
    let preferencesService: MockPreferencesService
    let clock: TestClock<Duration>
  }

  private func makeFixture() throws -> Fixture {
    let db = try DatabaseManager.inMemory()
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let permissionService = PermissionService(
      positioningService: positioningService,
      notificationService: LocalNotificationService()
    )
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let clock = TestClock()
    let chartVM = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      clock: clock,
      autoStart: false
    )
    return Fixture(
      chartVM: chartVM,
      preferencesService: preferencesService,
      clock: clock
    )
  }

  @Test("scheduleThrottledCameraSave coalesces repeated auto-follow calls into one write per interval with latest state")
  func throttledCameraSaveCoalescesWindow() async throws {
    let fixture = try makeFixture()
    let interval = AppConstants.Map.autoFollowCameraSaveInterval

    // Simulate repeated auto-follow updates across the first half of the 20 s coalescing window
    for step in 0..<10 {
      fixture.chartVM.centerCoordinate = CLLocationCoordinate2D(
        latitude: 46.15 + Double(step) * 0.001,
        longitude: -1.15 - Double(step) * 0.001
      )
      fixture.chartVM.zoomLevel = 14.0
      fixture.chartVM.chartDirection = Measurement(value: Double(step) * 5.0, unit: .degrees)
      fixture.chartVM.scheduleThrottledCameraSave()
    }
    await fixture.clock.advance(by: .seconds(10))

    // Still inside the 20 s coalescing window -> no UserDefaults write yet
    #expect(fixture.preferencesService.saveCameraStateCallCount == 0)

    // Final update before window expiry
    let latestCoord = CLLocationCoordinate2D(latitude: 46.2000, longitude: -1.2000)
    fixture.chartVM.centerCoordinate = latestCoord
    fixture.chartVM.chartDirection = Measurement(value: 123.5, unit: .degrees)
    fixture.chartVM.scheduleThrottledCameraSave()

    // Advance remaining duration to complete the 20 s window
    await fixture.clock.advance(by: interval - .seconds(10))

    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
    #expect(fixture.preferencesService.savedCameraCoordinate?.latitude == latestCoord.latitude)
    #expect(fixture.preferencesService.savedCameraCoordinate?.longitude == latestCoord.longitude)
    #expect(fixture.preferencesService.savedCameraDirection == 123.5)

    // Advancing further with no new updates does not trigger duplicate saves
    await fixture.clock.advance(by: interval)
    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
  }

  @Test("Immediate saveCameraState flushes right away and cancels any pending throttled save")
  func immediateSaveCancelsPendingThrottle() async throws {
    let fixture = try makeFixture()
    let interval = AppConstants.Map.autoFollowCameraSaveInterval

    fixture.chartVM.centerCoordinate = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)
    fixture.chartVM.scheduleThrottledCameraSave()
    await fixture.clock.advance(by: .seconds(5))
    #expect(fixture.preferencesService.saveCameraStateCallCount == 0)

    // User gesture completes -> immediate save
    let gestureCoord = CLLocationCoordinate2D(latitude: 46.25, longitude: -1.25)
    fixture.chartVM.centerCoordinate = gestureCoord
    fixture.chartVM.saveCameraState()

    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
    #expect(fixture.preferencesService.savedCameraCoordinate?.latitude == gestureCoord.latitude)

    // Advancing past the original throttle deadline must not trigger a second save
    await fixture.clock.advance(by: interval)
    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
  }

  @Test("pauseForBackground flushes a pending throttled save immediately without writing when nothing is pending")
  func pauseForBackgroundFlushesPendingSaveOnly() async throws {
    let fixture = try makeFixture()
    let interval = AppConstants.Map.autoFollowCameraSaveInterval

    // Backgrounding when nothing is pending must NOT write default coordinates (preserves savedLatitude == nil)
    fixture.chartVM.pauseForBackground()
    #expect(fixture.preferencesService.saveCameraStateCallCount == 0)
    #expect(fixture.preferencesService.savedCameraCoordinate == nil)

    fixture.chartVM.resumeFromBackground()

    // Schedule a throttled auto-follow save, then enter `.background` before the timer fires
    let trackingCoord = CLLocationCoordinate2D(latitude: 46.18, longitude: -1.18)
    fixture.chartVM.centerCoordinate = trackingCoord
    fixture.chartVM.scheduleThrottledCameraSave()
    await fixture.clock.advance(by: .seconds(3))
    #expect(fixture.preferencesService.saveCameraStateCallCount == 0)

    fixture.chartVM.pauseForBackground()
    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
    #expect(fixture.preferencesService.savedCameraCoordinate?.latitude == trackingCoord.latitude)

    // Advancing past the old deadline must not trigger a duplicate write
    await fixture.clock.advance(by: interval)
    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
  }

  @Test("scheduleThrottledCameraSave persists immediately if already paused for background")
  func scheduleWhileBackgroundedPersistsImmediately() async throws {
    let fixture = try makeFixture()
    fixture.chartVM.pauseForBackground()

    let finalCoord = CLLocationCoordinate2D(latitude: 46.19, longitude: -1.19)
    fixture.chartVM.centerCoordinate = finalCoord
    fixture.chartVM.scheduleThrottledCameraSave()

    #expect(fixture.preferencesService.saveCameraStateCallCount == 1)
    #expect(fixture.preferencesService.savedCameraCoordinate?.latitude == finalCoord.latitude)
  }

  @Test("chartDirection and currentVisibleBounds skip @Observable invalidation when assigned equal values")
  func chartDirectionAndVisibleBoundsEqualityGuards() throws {
    let fixture = try makeFixture()
    let initialDirection = Measurement(value: 45.0, unit: UnitAngle.degrees)
    let initialBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.5),
      northEast: CLLocationCoordinate2D(latitude: 46.5, longitude: -1.0)
    )
    fixture.chartVM.chartDirection = initialDirection
    fixture.chartVM.currentVisibleBounds = initialBounds

    final class Flag: @unchecked Sendable { var triggered = false }

    // 1. Writing equal chartDirection must NOT trigger observation
    let sameDirectionFlag = Flag()
    withObservationTracking {
      _ = fixture.chartVM.chartDirection
    } onChange: {
      sameDirectionFlag.triggered = true
    }
    fixture.chartVM.chartDirection = Measurement(value: 45.0, unit: UnitAngle.degrees)
    #expect(sameDirectionFlag.triggered == false)

    // Writing a different chartDirection MUST trigger observation
    fixture.chartVM.chartDirection = Measurement(value: 90.0, unit: UnitAngle.degrees)
    #expect(sameDirectionFlag.triggered == true)

    // 2. Writing equal currentVisibleBounds must NOT trigger observation
    let sameBoundsFlag = Flag()
    withObservationTracking {
      _ = fixture.chartVM.currentVisibleBounds
    } onChange: {
      sameBoundsFlag.triggered = true
    }
    fixture.chartVM.currentVisibleBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.5),
      northEast: CLLocationCoordinate2D(latitude: 46.5, longitude: -1.0)
    )
    #expect(sameBoundsFlag.triggered == false)

    // Writing different bounds MUST trigger observation
    fixture.chartVM.currentVisibleBounds = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.1, longitude: -1.5),
      northEast: CLLocationCoordinate2D(latitude: 46.6, longitude: -1.0)
    )
    #expect(sameBoundsFlag.triggered == true)
  }
}

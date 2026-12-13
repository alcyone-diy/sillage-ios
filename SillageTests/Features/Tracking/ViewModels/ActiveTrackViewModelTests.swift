//
//  ActiveTrackViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import CoreLocation
import Foundation
@testable import Sillage

@MainActor
@Suite("Active Track View Model Tests")
struct ActiveTrackViewModelTests {
  
  // MARK: - Mocks & Helpers
  
  class MockBackgroundLocationToken: BackgroundLocationToken {
    let onInvalidate: (() -> Void)?
    init(onInvalidate: (() -> Void)? = nil) {
      self.onInvalidate = onInvalidate
    }
    func invalidate() {
      onInvalidate?()
    }
  }

  @MainActor
  class MockPositioningService: PositioningService, Sendable {
    private var locationContinuations: [UUID: AsyncStream<PositioningState>.Continuation] = [:]

    var locationUpdates: AsyncStream<PositioningState> {
      let (stream, continuation) = AsyncStream.makeStream(of: PositioningState.self)
      let id = UUID()
      locationContinuations[id] = continuation
      continuation.onTermination = { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          self?.locationContinuations.removeValue(forKey: id)
        }
      }
      return stream
    }

    var subscriberCount: Int {
      locationContinuations.count
    }

    var isSubscribed: Bool {
      !locationContinuations.isEmpty
    }

    var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 5, unit: .meters))
    let (authorizationStatusStream, authContinuation) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
    
    var currentAuthorizationStatus: PositioningAuthorizationStatus = .authorizedAlways
    var lastKnownLocation: NavigationFix?

    private final class MockLocationUpdateToken: LocationUpdateToken {
      let onInvalidate: () -> Void
      init(onInvalidate: @escaping () -> Void) {
        self.onInvalidate = onInvalidate
      }
      func invalidate() {
        onInvalidate()
      }
    }
    
    func requestAuthorization() {}
    
    func requestLocationUpdates() -> any LocationUpdateToken {
      return MockLocationUpdateToken {}
    }
    
    func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {}
    func removeDistanceFilter(for identifier: String) {}
    
    func requestBackgroundLocation() -> any BackgroundLocationToken {
      return MockBackgroundLocationToken {}
    }
    
    func emit(fix: NavigationFix) {
      for continuation in locationContinuations.values {
        continuation.yield(.active(fix))
      }
    }
  }


  func createNavigationFix(
    latitude: CLLocationDegrees,
    longitude: CLLocationDegrees,
    speed: Double = 5,
    accuracy: Double = 5,
    timestamp: Date = Date()
  ) -> NavigationFix {
    return NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      horizontalAccuracy: Measurement(value: accuracy, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: Measurement(value: speed, unit: .metersPerSecond),
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }


  @Test("Stopping recording automatically displays saved track on chart")
  func testAutoDisplaySavedTrackOnStop() async throws {
    let databaseManager = try DatabaseManager.inMemory()
    let trackService = TrackService(databaseManager: databaseManager)
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    preferencesService.clearAll()
    let messageService = MessageService()
    let notificationService = MockNotificationService()
    let permissionService = PermissionService(
      positioningService: positioningService,
      notificationService: notificationService
    )

    let trackRecordingService = TrackRecordingService(
      positioningService: positioningService,
      databaseManager: databaseManager,
      preferencesService: preferencesService,
      messageService: messageService
    )

    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let anchorViewModel = AnchorViewModel(anchorService: anchorService)
    let mockAuthService = MockGeoGarageAuthService()
    let waypointService = WaypointService(databaseManager: databaseManager)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: databaseManager,
      instrumentDampingService: instrumentDampingService
    )

    let chartViewModel = ChartViewModel(
      positioningService: positioningService,
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      authService: mockAuthService,
      anchorService: anchorService,
      anchorViewModel: anchorViewModel,
      trackService: trackService,
      trackRecordingService: trackRecordingService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService,
      messageService: messageService,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )

    let activeTrackViewModel = ActiveTrackViewModel(
      trackRecordingService: trackRecordingService,
      permissionService: permissionService
    )

    #expect(chartViewModel.displayedTrackSessionID == nil)
    #expect(chartViewModel.savedTrackVisualState == nil)

    try await waitUntil { positioningService.subscriberCount >= 1 }
    let initialSubscribers = positioningService.subscriberCount

    // 1. Start recording
    activeTrackViewModel.toggleRecording()

    try await waitUntil {
      trackRecordingService.state == .waitingForFix && positioningService.subscriberCount > initialSubscribers
    }

    // 2. Feed GPS fixes
    let baseTime = Date()
    let fix1 = createNavigationFix(latitude: 48.8566, longitude: 2.3522, timestamp: baseTime)
    positioningService.emit(fix: fix1)
    try await waitUntil { trackRecordingService.trackPoints.count >= 1 }

    let fix2 = createNavigationFix(latitude: 48.8576, longitude: 2.3532, timestamp: baseTime.addingTimeInterval(5))
    positioningService.emit(fix: fix2)
    try await waitUntil { trackRecordingService.trackPoints.count >= 2 }

    let fix3 = createNavigationFix(latitude: 48.8586, longitude: 2.3542, timestamp: baseTime.addingTimeInterval(10))
    positioningService.emit(fix: fix3)
    try await waitUntil { trackRecordingService.trackPoints.count >= 3 }

    #expect(activeTrackViewModel.isRecording == true)

    // 3. Stop recording
    activeTrackViewModel.toggleRecording()

    try await waitUntil {
      trackRecordingService.state == .idle && chartViewModel.displayedTrackSessionID != nil
    }

    // 4. Assert that track is saved and automatically displayed on the chart
    let savedID = activeTrackViewModel.recentlySavedSessionID
    #expect(savedID != nil)
    #expect(chartViewModel.displayedTrackSessionID == savedID)
    #expect(chartViewModel.savedTrackVisualState != nil)
    #expect(chartViewModel.savedTrackVisualState?.segments.isEmpty == false)
  }
}

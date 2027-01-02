//
//  AnchorAlarmViewHeaderTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-01.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@Suite("AnchorAlarmView Primary Header Alerts")
@MainActor
struct AnchorAlarmViewHeaderTests {
  @Test("Degraded initial drop accuracy banner shows while dropped and clears once armed")
  func degradedInitialDropBannerScopedToDroppedState() {
    let degradedDrop = Measurement<UnitLength>(value: 21.0, unit: .meters)
    let healthyLive = Measurement<UnitLength>(value: 5.0, unit: .meters)

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .dropped,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: degradedDrop,
        gpsAccuracy: healthyLive,
        anchorDropError: nil
      ) == .degradedInitialDrop(degradedDrop)
    )

    // Once armed, historical drop accuracy must not remain as a permanent banner.
    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .armed,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: degradedDrop,
        gpsAccuracy: healthyLive,
        anchorDropError: nil
      ) == nil
    )

    // At the exact 15 m threshold (not strictly greater), no degraded banner is shown.
    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .dropped,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: Measurement(value: 15.0, unit: .meters),
        gpsAccuracy: healthyLive,
        anchorDropError: nil
      ) == nil
    )
  }

  @Test("While armed, live degraded GPS accuracy is surfaced instead of being masked by historical drop accuracy")
  func armedLiveDegradedGPSSurfacesOverHistoricalDropAccuracy() {
    let degradedDrop = Measurement<UnitLength>(value: 21.0, unit: .meters)
    let degradedLive = Measurement<UnitLength>(value: 38.0, unit: .meters)

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .armed,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: degradedDrop,
        gpsAccuracy: degradedLive,
        anchorDropError: nil
      ) == .degradedLiveGPS(degradedLive)
    )
  }

  @Test("Manual adjustment (nil initialAccuracy) clears initial drop banner while preserving live GPS warnings")
  func manualAdjustmentClearsInitialDropBanner() {
    let healthyLive = Measurement<UnitLength>(value: 6.0, unit: .meters)
    let degradedLive = Measurement<UnitLength>(value: 24.0, unit: .meters)

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .dropped,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: nil,
        gpsAccuracy: healthyLive,
        anchorDropError: nil
      ) == nil
    )

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .dropped,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: nil,
        gpsAccuracy: degradedLive,
        anchorDropError: nil
      ) == .degradedLiveGPS(degradedLive)
    )
  }

  @Test("Higher-priority alerts (pending position, active alarm, uncertain signal) override accuracy banners")
  func alertPriorityOrder() {
    let degradedDrop = Measurement<UnitLength>(value: 25.0, unit: .meters)
    let degradedLive = Measurement<UnitLength>(value: 40.0, unit: .meters)

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .droppedPendingPosition,
        alarmReasonDescription: nil,
        isSignalUncertain: true,
        initialAccuracy: degradedDrop,
        gpsAccuracy: degradedLive,
        anchorDropError: "Error"
      ) == .pendingPosition
    )

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .alarm(reason: .gpsSignalLost),
        alarmReasonDescription: "GPS signal lost",
        isSignalUncertain: true,
        initialAccuracy: degradedDrop,
        gpsAccuracy: degradedLive,
        anchorDropError: "Error"
      ) == .activeAlarm("GPS signal lost")
    )

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .armed,
        alarmReasonDescription: nil,
        isSignalUncertain: true,
        initialAccuracy: degradedDrop,
        gpsAccuracy: degradedLive,
        anchorDropError: "Error"
      ) == .signalUncertain
    )

    #expect(
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: .setup,
        alarmReasonDescription: nil,
        isSignalUncertain: false,
        initialAccuracy: nil,
        gpsAccuracy: Measurement(value: 5.0, unit: .meters),
        anchorDropError: "Drop failed"
      ) == .dropError("Drop failed")
    )
  }

  @Test("Real service chain: degraded drop -> armed shows live degraded GPS -> disarm does not resurface initial banner")
  func realServiceChainDropArmDisarmLifecycle() async throws {
    let positioning = MockPositioningService()
    let preferences = MockPreferencesService()
    preferences.clearAll()
    let notifications = MockNotificationService()
    let permissions = MockPermissionService()
    let monitoring = MockBackgroundMonitoringService()
    let stateStore = MockAnchorStateStore()
    let audio = MockAlarmAudioService()
    let service = AnchorService(
      positioningService: positioning,
      preferencesService: preferences,
      notificationService: notifications,
      permissionService: permissions,
      backgroundMonitoringService: monitoring,
      alarmAudioService: audio,
      stateStore: stateStore
    )
    let viewModel = AnchorViewModel(anchorService: service)

    let anchorCoord = CLLocationCoordinate2D(latitude: 47.5, longitude: -3.2)
    let dropAccuracy = Measurement<UnitLength>(value: 21.0, unit: .meters)
    let liveDegradedAccuracy = Measurement<UnitLength>(value: 32.0, unit: .meters)
    let healthyAccuracy = Measurement<UnitLength>(value: 5.0, unit: .meters)

    func resolvedAlert() -> AnchorAlarmView.PrimaryHeaderAlert? {
      AnchorAlarmView.resolvePrimaryHeaderAlert(
        state: viewModel.state,
        alarmReasonDescription: viewModel.alarmReasonDescription,
        isSignalUncertain: viewModel.isSignalUncertain,
        initialAccuracy: viewModel.initialAccuracy,
        gpsAccuracy: viewModel.gpsAccuracy,
        anchorDropError: viewModel.anchorDropError
      )
    }

    // 1. Degraded immediate drop shows the pre-arm initial-accuracy warning.
    service.drop(
      coordinate: anchorCoord,
      radius: Measurement(value: 100.0, unit: .meters),
      initialAccuracy: dropAccuracy
    )
    try await waitUntil { viewModel.state == .dropped && viewModel.initialAccuracy == dropAccuracy }
    #expect(resolvedAlert() == .degradedInitialDrop(dropAccuracy))

    // 2. Arming clears initialAccuracy and lets live degraded GPS surface without being masked.
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 100.0, unit: .meters))
    positioning.simulateFix(
      NavigationFix(
        coordinate: anchorCoord,
        horizontalAccuracy: liveDegradedAccuracy,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: Date()
      )
    )
    try await waitUntil { viewModel.state == .armed && viewModel.gpsAccuracy == liveDegradedAccuracy }
    #expect(viewModel.initialAccuracy == nil)
    #expect(resolvedAlert() == .degradedLiveGPS(liveDegradedAccuracy))

    // 3. When live GPS recovers while armed, the header clears completely.
    positioning.simulateFix(
      NavigationFix(
        coordinate: anchorCoord,
        horizontalAccuracy: healthyAccuracy,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: Date()
      )
    )
    try await waitUntil { viewModel.gpsAccuracy == healthyAccuracy }
    #expect(resolvedAlert() == nil)

    // 4. Disarming back to .dropped must not resurface the historical drop-accuracy banner.
    service.disarm()
    try await waitUntil { viewModel.state == .dropped }
    #expect(viewModel.initialAccuracy == nil)
    #expect(resolvedAlert() == nil)
  }

  @Test("Secondary alarm banners surface silence on drag/poorAccuracy, suppress contradictory silence on gpsLost, and show degraded GPS on drag")
  func secondaryAlarmBannerResolution() {
    let dragState = AnchorPresentationState.alarm(
      reason: .distanceExceeded(
        distance: Measurement(value: 70.0, unit: .meters),
        radius: Measurement(value: 40.0, unit: .meters)
      )
    )
    let poorAccuracyState = AnchorPresentationState.alarm(
      reason: .poorAccuracy(
        accuracy: Measurement(value: 35.0, unit: .meters),
        requiredAccuracy: Measurement(value: 20.0, unit: .meters)
      )
    )
    let gpsLostState = AnchorPresentationState.alarm(reason: .gpsSignalLost)

    // Signal silence takes priority over degraded GPS during `.drag` and `.poorAccuracy`.
    #expect(
      AnchorAlarmView.resolveSecondaryAlarmBanner(
        state: dragState,
        isSignalUncertain: true,
        dragDegradedGpsDescription: "GPS accuracy degraded (±35 m)"
      ) == .signalUncertain
    )
    #expect(
      AnchorAlarmView.resolveSecondaryAlarmBanner(
        state: poorAccuracyState,
        isSignalUncertain: true,
        dragDegradedGpsDescription: nil
      ) == .signalUncertain
    )

    // Never show "GPS-loss alarm imminent" under an already-active `.gpsSignalLost` alarm.
    #expect(
      AnchorAlarmView.resolveSecondaryAlarmBanner(
        state: gpsLostState,
        isSignalUncertain: true,
        dragDegradedGpsDescription: nil
      ) == nil
    )

    // Degraded GPS surfaces as secondary warning while `.drag` remains primary.
    #expect(
      AnchorAlarmView.resolveSecondaryAlarmBanner(
        state: dragState,
        isSignalUncertain: false,
        dragDegradedGpsDescription: "GPS accuracy degraded (±35 m)"
      ) == .degradedGps("GPS accuracy degraded (±35 m)")
    )

    // Outside `.alarm`, secondary alarm banners never appear.
    #expect(
      AnchorAlarmView.resolveSecondaryAlarmBanner(
        state: .armed,
        isSignalUncertain: true,
        dragDegradedGpsDescription: "GPS accuracy degraded (±35 m)"
      ) == nil
    )
  }
}

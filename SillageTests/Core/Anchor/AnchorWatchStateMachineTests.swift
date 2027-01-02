//
//  AnchorWatchStateMachineTests.swift
//  Alcyone SillageTests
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
@Suite("AnchorWatchStateMachine Pure Safety Transitions")
struct AnchorWatchStateMachineTests {
  private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
  private let anchorCoord = CLLocationCoordinate2D(latitude: 0.0, longitude: 179.9998)
  private let radius = Measurement(value: 40.0, unit: UnitLength.meters)

  private func makeFix(
    lat: Double,
    lon: Double,
    accuracyMeters: Double = 5.0,
    offsetSeconds: TimeInterval = 0
  ) -> NavigationFix {
    NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: baseDate.addingTimeInterval(offsetSeconds)
    )
  }

  @Test("Pending drop waits for accurate live fix, then arming requests monitoring, watchdog, and permissions")
  func pendingDropResolutionAndArmEffects() {
    var machine = AnchorWatchStateMachine()
    let t0 = ContinuousClock.now

    let dropEffects = machine.drop(radius: radius, lastKnownLocation: nil, now: baseDate)
    #expect(machine.status == .droppedPendingPosition)
    #expect(dropEffects.persistence == .immediate)
    #expect(dropEffects.monitoring == .syncActiveSession)
    #expect(dropEffects.shouldNotify)

    // Inaccurate fix leaves drop pending.
    let inaccurate = makeFix(lat: anchorCoord.latitude, lon: anchorCoord.longitude, accuracyMeters: 30.0)
    _ = machine.processIncomingFix(inaccurate, quality: .active, now: baseDate, monotonicNow: t0, isWatchdogRunning: false)
    #expect(machine.status == .droppedPendingPosition)

    // Accurate fresh fix locks anchor position and persists immediately.
    let accurate = makeFix(lat: anchorCoord.latitude, lon: anchorCoord.longitude, accuracyMeters: 6.0, offsetSeconds: 1)
    let resolveEffects = machine.processIncomingFix(
      accurate,
      quality: .active,
      now: baseDate.addingTimeInterval(1),
      monotonicNow: t0.advanced(by: .seconds(1)),
      isWatchdogRunning: false
    )
    #expect(machine.status == .dropped)
    #expect(resolveEffects.persistence == .immediate)

    // Arming starts monitoring watchdog, pre-warms alert orchestrator, and requests permissions.
    let armEffects = machine.arm(coordinate: anchorCoord, radius: radius)
    #expect(machine.status == .armed)
    #expect(machine.monitoringDistanceFilter == .unfiltered)
    #expect(armEffects.signalWatchdog == .restart(mode: .monitoring))
    #expect(armEffects.alert == .prepareForWatch)
    #expect(armEffects.shouldRequestArmingPermissions)
    #expect(armEffects.persistence == .immediate)
  }

  @Test("Real drag across ±180° overrides silenced GPS-lost alarm and immediately unmutes")
  func dragAcrossAntiMeridianOverridesSilencedGpsLost() throws {
    var machine = AnchorWatchStateMachine()
    let t0 = ContinuousClock.now
    _ = machine.arm(coordinate: anchorCoord, radius: radius)

    // Silence watchdog expires -> `.gpsSignalLost`, no stale distance retained.
    let uncertainEffects = machine.handleSignalWatchdogUncertain()
    #expect(machine.isSignalUncertain)
    #expect(uncertainEffects.shouldNotify)

    let lostEffects = machine.handleSignalWatchdogExpired(now: baseDate.addingTimeInterval(60))
    #expect(machine.status == .alarm(reason: .gpsSignalLost))
    #expect(machine.latestFix == nil)
    #expect(machine.currentDistance == nil)
    #expect(!machine.isSignalUncertain)
    #expect(lostEffects.alert == .trigger(reason: .gpsSignalLost, isResumed: false))

    // Skipper silences GPS-lost alarm.
    let silenceEffects = machine.silenceAlarm()
    #expect(machine.isMuted)
    #expect(silenceEffects.alert == .stopAll(clearNotifications: true))

    // Poor-accuracy fix during `.gpsSignalLost` keeps telemetry redacted and starts recovery timer.
    let poorFix = makeFix(lat: anchorCoord.latitude, lon: anchorCoord.longitude, accuracyMeters: 45.0, offsetSeconds: 61)
    let poorEffects = machine.processIncomingFix(
      poorFix,
      quality: .active,
      now: baseDate.addingTimeInterval(61),
      monotonicNow: t0.advanced(by: .seconds(61)),
      isWatchdogRunning: false
    )
    #expect(machine.latestFix == nil)
    #expect(machine.currentDistance == nil)
    #expect(poorEffects.gpsLostRecovery == .start)

    // Accurate live fix across ±180° (~66 m east of anchor, outside 40 m radius) immediately escalates unmuted.
    let dragFix = makeFix(lat: 0.0, lon: -179.9996, accuracyMeters: 6.0, offsetSeconds: 62)
    let dragEffects = machine.processIncomingFix(
      dragFix,
      quality: .active,
      now: baseDate.addingTimeInterval(62),
      monotonicNow: t0.advanced(by: .seconds(62)),
      isWatchdogRunning: false
    )
    #expect(machine.status.alarmReason?.kind == .drag)
    #expect(!machine.isMuted)
    #expect(machine.currentDistance != nil)
    #expect(dragEffects.gpsLostRecovery == .cancel)
    #expect(dragEffects.signalWatchdog == .restart(mode: .monitoring))
    if case .trigger(let reason, let isResumed) = dragEffects.alert {
      #expect(reason.kind == .drag)
      #expect(!isResumed)
    } else {
      Issue.record("Expected unmuted drag alert trigger, got \(dragEffects.alert)")
    }
  }

  @Test("Degraded fix within radius/2 triggers immediate drag without waiting for debounce")
  func degradedFixWithinRadiusHalfTriggersImmediateDrag() {
    var machine = AnchorWatchStateMachine()
    let largeRadius = Measurement(value: 200.0, unit: UnitLength.meters) // requiredAccuracy = 100 m
    _ = machine.arm(coordinate: anchorCoord, radius: largeRadius)

    // Accuracy 70 m (> 50 m positioning threshold -> `.degraded`, but <= 100 m required) at ~250 m north.
    let degradedDragFix = makeFix(
      lat: anchorCoord.latitude + 0.00225,
      lon: anchorCoord.longitude,
      accuracyMeters: 70.0,
      offsetSeconds: 1
    )
    let effects = machine.processIncomingFix(
      degradedDragFix,
      quality: .degraded,
      now: baseDate.addingTimeInterval(1),
      monotonicNow: ContinuousClock.now,
      isWatchdogRunning: true
    )

    #expect(machine.status.alarmReason?.kind == .drag)
    #expect(machine.isSensorDegraded)
    #expect(machine.degradedState == .elapsed)
    if case .trigger(let reason, _) = effects.alert {
      #expect(reason.kind == .drag)
    } else {
      Issue.record("Expected immediate drag alarm on degraded fix within radius/2")
    }
  }

  @Test("Five consecutive live accurate in-circle fixes auto-resolve alarm; degraded fix or 10 s silence resets streak")
  func autoResolveHysteresisAndInterruptions() {
    var machine = AnchorWatchStateMachine()
    let t0 = ContinuousClock.now
    _ = machine.arm(coordinate: anchorCoord, radius: radius)

    // Trigger drag first (~80 m north).
    let outsideFix = makeFix(lat: anchorCoord.latitude + 0.00072, lon: anchorCoord.longitude, accuracyMeters: 5.0, offsetSeconds: 1)
    _ = machine.processIncomingFix(outsideFix, quality: .active, now: baseDate.addingTimeInterval(1), monotonicNow: t0, isWatchdogRunning: true)
    #expect(machine.status.alarmReason?.kind == .drag)

    // 3 good fixes inside circle -> still alarming with progress 3/5.
    for step in 1...3 {
      let insideFix = makeFix(lat: anchorCoord.latitude, lon: anchorCoord.longitude, accuracyMeters: 5.0, offsetSeconds: TimeInterval(1 + step))
      _ = machine.processIncomingFix(
        insideFix,
        quality: .active,
        now: baseDate.addingTimeInterval(TimeInterval(1 + step)),
        monotonicNow: t0.advanced(by: .seconds(step)),
        isWatchdogRunning: true
      )
    }
    #expect(machine.autoResolveProgress == AnchorAutoResolveProgress(currentFixes: 3, requiredFixes: 5))

    // 10 s silence uncertainty breaks the consecutive streak.
    _ = machine.handleSignalWatchdogUncertain()
    #expect(machine.autoResolveProgress == nil)
    #expect(machine.isSignalUncertain)

    // 5 fresh accurate fixes inside circle auto-resolve cleanly to `.armed`.
    var finalEffects = AnchorWatchEffects()
    for step in 1...AnchorWatchStateMachine.fixesInsideCircleToResolve {
      let t = TimeInterval(20 + step)
      let insideFix = makeFix(lat: anchorCoord.latitude, lon: anchorCoord.longitude, accuracyMeters: 5.0, offsetSeconds: t)
      finalEffects = machine.processIncomingFix(
        insideFix,
        quality: .active,
        now: baseDate.addingTimeInterval(t),
        monotonicNow: t0.advanced(by: .seconds(20 + step)),
        isWatchdogRunning: true
      )
    }

    #expect(machine.status == .armed)
    #expect(!machine.isMuted)
    #expect(!machine.isSignalUncertain)
    #expect(machine.autoResolveProgress == nil)
    #expect(finalEffects.alert == .stopAll(clearNotifications: true))
    #expect(finalEffects.persistence == .immediate)
    #expect(finalEffects.signalWatchdog == .restart(mode: .monitoring))
  }
}

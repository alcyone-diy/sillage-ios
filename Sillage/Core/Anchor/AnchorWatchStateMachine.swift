//
//  AnchorWatchStateMachine.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import OSLog

/// Pure, synchronous domain state machine for Alcyone Sillage's Anchor Watch (`SAFETY_INVARIANTS.md` §1 & §2).
///
/// Composes `AnchorFixFreshnessPolicy`, `AnchorAlarmEpisode`, `AnchorDegradedSignalPolicy`, and
/// `AnchorEvaluator` without performing any async work, disk I/O, or platform service calls (logging only via `OSLog`).
/// Every mutating transition returns explicit `AnchorWatchEffects` executed in strict safety order by `AnchorService`.
public struct AnchorWatchStateMachine: Sendable {
  /// Single source of truth alias for consecutive accurate fixes inside the circle needed to auto-resolve.
  nonisolated public static var fixesInsideCircleToResolve: Int {
    AnchorAlarmEpisode.fixesInsideCircleToResolve
  }

  private enum DegradedEvaluationSource {
    case incomingDegradedFix
    case debounceTimerExpired
  }

  // MARK: - Domain State

  public private(set) var activeWatch: AnchorWatch?
  public private(set) var status: AnchorStatus
  public private(set) var isSignalUncertain: Bool = false
  public private(set) var latestFix: NavigationFix?
  public private(set) var currentDistance: Measurement<UnitLength>?
  public private(set) var gpsAccuracy: Measurement<UnitLength>?

  private var alarmEpisode: AnchorAlarmEpisode
  private var degradedPolicy = AnchorDegradedSignalPolicy()
  private var freshnessPolicy = AnchorFixFreshnessPolicy()
  private let evaluator = AnchorEvaluator()

  private let deferAlarmAlertResume: Bool
  private let timing: AnchorWatchTimingConfig

  public var alarmPeaks: AnchorAlarmPeaks { alarmEpisode.peaks }
  public var isMuted: Bool { alarmEpisode.isMuted }
  public var isSensorDegraded: Bool { degradedPolicy.isSensorDegraded }
  public var degradedState: AnchorDegradedSignalPolicy.DegradedSignalState { degradedPolicy.degradedState }
  public var gpsLostRecoveryState: AnchorDegradedSignalPolicy.GpsLostRecoveryState { degradedPolicy.gpsLostRecoveryState }
  public var alarmReason: AnchorAlarmReason? { status.alarmReason }

  public var autoResolveProgress: AnchorAutoResolveProgress? {
    alarmEpisode.autoResolveProgress(for: status)
  }

  public var sessionData: AnchorSessionData {
    AnchorSessionData(activeWatch: activeWatch, status: status, alarmPeaks: alarmEpisode.peaks)
  }

  /// Distance filter required for background monitoring in the current status.
  /// Why `.unfiltered` once armed: any distance filter silences a stationary vessel, making a frozen GNSS stream
  /// indistinguishable from normal anchorage. Before arming and after disarming, 1 m suffices for passive telemetry.
  public var monitoringDistanceFilter: PositioningDistanceFilter {
    switch status {
    case .armed, .alarm:
      return .unfiltered
    case .inactive, .droppedPendingPosition, .dropped:
      return .distance(Measurement(value: 1.0, unit: .meters))
    }
  }

  /// Desired silence-watchdog operating mode for the current watch state, or `nil` when watchdog must not run.
  public var desiredWatchdogMode: AnchorSignalWatchdogMode? {
    switch status {
    case .armed:
      return .monitoring
    case .alarm(let reason):
      switch reason {
      case .debugSimulation:
        return nil
      case .distanceExceeded, .poorAccuracy:
        return .monitoring
      case .gpsSignalLost:
        return alarmEpisode.hasActiveInCircleStreak ? .gpsLostRecovery : nil
      }
    case .inactive, .droppedPendingPosition, .dropped:
      return nil
    }
  }

  public init(
    initialSession: AnchorSessionData = AnchorSessionData(),
    deferAlarmAlertResume: Bool = false,
    timing: AnchorWatchTimingConfig = .default
  ) {
    self.activeWatch = initialSession.activeWatch
    self.status = initialSession.status
    self.alarmEpisode = AnchorAlarmEpisode(peaks: initialSession.alarmPeaks)
    self.deferAlarmAlertResume = deferAlarmAlertResume
    self.timing = timing
  }

  public func makeState(setupPreview: AnchorSetupPreview?) -> AnchorState {
    AnchorState(
      activeWatch: activeWatch,
      status: status,
      currentDistance: currentDistance,
      latestFix: latestFix,
      gpsAccuracy: gpsAccuracy,
      isMuted: isMuted,
      isSensorDegraded: isSensorDegraded,
      isSignalUncertain: isSignalUncertain,
      alarmPeaks: alarmPeaks,
      autoResolveProgress: autoResolveProgress,
      setupPreview: setupPreview
    )
  }

  /// Returns the freshest available fix among `latestFix` and `lastKnownLocation` within `maxDropFixAge`.
  public func bestAvailableFix(lastKnownLocation: NavigationFix?, now: Date) -> NavigationFix? {
    AnchorFixFreshnessPolicy.bestAvailableFix(candidates: [latestFix, lastKnownLocation], now: now)
  }

  // MARK: - Setup Hydration & Cleanup

  @discardableResult
  public mutating func hydrateSetupFixIfInactive(lastKnownLocation: NavigationFix?, now: Date) -> Bool {
    guard status == .inactive, latestFix == nil,
          let fix = bestAvailableFix(lastKnownLocation: lastKnownLocation, now: now) else {
      return false
    }
    latestFix = fix
    gpsAccuracy = fix.horizontalAccuracy
    return true
  }

  /// Drops cached position and distance once the GPS stream is stopped or lost (`SAFETY_INVARIANTS.md` §1).
  public mutating func discardLatestFix() {
    latestFix = nil
    gpsAccuracy = nil
    currentDistance = nil
    freshnessPolicy.resetPendingDropBaseline()
  }

  // MARK: - Session Lifecycle Commands

  public mutating func prepareResume() -> AnchorWatchEffects {
    guard status != .inactive else { return AnchorWatchEffects() }
    var effects = AnchorWatchEffects()
    let statusLabel = status.logLabel
    let reasonSummary = AnchorAlarmDiagnostics.formatOptionalReason(alarmReason)
    let muted = isMuted
    Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Resuming anchor watch from persisted state (status: \(statusLabel, privacy: .public), reason: \(reasonSummary, privacy: .public), isMuted: \(muted, privacy: .public)).")
    effects.monitoring = .syncActiveSession

    switch status {
    case .armed:
      effects.alert = .prepareForWatch
      effects.signalWatchdog = .restart(mode: .monitoring)
    case .alarm(let reason):
      if let mode = desiredWatchdogMode {
        effects.signalWatchdog = .restart(mode: mode)
      }
      if !isMuted {
        if deferAlarmAlertResume {
          Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Deferring persisted .alarm restart until bootstrap completes (reason: \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public)).")
          alarmEpisode.deferPersistedAlarmResume()
        } else {
          Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM RE-TRIGGERED [persisted relaunch] — \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public) | Details: Resumed persisted .alarm state from disk while unmuted.")
          effects.alert = .trigger(reason: reason, isResumed: true)
        }
      } else {
        Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Persisted .alarm anchor watch is muted; not restarting alert.")
      }
    case .inactive, .droppedPendingPosition, .dropped:
      break
    }

    return effects
  }

  public mutating func drop(
    coordinate: CLLocationCoordinate2D? = nil,
    radius: Measurement<UnitLength>,
    initialAccuracy: Measurement<UnitLength>? = nil,
    lastKnownLocation: NavigationFix?,
    now: Date
  ) -> AnchorWatchEffects {
    var effects = AnchorWatchEffects()
    // Intentionally accepts a degraded immediate fix (kept in `initialAccuracy` for the warning banner and manual
    // adjustment): deferring the lock while backing down on the chain would place the anchor far from where it fell.
    let fixToUse = (coordinate != nil) ? nil : bestAvailableFix(lastKnownLocation: lastKnownLocation, now: now)
    freshnessPolicy.resetPendingDrop()
    let resolvedCoordinate = coordinate ?? fixToUse?.coordinate
    let resolvedAccuracy = initialAccuracy ?? fixToUse?.horizontalAccuracy

    if let coord = resolvedCoordinate {
      if let accuracy = resolvedAccuracy {
        let formattedAccuracy = accuracy.marineAnchorDistanceFormatted()
        Logger.anchor.info("⚓️ Dropping anchor at (\(coord.latitude, privacy: .public), \(coord.longitude, privacy: .public)) with accuracy \(formattedAccuracy, privacy: .public)")
      } else {
        Logger.anchor.info("⚓️ Dropping anchor at (\(coord.latitude, privacy: .public), \(coord.longitude, privacy: .public)) with unknown accuracy")
      }
      activeWatch = AnchorWatch(coordinate: coord, radius: radius, initialAccuracy: resolvedAccuracy)
      status = .dropped
    } else {
      Logger.anchor.warning("⚓️ No fresh GPS fix (<= \(AnchorFixFreshnessPolicy.maxDropFixAge, privacy: .public)s) available at drop time. Transitioning to pending position state (.droppedPendingPosition)")
      activeWatch = AnchorWatch(coordinate: nil, radius: radius, initialAccuracy: nil)
      status = .droppedPendingPosition
    }

    resetWatchTransientState(resetWatermark: true, effects: &effects)
    effects.requestPersistence(.immediate)
    effects.monitoring = .syncActiveSession
    effects.shouldNotify = true
    return effects
  }

  public mutating func update(radius: Measurement<UnitLength>) -> AnchorWatchEffects {
    guard let watch = activeWatch else { return AnchorWatchEffects() }
    Logger.anchor.info("⚓️ Updating anchor radius to \(radius.value, privacy: .public) \(radius.unit.symbol, privacy: .public)")
    activeWatch = watch.withRadius(radius)
    var effects = AnchorWatchEffects()
    effects.requestPersistence(.immediate)
    effects.shouldNotify = true
    return effects
  }

  public mutating func adjustAnchorPosition(to newCoordinate: CLLocationCoordinate2D) -> AnchorWatchEffects {
    guard let watch = activeWatch else { return AnchorWatchEffects() }
    Logger.anchor.info("⚓️ Manually adjusting anchor position to (\(newCoordinate.latitude, privacy: .public), \(newCoordinate.longitude, privacy: .public))")
    var effects = AnchorWatchEffects()
    alarmEpisode.resetInCircleStreak()
    activeWatch = watch.withManualCoordinate(newCoordinate)

    if status.alarmReason?.kind == .gpsLost {
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false, effects: &effects)
    } else {
      let recalculated = latestFix.flatMap { newCoordinate.geodesicDistance(to: $0.coordinate) }
      if latestFix != nil {
        currentDistance = recalculated
      }
      alarmEpisode.updateDragPeakAfterManualAdjustment(
        recalculatedDistance: recalculated,
        fixAccuracy: latestFix?.horizontalAccuracy,
        status: status,
        watchRadius: watch.radius
      )
    }

    effects.requestPersistence(.immediate)
    effects.shouldNotify = true
    return effects
  }

  public mutating func arm(coordinate: CLLocationCoordinate2D, radius: Measurement<UnitLength>) -> AnchorWatchEffects {
    Logger.anchor.info("⚓️ Arming anchor watch at (\(coordinate.latitude, privacy: .public), \(coordinate.longitude, privacy: .public)). Radius: \(radius.value, privacy: .public) \(radius.unit.symbol, privacy: .public)")
    var effects = AnchorWatchEffects()

    // Arming explicitly acknowledges the dropped position, so clear `initialAccuracy` (preventing pre-arm banner on disarm).
    activeWatch = AnchorWatch(
      coordinate: coordinate,
      radius: radius,
      initialAccuracy: nil,
      swingHistory: activeWatch?.swingHistory ?? []
    )
    status = .armed
    resetWatchTransientState(resetWatermark: true, effects: &effects)

    effects.requestPersistence(.immediate)
    effects.shouldRequestArmingPermissions = true
    effects.monitoring = .syncActiveSession
    effects.signalWatchdog = .restart(mode: .monitoring)
    effects.alert = .prepareForWatch
    effects.shouldNotify = true
    return effects
  }

  public mutating func disarm() -> AnchorWatchEffects {
    Logger.anchor.info("⚓️ Disarming anchor watch (reverting to dropped state).")
    var effects = AnchorWatchEffects()

    // Clear any legacy persisted `initialAccuracy` so disarming never resurfaces the pre-arm degraded-drop banner.
    if let watch = activeWatch, watch.initialAccuracy != nil {
      activeWatch = watch.clearingInitialAccuracy()
    }
    status = .dropped
    resetWatchTransientState(resetWatermark: true, effects: &effects)

    effects.requestPersistence(.immediate)
    effects.alert = .stopAll(clearNotifications: true)
    effects.monitoring = .syncActiveSession
    effects.shouldNotify = true
    return effects
  }

  public mutating func clear(keepLiveFixForSetupUI: Bool) -> AnchorWatchEffects {
    Logger.anchor.info("⚓️ Clearing anchor watch completely.")
    var effects = AnchorWatchEffects()

    activeWatch = nil
    status = .inactive
    currentDistance = nil
    freshnessPolicy.resetPendingDropBaseline()
    resetWatchTransientState(resetWatermark: true, effects: &effects)

    if !keepLiveFixForSetupUI {
      discardLatestFix()
    }

    effects.requestPersistence(.immediate)
    effects.alert = .stopAll(clearNotifications: true)
    effects.monitoring = .syncActiveSession
    effects.shouldNotify = true
    return effects
  }

  public mutating func silenceAlarm() -> AnchorWatchEffects {
    var effects = AnchorWatchEffects()
    guard alarmEpisode.silence(for: status) else {
      let statusLabel = status.logLabel
      Logger.anchor.info("⚓️ Ignoring silenceAlarm() while status is \(statusLabel, privacy: .public); ensuring alerts are stopped without muting.")
      effects.alert = .stopAll(clearNotifications: false)
      return effects
    }
    Logger.anchor.info("⚓️ Silencing anchor alarm notifications.")
    effects.alert = .stopAll(clearNotifications: true)
    effects.shouldNotify = true
    return effects
  }

  public mutating func unSilenceAlarm() -> AnchorWatchEffects {
    Logger.anchor.info("⚓️ Unsilencing anchor alarm notifications.")
    alarmEpisode.unSilence()
    var effects = AnchorWatchEffects()
    effects.shouldNotify = true
    return effects
  }

  public mutating func consumePendingColdLaunchSilence() -> AnchorWatchEffects {
    var effects = AnchorWatchEffects()
    switch alarmEpisode.consumeColdLaunchSilence(for: status) {
    case .silencedDeferredAlarm:
      Logger.anchor.info("⚓️ Consuming pending cold-launch anchor silence command before resuming alerts.")
      effects.alert = .stopAll(clearNotifications: true)
      effects.shouldNotify = true
    case .ignoredOutsideAlarm:
      Logger.anchor.info("⚓️ Consuming pending cold-launch anchor silence command outside .alarm; stopping residual alerts without muting.")
      effects.alert = .stopAll(clearNotifications: false)
    case .skippedFreshLiveAlarm:
      let statusLabel = status.logLabel
      let muted = isMuted
      Logger.anchor.notice("[ANCHOR_ALARM] ⚓️ Skipping pending cold-launch silence: a fresh live alarm triggered during bootstrap (status: \(statusLabel, privacy: .public), isMuted: \(muted, privacy: .public)).")
    }
    return effects
  }

  public mutating func resumeAlarmAlertIfNeeded() -> AnchorWatchEffects {
    guard let reason = alarmEpisode.consumeDeferredAlarmResume(for: status) else {
      return AnchorWatchEffects()
    }
    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM RE-TRIGGERED [deferred persisted relaunch] — \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public) | Details: App bootstrap completed without a pending silence command; restarting persisted .alarm alert.")
    var effects = AnchorWatchEffects()
    effects.alert = .trigger(reason: reason, isResumed: true)
    return effects
  }

  public mutating func simulateDebugDragging(lastKnownLocation: NavigationFix?) -> AnchorWatchEffects {
    Logger.anchor.fault("🚨 Debug dragging simulation triggered!")
    var effects = AnchorWatchEffects()
    alarmEpisode.prepareForDebugSimulation()

    let referenceFix = latestFix ?? lastKnownLocation
    let anchorCoordinate: CLLocationCoordinate2D
    if let referenceFix {
      if latestFix == nil {
        latestFix = referenceFix
        gpsAccuracy = referenceFix.horizontalAccuracy
      }
      anchorCoordinate = CLLocationCoordinate2D(
        latitude: referenceFix.coordinate.latitude + 0.0015, // ~165 meters north
        longitude: referenceFix.coordinate.longitude
      )
    } else {
      anchorCoordinate = CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621)
    }

    activeWatch = AnchorWatch(
      coordinate: anchorCoordinate,
      radius: Measurement(value: 30, unit: .meters),
      initialAccuracy: Measurement(value: 5, unit: .meters)
    )
    currentDistance = Measurement(value: 165, unit: .meters)
    effects.monitoring = .ensureListeningOnly
    triggerAlarm(
      reason: .debugSimulation,
      explanation: "Triggered manually via simulateDebugDragging().",
      effects: &effects
    )
    return effects
  }

  // MARK: - GNSS Stream & Timer Inputs

  /// Unified entry point for `.active` and `.degraded` fixes from `PositioningService`.
  public mutating func processIncomingFix(
    _ fix: NavigationFix,
    quality: AnchorFixStreamQuality,
    now: Date,
    monotonicNow: ContinuousClock.Instant,
    isWatchdogRunning: Bool
  ) -> AnchorWatchEffects {
    var effects = AnchorWatchEffects()

    if !AnchorFixFreshnessPolicy.isValidFix(fix), status.isArmedOrAlarming {
      let explanation = AnchorAlarmDiagnostics.invalidFixExplanation(
        fix: fix,
        watch: activeWatch,
        streamState: quality.logLabel,
        now: now
      )
      handleSignalBlackout(explanation: explanation, effects: &effects)
      return effects
    }

    let isLive = registerFixForSignalWatchdog(fix, now: now, effects: &effects)

    if quality == .active, isLive || !status.isArmedOrAlarming {
      resetDegradedState(effects: &effects)
    } else if quality == .degraded {
      // Never auto-resolve an active alarm on degraded GPS data (`SAFETY_INVARIANTS.md` §1).
      alarmEpisode.resetInCircleStreak()
    }

    if rejectStaleAlarmReplayIfNeeded(isLiveStreamFix: isLive, effects: &effects) {
      return effects
    }

    if status.alarmReason?.kind == .gpsLost {
      processGpsLostFix(
        fix,
        quality: quality,
        isLiveStreamFix: isLive,
        now: now,
        isWatchdogRunning: isWatchdogRunning,
        effects: &effects
      )
      return effects
    }

    latestFix = fix
    gpsAccuracy = fix.horizontalAccuracy
    resolvePendingDropIfNeeded(with: fix, now: now, monotonicNow: monotonicNow, effects: &effects)

    guard let watch = activeWatch,
          let anchorCoord = watch.coordinate,
          status != .inactive,
          status != .droppedPendingPosition else {
      effects.shouldNotify = true
      return effects
    }

    let distance = anchorCoord.geodesicDistance(to: fix.coordinate)
    currentDistance = distance
    recordSwingPointIfEligible(fix: fix, watch: watch, isLiveStreamFix: isLive, effects: &effects)

    switch quality {
    case .active:
      evaluateActiveFix(fix, watch: watch, distance: distance, isLiveStreamFix: isLive, isRecoveringFromGpsLost: false, now: now, isWatchdogRunning: isWatchdogRunning, effects: &effects)
    case .degraded:
      evaluateDegradedFix(fix, watch: watch, distance: distance, now: now, effects: &effects)
    }
    return effects
  }

  public mutating func handleLostFix(
    errorDescription: String,
    authorizationStatusDescription: String
  ) -> AnchorWatchEffects {
    var effects = AnchorWatchEffects()
    let explanation = "Positioning stream emitted .lost (\(errorDescription), authorizationStatus: \(authorizationStatusDescription))."
    handleSignalBlackout(explanation: explanation, effects: &effects)
    return effects
  }

  public mutating func handleSignalWatchdogUncertain() -> AnchorWatchEffects {
    guard desiredWatchdogMode == .monitoring, !isSignalUncertain else { return AnchorWatchEffects() }
    var effects = AnchorWatchEffects()
    let uncertainDuration = min(timing.signalUncertainAfter, timing.signalSilenceTimeout)
    let uncertainSeconds = uncertainDuration.timeInterval
    let remainingSeconds = (timing.signalSilenceTimeout - uncertainDuration).timeInterval
    // A 10 s GNSS dropout breaks the consecutive in-circle streak (`SAFETY_INVARIANTS.md` §1).
    alarmEpisode.resetInCircleStreak()
    Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ No fresh GPS fix for \(String(format: "%.1f", uncertainSeconds), privacy: .public)s at anchor. Awaiting fix before raising GPS-loss alarm in \(String(format: "%.1f", remainingSeconds), privacy: .public)s.")
    isSignalUncertain = true
    effects.shouldNotify = true
    return effects
  }

  public mutating func handleSignalWatchdogRecoveryInterrupted() -> AnchorWatchEffects {
    guard desiredWatchdogMode == .gpsLostRecovery else { return AnchorWatchEffects() }
    var effects = AnchorWatchEffects()
    let uncertainSeconds = min(timing.signalUncertainAfter, timing.signalSilenceTimeout).timeInterval
    alarmEpisode.resetInCircleStreak()
    Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GNSS silence (\(String(format: "%.1f", uncertainSeconds), privacy: .public)s) interrupted .gpsSignalLost recovery; cleared live distance and reset auto-resolve countdown.")
    discardLatestFix()
    stopSignalWatchdog(resetWatermark: false, effects: &effects)
    effects.shouldNotify = true
    return effects
  }

  public mutating func handleSignalWatchdogExpired(now: Date) -> AnchorWatchEffects {
    guard desiredWatchdogMode != nil else { return AnchorWatchEffects() }
    var effects = AnchorWatchEffects()
    let explanation = AnchorAlarmDiagnostics.watchdogExpiredExplanation(
      timeoutSeconds: timing.signalSilenceTimeout.timeInterval,
      lastLiveFixTimestamp: freshnessPolicy.lastLiveFixTimestamp,
      now: now,
      signalUncertainShown: isSignalUncertain
    )
    if status.alarmReason?.kind == .gpsLost {
      Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GNSS silence recurred during .gpsSignalLost recovery; cleared live distance and reset auto-resolve countdown.")
    }
    handleSignalBlackout(explanation: explanation, effects: &effects)
    return effects
  }

  public mutating func handleDegradedDebounceExpired(now: Date) -> AnchorWatchEffects {
    guard status == .armed, degradedPolicy.markDebounceElapsedIfDebouncing() else { return AnchorWatchEffects() }
    var effects = AnchorWatchEffects()
    triggerDegradedAlarmIfNeeded(
      includeAccuracyAlarms: true,
      source: .debounceTimerExpired,
      now: now,
      effects: &effects
    )
    return effects
  }

  public mutating func handleGpsLostRecoveryWindowReady() {
    guard status.alarmReason?.kind == .gpsLost else { return }
    degradedPolicy.handleGpsLostRecoveryWindowReady()
  }

  public mutating func handleGpsLostRecoveryWindowExpired() {
    guard status.alarmReason?.kind == .gpsLost else { return }
    degradedPolicy.handleGpsLostRecoveryWindowExpired()
  }

  // MARK: - Unified Fix Evaluation Helpers

  /// Unified GPS blackout transition shared across `.lost`, invalid fixes, and silence watchdog expiration.
  private mutating func handleSignalBlackout(explanation: String, effects: inout AnchorWatchEffects) {
    alarmEpisode.resetInCircleStreak()
    resetDegradedState(effects: &effects)
    cancelGpsLostRecovery(effects: &effects)
    discardLatestFix()

    if status == .armed || (status.isAlarm && status.alarmReason?.kind != .gpsLost) {
      triggerAlarm(reason: .gpsSignalLost, explanation: explanation, effects: &effects)
    } else {
      stopSignalWatchdog(resetWatermark: !status.isArmedOrAlarming, effects: &effects)
      effects.shouldNotify = true
    }
  }

  private mutating func registerFixForSignalWatchdog(
    _ fix: NavigationFix,
    now: Date,
    effects: inout AnchorWatchEffects
  ) -> Bool {
    let isLive = freshnessPolicy.recordLiveFixProof(fix, now: now)
    guard let mode = desiredWatchdogMode else { return isLive }

    guard isLive else {
      let fixAge = now.timeIntervalSince(fix.timestamp)
      Logger.anchor.warning("⚓️ Ignored stale, non-progressing fix for the silence watchdog (age: \(fixAge, privacy: .public)s).")
      return false
    }

    let wasUncertain = isSignalUncertain
    isSignalUncertain = false
    effects.signalWatchdog = .restart(mode: mode)
    if wasUncertain {
      effects.shouldNotify = true
    }
    return true
  }

  /// Rejects stale cached replays during any active alarm (`SAFETY_INVARIANTS.md` §1 & §2).
  private mutating func rejectStaleAlarmReplayIfNeeded(
    isLiveStreamFix: Bool,
    effects: inout AnchorWatchEffects
  ) -> Bool {
    guard status.isAlarm, !isLiveStreamFix else { return false }
    alarmEpisode.resetInCircleStreak()
    if status.alarmReason?.kind == .gpsLost {
      cancelGpsLostRecovery(effects: &effects)
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false, effects: &effects)
    }
    effects.shouldNotify = true
    return true
  }

  private mutating func resolvePendingDropIfNeeded(
    with fix: NavigationFix,
    now: Date,
    monotonicNow: ContinuousClock.Instant,
    effects: inout AnchorWatchEffects
  ) {
    guard status == .droppedPendingPosition, let watch = activeWatch else { return }
    switch freshnessPolicy.evaluatePendingDrop(
      fix: fix,
      radius: watch.radius,
      now: now,
      monotonicNow: monotonicNow
    ) {
    case .inaccurate(let shouldLog):
      if shouldLog {
        Logger.anchor.warning("⚓️ Pending drop waiting for a more accurate fix (\(fix.horizontalAccuracy.marineAnchorDistanceFormatted(), privacy: .public)).")
      }
    case .awaitingLiveStream(let initialStaleOffsetSeconds):
      if let offset = initialStaleOffsetSeconds {
        Logger.anchor.warning("⚓️ Pending drop received a stale fix (timestamp offset: \(offset, privacy: .public)s). Waiting for a live fix.")
      }
    case .resolved(let clockSkewOffsetSeconds):
      if let offset = clockSkewOffsetSeconds {
        Logger.anchor.warning("⚓️ Live GNSS stream confirmed while fixes look stale: the system clock is probably off by \(offset, privacy: .public)s.")
      }
      let accuracyMeters = fix.horizontalAccuracy.converted(to: .meters).value
      Logger.anchor.info("⚓️ Acquired first GPS fix for pending anchor drop at (\(fix.coordinate.latitude, privacy: .public), \(fix.coordinate.longitude, privacy: .public)) with accuracy \(accuracyMeters, privacy: .public)m")
      activeWatch = watch.resolvingPendingPosition(
        coordinate: fix.coordinate,
        initialAccuracy: fix.horizontalAccuracy
      )
      status = .dropped
      effects.requestPersistence(.immediate)
    }
  }

  /// Unified `.gpsSignalLost` handler across `.active` and `.degraded` streams.
  /// Keeps `latestFix`, `gpsAccuracy`, and `currentDistance` redacted unless this live fix escalates to `.drag`,
  /// advances `.active` in-circle auto-resolution, or completes sustained `.poorAccuracy` recovery (`SAFETY_INVARIANTS.md` §1 & §2).
  private mutating func processGpsLostFix(
    _ fix: NavigationFix,
    quality: AnchorFixStreamQuality,
    isLiveStreamFix: Bool,
    now: Date,
    isWatchdogRunning: Bool,
    effects: inout AnchorWatchEffects
  ) {
    guard let watch = activeWatch, let anchorCoord = watch.coordinate else {
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false, effects: &effects)
      effects.shouldNotify = true
      return
    }

    let distance = anchorCoord.geodesicDistance(to: fix.coordinate)
    let evaluationResult = evaluator.evaluate(
      fix: fix,
      watch: watch,
      currentStatus: status,
      precomputedDistance: distance
    )

    if case .triggerAlarm(let reason) = evaluationResult, reason.kind == .drag {
      acceptGpsLostTelemetry(fix, distance: distance, watch: watch, isLiveStreamFix: isLiveStreamFix, effects: &effects)
      if quality == .degraded {
        degradedPolicy.markDegradedDuringAlarmIfClear()
      }
      let note: String? = quality == .degraded
        ? "immediate distance check on .degraded fix (accuracy <= radius/2, degradedPhase: \(degradedPolicy.diagnosticPhaseLabel))"
        : nil
      triggerEvaluatorAlarm(reason, fix: fix, watch: watch, distance: distance, streamState: quality.logLabel, now: now, note: note, effects: &effects)
      return
    }

    if quality == .active, case .autoResolveAlarm = evaluationResult, isLiveStreamFix {
      acceptGpsLostTelemetry(fix, distance: distance, watch: watch, isLiveStreamFix: isLiveStreamFix, effects: &effects)
      evaluateActiveFix(
        fix,
        watch: watch,
        distance: distance,
        precomputedEvaluation: evaluationResult,
        isLiveStreamFix: isLiveStreamFix,
        isRecoveringFromGpsLost: true,
        now: now,
        isWatchdogRunning: isWatchdogRunning,
        effects: &effects
      )
      return
    }

    let requiredAccuracy = AnchorEvaluator.requiredAccuracy(for: watch.radius)
    if isLiveStreamFix,
       AnchorFixFreshnessPolicy.isValidFix(fix),
       fix.horizontalAccuracy > requiredAccuracy {
      switch degradedPolicy.recordGpsLostPoorAccuracyFix(fix.horizontalAccuracy) {
      case .startTimer:
        effects.gpsLostRecovery = .start
      case .waiting:
        break
      case .completed(let candidatePeak):
        effects.gpsLostRecovery = .cancel
        let peakAccuracy = alarmEpisode.recordRecoveredPoorAccuracyPeak(candidatePeak)
        latestFix = fix
        gpsAccuracy = fix.horizontalAccuracy
        degradedPolicy.setDegradedFromRecovery(isDegradedStream: quality == .degraded)
        currentDistance = distance
        status = .alarm(reason: .poorAccuracy(accuracy: peakAccuracy, requiredAccuracy: requiredAccuracy))
        isSignalUncertain = false
        let muted = isMuted
        Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Sustained poor-accuracy GPS resumed after .gpsSignalLost; transitioned quietly to .poorAccuracy (muted: \(muted, privacy: .public)).")
        effects.signalWatchdog = .restart(mode: .monitoring)
        effects.requestPersistence(.immediate)
        effects.shouldNotify = true
        return
      }
    } else {
      cancelGpsLostRecovery(effects: &effects)
    }

    alarmEpisode.resetInCircleStreak()
    discardLatestFix()
    stopSignalWatchdog(resetWatermark: false, effects: &effects)
    effects.shouldNotify = true
  }

  private mutating func evaluateActiveFix(
    _ fix: NavigationFix,
    watch: AnchorWatch,
    distance: Measurement<UnitLength>?,
    precomputedEvaluation: AnchorEvaluationResult? = nil,
    isLiveStreamFix: Bool,
    isRecoveringFromGpsLost: Bool,
    now: Date,
    isWatchdogRunning: Bool,
    effects: inout AnchorWatchEffects
  ) {
    let evaluationResult = precomputedEvaluation ?? evaluator.evaluate(
      fix: fix,
      watch: watch,
      currentStatus: status,
      precomputedDistance: distance
    )

    if !isRecoveringFromGpsLost, status.isAlarm,
       alarmEpisode.recordPeaks(distance: distance, accuracy: fix.horizontalAccuracy, status: status, watchRadius: watch.radius) {
      effects.requestPersistence(.scheduleDebounced)
    }

    switch evaluationResult {
    case .maintainState:
      alarmEpisode.resetInCircleStreak()

    case .triggerAlarm(let reason):
      alarmEpisode.resetInCircleStreak()
      let note: String? = if case .poorAccuracy = reason {
        "triggered immediately on .active fix (accuracy <= 50m positioning threshold, so no degraded debounce)"
      } else {
        nil
      }
      triggerEvaluatorAlarm(reason, fix: fix, watch: watch, distance: distance, streamState: "active", now: now, note: note, effects: &effects)
      return

    case .autoResolveAlarm(let reason):
      guard isLiveStreamFix else { break }
      if !alarmEpisode.recordInCircleFix() {
        if isRecoveringFromGpsLost, !isWatchdogRunning {
          effects.signalWatchdog = .startIfStopped(mode: .gpsLostRecovery)
        }
        break
      }
      switch reason {
      case .vesselReturnedInCircle(let resolvedDistance):
        Logger.anchor.info("⚓️ Vessel returned within anchor radius (\(Int(resolvedDistance.value), privacy: .public)m). Auto-resolving alarm.")
        status = .armed
        alarmEpisode.reset()
        isSignalUncertain = false
        cancelGpsLostRecovery(effects: &effects)
        effects.alert = .stopAll(clearNotifications: true)
        effects.requestPersistence(.immediate)
        effects.signalWatchdog = .restart(mode: .monitoring)
      }
    }

    effects.shouldNotify = true
  }

  private mutating func evaluateDegradedFix(
    _ fix: NavigationFix,
    watch: AnchorWatch,
    distance: Measurement<UnitLength>?,
    now: Date,
    effects: inout AnchorWatchEffects
  ) {
    guard status.isArmedOrAlarming else {
      effects.shouldNotify = true
      return
    }

    let wasDebounceElapsed = degradedPolicy.hasDebounceElapsed
    if status.isAlarm {
      degradedPolicy.markDegradedDuringAlarmIfClear()
      if alarmEpisode.recordPeaks(distance: distance, accuracy: fix.horizontalAccuracy, status: status, watchRadius: watch.radius) {
        effects.requestPersistence(.scheduleDebounced)
      }
    }

    if triggerDegradedAlarmIfNeeded(
      includeAccuracyAlarms: status == .armed && wasDebounceElapsed,
      source: .incomingDegradedFix,
      markDegradedElapsedOnTrigger: true,
      now: now,
      effects: &effects
    ) {
      return
    }

    if status == .armed, degradedPolicy.beginDebounceIfClear() {
      let message = AnchorAlarmDiagnostics.degradedDebounceStartedMessage(
        accuracy: fix.horizontalAccuracy,
        watchRadius: watch.radius,
        delaySeconds: timing.degradedAlertDelay.timeInterval
      )
      Logger.anchor.warning("\(message, privacy: .public)")
      effects.degradedDebounce = .start
    }
    effects.shouldNotify = true
  }

  @discardableResult
  private mutating func triggerDegradedAlarmIfNeeded(
    includeAccuracyAlarms: Bool,
    source: DegradedEvaluationSource,
    markDegradedElapsedOnTrigger: Bool = false,
    now: Date,
    effects: inout AnchorWatchEffects
  ) -> Bool {
    guard status == .armed || status.canEscalateToDistanceExceeded,
          let watch = activeWatch,
          let fix = latestFix,
          case .triggerAlarm(let reason) = evaluator.evaluate(
            fix: fix,
            watch: watch,
            currentStatus: status,
            precomputedDistance: currentDistance
          ) else {
      return false
    }

    let note: String
    switch reason {
    case .distanceExceeded:
      note = "immediate distance check on .degraded fix (accuracy <= radius/2, degradedPhase: \(degradedPolicy.diagnosticPhaseLabel))"
    case .gpsSignalLost, .poorAccuracy:
      guard status == .armed, includeAccuracyAlarms else { return false }
      note = switch source {
      case .debounceTimerExpired:
        "degraded accuracy debounce (\(String(format: "%.1f", timing.degradedAlertDelay.timeInterval))s) expired while fix remained degraded"
      case .incomingDegradedFix:
        "incoming .degraded fix after debounce window had already elapsed"
      }
    case .debugSimulation:
      return false
    }

    if markDegradedElapsedOnTrigger {
      degradedPolicy.markElapsed()
    }
    triggerEvaluatorAlarm(reason, fix: fix, watch: watch, distance: currentDistance, streamState: "degraded", now: now, note: note, effects: &effects)
    return true
  }

  // MARK: - Swing History & Alarm Trigger

  private mutating func acceptGpsLostTelemetry(
    _ fix: NavigationFix,
    distance: Measurement<UnitLength>?,
    watch: AnchorWatch,
    isLiveStreamFix: Bool,
    effects: inout AnchorWatchEffects
  ) {
    latestFix = fix
    gpsAccuracy = fix.horizontalAccuracy
    currentDistance = distance
    cancelGpsLostRecovery(effects: &effects)
    recordSwingPointIfEligible(fix: fix, watch: watch, isLiveStreamFix: isLiveStreamFix, effects: &effects)
  }

  private mutating func triggerEvaluatorAlarm(
    _ reason: AnchorAlarmReason,
    fix: NavigationFix,
    watch: AnchorWatch,
    distance: Measurement<UnitLength>?,
    streamState: String,
    now: Date,
    note: String?,
    effects: inout AnchorWatchEffects
  ) {
    let explanation = AnchorAlarmDiagnostics.evaluatorTriggerExplanation(
      reason: reason,
      fix: fix,
      watch: watch,
      distance: distance,
      streamState: streamState,
      now: now,
      additionalNote: note
    )
    triggerAlarm(reason: reason, explanation: explanation, effects: &effects)
  }

  private mutating func recordSwingPointIfEligible(
    fix: NavigationFix,
    watch: AnchorWatch,
    isLiveStreamFix: Bool,
    effects: inout AnchorWatchEffects
  ) {
    guard isLiveStreamFix,
          status == .dropped || (status.isArmedOrAlarming && AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius)) else {
      return
    }
    if activeWatch?.recordSwingPointIfMoved(coordinate: fix.coordinate, timestamp: fix.timestamp) == true {
      effects.requestPersistence(.scheduleDebounced)
    }
  }

  private mutating func triggerAlarm(
    reason: AnchorAlarmReason,
    explanation: String,
    effects: inout AnchorWatchEffects
  ) {
    let transition = AnchorAlarmDiagnostics.alarmTransitionLabel(from: status, wasMuted: isMuted)
    let summary = AnchorAlarmDiagnostics.formatReason(reason)
    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM TRIGGERED [\(transition, privacy: .public)] — \(summary, privacy: .public) | Details: \(explanation, privacy: .public)")

    effects.degradedDebounce = .cancel
    cancelGpsLostRecovery(effects: &effects)
    status = .alarm(reason: reason)

    let shouldTriggerAlert = alarmEpisode.recordAlarmTriggered(reason: reason)

    if reason.kind == .gpsLost {
      resetDegradedState(effects: &effects)
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false, effects: &effects)
    } else {
      degradedPolicy.markElapsedIfSensorDegraded()
      isSignalUncertain = false
      effects.signalWatchdog = desiredWatchdogMode.map { .restart(mode: $0) } ?? .stop
    }

    effects.requestPersistence(.immediate)
    effects.shouldNotify = true

    if shouldTriggerAlert {
      effects.alert = .trigger(reason: reason, isResumed: false)
    } else {
      Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Returned to .gpsSignalLost while prior GPS-lost silence remains active in episode; preserving muted state.")
    }
  }

  // MARK: - Internal State Cleanup Helpers

  private mutating func resetWatchTransientState(resetWatermark: Bool, effects: inout AnchorWatchEffects) {
    alarmEpisode.reset()
    resetDegradedState(effects: &effects)
    cancelGpsLostRecovery(effects: &effects)
    stopSignalWatchdog(resetWatermark: resetWatermark, effects: &effects)
  }

  private mutating func resetDegradedState(effects: inout AnchorWatchEffects) {
    degradedPolicy.resetDegraded()
    effects.degradedDebounce = .cancel
  }

  private mutating func cancelGpsLostRecovery(effects: inout AnchorWatchEffects) {
    degradedPolicy.resetGpsLostRecovery()
    effects.gpsLostRecovery = .cancel
  }

  private mutating func stopSignalWatchdog(resetWatermark: Bool, effects: inout AnchorWatchEffects) {
    isSignalUncertain = false
    effects.signalWatchdog = .stop
    if resetWatermark {
      freshnessPolicy.resetLiveFixWatermark()
    }
  }
}

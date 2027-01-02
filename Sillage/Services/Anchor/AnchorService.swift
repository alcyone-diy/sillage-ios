//
//  AnchorService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import OSLog

@MainActor
final class AnchorService {
  
  private let positioningService: PositioningService
  private var preferencesService: PreferencesServiceProtocol
  private let permissionService: PermissionServiceProtocol
  private let backgroundMonitoringService: BackgroundMonitoringService
  private let stateStore: AnchorStateStoreProtocol
  public let alarmAudioService: any AlarmAudioServiceProtocol
  private let alertOrchestrator: any AnchorAlertOrchestrating
  private let deferAlarmAlertResume: Bool
  /// Tracks whether `resumeWatch()` actually deferred a persisted `.alarm` alert during bootstrap,
  /// preventing `resumeAlarmAlertIfNeeded()` from double-triggering if a fresh alarm occurred mid-bootstrap.
  private var hasPendingDeferredAlarmAlert = false
  
  private enum DegradedPhase {
    case none
    case debouncing
    case elapsed
  }

  private(set) var activeWatch: AnchorWatch?
  private(set) var status: AnchorStatus = .inactive
  private(set) var alarmPeaks: AnchorAlarmPeaks = AnchorAlarmPeaks()
  private(set) var isMuted: Bool = false
  private(set) var isSensorDegraded: Bool = false
  /// `true` while an armed or active watch has not received a fresh fix for `signalUncertainAfter`, before the silence alarm.
  private(set) var isSignalUncertain: Bool = false
  private var degradedPhase: DegradedPhase = .none

  /// Active alarm reason when `status` is `.alarm(reason:)`, or `nil` otherwise.
  var alarmReason: AnchorAlarmReason? {
    status.alarmReason
  }

  var defaultRadius: Measurement<UnitLength> {
    get { preferencesService.savedAnchorRadius }
    set { preferencesService.savedAnchorRadius = newValue }
  }
  
  private(set) var latestFix: NavigationFix?
  private(set) var currentDistance: Measurement<UnitLength>?
  private(set) var gpsAccuracy: Measurement<UnitLength>?
  private(set) var setupPreview: AnchorSetupPreview?
  
  /// Non-nil while an active alarm is confirming consecutive accurate fixes back inside the guard circle.
  var autoResolveProgress: AnchorAutoResolveProgress? {
    guard status.isAlarm, consecutiveFixesInsideCircle > 0 else { return nil }
    return AnchorAutoResolveProgress(
      currentFixes: consecutiveFixesInsideCircle,
      requiredFixes: Self.fixesInsideCircleToResolve
    )
  }

  public var currentState: AnchorState {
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
  
  // MARK: - Drop Fix Freshness

  /// Maximum age (absolute, so future timestamps are rejected too) of a fix used to place the anchor.
  /// Why 15 s: at 2-3 kn a vessel covers 60-90 m in 60 s, which can exceed the swing radius itself.
  static let maxDropFixAge: TimeInterval = 15
  /// Minimum real (monotonic) time between two pending-drop fixes before their cadence is compared.
  /// Why: CoreLocation can deliver a buffered batch of old fixes within milliseconds; a live stream cannot.
  static let minCadenceElapsed: TimeInterval = 1.0
  /// Minimum measurement-time progress between two fixes; rejects duplicated fixes re-delivered as-is.
  static let minCadenceTimestampDelta: TimeInterval = 0.5
  /// Maximum gap between measurement-time progress and real elapsed time (delivery jitter tolerance).
  static let maxCadenceDrift: TimeInterval = 1.5

  private let now: @Sendable () -> Date
  private let monotonicNow: @Sendable () -> ContinuousClock.Instant

  /// First rejected fix of a pending drop, used as a reference to prove the GNSS stream is live.
  private struct PendingFixBaseline {
    let timestamp: Date
    let receivedAt: ContinuousClock.Instant
  }
  private var pendingFixBaseline: PendingFixBaseline?

  /// Returns `true` when the fix measurement time is within `maxDropFixAge` of the system clock.
  private func isFresh(_ fix: NavigationFix) -> Bool {
    abs(now().timeIntervalSince(fix.timestamp)) <= Self.maxDropFixAge
  }

  /// Returns the freshest available navigation fix for placing an anchor, or `nil` if none is fresh enough.
  /// Technical Design Choice: Applies the `maxDropFixAge` check to `latestFix` too, not only to `lastKnownLocation`.
  /// `latestFix` is cleared when the stream stops or is lost, but a silent GPS freeze (no `.lost` event) leaves it
  /// untouched, and `processLocationFix` keeps feeding it with stale or cached CoreLocation fixes.
  /// Candidates are filtered by freshness *before* picking the most recent one, so an aberrant future timestamp
  /// cannot mask a valid fix. Pure on purpose (no logging): SwiftUI may read it on every refresh;
  /// the caller (`drop`) logs the fallback to `.droppedPendingPosition`.
  var bestAvailableFix: NavigationFix? {
    [latestFix, positioningService.lastKnownLocation]
      .compactMap { $0 }
      .filter(isFresh)
      .max { $0.timestamp < $1.timestamp }
  }

  /// Decides whether `fix` may resolve a `.droppedPendingPosition` anchor.
  /// - Nominal path: the fix is fresh against the system clock.
  /// - Otherwise it is either a cached/buffered CoreLocation fix or the system clock is off (e.g. manually set).
  ///   A live GNSS stream is proven when two rejected fixes show measurement time advancing at the same pace
  ///   as real monotonic time; buffered batches arrive almost at once, so they never pass this check.
  ///   No timeout: with no live signal the drop stays pending rather than using a stale position.
  private func canResolvePendingDrop(with fix: NavigationFix) -> Bool {
    if isFresh(fix) {
      pendingFixBaseline = nil
      return true
    }

    let currentInstant = monotonicNow()
    let current = PendingFixBaseline(timestamp: fix.timestamp, receivedAt: currentInstant)
    guard let baseline = pendingFixBaseline else {
      pendingFixBaseline = current
      Logger.anchor.warning("⚓️ Pending drop received a stale fix (timestamp offset: \(self.now().timeIntervalSince(fix.timestamp), privacy: .public)s). Waiting for a live fix.")
      return false
    }

    let elapsed = baseline.receivedAt.duration(to: currentInstant).totalSeconds
    // Do not touch the baseline below 1 s: a > 1 Hz receiver would otherwise never accumulate enough elapsed time.
    guard elapsed >= Self.minCadenceElapsed else { return false }

    let timestampDelta = fix.timestamp.timeIntervalSince(baseline.timestamp)
    if timestampDelta >= Self.minCadenceTimestampDelta,
       abs(timestampDelta - elapsed) <= Self.maxCadenceDrift {
      pendingFixBaseline = nil
      Logger.anchor.warning("⚓️ Live GNSS stream confirmed while fixes look stale: the system clock is probably off by \(self.now().timeIntervalSince(fix.timestamp), privacy: .public)s.")
      return true
    }

    // Timestamp jump after a stale batch, or a duplicated fix: restart the proof from this fix.
    pendingFixBaseline = current
    return false
  }

  /// Drops the cached position and distance once the GPS stream is no longer running or has been lost, so the UI and
  /// later drops never show a stale reassuring distance or reuse data from a previous session (`SAFETY_INVARIANTS.md` §1).
  private func discardLatestFix() {
    latestFix = nil
    gpsAccuracy = nil
    currentDistance = nil
    pendingFixBaseline = nil
  }
  
  private var monitoringToken: (any BackgroundMonitoringToken)?
  private var setupLocationToken: (any LocationUpdateToken)?
  
  private final class TaskCancellable: @unchecked Sendable {
    var task: Task<Void, Never>?
    deinit { task?.cancel() }
  }
  
  private var locationUpdateTask = TaskCancellable()
  private var degradedAlertTask: Task<Void, Never>?
  /// Tracks the `degradedAlertDelay` (2 s) cadence window before a quiet `.gpsSignalLost -> .poorAccuracy`
  /// transition can complete on a subsequent live poor-accuracy fix.
  private var pendingGpsLostToDegradedTask: Task<Void, Never>?
  private var gpsLostRecoveryWindowReady = false
  /// Transient peak accuracy accumulated during an unconfirmed `.gpsSignalLost -> .poorAccuracy` recovery
  /// window; promoted into `alarmPeaks.maxAccuracy` only if sustained (>= 2 live fixes over 2..15 s) completes.
  private var pendingGpsLostRecoveryPeakAccuracy: Measurement<UnitLength>?
  /// Remembers whether the skipper already silenced `.gpsSignalLost` during the current unresolved GPS-alarm
  /// episode so cliff-side `.gpsSignalLost -> .poorAccuracy -> .gpsSignalLost` oscillations do not re-unmute.
  private var hasSilencedGpsLostInEpisode = false
  private let degradedAlertDelay: Duration

  // MARK: - GNSS Silence Watchdog

  /// Silence after which an armed watch raises `.gpsSignalLost`.
  /// Why a watchdog: CoreLocation can stop delivering fixes without ever calling `didFailWithError`, and transient
  /// errors (`kCLErrorLocationUnknown`) are deliberately ignored by the positioning service. Without this timer a
  /// real GPS blackout at anchor would be silent. Kept independent from track recording, which must not split a
  /// segment on a brief loss.
  nonisolated static let defaultSignalSilenceTimeout: Duration = .seconds(60)
  /// Silence after which the UI shows an "awaiting fix" hint (no siren) ahead of the alarm.
  nonisolated static let defaultSignalUncertainAfter: Duration = .seconds(10)

  private let signalSilenceTimeout: Duration
  private let signalUncertainAfter: Duration
  private let clock: any Clock<Duration>
  private let signalWatchdogTask = TaskCancellable()
  /// Latest fix measurement time seen since arming. Lets the watchdog recognise a live stream when the system clock is
  /// off (see `registerFixForSignalWatchdog`). Preserved across active-watch `.gpsSignalLost` transitions so older
  /// cached batches remain rejected, and reset on session boundaries (`arm`, `disarm`, `clear`, or `.lost` while inactive).
  private var lastWatchdogFixTimestamp: Date?
  
  // MARK: - State Stream
  
  private var updateContinuations: [UUID: AsyncStream<AnchorState>.Continuation] = [:]
  
  public var stateUpdates: AsyncStream<AnchorState> {
    observeStateUpdates(replayCurrent: true)
  }

  public func observeStateUpdates(replayCurrent: Bool = true) -> AsyncStream<AnchorState> {
    let (stream, continuation) = AsyncStream.makeStream(of: AnchorState.self)
    let id = UUID()
    updateContinuations[id] = continuation
    
    // Yield current state snapshot immediately upon subscription unless the caller already hydrated synchronously.
    if replayCurrent {
      continuation.yield(currentState)
    }
    
    continuation.onTermination = { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in
        self?.updateContinuations.removeValue(forKey: id)
      }
    }
    
    return stream
  }
  
  private func notifyStateChange() {
    let snapshot = currentState
    for continuation in updateContinuations.values {
      continuation.yield(snapshot)
    }
  }
  
  @MainActor
  init(
    positioningService: PositioningService,
    preferencesService: PreferencesServiceProtocol,
    notificationService: NotificationService,
    permissionService: PermissionServiceProtocol,
    backgroundMonitoringService: BackgroundMonitoringService,
    alarmAudioService: any AlarmAudioServiceProtocol,
    stateStore: AnchorStateStoreProtocol,
    alertOrchestrator: (any AnchorAlertOrchestrating)? = nil,
    deferAlarmAlertResume: Bool = false,
    degradedAlertDelay: Duration = .seconds(2),
    signalSilenceTimeout: Duration = AnchorService.defaultSignalSilenceTimeout,
    signalUncertainAfter: Duration = AnchorService.defaultSignalUncertainAfter,
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.positioningService = positioningService
    self.preferencesService = preferencesService
    self.permissionService = permissionService
    self.backgroundMonitoringService = backgroundMonitoringService
    self.alarmAudioService = alarmAudioService
    self.stateStore = stateStore
    self.alertOrchestrator = alertOrchestrator ?? FallbackInAppAnchorAlertOrchestrator(
      alarmAudioService: alarmAudioService,
      notificationService: notificationService
    )
    self.deferAlarmAlertResume = deferAlarmAlertResume
    self.degradedAlertDelay = degradedAlertDelay
    self.signalSilenceTimeout = signalSilenceTimeout
    self.signalUncertainAfter = signalUncertainAfter
    self.clock = clock
    self.now = now
    self.monotonicNow = monotonicNow

    // Resume from persistent state
    let session = stateStore.loadSession()
    self.activeWatch = session.activeWatch
    self.status = session.status
    self.alarmPeaks = session.alarmPeaks
    
    if self.status != .inactive {
      // Subscribe before resuming monitoring so synchronous providers cannot drop an initial fix,
      // and defer GPS subscription while inactive so free navigation does not wake AnchorService.
      startListeningToGPS()
      resumeWatch()
    }
  }

  isolated deinit {
    degradedAlertTask?.cancel()
    pendingGpsLostToDegradedTask?.cancel()
    debouncePersistTask?.cancel()
  }
  
  /// Publishes (or clears with `nil`) transient anchor setup/adjustment UI state so chart consumers
  /// can react through `stateUpdates` without holding a reference to `AnchorViewModel`.
  func setSetupPreview(_ preview: AnchorSetupPreview?) {
    guard setupPreview != preview else { return }
    setupPreview = preview
    notifyStateChange()
  }

  /// Technical Design Choice: Resource & Lifecycle Management
  /// Requests a foreground `LocationUpdateToken` when setup UI is active, preventing continuous high-frequency GPS drain
  /// when the user is not actively viewing or setting up an anchor.
  func startSetupLocationUpdates() {
    guard setupLocationToken == nil else { return }
    Logger.anchor.info("⚓️ Starting setup location updates for Anchor UI")
    ensureListeningToGPS()
    setupLocationToken = positioningService.requestLocationUpdates()
    // Hydrate from a fresh `lastKnownLocation` when opening setup while stationary under a free-nav
    // distance filter, so degraded GPS accuracy warnings render immediately before dropping anchor.
    if status == .inactive, latestFix == nil, let fix = bestAvailableFix {
      latestFix = fix
      gpsAccuracy = fix.horizontalAccuracy
      notifyStateChange()
    }
  }

  func stopSetupLocationUpdates() {
    guard setupLocationToken != nil else { return }
    Logger.anchor.info("⚓️ Stopping setup location updates for Anchor UI")
    setupLocationToken?.invalidate()
    setupLocationToken = nil
    if status == .inactive {
      locationUpdateTask.task?.cancel()
      locationUpdateTask.task = nil
      // The stream is really stopped: the cached fix would only get staler.
      discardLatestFix()
      notifyStateChange()
    }
  }
  
  /// Drops anchor using the provided coordinate or best available fix.
  /// If no fix is available at drop time, enters `.droppedPendingPosition` state until the first GPS fix arrives.
  func drop(
    coordinate: CLLocationCoordinate2D? = nil,
    radius: Measurement<UnitLength>,
    initialAccuracy: Measurement<UnitLength>? = nil
  ) {
    // Intentionally accepts a degraded immediate fix (kept in `initialAccuracy` for the warning banner and manual
    // adjustment): deferring the lock while the vessel backs down on its chain would place the anchor far from
    // where it actually fell.
    let fixToUse = (coordinate != nil) ? nil : bestAvailableFix
    // A new pending wait must start its live-stream proof from scratch.
    pendingFixBaseline = nil
    hasLoggedInaccuratePendingFix = false
    consecutiveFixesInsideCircle = 0
    let resolvedCoordinate = coordinate ?? fixToUse?.coordinate
    let resolvedAccuracy = initialAccuracy ?? fixToUse?.horizontalAccuracy
    
    if let coord = resolvedCoordinate {
      if let accuracy = resolvedAccuracy {
        let formattedAccuracy = accuracy.marineAnchorDistanceFormatted()
        Logger.anchor.info("⚓️ Dropping anchor at (\(coord.latitude, privacy: .public), \(coord.longitude, privacy: .public)) with accuracy \(formattedAccuracy, privacy: .public)")
      } else {
        Logger.anchor.info("⚓️ Dropping anchor at (\(coord.latitude, privacy: .public), \(coord.longitude, privacy: .public)) with unknown accuracy")
      }
      self.activeWatch = AnchorWatch(coordinate: coord, radius: radius, initialAccuracy: resolvedAccuracy)
      self.status = .dropped
    } else {
      Logger.anchor.warning("⚓️ No fresh GPS fix (<= \(Self.maxDropFixAge, privacy: .public)s) available at drop time. Transitioning to pending position state (.droppedPendingPosition)")
      self.activeWatch = AnchorWatch(coordinate: nil, radius: radius, initialAccuracy: nil)
      self.status = .droppedPendingPosition
    }
    
    self.alarmPeaks = AnchorAlarmPeaks()
    self.isMuted = false
    self.hasSilencedGpsLostInEpisode = false
    self.hasPendingDeferredAlarmAlert = false
    self.lastWatchdogFixTimestamp = nil
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    persistState()
    
    ensureListeningToGPS()
    startMonitoringSession()
    notifyStateChange()
  }
  
  func update(radius: Measurement<UnitLength>) {
    guard let watch = activeWatch else { return }
    Logger.anchor.info("⚓️ Updating anchor radius to \(radius.value, privacy: .public) \(radius.unit.symbol, privacy: .public)")
    self.activeWatch = AnchorWatch(
      coordinate: watch.coordinate,
      radius: radius,
      initialAccuracy: watch.initialAccuracy,
      createdAt: watch.createdAt,
      swingHistory: watch.swingHistory
    )
    persistState()
    notifyStateChange()
  }
  
  /// Technical Design Choice: Manual Anchor Position Adjustment
  /// Re-instantiates `activeWatch` with the new coordinate, recalculates distance immediately (except during
  /// `.gpsSignalLost`), resets the auto-resolution fix counter, and resets `initialAccuracy` to `nil` as manual
  /// human confirmation guarantees position accuracy.
  func adjustAnchorPosition(to newCoordinate: CLLocationCoordinate2D) {
    guard let watch = activeWatch else { return }
    Logger.anchor.info("⚓️ Manually adjusting anchor position to (\(newCoordinate.latitude, privacy: .public), \(newCoordinate.longitude, privacy: .public))")
    consecutiveFixesInsideCircle = 0
    
    self.activeWatch = AnchorWatch(
      coordinate: newCoordinate,
      radius: watch.radius,
      initialAccuracy: nil,
      createdAt: watch.createdAt,
      swingHistory: watch.swingHistory
    )
    
    if status.alarmReason?.kind == .gpsLost {
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false)
    } else if let fix = latestFix {
      let recalculated = newCoordinate.geodesicDistance(to: fix.coordinate)
      self.currentDistance = recalculated
      if status.alarmReason?.kind == .drag {
        if let recalculated,
           recalculated > watch.radius,
           AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius) {
          alarmPeaks.maxDistance = recalculated
        } else {
          // Vessel is now within the adjusted circle (or fix accuracy is degraded): clear the accumulated
          // peak instead of clamping to `watch.radius` (`max R / R`); the banner falls back to the initial
          // trigger distance while awaiting auto-resolution.
          alarmPeaks.maxDistance = nil
        }
      }
    } else if status.alarmReason?.kind == .drag {
      alarmPeaks.maxDistance = nil
    }
    
    persistState()
    notifyStateChange()
  }


  func arm(coordinate: CLLocationCoordinate2D, radius: Measurement<UnitLength>) {
    Logger.anchor.info("⚓️ Arming anchor watch at (\(coordinate.latitude, privacy: .public), \(coordinate.longitude, privacy: .public)). Radius: \(radius.value, privacy: .public) \(radius.unit.symbol, privacy: .public)")
    consecutiveFixesInsideCircle = 0
    
    // Arming explicitly acknowledges and validates the dropped anchor position, so clear `initialAccuracy`
    // (same as manual adjustment) to prevent the pre-arm degraded-drop banner from reappearing on disarm.
    let currentHistory = activeWatch?.swingHistory ?? []
    let watch = AnchorWatch(
      coordinate: coordinate,
      radius: radius,
      initialAccuracy: nil,
      swingHistory: currentHistory
    )
    self.activeWatch = watch
    self.status = .armed
    self.alarmPeaks = AnchorAlarmPeaks()
    self.isMuted = false
    self.hasSilencedGpsLostInEpisode = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    persistState()
    
    Task { [weak self] in
      let notificationGranted = await self?.permissionService.requestCriticalNotificationAuthorization() ?? false
      // Avoid firing the AlarmKit prompt while iOS is opening System Settings for denied notifications.
      guard notificationGranted else { return }
      // Best-effort AlarmKit permission request (iOS 26+): never blocks arming if denied or unsupported.
      _ = await self?.permissionService.requestAlarmAuthorization()
    }
    
    ensureListeningToGPS()
    startMonitoringSession()
    lastWatchdogFixTimestamp = nil
    restartSignalWatchdog()
    alertOrchestrator.prepareForWatch()
    notifyStateChange()
  }
  
  func disarm() {
    Logger.anchor.info("⚓️ Disarming anchor watch (reverting to dropped state).")
    consecutiveFixesInsideCircle = 0
    
    // Also clear any legacy persisted `initialAccuracy` from an already-armed session saved before arming
    // began clearing it, so disarming never resurfaces the pre-arm degraded-drop banner.
    if let watch = activeWatch, watch.initialAccuracy != nil {
      self.activeWatch = AnchorWatch(
        coordinate: watch.coordinate,
        radius: watch.radius,
        initialAccuracy: nil,
        createdAt: watch.createdAt,
        swingHistory: watch.swingHistory
      )
    }
    self.status = .dropped
    self.alarmPeaks = AnchorAlarmPeaks()
    self.isMuted = false
    self.hasSilencedGpsLostInEpisode = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    stopSignalWatchdog()
    persistState()
    
    alertOrchestrator.stopAllAlerts()
    // Release `.unfiltered` immediately on disarm while preserving the 1 m `.dropped` monitoring
    // session so distance, swing history, and the Live Activity remain live until `clear()`.
    if activeWatch != nil {
      startMonitoringSession()
    } else {
      monitoringToken?.invalidate()
      monitoringToken = nil
    }
    
    notifyStateChange()
  }
  
  /// Clears the active anchor session and returns the service to `.inactive`.
  /// Preserves an active `setupLocationToken` so foreground setup UI continues receiving GPS updates cleanly.
  func clear() {
    Logger.anchor.info("⚓️ Clearing anchor watch completely.")
    consecutiveFixesInsideCircle = 0
    
    self.activeWatch = nil
    self.status = .inactive
    self.alarmPeaks = AnchorAlarmPeaks()
    self.isMuted = false
    self.hasSilencedGpsLostInEpisode = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    stopSignalWatchdog()
    persistState()
    self.currentDistance = nil
    self.pendingFixBaseline = nil

    alertOrchestrator.stopAllAlerts()
    monitoringToken?.invalidate()
    monitoringToken = nil

    if setupLocationToken != nil {
      ensureListeningToGPS()
    } else {
      locationUpdateTask.task?.cancel()
      locationUpdateTask.task = nil
      // Only when the stream really stops: otherwise the setup UI would lose its live fix for ~1 s.
      discardLatestFix()
    }
    
    notifyStateChange()
  }
  
  func silenceAlarm() {
    // CRITICAL MARINE SAFETY: Never arm a hidden pre-mute outside `.alarm`.
    // A late Lock Screen or notification silence tap after auto-resolution or re-arming would
    // otherwise silence the next real anchor alarm with no visible muted indicator.
    // Still stop any residual siren or system alarm defensively without setting `isMuted`.
    guard status.isAlarm else {
      Logger.anchor.info("⚓️ Ignoring silenceAlarm() while status is \(self.status.logLabel, privacy: .public); ensuring alerts are stopped without muting.")
      alertOrchestrator.stopAllAlerts(clearNotifications: false)
      return
    }
    Logger.anchor.info("⚓️ Silencing anchor alarm notifications.")
    isMuted = true
    if status.alarmReason?.kind == .gpsLost {
      hasSilencedGpsLostInEpisode = true
    }
    hasPendingDeferredAlarmAlert = false
    alertOrchestrator.stopAllAlerts()
    notifyStateChange()
  }

  func unSilenceAlarm() {
    Logger.anchor.info("⚓️ Unsilencing anchor alarm notifications.")
    isMuted = false
    hasSilencedGpsLostInEpisode = false
    notifyStateChange()
  }
  
  /// Consumes a cold-launch Lock Screen silence command (`SilenceAnchorAlarmIntent` or
  /// `anchorActionSilence`) once `AppEnvironment` reaches `.ready`.
  ///
  /// Only silences when the active `.alarm` is still the persisted deferred alarm from disk
  /// (`hasPendingDeferredAlarmAlert == true`). If a brand-new live alarm or `.distanceExceeded`
  /// escalation triggered during bootstrap `await`s (`hasPendingDeferredAlarmAlert == false`),
  /// it is left unmuted so a stale Lock Screen tap can never suppress a fresh drag alarm
  /// (`SAFETY_INVARIANTS.md` §1).
  func consumePendingColdLaunchSilence() {
    if hasPendingDeferredAlarmAlert {
      Logger.anchor.info("⚓️ Consuming pending cold-launch anchor silence command before resuming alerts.")
      silenceAlarm()
    } else if !status.isAlarm {
      Logger.anchor.info("⚓️ Consuming pending cold-launch anchor silence command outside .alarm; stopping residual alerts without muting.")
      alertOrchestrator.stopAllAlerts(clearNotifications: false)
    } else {
      Logger.anchor.notice("[ANCHOR_ALARM] ⚓️ Skipping pending cold-launch silence: a fresh live alarm triggered during bootstrap (status: \(self.status.logLabel, privacy: .public), isMuted: \(self.isMuted, privacy: .public)).")
    }
  }

  /// Triggers a deferred persisted `.alarm` alert once `AppEnvironment` finishes bootstrapping
  /// and confirms no cold-launch Lock Screen silence command is pending.
  func resumeAlarmAlertIfNeeded() {
    guard hasPendingDeferredAlarmAlert else { return }
    hasPendingDeferredAlarmAlert = false
    guard case .alarm(let reason) = status, !isMuted else {
      Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Skipped deferred persisted .alarm restart (status: \(self.status.logLabel, privacy: .public), isMuted: \(self.isMuted, privacy: .public)).")
      return
    }
    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM RE-TRIGGERED [deferred persisted relaunch] — \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public) | Details: App bootstrap completed without a pending silence command; restarting persisted .alarm alert.")
    alertOrchestrator.triggerAlarmAlert(makeAlertPayload(for: reason, isResumed: true))
  }

  private func resumeWatch() {
    Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Resuming anchor watch from persisted state (status: \(self.status.logLabel, privacy: .public), reason: \(AnchorAlarmDiagnostics.formatOptionalReason(self.alarmReason), privacy: .public), isMuted: \(self.isMuted, privacy: .public)).")
    startMonitoringSession()
    switch status {
    case .armed:
      alertOrchestrator.prepareForWatch()
      // A relaunch gets a fresh silence window to obtain its first fix.
      restartSignalWatchdog()
    case .alarm(let reason):
      // Keep the silence watchdog running during non-GPS-lost alarms so a silent GNSS blackout
      // while dragging or degraded transitions cleanly to `.gpsSignalLost`.
      if reason.kind != .gpsLost {
        restartSignalWatchdog()
      }
      // Relaunching directly into persisted `.alarm` must explicitly restart the active alert channel
      // unless bootstrap defers activation to `resumeAlarmAlertIfNeeded()`.
      if !isMuted {
        if deferAlarmAlertResume {
          Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Deferring persisted .alarm restart until bootstrap completes (reason: \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public)).")
          hasPendingDeferredAlarmAlert = true
        } else {
          Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM RE-TRIGGERED [persisted relaunch] — \(AnchorAlarmDiagnostics.formatReason(reason), privacy: .public) | Details: Resumed persisted .alarm state from disk while unmuted.")
          alertOrchestrator.triggerAlarmAlert(makeAlertPayload(for: reason, isResumed: true))
        }
      } else {
        Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Persisted .alarm anchor watch is muted; not restarting alert.")
      }
    case .inactive, .droppedPendingPosition, .dropped:
      break
    }
  }
  
  /// Distance filter requested while this service monitors the position.
  /// Why `.unfiltered` once armed: with any distance filter CoreLocation stays silent for a stationary vessel,
  /// which is indistinguishable from a frozen GNSS stream. A steady stream gives the silence watchdog a reliable
  /// heartbeat. Before arming and after disarming, a 1 m filter is enough for passive telemetry and Live Activity
  /// updates; the monitoring token is released completely when the anchor is weighed (`clear()`).
  private var monitoringDistanceFilter: PositioningDistanceFilter {
    switch status {
    case .armed, .alarm:
      return .unfiltered
    case .inactive, .droppedPendingPosition, .dropped:
      return .distance(Measurement(value: 1.0, unit: .meters))
    }
  }

  private func startMonitoringSession() {
    let filter = monitoringDistanceFilter
    if let token = monitoringToken {
      token.update(distanceFilter: filter)
    } else {
      monitoringToken = backgroundMonitoringService.startMonitoring(
        ownerIdentifier: "AnchorWatch",
        distanceFilter: filter
      )
    }
  }

  // MARK: - Silence Watchdog Control

  /// Watchdog runs whenever the watch is actively relying on live GNSS fixes: while `.armed`, during
  /// `.drag` (excluding `.debugSimulation`) / `.gpsDegraded` alarms, and while `.gpsSignalLost` is counting
  /// consecutive fixes inside the circle (so a mid-recovery blackout clears the live distance and countdown).
  private var shouldRunSignalWatchdog: Bool {
    switch status {
    case .armed:
      return true
    case .alarm(let reason):
      switch reason {
      case .debugSimulation:
        return false
      case .distanceExceeded, .poorAccuracy:
        return true
      case .gpsSignalLost:
        return consecutiveFixesInsideCircle > 0
      }
    case .inactive, .droppedPendingPosition, .dropped:
      return false
    }
  }

  private func stopSignalWatchdog(resetWatermark: Bool = true) {
    signalWatchdogTask.task?.cancel()
    signalWatchdogTask.task = nil
    isSignalUncertain = false
    if resetWatermark {
      lastWatchdogFixTimestamp = nil
    }
  }

  /// Restarts the silence countdown from now while `shouldRunSignalWatchdog` is `true`.
  private func restartSignalWatchdog() {
    signalWatchdogTask.task?.cancel()
    signalWatchdogTask.task = nil
    isSignalUncertain = false
    guard shouldRunSignalWatchdog else { return }

    let uncertainAfter = min(signalUncertainAfter, signalSilenceTimeout)
    let remaining = signalSilenceTimeout - uncertainAfter
    let clock = self.clock
    signalWatchdogTask.task = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: uncertainAfter)
        // Optional chaining (no strong binding) so `self` is not retained across the next suspension point.
        self?.markSignalUncertain()
        try await clock.sleep(for: remaining)
        self?.handleSignalSilenceExpired()
      } catch {
        // Cancelled by a fresh fix, disarm, clear or alarm: nothing to do.
      }
    }
  }

  private func markSignalUncertain() {
    guard shouldRunSignalWatchdog, !isSignalUncertain else { return }
    let uncertainSeconds = min(signalUncertainAfter, signalSilenceTimeout).totalSeconds
    let remainingSeconds = (signalSilenceTimeout - min(signalUncertainAfter, signalSilenceTimeout)).totalSeconds
    // A 10 s GNSS dropout breaks the consecutive in-circle streak (`SAFETY_INVARIANTS.md` §1):
    // a single fix arriving after 55 s of silence must never auto-resolve an active alarm.
    consecutiveFixesInsideCircle = 0
    if status.alarmReason?.kind == .gpsLost {
      // Mid-recovery silence during `.gpsSignalLost`: abort recovery immediately instead of displaying
      // a stale distance and a contradictory "GPS-loss alarm imminent" warning under "GPS LOST".
      Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GNSS silence (\(String(format: "%.1f", uncertainSeconds), privacy: .public)s) interrupted .gpsSignalLost recovery; cleared live distance and reset auto-resolve countdown.")
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false)
      notifyStateChange()
      return
    }
    Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ No fresh GPS fix for \(String(format: "%.1f", uncertainSeconds), privacy: .public)s at anchor. Awaiting fix before raising GPS-loss alarm in \(String(format: "%.1f", remainingSeconds), privacy: .public)s.")
    isSignalUncertain = true
    notifyStateChange()
  }

  private func handleSignalSilenceExpired() {
    guard shouldRunSignalWatchdog else { return }
    let timeoutStr = String(format: "%.1f", signalSilenceTimeout.totalSeconds)
    let lastFixInfo: String
    if let lastTimestamp = lastWatchdogFixTimestamp {
      let age = now().timeIntervalSince(lastTimestamp)
      lastFixInfo = "last watchdog fix \(String(format: "%.1f", age))s ago"
    } else {
      lastFixInfo = "no fresh/progressing fix received since arming"
    }
    let explanation = "GNSS silence watchdog expired after \(timeoutStr)s without a fresh or progressing fix (\(lastFixInfo), signalUncertainShown: \(isSignalUncertain))."
    consecutiveFixesInsideCircle = 0
    cancelPendingGpsLostToDegradedTask()
    discardLatestFix()
    if status.alarmReason?.kind == .gpsLost {
      Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GNSS silence recurred during .gpsSignalLost recovery; cleared live distance and reset auto-resolve countdown.")
      stopSignalWatchdog(resetWatermark: false)
      notifyStateChange()
    } else {
      triggerAlarm(reason: .gpsSignalLost, explanation: explanation)
    }
  }

  /// Evaluates whether `fix` proves a live GNSS stream (fresh against system clock OR timestamp strictly
  /// advancing past every fix previously seen), advancing `lastWatchdogFixTimestamp` monotonically.
  /// Supports devices with offset system clocks while rejecting repeated cached fixes.
  private func recordLiveFixProof(_ fix: NavigationFix) -> Bool {
    let hasProgressed = lastWatchdogFixTimestamp.map { fix.timestamp > $0 } ?? false
    // Always keep the maximum so an older cached fix after a newer one can never look like progress.
    lastWatchdogFixTimestamp = max(lastWatchdogFixTimestamp ?? fix.timestamp, fix.timestamp)
    return isFresh(fix) || hasProgressed
  }

  /// Feeds the watchdog with an incoming fix; the countdown restarts only for a fix proving a live stream.
  /// A fix counts when:
  /// - its own measurement time is fresh against the system clock, or
  /// - its measurement time strictly progresses past every fix seen since arming. This keeps a healthy stream alive when
  ///   the system clock is off by more than `maxDropFixAge` (e.g. an iPad without network time for days), whereas a cached
  ///   position re-delivered with the same timestamp never progresses and is ignored.
  /// Known trade-off: a buffered batch of old fixes with increasing timestamps also progresses. It restarts the countdown
  /// once; the silence that follows still raises the alarm one window later, so detection is delayed, never lost.
  /// A stationary vessel still emits fixes with new timestamps thanks to the unfiltered stream requested while armed.
  @discardableResult
  private func registerFixForSignalWatchdog(_ fix: NavigationFix) -> Bool {
    let isLive = recordLiveFixProof(fix)
    guard shouldRunSignalWatchdog else { return isLive }

    guard isLive else {
      Logger.anchor.warning("⚓️ Ignored stale, non-progressing fix for the silence watchdog (age: \(self.now().timeIntervalSince(fix.timestamp), privacy: .public)s).")
      return false
    }

    let wasUncertain = isSignalUncertain
    restartSignalWatchdog()
    // Publish the cleared hint explicitly rather than relying on the caller emitting a state afterwards.
    if wasUncertain {
      notifyStateChange()
    }
    return true
  }
  
  private func persistState() {
    debouncePersistTask?.cancel()
    debouncePersistTask = nil
    
    let session = AnchorSessionData(
      activeWatch: activeWatch,
      status: status,
      alarmPeaks: alarmPeaks
    )
    stateStore.saveSession(session)
  }

  
  private func ensureListeningToGPS() {
    if locationUpdateTask.task == nil {
      startListeningToGPS()
    }
  }

  private func cancelDegradedAlertTask() {
    degradedAlertTask?.cancel()
    degradedAlertTask = nil
  }

  private func cancelPendingGpsLostToDegradedTask() {
    pendingGpsLostToDegradedTask?.cancel()
    pendingGpsLostToDegradedTask = nil
    gpsLostRecoveryWindowReady = false
    pendingGpsLostRecoveryPeakAccuracy = nil
  }

  private func resetDegradedState() {
    cancelDegradedAlertTask()
    isSensorDegraded = false
    degradedPhase = .none
  }

  private static func isValidLocationFix(_ fix: NavigationFix) -> Bool {
    fix.horizontalAccuracy.value.isFinite
      && fix.horizontalAccuracy > Measurement(value: 0.0, unit: .meters)
      && CLLocationCoordinate2DIsValid(fix.coordinate)
  }

  private func handleInvalidLocationFix(_ fix: NavigationFix, streamState: String) {
    consecutiveFixesInsideCircle = 0
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    discardLatestFix()
    if status == .armed || (status.isAlarm && status.alarmReason?.kind != .gpsLost) {
      let explanation: String
      if let watch = activeWatch {
        explanation = AnchorAlarmDiagnostics.evaluatorTriggerExplanation(
          reason: .gpsSignalLost,
          fix: fix,
          watch: watch,
          distance: nil,
          streamState: streamState,
          now: now(),
          additionalNote: "invalid accuracy (<= 0 m) or coordinate"
        )
      } else {
        explanation = "Invalid accuracy (<= 0 m) or coordinate on \(streamState) fix."
      }
      triggerAlarm(reason: .gpsSignalLost, explanation: explanation)
    } else if status.alarmReason?.kind == .gpsLost {
      stopSignalWatchdog(resetWatermark: false)
      notifyStateChange()
    } else {
      notifyStateChange()
    }
  }

  private func startListeningToGPS() {
    locationUpdateTask.task?.cancel()
    // Subscribe synchronously on @MainActor so no fix emitted right after arm()/drop()/setup is missed.
    let stream = positioningService.locationUpdates
    locationUpdateTask.task = Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled else { break }
        switch state {
        case .active(let fix):
          guard let self else { break }
          if !Self.isValidLocationFix(fix), self.status.isArmedOrAlarming {
            self.handleInvalidLocationFix(fix, streamState: "active")
            break
          }
          let isLive = self.registerFixForSignalWatchdog(fix)
          if isLive || !self.status.isArmedOrAlarming {
            self.resetDegradedState()
          }
          self.processLocationFix(fix, evaluateAlarm: true, isLiveStreamFix: isLive)
        case .degraded(let fix):
          guard let self else { break }
          if !Self.isValidLocationFix(fix), self.status.isArmedOrAlarming {
            self.handleInvalidLocationFix(fix, streamState: "degraded")
            break
          }
          let isLive = self.registerFixForSignalWatchdog(fix)
          self.handleDegradedLocationFix(fix, isLiveStreamFix: isLive)
        case .lost(let error):
          self?.handleLostFix(error: error)
        }
      }
    }
  }
  
  /// GPS stream lost: forget the last position and distance so the UI never displays a stale reassuring distance,
  /// and transition any armed or non-GPS-lost alarm state into `.gpsSignalLost` so the skipper is alerted.
  private func handleLostFix(error: Error) {
    consecutiveFixesInsideCircle = 0
    resetDegradedState()
    cancelPendingGpsLostToDegradedTask()
    discardLatestFix()
    if status == .armed || (status.isAlarm && status.alarmReason?.kind != .gpsLost) {
      let errorDescription: String
      if let clError = error as? CLError {
        errorDescription = "CLError(code: \(clError.code.rawValue)) \(clError.localizedDescription)"
      } else {
        errorDescription = "\(type(of: error)): \(error.localizedDescription)"
      }
      let authStatus = String(describing: positioningService.currentAuthorizationStatus)
      let explanation = "Positioning stream emitted .lost (\(errorDescription), authorizationStatus: \(authStatus))."
      triggerAlarm(reason: .gpsSignalLost, explanation: explanation)
    } else {
      // Stop any mid-recovery silence watchdog so `isSignalUncertain` never remains stuck at `true`,
      // while preserving `lastWatchdogFixTimestamp` if the watch remains active so older cached batches stay rejected.
      stopSignalWatchdog(resetWatermark: !status.isArmedOrAlarming)
      notifyStateChange()
    }
  }

  /// Handles temporary GPS accuracy degradation during anchor watch.
  /// Technical Design Choice:
  /// - Never auto-resolves an active alarm on `.degraded` fixes (`SAFETY_INVARIANTS.md` §1).
  /// - `CoreLocationPositioningService` marks any fix with `horizontalAccuracy > 50 m` as `.degraded`, whereas
  ///   `AnchorEvaluator.requiredAccuracy(for:)` scales with `radius / 2` (up to 250 m for a 500 m radius).
  ///   When a `.degraded` fix still satisfies `AnchorEvaluator.isAccurateEnough(_:for:)` for a large radius,
  ///   `.distanceExceeded` triggers immediately so a vessel can never drag silently outside the guard circle.
  /// - Never downgrades a confirmed `.drag` alarm to `.poorAccuracy` (preserves drag headline, peak distance,
  ///   and mute state while surfacing degraded GPS as a secondary warning).
  /// - While in `.gpsSignalLost`, never publishes `currentDistance` on a degraded non-escalating fix, and
  ///   transitions quietly to `.poorAccuracy` (without unmuting or re-alerting) only after `degradedAlertDelay` (2 s)
  ///   of sustained poor-accuracy fixes.
  private func handleDegradedLocationFix(_ fix: NavigationFix, isLiveStreamFix: Bool = true) {
    consecutiveFixesInsideCircle = 0

    // Never allow a stale cached replay to overwrite active alarm telemetry, escalate `.gpsSignalLost`,
    // or leave a mid-recovery silence watchdog running (`SAFETY_INVARIANTS.md` §1 & §2).
    if status.isAlarm, !isLiveStreamFix {
      if status.alarmReason?.kind == .gpsLost {
        cancelPendingGpsLostToDegradedTask()
        discardLatestFix()
        stopSignalWatchdog(resetWatermark: false)
      }
      notifyStateChange()
      return
    }

    // While in `.gpsSignalLost`, never write `latestFix`, `gpsAccuracy`, or `currentDistance` unless this fix
    // escalates to `.distanceExceeded` or completes a sustained (>= 2 live fixes over >= 2 s) `.poorAccuracy`
    // recovery (`SAFETY_INVARIANTS.md` §1 & §2 — prevents bogus Lock Screen mini-radar dots, frozen SOG, and
    // unthrottled ActivityKit wakeups).
    if status.alarmReason?.kind == .gpsLost {
      if let watch = activeWatch, let anchorCoord = watch.coordinate {
        let candidateDistance = anchorCoord.geodesicDistance(to: fix.coordinate)
        if AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius),
           let candidateDistance,
           candidateDistance > watch.radius {
          self.latestFix = fix
          self.gpsAccuracy = fix.horizontalAccuracy
          self.currentDistance = candidateDistance
          self.isSensorDegraded = true
          recordSwingPointIfNeeded(fix: fix)
          cancelPendingGpsLostToDegradedTask()
          if !triggerDegradedAlarmIfNeeded(includeAccuracyAlarms: false, source: .incomingDegradedFix) {
            notifyStateChange()
          }
          return
        }
        if fix.horizontalAccuracy > AnchorEvaluator.requiredAccuracy(for: watch.radius) {
          if attemptGpsLostToPoorAccuracyRecovery(with: fix, watch: watch, isDegradedStream: true) {
            return
          }
        } else {
          cancelPendingGpsLostToDegradedTask()
        }
      }
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false)
      notifyStateChange()
      return
    }

    processLocationFix(fix, evaluateAlarm: false, notify: false, isLiveStreamFix: isLiveStreamFix)

    guard status.isArmedOrAlarming else {
      notifyStateChange()
      return
    }
    isSensorDegraded = true

    if status.isAlarm, let watch = activeWatch {
      recordAlarmPeaks(distance: currentDistance, accuracy: fix.horizontalAccuracy, watch: watch)
    }

    if triggerDegradedAlarmIfNeeded(
      includeAccuracyAlarms: status == .armed && degradedPhase == .elapsed,
      source: .incomingDegradedFix
    ) {
      return
    }

    guard status == .armed else {
      notifyStateChange()
      return
    }

    switch degradedPhase {
    case .none:
      degradedPhase = .debouncing
      let accuracyMeters = String(format: "%.1f", fix.horizontalAccuracy.converted(to: .meters).value)
      let delaySeconds = String(format: "%.1f", degradedAlertDelay.totalSeconds)
      if let watch = activeWatch {
        let radiusMeters = String(format: "%.1f", watch.radius.converted(to: .meters).value)
        let requiredMeters = String(format: "%.1f", AnchorEvaluator.requiredAccuracy(for: watch.radius).converted(to: .meters).value)
        Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GPS accuracy degraded at anchor (accuracy: \(accuracyMeters, privacy: .public)m, required: <= \(requiredMeters, privacy: .public)m for radius \(radiusMeters, privacy: .public)m). Debouncing accuracy alarm for \(delaySeconds, privacy: .public)s while preserving distance checks when accuracy suffices.")
      } else {
        Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ GPS accuracy degraded at anchor (accuracy: \(accuracyMeters, privacy: .public)m). Debouncing accuracy alarm for \(delaySeconds, privacy: .public)s while preserving distance checks when accuracy suffices.")
      }
      scheduleDegradedAlertTask()
      notifyStateChange()
    case .debouncing, .elapsed:
      notifyStateChange()
    }
  }

  private enum DegradedEvaluationSource {
    case incomingDegradedFix
    case debounceTimerExpired
  }

  private func scheduleDegradedAlertTask() {
    let delay = degradedAlertDelay
    let clock = self.clock
    cancelDegradedAlertTask()
    degradedAlertTask = Task { @MainActor [weak self] in
      try? await clock.sleep(for: delay)
      guard let self = self,
            !Task.isCancelled,
            self.isSensorDegraded,
            self.status == .armed else { return }

      self.degradedPhase = .elapsed
      self.triggerDegradedAlarmIfNeeded(includeAccuracyAlarms: true, source: .debounceTimerExpired)
    }
  }

  /// Requires at least 2 live poor-accuracy fixes separated by `>= degradedAlertDelay` (2 s) on `self.clock`
  /// before transitioning quietly from `.gpsSignalLost` to `.poorAccuracy` (preserving `isMuted`).
  /// Rejects single multipath blips and sub-2 s buffered bursts without leaking `latestFix`/`gpsAccuracy`/`currentDistance`.
  private func attemptGpsLostToPoorAccuracyRecovery(
    with fix: NavigationFix,
    watch: AnchorWatch,
    isDegradedStream: Bool
  ) -> Bool {
    let requiredAccuracy = AnchorEvaluator.requiredAccuracy(for: watch.radius)
    guard status.alarmReason?.kind == .gpsLost,
          Self.isValidLocationFix(fix),
          fix.horizontalAccuracy > requiredAccuracy else {
      return false
    }

    let candidatePeak = max(pendingGpsLostRecoveryPeakAccuracy ?? fix.horizontalAccuracy, fix.horizontalAccuracy)
    pendingGpsLostRecoveryPeakAccuracy = candidatePeak

    if gpsLostRecoveryWindowReady {
      cancelPendingGpsLostToDegradedTask()
      let peakAccuracy = max(alarmPeaks.maxAccuracy ?? candidatePeak, candidatePeak)
      alarmPeaks.maxAccuracy = peakAccuracy
      self.latestFix = fix
      self.gpsAccuracy = fix.horizontalAccuracy
      self.isSensorDegraded = isDegradedStream
      if let anchorCoord = watch.coordinate {
        self.currentDistance = anchorCoord.geodesicDistance(to: fix.coordinate)
      }
      self.status = .alarm(reason: .poorAccuracy(accuracy: peakAccuracy, requiredAccuracy: requiredAccuracy))
      Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Sustained poor-accuracy GPS resumed after .gpsSignalLost; transitioned quietly to .poorAccuracy (muted: \(self.isMuted, privacy: .public)).")
      restartSignalWatchdog()
      persistState()
      notifyStateChange()
      return true
    }

    if pendingGpsLostToDegradedTask == nil {
      let delay = degradedAlertDelay
      let expirationWindow = Duration.seconds(Self.maxDropFixAge) - delay
      let clock = self.clock
      pendingGpsLostToDegradedTask = Task { @MainActor [weak self] in
        do {
          try await clock.sleep(for: delay)
          guard !Task.isCancelled else { return }
          // Re-acquire `self` per suspension point so the task never retains `AnchorService` across sleeps.
          if let self {
            guard self.status.alarmReason?.kind == .gpsLost else { return }
            self.gpsLostRecoveryWindowReady = true
          } else {
            return
          }
          if expirationWindow > .zero {
            try await clock.sleep(for: expirationWindow)
            guard !Task.isCancelled else { return }
            if let self {
              guard self.status.alarmReason?.kind == .gpsLost else { return }
              // Expire the recovery window after 15 s without a follow-up fix (immune to NTP clock jumps).
              self.gpsLostRecoveryWindowReady = false
              self.pendingGpsLostRecoveryPeakAccuracy = nil
              self.pendingGpsLostToDegradedTask = nil
            }
          }
        } catch {
          // Cancelled by recovery, escalation, disarm, or clear.
        }
      }
    }
    return false
  }

  /// Evaluates whether the latest degraded fix triggers or escalates an alarm.
  /// - `.distanceExceeded` (only emitted by `AnchorEvaluator` when `isAccurateEnough(_:for:)` is true)
  ///   triggers immediately regardless of debounce phase, closing the 50 m..radius/2 dead zone.
  /// - `.poorAccuracy` and `.gpsSignalLost` trigger only while `.armed` once `includeAccuracyAlarms` is true.
  /// - Never evaluates `.autoResolveAlarm` on degraded GPS data.
  @discardableResult
  private func triggerDegradedAlarmIfNeeded(
    includeAccuracyAlarms: Bool,
    source: DegradedEvaluationSource
  ) -> Bool {
    guard status == .armed || status.canEscalateToDistanceExceeded,
          let watch = activeWatch,
          let fix = latestFix else {
      return false
    }
    let evaluationResult = evaluator.evaluate(
      fix: fix,
      watch: watch,
      currentStatus: status,
      precomputedDistance: currentDistance
    )
    guard case .triggerAlarm(let reason) = evaluationResult else {
      return false
    }
    switch reason {
    case .distanceExceeded:
      let note = "immediate distance check on .degraded fix (accuracy <= radius/2, degradedPhase: \(String(describing: degradedPhase)))"
      let explanation = AnchorAlarmDiagnostics.evaluatorTriggerExplanation(
        reason: reason,
        fix: fix,
        watch: watch,
        distance: currentDistance,
        streamState: "degraded",
        now: now(),
        additionalNote: note
      )
      triggerAlarm(reason: reason, explanation: explanation)
      return true
    case .gpsSignalLost, .poorAccuracy:
      guard status == .armed, includeAccuracyAlarms else { return false }
      let note: String
      switch source {
      case .debounceTimerExpired:
        note = "degraded accuracy debounce (\(String(format: "%.1f", degradedAlertDelay.totalSeconds))s) expired while fix remained degraded"
      case .incomingDegradedFix:
        note = "incoming .degraded fix after debounce window had already elapsed"
      }
      let explanation = AnchorAlarmDiagnostics.evaluatorTriggerExplanation(
        reason: reason,
        fix: fix,
        watch: watch,
        distance: currentDistance,
        streamState: "degraded",
        now: now(),
        additionalNote: note
      )
      triggerAlarm(reason: reason, explanation: explanation)
      return true
    case .debugSimulation:
      return false
    }
  }
  
  private let evaluator = AnchorEvaluator()

  /// Consecutive good fixes inside the circle needed to auto-resolve a dragging alarm (~5 s at 1 Hz).
  static let fixesInsideCircleToResolve = 5
  private var consecutiveFixesInsideCircle = 0
  /// Limits the "waiting for a more accurate fix" log to once per pending drop.
  private var hasLoggedInaccuratePendingFix = false

  private func processLocationFix(
    _ fix: NavigationFix,
    evaluateAlarm: Bool = true,
    notify: Bool = true,
    isLiveStreamFix: Bool = true
  ) {
    let isGpsLostStatus = status.alarmReason?.kind == .gpsLost
    // During any active alarm, a stale cached replay must never overwrite live telemetry, escalate
    // `.gpsSignalLost`, or preserve an in-progress auto-resolve streak (`SAFETY_INVARIANTS.md` §1 & §2).
    if status.isAlarm, !isLiveStreamFix {
      consecutiveFixesInsideCircle = 0
      if isGpsLostStatus {
        cancelPendingGpsLostToDegradedTask()
        discardLatestFix()
        stopSignalWatchdog(resetWatermark: false)
      }
      if notify {
        notifyStateChange()
      }
      return
    }
    if !isGpsLostStatus {
      self.latestFix = fix
      self.gpsAccuracy = fix.horizontalAccuracy
    }
    
    // Technical Design Choice: Auto-fulfill pending position drop on first incoming GPS fix
    // Stale or buffered fixes still feed `latestFix` (no silent filtering), but must never place the anchor.
    // The accuracy check comes first: a pending drop placed from an 80 m cold-start fix would put the anchor (and
    // the whole swing circle) off by that much. Unlike an immediate `drop()`, no fix existed at drop time anyway,
    // so waiting for one the watch can trust costs little.
    if status == .droppedPendingPosition, let watch = activeWatch,
       !AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius) {
      // Logged once per pending drop: the GPS can hover just above the threshold for minutes at 1 Hz.
      if !hasLoggedInaccuratePendingFix {
        hasLoggedInaccuratePendingFix = true
        Logger.anchor.warning("⚓️ Pending drop waiting for a more accurate fix (\(fix.horizontalAccuracy.marineAnchorDistanceFormatted(), privacy: .public)).")
      }
    } else if status == .droppedPendingPosition, let watch = activeWatch, canResolvePendingDrop(with: fix) {
      let accuracyMeters = fix.horizontalAccuracy.converted(to: .meters).value
      Logger.anchor.info("⚓️ Acquired first GPS fix for pending anchor drop at (\(fix.coordinate.latitude, privacy: .public), \(fix.coordinate.longitude, privacy: .public)) with accuracy \(accuracyMeters, privacy: .public)m")
      
      self.activeWatch = AnchorWatch(
        coordinate: fix.coordinate,
        radius: watch.radius,
        initialAccuracy: fix.horizontalAccuracy,
        createdAt: watch.createdAt
      )
      self.status = .dropped
      persistState()
    }
    
    guard let watch = activeWatch, let anchorCoord = watch.coordinate, status != .inactive, status != .droppedPendingPosition else {
      // Publish live `latestFix` / `gpsAccuracy` updates even while in `.setup` (`.inactive`).
      if notify {
        notifyStateChange()
      }
      return
    }
    
    let distance = anchorCoord.geodesicDistance(to: fix.coordinate)
    
    if evaluateAlarm {
      let evaluationResult = evaluator.evaluate(
        fix: fix,
        watch: watch,
        currentStatus: status,
        precomputedDistance: distance
      )

      if isGpsLostStatus {
        // Never publish `latestFix`, `gpsAccuracy`, or `currentDistance` while `.gpsSignalLost` remains
        // unresolved on poor accuracy or a stale cached fix (`SAFETY_INVARIANTS.md` §1 & §2).
        if case .autoResolveAlarm = evaluationResult, isLiveStreamFix {
          self.latestFix = fix
          self.gpsAccuracy = fix.horizontalAccuracy
          self.currentDistance = distance
          cancelPendingGpsLostToDegradedTask()
        } else if case .triggerAlarm(let reason) = evaluationResult, reason.kind == .drag {
          self.latestFix = fix
          self.gpsAccuracy = fix.horizontalAccuracy
          self.currentDistance = distance
          cancelPendingGpsLostToDegradedTask()
        } else {
          if isLiveStreamFix, fix.horizontalAccuracy > AnchorEvaluator.requiredAccuracy(for: watch.radius) {
            if attemptGpsLostToPoorAccuracyRecovery(with: fix, watch: watch, isDegradedStream: false) {
              return
            }
          } else {
            cancelPendingGpsLostToDegradedTask()
          }
          discardLatestFix()
          stopSignalWatchdog(resetWatermark: false)
        }
      } else {
        self.currentDistance = distance
      }
      
      // Record swing point only for live, trustworthy fixes (never stale cache replays or degraded multipath jumps).
      if isLiveStreamFix,
         status == .dropped || (status.isArmedOrAlarming && AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius)) {
        recordSwingPointIfNeeded(fix: fix)
      }

      if !isGpsLostStatus, status.isAlarm {
        recordAlarmPeaks(distance: distance, accuracy: fix.horizontalAccuracy, watch: watch)
      }

      if case .autoResolveAlarm = evaluationResult {
        if isLiveStreamFix {
          consecutiveFixesInsideCircle += 1
        }
      } else {
        consecutiveFixesInsideCircle = 0
      }

      switch evaluationResult {
      case .maintainState:
        break
        
      case .triggerAlarm(let reason):
        let additionalNote: String?
        if case .poorAccuracy = reason {
          additionalNote = "triggered immediately on .active fix (accuracy <= 50m positioning threshold, so no degraded debounce)"
        } else {
          additionalNote = nil
        }
        let explanation = AnchorAlarmDiagnostics.evaluatorTriggerExplanation(
          reason: reason,
          fix: fix,
          watch: watch,
          distance: distance,
          streamState: "active",
          now: now(),
          additionalNote: additionalNote
        )
        triggerAlarm(reason: reason, explanation: explanation)
        return
        
      case .autoResolveAlarm(let reason):
        // Hysteresis: a dragging boat sitting on the radius would otherwise stop and restart the siren (and unmute
        // it) on every GPS jitter. Only several consecutive live fixes inside the circle resolve the alarm. This also
        // applies on purpose to sensor alarms (`.poorAccuracy`, `.gpsSignalLost`) while GPS quality oscillates.
        guard isLiveStreamFix else { break }
        if consecutiveFixesInsideCircle < Self.fixesInsideCircleToResolve {
          // If recovering from `.gpsSignalLost`, start the silence watchdog once on the first accepted fix
          // (subsequent fixes already reset it via `registerFixForSignalWatchdog`).
          if isGpsLostStatus, signalWatchdogTask.task == nil {
            restartSignalWatchdog()
          }
          break
        }
        consecutiveFixesInsideCircle = 0
        switch reason {
        case .vesselReturnedInCircle(let distance):
          Logger.anchor.info("⚓️ Vessel returned within anchor radius (\(Int(distance.value), privacy: .public)m). Auto-resolving alarm.")
          status = .armed
          alarmPeaks = AnchorAlarmPeaks()
          isMuted = false
          hasSilencedGpsLostInEpisode = false
          hasPendingDeferredAlarmAlert = false
          cancelPendingGpsLostToDegradedTask()
          alertOrchestrator.stopAllAlerts()
          persistState()
          restartSignalWatchdog()
        }
      }
    } else {
      self.currentDistance = distance
      if isLiveStreamFix,
         status == .dropped || (status.isArmedOrAlarming && AnchorEvaluator.isAccurateEnough(fix.horizontalAccuracy, for: watch.radius)) {
        recordSwingPointIfNeeded(fix: fix)
      }
    }

    if notify {
      notifyStateChange()
    }
  }

  // MARK: - Swing History & Debounced Persistence

  private static let minSwingDistanceThreshold = Measurement(value: 2.0, unit: UnitLength.meters)
  private var debouncePersistTask: Task<Void, Never>?

  /// Records a vessel location fix into activeWatch.swingHistory if purely spatial filtering conditions are met.
  /// Technical Design Choice: Purely spatial sampling (>= 2m movement) ensures stationary vessels do not exhaust
  /// the circular buffer over long anchorage periods. Updates in-memory state immediately for live map rendering,
  /// while disk persistence is debounced asynchronously to ensure eventual consistency even if movement stops.
  private func recordSwingPointIfNeeded(fix: NavigationFix) {
    guard activeWatch != nil, (status == .dropped || status.isArmedOrAlarming) else { return }

    let newCoord = fix.coordinate
    if let lastCoordinate = activeWatch?.swingHistory.last?.coordinate {
      // Purely spatial filter: strictly require moving >= 2 meters with valid geodesic coordinates
      guard let deltaDistance = lastCoordinate.geodesicDistance(to: newCoord),
            deltaDistance >= Self.minSwingDistanceThreshold else {
        return
      }
    }

    let sample = AnchorSwingPoint(coordinate: newCoord, timestamp: fix.timestamp)
    // Mutate `activeWatch` directly without binding a local copy so ARC does not trigger a CoW reallocation.
    activeWatch?.appendSwingPoint(sample)
    
    schedulePersistState()
  }

  /// Immediately flushes any pending debounced persistence task (swing trail or alarm peaks) on backgrounding.
  func flushPendingPersistenceIfNeeded() {
    guard debouncePersistTask != nil else { return }
    persistState()
  }

  /// Flushes any pending debounced snapshot and awaits the background disk writer before OS suspension.
  func emergencyFlushAsync() async {
    flushPendingPersistenceIfNeeded()
    await stateStore.flush()
  }

  /// Schedules a debounced disk save task (5 minutes) if a persistence task is not already pending.
  /// Technical Design Choice: Ensures that state is deterministically flushed to disk after movement stops,
  /// without swamping disk I/O on every 2-meter position update.
  private func schedulePersistState() {
    guard debouncePersistTask == nil else { return }
    let clock = self.clock
    
    debouncePersistTask = Task { @MainActor [weak self] in
      try? await clock.sleep(for: .seconds(300))
      guard !Task.isCancelled else { return }
      self?.persistState()
      self?.debouncePersistTask = nil
    }
  }



  /// Constructs localized notification titles and descriptive bodies for anchor alarm triggers.
  /// Technical Design Choice: Uses `marineAnchorDistanceFormatted()` on `Measurement<UnitLength>`
  /// to ensure dynamic unit representation (meters for metric, feet for US/UK) based on user phone settings.
  private func notificationContent(for reason: AnchorAlarmReason) -> (title: String, body: String) {
    switch reason {
    case .distanceExceeded(let distance, let radius):
      let distStr = distance.marineAnchorDistanceFormatted()
      let radStr = radius.marineAnchorDistanceFormatted()
      return (
        title: String(localized: "⚓️ DRAGGING ANCHOR!"),
        body: String(localized: "Vessel position is \(distStr) from anchor point (radius limit: \(radStr)).")
      )
    case .poorAccuracy(let accuracy, let requiredAccuracy):
      let accStr = accuracy.marineAnchorDistanceFormatted()
      let reqStr = requiredAccuracy.marineAnchorDistanceFormatted()
      return (
        title: String(localized: "⚠️ Anchor Alarm: GPS Degraded"),
        body: String(localized: "GPS accuracy degraded to \(accStr) (required: \(reqStr)).")
      )
    case .gpsSignalLost:
      return (
        title: String(localized: "⚠️ Anchor Alarm: GPS Lost"),
        body: String(localized: "GPS position signal lost during active anchor watch.")
      )
    case .debugSimulation:
      return (
        title: String(localized: "⚓️ DRAGGING ANCHOR! (Debug)"),
        body: String(localized: "Debug simulation anchor alarm triggered.")
      )
    }
  }

  private func makeAlertPayload(
    for reason: AnchorAlarmReason,
    isResumed: Bool
  ) -> AnchorAlarmAlertPayload {
    let content = notificationContent(for: reason)
    return AnchorAlarmAlertPayload(
      reason: reason,
      notificationTitle: content.title,
      notificationBody: content.body,
      isResumed: isResumed
    )
  }

  /// Records worst distance / accuracy observed during the current alarm episode without mutating
  /// `status` (so root views and Live Activity throttling remain untouched) and persists debounced.
  private func recordAlarmPeaks(
    distance: Measurement<UnitLength>?,
    accuracy: Measurement<UnitLength>,
    watch: AnchorWatch
  ) {
    var didUpdate = false
    if status.alarmReason?.kind == .drag,
       let distance,
       distance.value.isFinite,
       distance > watch.radius,
       AnchorEvaluator.isAccurateEnough(accuracy, for: watch.radius),
       alarmPeaks.maxDistance.map({ distance > $0 }) ?? true {
      alarmPeaks.maxDistance = distance
      didUpdate = true
    }
    if accuracy.value.isFinite,
       accuracy > AnchorEvaluator.requiredAccuracy(for: watch.radius),
       alarmPeaks.maxAccuracy.map({ accuracy > $0 }) ?? true {
      alarmPeaks.maxAccuracy = accuracy
      didUpdate = true
    }
    if didUpdate {
      schedulePersistState()
    }
  }

  private func triggerAlarm(reason: AnchorAlarmReason, explanation: String) {
    let previousStatus = status
    let wasMuted = isMuted
    let transition: String
    if case .alarm(let previousReason) = previousStatus {
      transition = "transition from \(AnchorAlarmDiagnostics.formatReason(previousReason)), wasMuted: \(wasMuted)"
    } else {
      transition = "from status: \(previousStatus.logLabel)"
    }
    let summary = AnchorAlarmDiagnostics.formatReason(reason)
    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM TRIGGERED [\(transition, privacy: .public)] — \(summary, privacy: .public) | Details: \(explanation, privacy: .public)")
    
    consecutiveFixesInsideCircle = 0
    cancelDegradedAlertTask()
    cancelPendingGpsLostToDegradedTask()
    self.status = .alarm(reason: reason)
    switch reason {
    case .distanceExceeded(let distance, _):
      alarmPeaks.maxDistance = max(alarmPeaks.maxDistance ?? distance, distance)
    case .poorAccuracy(let accuracy, _):
      alarmPeaks.maxAccuracy = max(alarmPeaks.maxAccuracy ?? accuracy, accuracy)
    case .gpsSignalLost, .debugSimulation:
      break
    }
    if reason.kind == .gpsLost {
      // Unify degraded-sensor state and never retain a stale reassuring distance/fix when GPS is lost (`SAFETY_INVARIANTS.md` §1).
      // Keep `lastWatchdogFixTimestamp` monotonic while the watch stays active so older cached batches cannot masquerade as live.
      resetDegradedState()
      discardLatestFix()
      stopSignalWatchdog(resetWatermark: false)
    } else {
      if isSensorDegraded {
        degradedPhase = .elapsed
      }
      // Keep the silence watchdog armed during `.drag` / `.gpsDegraded` (excluding `.debugSimulation`) so a silent GNSS blackout transitions to `.gpsSignalLost`.
      restartSignalWatchdog()
    }
    // If the skipper already silenced `.gpsSignalLost` in this unresolved GPS-alarm episode and signal
    // dropped out again after a temporary `.poorAccuracy` recovery, keep mute intact to prevent cliff-side
    // alarm fatigue; confirmed physical `.drag` always resets this and unmutes (`SAFETY_INVARIANTS.md` §1).
    let preservePriorGpsLostSilence =
      reason.kind == .gpsLost && wasMuted && hasSilencedGpsLostInEpisode
    if reason.kind == .drag {
      hasSilencedGpsLostInEpisode = false
    }

    if preservePriorGpsLostSilence {
      Logger.anchor.info("[ANCHOR_ALARM] ⚓️ Returned to .gpsSignalLost while prior GPS-lost silence remains active in episode; preserving muted state.")
      self.hasPendingDeferredAlarmAlert = false
      persistState()
      notifyStateChange()
      return
    }

    // Escalating into a new unacknowledged alarm mode always unmutes and re-alerts (`SAFETY_INVARIANTS.md` §1).
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    persistState()
    
    alertOrchestrator.triggerAlarmAlert(makeAlertPayload(for: reason, isResumed: false))
    
    notifyStateChange()
  }
  
  func simulateDebugDragging() {
    Logger.anchor.fault("🚨 Debug dragging simulation triggered!")
    self.isMuted = false
    self.alarmPeaks = AnchorAlarmPeaks()
    self.hasSilencedGpsLostInEpisode = false
    
    // Offset simulated anchor coordinate from current GPS location so real GPS fixes compute distance > radius.
    // Falls back to `positioningService.lastKnownLocation` when triggered from `.inactive` (lazy GPS subscription).
    let referenceFix = latestFix ?? positioningService.lastKnownLocation
    if let referenceFix {
      if latestFix == nil {
        self.latestFix = referenceFix
        self.gpsAccuracy = referenceFix.horizontalAccuracy
      }
      let currentCoord = referenceFix.coordinate
      let offsetLat = currentCoord.latitude + 0.0015 // ~165 meters north
      self.activeWatch = AnchorWatch(
        coordinate: CLLocationCoordinate2D(latitude: offsetLat, longitude: currentCoord.longitude),
        radius: Measurement(value: 30, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      )
    } else {
      self.activeWatch = AnchorWatch(
        coordinate: CLLocationCoordinate2D(latitude: 47.218371, longitude: -1.553621),
        radius: Measurement(value: 30, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      )
    }
    self.currentDistance = Measurement(value: 165, unit: .meters)
    ensureListeningToGPS()
    triggerAlarm(reason: .debugSimulation, explanation: "Triggered manually via simulateDebugDragging().")
  }
}

private extension Duration {
  /// Seconds as a `TimeInterval`, to compare monotonic elapsed time with `Date` differences.
  var totalSeconds: TimeInterval {
    TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
  }
}

/// Pure-Swift fallback orchestrator used when `AnchorService` is instantiated directly without
/// an explicit infrastructure orchestrator (e.g. legacy unit tests). Keeps `Services/Anchor/`
/// 100% agnostic of `AlarmKit` and `UIKit`.
@MainActor
private final class FallbackInAppAnchorAlertOrchestrator: AnchorAlertOrchestrating {
  private let alarmAudioService: any AlarmAudioServiceProtocol
  private let notificationService: any NotificationService
  private var alertGeneration: UInt64 = 0
  private var notificationTask: Task<Void, Never>?

  init(
    alarmAudioService: any AlarmAudioServiceProtocol,
    notificationService: any NotificationService
  ) {
    self.alarmAudioService = alarmAudioService
    self.notificationService = notificationService
  }

  isolated deinit {
    notificationTask?.cancel()
  }

  func prepareForWatch() {
    alarmAudioService.prepareAudioSession()
  }

  func triggerAlarmAlert(_ payload: AnchorAlarmAlertPayload) {
    alertGeneration &+= 1
    let generation = alertGeneration
    notificationTask?.cancel()
    notificationTask = nil

    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 Dispatching fallback in-app anchor alarm (reason: \(AnchorAlarmDiagnostics.formatReason(payload.reason), privacy: .public), resumed: \(payload.isResumed, privacy: .public), sendNotification: \(!payload.isResumed, privacy: .public)).")
    alarmAudioService.startSiren()
    guard !payload.isResumed else { return }

    let notificationService = self.notificationService
    notificationTask = Task { @MainActor [weak self] in
      guard self?.alertGeneration == generation, !Task.isCancelled else { return }
      do {
        try await notificationService.sendCriticalNotification(
          title: payload.notificationTitle,
          body: payload.notificationBody,
          identifier: NotificationIntent.anchorDragging.rawValue
        )
      } catch {
        Logger.anchor.error("Failed to schedule anchor dragging critical notification: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func stopAllAlerts(clearNotifications: Bool) {
    alertGeneration &+= 1
    notificationTask?.cancel()
    notificationTask = nil
    alarmAudioService.stopSiren()
    if clearNotifications {
      notificationService.clearAllNotifications()
    }
  }
}

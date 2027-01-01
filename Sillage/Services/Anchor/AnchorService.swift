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
  private(set) var isMuted: Bool = false
  private(set) var isSensorDegraded: Bool = false
  /// `true` while an armed watch has not received a fresh fix for `signalUncertainAfter`, before the silence alarm.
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

  /// Drops the cached position once the GPS stream is no longer running or has been lost, so the UI and
  /// later drops never reuse data from a previous session (Nil Over Defaults).
  private func discardLatestFix() {
    latestFix = nil
    gpsAccuracy = nil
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
  /// off (see `registerFixForSignalWatchdog`). Reset whenever the watchdog stops or the watch is armed.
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
    
    if self.status != .inactive {
      // Subscribe before resuming monitoring so synchronous providers cannot drop an initial fix,
      // and defer GPS subscription while inactive so free navigation does not wake AnchorService.
      startListeningToGPS()
      resumeWatch()
    }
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
    
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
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
  /// Re-instantiates `activeWatch` with the new coordinate, recalculates distance immediately,
  /// and resets `initialAccuracy` to `nil` as manual human confirmation guarantees position accuracy.
  func adjustAnchorPosition(to newCoordinate: CLLocationCoordinate2D) {
    guard let watch = activeWatch else { return }
    Logger.anchor.info("⚓️ Manually adjusting anchor position to (\(newCoordinate.latitude, privacy: .public), \(newCoordinate.longitude, privacy: .public))")
    
    self.activeWatch = AnchorWatch(
      coordinate: newCoordinate,
      radius: watch.radius,
      initialAccuracy: nil,
      createdAt: watch.createdAt,
      swingHistory: watch.swingHistory
    )
    
    if let fix = latestFix {
      self.currentDistance = newCoordinate.geodesicDistance(to: fix.coordinate)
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
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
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
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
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
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    resetDegradedState()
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
    hasPendingDeferredAlarmAlert = false
    alertOrchestrator.stopAllAlerts()
    notifyStateChange()
  }

  func unSilenceAlarm() {
    Logger.anchor.info("⚓️ Unsilencing anchor alarm notifications.")
    isMuted = false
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

  private func stopSignalWatchdog() {
    signalWatchdogTask.task?.cancel()
    signalWatchdogTask.task = nil
    isSignalUncertain = false
    lastWatchdogFixTimestamp = nil
  }

  /// Restarts the silence countdown from now. Only an armed watch is monitored: other statuses never raise
  /// `.gpsSignalLost`, and `.alarm` already has an active alarm.
  private func restartSignalWatchdog() {
    signalWatchdogTask.task?.cancel()
    signalWatchdogTask.task = nil
    isSignalUncertain = false
    guard status == .armed else { return }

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
    guard status == .armed, !isSignalUncertain else { return }
    let uncertainSeconds = min(signalUncertainAfter, signalSilenceTimeout).totalSeconds
    let remainingSeconds = (signalSilenceTimeout - min(signalUncertainAfter, signalSilenceTimeout)).totalSeconds
    Logger.anchor.warning("[ANCHOR_ALARM] ⚓️ No fresh GPS fix for \(String(format: "%.1f", uncertainSeconds), privacy: .public)s at anchor. Awaiting fix before raising GPS-loss alarm in \(String(format: "%.1f", remainingSeconds), privacy: .public)s.")
    isSignalUncertain = true
    notifyStateChange()
  }

  private func handleSignalSilenceExpired() {
    guard status == .armed else { return }
    let timeoutStr = String(format: "%.1f", signalSilenceTimeout.totalSeconds)
    let lastFixInfo: String
    if let lastTimestamp = lastWatchdogFixTimestamp {
      let age = now().timeIntervalSince(lastTimestamp)
      lastFixInfo = "last watchdog fix \(String(format: "%.1f", age))s ago"
    } else {
      lastFixInfo = "no fresh/progressing fix received since arming"
    }
    let explanation = "GNSS silence watchdog expired after \(timeoutStr)s without a fresh or progressing fix (\(lastFixInfo), signalUncertainShown: \(isSignalUncertain))."
    triggerAlarm(reason: .gpsSignalLost, explanation: explanation)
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
  private func registerFixForSignalWatchdog(_ fix: NavigationFix) {
    guard status == .armed else { return }

    let hasProgressed = lastWatchdogFixTimestamp.map { fix.timestamp > $0 } ?? false
    // Always keep the maximum so an older cached fix after a newer one can never look like progress.
    lastWatchdogFixTimestamp = max(lastWatchdogFixTimestamp ?? fix.timestamp, fix.timestamp)

    guard isFresh(fix) || hasProgressed else {
      Logger.anchor.warning("⚓️ Ignored stale, non-progressing fix for the silence watchdog (age: \(self.now().timeIntervalSince(fix.timestamp), privacy: .public)s).")
      return
    }

    let wasUncertain = isSignalUncertain
    restartSignalWatchdog()
    // Publish the cleared hint explicitly rather than relying on the caller emitting a state afterwards.
    if wasUncertain {
      notifyStateChange()
    }
  }
  
  private func persistState() {
    debouncePersistTask?.cancel()
    debouncePersistTask = nil
    
    let session = AnchorSessionData(
      activeWatch: activeWatch,
      status: status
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

  private func resetDegradedState() {
    cancelDegradedAlertTask()
    isSensorDegraded = false
    degradedPhase = .none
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
          self?.resetDegradedState()
          self?.registerFixForSignalWatchdog(fix)
          self?.processLocationFix(fix, evaluateAlarm: true)
        case .degraded(let fix):
          self?.registerFixForSignalWatchdog(fix)
          self?.handleDegradedLocationFix(fix)
        case .lost(let error):
          self?.handleLostFix(error: error)
        }
      }
    }
  }
  
  /// GPS stream lost: forget the last position so it can neither be shown nor reused to place an anchor.
  private func handleLostFix(error: Error) {
    consecutiveFixesInsideCircle = 0
    discardLatestFix()
    if status == .armed {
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
      notifyStateChange()
    }
  }

  /// Handles temporary GPS accuracy degradation during anchor watch.
  /// Technical Design Choice:
  /// - Never auto-resolves an active `.dragging` alarm on `.degraded` fixes (`SAFETY_INVARIANTS.md` §1).
  /// - `CoreLocationPositioningService` marks any fix with `horizontalAccuracy > 50 m` as `.degraded`, whereas
  ///   `AnchorEvaluator.requiredAccuracy(for:)` scales with `radius / 2` (up to 250 m for a 500 m radius).
  ///   When a `.degraded` fix still satisfies `AnchorEvaluator.isAccurateEnough(_:for:)` for a large radius,
  ///   `.distanceExceeded` must trigger immediately so a vessel can never drag silently outside the guard circle.
  /// - Accuracy alarms (`.poorAccuracy` / `.gpsSignalLost`) debounce over `degradedAlertDelay` (2 s default) to
  ///   prevent flapping on brief fluctuations; once elapsed, subsequent `.degraded` fixes trigger accuracy alarms
  ///   immediately. While the vessel remains inside the circle with `accuracy <= radius / 2`, monitoring stays
  ///   active without firing a spurious critical notification (`isSensorDegraded` surfaces the amber caution on
  ///   the Live Activity; in-app views and the chart already surface degraded accuracy from `gpsAccuracy` and
  ///   `InstrumentState.gpsState`).
  /// - When already `.dragging`, no debounce task is scheduled so a secondary accuracy notification can never
  ///   stack on an active alarm, while a trustworthy fix (`accuracy <= radius / 2`) outside the circle still
  ///   escalates a prior `.poorAccuracy` or `.gpsSignalLost` alarm immediately to `.distanceExceeded`.
  private func handleDegradedLocationFix(_ fix: NavigationFix) {
    consecutiveFixesInsideCircle = 0
    processLocationFix(fix, evaluateAlarm: false, notify: false)

    guard status.isArmedOrAlarming else {
      notifyStateChange()
      return
    }
    isSensorDegraded = true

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

  /// Evaluates whether the latest degraded fix triggers or escalates an alarm.
  /// - `.distanceExceeded` (only emitted by `AnchorEvaluator` when `isAccurateEnough(_:for:)` is true)
  ///   triggers immediately regardless of debounce phase, closing the 50 m..radius/2 dead zone both on initial
  ///   arming and when escalating a silenced `.poorAccuracy` / `.gpsSignalLost` alarm.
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

  private func processLocationFix(_ fix: NavigationFix, evaluateAlarm: Bool = true, notify: Bool = true) {
    self.latestFix = fix
    self.gpsAccuracy = fix.horizontalAccuracy
    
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
    self.currentDistance = distance
    
    if evaluateAlarm {
      let evaluationResult = evaluator.evaluate(
        fix: fix,
        watch: watch,
        currentStatus: status,
        precomputedDistance: distance
      )
      
      // Record swing point if vessel moved spatially >= 2m in dropped, armed, or alarm status
      if status == .dropped || status.isArmedOrAlarming {
        recordSwingPointIfNeeded(fix: fix)
      }

      if case .autoResolveAlarm = evaluationResult {
        consecutiveFixesInsideCircle += 1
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
        // it) on every GPS jitter. Only several consecutive fixes inside the circle resolve the alarm. This also
        // applies on purpose to sensor alarms (`.poorAccuracy`, `.gpsSignalLost`) while GPS quality oscillates.
        guard consecutiveFixesInsideCircle >= Self.fixesInsideCircleToResolve else { break }
        consecutiveFixesInsideCircle = 0
        switch reason {
        case .vesselReturnedInCircle(let distance):
          Logger.anchor.info("⚓️ Vessel returned within anchor radius (\(Int(distance.value), privacy: .public)m). Auto-resolving alarm.")
          status = .armed
          isMuted = false
          hasPendingDeferredAlarmAlert = false
          alertOrchestrator.stopAllAlerts()
          persistState()
          restartSignalWatchdog()
        }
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

  /// Schedules a debounced disk save task (5 minutes) if a persistence task is not already pending.
  /// Technical Design Choice: Ensures that state is deterministically flushed to disk after movement stops,
  /// without swamping disk I/O on every 2-meter position update.
  private func schedulePersistState() {
    guard debouncePersistTask == nil else { return }
    
    debouncePersistTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(300))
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

  private func triggerAlarm(reason: AnchorAlarmReason, explanation: String) {
    let previousStatus = status
    let wasMuted = isMuted
    let transition: String
    if case .alarm(let previousReason) = previousStatus {
      transition = "escalation from \(AnchorAlarmDiagnostics.formatReason(previousReason)), wasMuted: \(wasMuted)"
    } else {
      transition = "from status: \(previousStatus.logLabel)"
    }
    let summary = AnchorAlarmDiagnostics.formatReason(reason)
    Logger.anchor.fault("[ANCHOR_ALARM] 🚨 ANCHOR ALARM TRIGGERED [\(transition, privacy: .public)] — \(summary, privacy: .public) | Details: \(explanation, privacy: .public)")
    
    consecutiveFixesInsideCircle = 0
    cancelDegradedAlertTask()
    stopSignalWatchdog()
    if isSensorDegraded {
      degradedPhase = .elapsed
    }
    self.status = .alarm(reason: reason)
    // Real dragging overriding a silenced GPS alarm must always unmute and re-alert (`SAFETY_INVARIANTS.md` §1).
    self.isMuted = false
    self.hasPendingDeferredAlarmAlert = false
    persistState()
    
    alertOrchestrator.triggerAlarmAlert(makeAlertPayload(for: reason, isResumed: false))
    
    notifyStateChange()
  }
  
  func simulateDebugDragging() {
    Logger.anchor.fault("🚨 Debug dragging simulation triggered!")
    self.isMuted = false
    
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

//
//  AnchorService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import OSLog

/// `@MainActor` façade coordinating Alcyone Sillage's Anchor Watch (`SAFETY_INVARIANTS.md` §1 & §2).
///
/// Delegates domain state transitions to `AnchorWatchStateMachine`, timer scheduling to
/// `AnchorWatchTimerScheduler`, disk persistence/flushing to `AnchorSessionPersistenceCoordinator`,
/// and alert delivery to `AnchorAlertOrchestrating`, while owning GNSS subscriptions, background
/// monitoring leases, and the `AsyncStream<AnchorState>` broadcast channel.
@MainActor
final class AnchorService {
  // MARK: - Single-Source-of-Truth Threshold Aliases

  static var maxDropFixAge: TimeInterval { AnchorFixFreshnessPolicy.maxDropFixAge }
  static var minCadenceElapsed: TimeInterval { AnchorFixFreshnessPolicy.minCadenceElapsed }
  static var minCadenceTimestampDelta: TimeInterval { AnchorFixFreshnessPolicy.minCadenceTimestampDelta }
  static var maxCadenceDrift: TimeInterval { AnchorFixFreshnessPolicy.maxCadenceDrift }
  static var fixesInsideCircleToResolve: Int { AnchorWatchStateMachine.fixesInsideCircleToResolve }

  nonisolated static var defaultSignalSilenceTimeout: Duration {
    AnchorWatchTimingConfig.defaultSignalSilenceTimeout
  }
  nonisolated static var defaultSignalUncertainAfter: Duration {
    AnchorWatchTimingConfig.defaultSignalUncertainAfter
  }
  nonisolated static var defaultDegradedAlertDelay: Duration {
    AnchorWatchTimingConfig.defaultDegradedAlertDelay
  }

  // MARK: - Dependencies & Collaborators

  private let positioningService: PositioningService
  private var preferencesService: PreferencesServiceProtocol
  private let permissionService: PermissionServiceProtocol
  private let backgroundMonitoringService: BackgroundMonitoringService
  public let alarmAudioService: any AlarmAudioServiceProtocol
  private let alertOrchestrator: any AnchorAlertOrchestrating

  private let persistenceCoordinator: AnchorSessionPersistenceCoordinator
  private let timerScheduler: AnchorWatchTimerScheduler
  private var stateMachine: AnchorWatchStateMachine

  private let now: @Sendable () -> Date
  private let monotonicNow: @Sendable () -> ContinuousClock.Instant

  private var monitoringToken: (any BackgroundMonitoringToken)?
  private var setupLocationToken: (any LocationUpdateToken)?
  private var locationUpdateTask: Task<Void, Never>?
  private var updateContinuations: [UUID: AsyncStream<AnchorState>.Continuation] = [:]

  // MARK: - Exposed State

  var activeWatch: AnchorWatch? { stateMachine.activeWatch }
  var status: AnchorStatus { stateMachine.status }
  var alarmPeaks: AnchorAlarmPeaks { stateMachine.alarmPeaks }
  var isMuted: Bool { stateMachine.isMuted }
  var isSensorDegraded: Bool { stateMachine.isSensorDegraded }
  var isSignalUncertain: Bool { stateMachine.isSignalUncertain }
  var alarmReason: AnchorAlarmReason? { stateMachine.alarmReason }
  var latestFix: NavigationFix? { stateMachine.latestFix }
  var currentDistance: Measurement<UnitLength>? { stateMachine.currentDistance }
  var gpsAccuracy: Measurement<UnitLength>? { stateMachine.gpsAccuracy }
  var autoResolveProgress: AnchorAutoResolveProgress? { stateMachine.autoResolveProgress }
  private(set) var setupPreview: AnchorSetupPreview?

  var defaultRadius: Measurement<UnitLength> {
    get { preferencesService.savedAnchorRadius }
    set { preferencesService.savedAnchorRadius = newValue }
  }

  public var currentState: AnchorState {
    stateMachine.makeState(setupPreview: setupPreview)
  }

  /// Returns the freshest available navigation fix for placing an anchor, or `nil` if none is fresh enough.
  var bestAvailableFix: NavigationFix? {
    stateMachine.bestAvailableFix(
      lastKnownLocation: positioningService.lastKnownLocation,
      now: now()
    )
  }

  // MARK: - State Stream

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

  // MARK: - Lifecycle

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
    degradedAlertDelay: Duration = AnchorWatchTimingConfig.defaultDegradedAlertDelay,
    signalSilenceTimeout: Duration = AnchorWatchTimingConfig.defaultSignalSilenceTimeout,
    signalUncertainAfter: Duration = AnchorWatchTimingConfig.defaultSignalUncertainAfter,
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.positioningService = positioningService
    self.preferencesService = preferencesService
    self.permissionService = permissionService
    self.backgroundMonitoringService = backgroundMonitoringService
    self.alarmAudioService = alarmAudioService
    self.alertOrchestrator = alertOrchestrator ?? FallbackInAppAnchorAlertOrchestrator(
      alarmAudioService: alarmAudioService,
      notificationService: notificationService
    )
    self.now = now
    self.monotonicNow = monotonicNow

    let timing = AnchorWatchTimingConfig(
      signalSilenceTimeout: signalSilenceTimeout,
      signalUncertainAfter: signalUncertainAfter,
      degradedAlertDelay: degradedAlertDelay
    )

    let persistenceCoordinator = AnchorSessionPersistenceCoordinator(
      stateStore: stateStore,
      clock: clock
    )
    self.persistenceCoordinator = persistenceCoordinator

    let timerScheduler = AnchorWatchTimerScheduler(
      clock: clock,
      timing: timing
    )
    self.timerScheduler = timerScheduler

    let initialSession = persistenceCoordinator.loadSession()
    self.stateMachine = AnchorWatchStateMachine(
      initialSession: initialSession,
      deferAlarmAlertResume: deferAlarmAlertResume,
      timing: timing
    )

    timerScheduler.setEventHandler { [weak self] event in
      self?.handleTimerEvent(event)
    }

    if stateMachine.status != .inactive {
      // Resume persisted session: `apply(_:)` subscribes to GPS before starting monitoring so synchronous
      // providers cannot drop an initial fix, while inactive launches keep GPS subscription deferred.
      apply(stateMachine.prepareResume())
    }
  }

  isolated deinit {
    locationUpdateTask?.cancel()
  }

  // MARK: - Setup UI Controls

  /// Publishes (or clears with `nil`) transient anchor setup/adjustment UI state so chart consumers
  /// can react through `stateUpdates` without holding a reference to `AnchorViewModel`.
  func setSetupPreview(_ preview: AnchorSetupPreview?) {
    guard setupPreview != preview else { return }
    setupPreview = preview
    notifyStateChange()
  }

  /// Requests a foreground `LocationUpdateToken` when setup UI is active, preventing continuous
  /// high-frequency GPS drain when the user is not viewing or setting up an anchor.
  func startSetupLocationUpdates() {
    guard setupLocationToken == nil else { return }
    Logger.anchor.info("⚓️ Starting setup location updates for Anchor UI")
    ensureListeningToGPS()
    setupLocationToken = positioningService.requestLocationUpdates()
    if stateMachine.hydrateSetupFixIfInactive(
      lastKnownLocation: positioningService.lastKnownLocation,
      now: now()
    ) {
      notifyStateChange()
    }
  }

  func stopSetupLocationUpdates() {
    guard setupLocationToken != nil else { return }
    Logger.anchor.info("⚓️ Stopping setup location updates for Anchor UI")
    setupLocationToken?.invalidate()
    setupLocationToken = nil
    if stateMachine.status == .inactive {
      locationUpdateTask?.cancel()
      locationUpdateTask = nil
      // The stream is really stopped: the cached fix would only get staler.
      stateMachine.discardLatestFix()
      notifyStateChange()
    }
  }

  // MARK: - Watch Commands

  /// Drops anchor using the provided coordinate or best available fix.
  /// If no fix is available at drop time, enters `.droppedPendingPosition` state until the first live accurate fix arrives.
  func drop(
    coordinate: CLLocationCoordinate2D? = nil,
    radius: Measurement<UnitLength>,
    initialAccuracy: Measurement<UnitLength>? = nil
  ) {
    apply(
      stateMachine.drop(
        coordinate: coordinate,
        radius: radius,
        initialAccuracy: initialAccuracy,
        lastKnownLocation: positioningService.lastKnownLocation,
        now: now()
      )
    )
  }

  func update(radius: Measurement<UnitLength>) {
    apply(stateMachine.update(radius: radius))
  }

  func adjustAnchorPosition(to newCoordinate: CLLocationCoordinate2D) {
    apply(stateMachine.adjustAnchorPosition(to: newCoordinate))
  }

  func arm(coordinate: CLLocationCoordinate2D, radius: Measurement<UnitLength>) {
    apply(stateMachine.arm(coordinate: coordinate, radius: radius))
  }

  func disarm() {
    apply(stateMachine.disarm())
  }

  /// Clears the active anchor session and returns the service to `.inactive`.
  /// Preserves an active `setupLocationToken` so foreground setup UI continues receiving GPS updates cleanly.
  func clear() {
    apply(stateMachine.clear(keepLiveFixForSetupUI: setupLocationToken != nil))
  }

  func silenceAlarm() {
    apply(stateMachine.silenceAlarm())
  }

  func unSilenceAlarm() {
    apply(stateMachine.unSilenceAlarm())
  }

  func consumePendingColdLaunchSilence() {
    apply(stateMachine.consumePendingColdLaunchSilence())
  }

  func resumeAlarmAlertIfNeeded() {
    apply(stateMachine.resumeAlarmAlertIfNeeded())
  }

  func simulateDebugDragging() {
    apply(stateMachine.simulateDebugDragging(lastKnownLocation: positioningService.lastKnownLocation))
  }

  // MARK: - Persistence Flushes

  /// Immediately flushes any pending debounced persistence task (swing trail or alarm peaks) on backgrounding.
  func flushPendingPersistenceIfNeeded() {
    persistenceCoordinator.flushIfNeeded { stateMachine.sessionData }
  }

  /// Flushes any pending debounced snapshot and awaits the background disk writer before OS suspension.
  func emergencyFlushAsync() async {
    await persistenceCoordinator.emergencyFlushAsync { stateMachine.sessionData }
  }

  // MARK: - Effect Execution

  /// Executes state-machine side effects in strict marine-safety order:
  /// 1. Persistence (durable before any alarm alert launches)
  /// 2. Timers (watchdog, degraded debounce, GPS-lost recovery window)
  /// 3. GPS subscription before monitoring lease sync (so synchronous providers never drop an initial fix)
  /// 4. Alert orchestrator
  /// 5. Non-blocking arming permissions
  /// 6. Immutable state broadcast
  private func apply(_ effects: AnchorWatchEffects) {
    switch effects.persistence {
    case .none:
      break
    case .scheduleDebounced:
      persistenceCoordinator.scheduleDebouncedPersist { [weak self] in
        self?.stateMachine.sessionData
      }
    case .immediate:
      persistenceCoordinator.persistImmediately(stateMachine.sessionData)
    }

    switch effects.degradedDebounce {
    case .unchanged:
      break
    case .start:
      timerScheduler.startDegradedDebounce()
    case .cancel:
      timerScheduler.cancelDegradedDebounce()
    }

    switch effects.gpsLostRecovery {
    case .unchanged:
      break
    case .start:
      timerScheduler.startGpsLostRecoveryWindowIfNeeded()
    case .cancel:
      timerScheduler.cancelGpsLostRecoveryWindow()
    }

    switch effects.signalWatchdog {
    case .unchanged:
      break
    case .stop:
      timerScheduler.stopSignalWatchdog()
    case .restart(let mode):
      timerScheduler.restartSignalWatchdog(mode: mode)
    case .startIfStopped(let mode):
      timerScheduler.startSignalWatchdogIfStopped(mode: mode)
    }

    switch effects.monitoring {
    case .unchanged:
      break
    case .ensureListeningOnly:
      ensureListeningToGPS()
    case .syncActiveSession:
      syncMonitoringAndGpsSubscription()
    }

    switch effects.alert {
    case .none:
      break
    case .prepareForWatch:
      alertOrchestrator.prepareForWatch()
    case .trigger(let reason, let isResumed):
      alertOrchestrator.triggerAlarmAlert(
        AnchorAlertPayloadBuilder.makePayload(for: reason, isResumed: isResumed)
      )
    case .stopAll(let clearNotifications):
      alertOrchestrator.stopAllAlerts(clearNotifications: clearNotifications)
    }

    if effects.shouldRequestArmingPermissions {
      requestArmingPermissions()
    }

    if effects.shouldNotify {
      notifyStateChange()
    }
  }

  private func requestArmingPermissions() {
    Task { [weak self] in
      let notificationGranted = await self?.permissionService.requestCriticalNotificationAuthorization() ?? false
      // Avoid firing the AlarmKit prompt while iOS is opening System Settings for denied notifications.
      guard notificationGranted else { return }
      // Best-effort AlarmKit permission request (iOS 26+): never blocks arming if denied or unsupported.
      _ = await self?.permissionService.requestAlarmAuthorization()
    }
  }

  // MARK: - Monitoring Lease & GPS Stream

  private func syncMonitoringAndGpsSubscription() {
    if stateMachine.status == .inactive {
      monitoringToken?.invalidate()
      monitoringToken = nil
      if setupLocationToken != nil {
        ensureListeningToGPS()
      } else {
        locationUpdateTask?.cancel()
        locationUpdateTask = nil
      }
      return
    }

    // Subscribe BEFORE starting/updating monitoring so synchronous providers cannot drop an initial fix.
    ensureListeningToGPS()
    if stateMachine.activeWatch != nil {
      let filter = stateMachine.monitoringDistanceFilter
      if let token = monitoringToken {
        token.update(distanceFilter: filter)
      } else {
        monitoringToken = backgroundMonitoringService.startMonitoring(
          ownerIdentifier: "AnchorWatch",
          distanceFilter: filter
        )
      }
    } else {
      monitoringToken?.invalidate()
      monitoringToken = nil
    }
  }

  private func ensureListeningToGPS() {
    if locationUpdateTask == nil {
      startListeningToGPS()
    }
  }

  private func startListeningToGPS() {
    locationUpdateTask?.cancel()
    // Subscribe synchronously on @MainActor so no fix emitted right after arm()/drop()/setup is missed.
    let stream = positioningService.locationUpdates
    locationUpdateTask = Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled else { break }
        guard let self else { break }
        self.handlePositioningState(state)
      }
    }
  }

  private func handlePositioningState(_ state: PositioningState) {
    switch state {
    case .active(let fix):
      apply(
        stateMachine.processIncomingFix(
          fix,
          quality: .active,
          now: now(),
          monotonicNow: monotonicNow(),
          isWatchdogRunning: timerScheduler.isSignalWatchdogRunning
        )
      )
    case .degraded(let fix):
      apply(
        stateMachine.processIncomingFix(
          fix,
          quality: .degraded,
          now: now(),
          monotonicNow: monotonicNow(),
          isWatchdogRunning: timerScheduler.isSignalWatchdogRunning
        )
      )
    case .lost(let error):
      let errorDescription: String
      if let clError = error as? CLError {
        errorDescription = "CLError(code: \(clError.code.rawValue)) \(clError.localizedDescription)"
      } else {
        errorDescription = "\(type(of: error)): \(error.localizedDescription)"
      }
      let authStatus = String(describing: positioningService.currentAuthorizationStatus)
      apply(
        stateMachine.handleLostFix(
          errorDescription: errorDescription,
          authorizationStatusDescription: authStatus
        )
      )
    }
  }

  // MARK: - Timer Event Handling

  private func handleTimerEvent(_ event: AnchorWatchTimerScheduler.Event) {
    switch event {
    case .signalWatchdogUncertain:
      apply(stateMachine.handleSignalWatchdogUncertain())
    case .signalWatchdogRecoveryInterrupted:
      apply(stateMachine.handleSignalWatchdogRecoveryInterrupted())
    case .signalWatchdogExpired:
      apply(stateMachine.handleSignalWatchdogExpired(now: now()))
    case .degradedDebounceExpired:
      apply(stateMachine.handleDegradedDebounceExpired(now: now()))
    case .gpsLostRecoveryWindowReady:
      stateMachine.handleGpsLostRecoveryWindowReady()
    case .gpsLostRecoveryWindowExpired:
      stateMachine.handleGpsLostRecoveryWindowExpired()
    }
  }
}

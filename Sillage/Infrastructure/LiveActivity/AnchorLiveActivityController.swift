//
//  AnchorLiveActivityController.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import OSLog
import SillageLiveActivityShared
import UIKit

/// Manages the lifecycle, startup reconciliation, update budget, heartbeat, and 8-hour
/// foreground renewal of the anchor watch Live Activity (`ActivityKit`).
///
/// Safety invariant: The Live Activity is strictly a passive display (iOS caps active
/// duration at 8 hours). `AnchorService`, background location, the siren, and critical
/// notifications remain the sole source of truth for monitoring and alarming.
@MainActor
final class AnchorLiveActivityController {

  // MARK: - Policy Constants

  /// Minimum geodesic vessel displacement required for a quiet-watch throttled update.
  /// Covers both radial drift and lateral swinging around the anchor on the mini-radar.
  static let movementThreshold = Measurement<UnitLength>(value: 3.0, unit: .meters)

  /// Minimum time interval between two quiet-watch throttled updates (`FrequentUpdates = NO`).
  static let minimumThrottledUpdateInterval: TimeInterval = 30

  /// Anti-OOM heartbeat cadence when no other update has been published.
  static let heartbeatInterval: Duration = .seconds(180)

  /// `staleDate` margin (> 2.5× heartbeat) reserved strictly to detect app crash / OOM kill
  /// without false stale warnings under iOS background throttling overnight.
  static let staleInterval: TimeInterval = 8 * 60

  /// Age threshold (7 h 30 min) at which returning to the foreground proactively renews the
  /// Live Activity ahead of iOS's 8-hour active limit.
  static let renewalThreshold: TimeInterval = 7.5 * 3600

  /// Minimum session age (15 min) before arming from `.dropped` / `.droppedPendingPosition`
  /// proactively renews the Live Activity so a daytime anchorage does not eat into the 8-hour
  /// overnight window.
  static let armingRenewalMinimumAge: TimeInterval = 15 * 60

  /// Distance-to-radius ratio triggering an immediate attention-zone update on entry.
  static let attentionEnterRadiusFraction: Double = AnchorLiveActivityAttributes.attentionRadiusFraction

  /// Hysteresis exit ratio: vessel must retreat below 65% of radius before the attention-zone
  /// latch resets, preventing 1 Hz GPS jitter around 75% from exhausting ActivityKit's budget.
  static let attentionExitRadiusFraction: Double = 0.65

  // MARK: - Internal State Types

  private struct ActiveActivitySession {
    let activityID: String
    let sessionId: UUID
    let startedAt: Date
  }

  private struct PublishedSnapshot {
    let status: AnchorStatus
    let dragReason: AnchorLiveActivityAttributes.ContentState.DragReason?
    let signalHealth: AnchorLiveActivityAttributes.ContentState.SignalHealth
    let isMuted: Bool
    let radius: Measurement<UnitLength>
    let anchorCoordinate: CLLocationCoordinate2D?
    let vesselCoordinate: CLLocationCoordinate2D?
    let isInAttentionZone: Bool
    let publishedAt: Date
  }

  // MARK: - Dependencies

  private let makeStateUpdates: @MainActor () -> AsyncStream<AnchorState>
  private let currentStateProvider: (@MainActor () -> AnchorState)?
  private let client: any AnchorLiveActivityClientProtocol
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let isAppActive: @MainActor () -> Bool

  // MARK: - Mutable Lifecycle State

  private var isStarted: Bool = false
  private var hasReconciled: Bool = false
  private var latestState: AnchorState
  private var activeSession: ActiveActivitySession?
  private var lastPublished: PublishedSnapshot?
  /// Stable across an entire anchor session (including drop/arm/disarm transitions, radius edits,
  /// manual anchor moves, dragging/auto-resolve transitions, and 8-hour Live Activity renewals).
  private var currentWatchSessionId: UUID?
  /// Prevents 1 Hz retry loops when Live Activities are disabled or creation fails;
  /// reset on new anchor session, transition into armed/dragging, or foreground return (`refreshForForeground`).
  private var creationSuppressed: Bool = false

  private var heartbeatToken: UInt64 = 0
  private var pendingOperationID: UInt64 = 0
  private var pendingOperation: Task<Void, Never>?

  nonisolated(unsafe) private var stateUpdatesTask: Task<Void, Never>?
  nonisolated(unsafe) private var heartbeatTask: Task<Void, Never>?

  // MARK: - Initialization (Pure Init)

  convenience init(
    anchorService: AnchorService,
    client: any AnchorLiveActivityClientProtocol = ActivityKitAnchorLiveActivityClient(),
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    isAppActive: @escaping @MainActor () -> Bool = {
      UIApplication.shared.applicationState == .active
    }
  ) {
    self.init(
      initialState: anchorService.currentState,
      makeStateUpdates: { anchorService.stateUpdates },
      currentStateProvider: { anchorService.currentState },
      client: client,
      clock: clock,
      now: now,
      isAppActive: isAppActive
    )
  }

  init(
    initialState: AnchorState,
    makeStateUpdates: @escaping @MainActor () -> AsyncStream<AnchorState>,
    currentStateProvider: (@MainActor () -> AnchorState)? = nil,
    client: any AnchorLiveActivityClientProtocol = ActivityKitAnchorLiveActivityClient(),
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    isAppActive: @escaping @MainActor () -> Bool = {
      UIApplication.shared.applicationState == .active
    }
  ) {
    self.latestState = initialState
    self.makeStateUpdates = makeStateUpdates
    self.currentStateProvider = currentStateProvider
    self.client = client
    self.clock = clock
    self.now = now
    self.isAppActive = isAppActive
  }

  deinit {
    stateUpdatesTask?.cancel()
    heartbeatTask?.cancel()
  }

  // MARK: - Public Lifecycle API

  /// Begins observing `AnchorService.stateUpdates`. Pure `init` defers all subscriptions here.
  func start() {
    guard !isStarted else { return }
    isStarted = true
    let stream = makeStateUpdates()
    stateUpdatesTask = Task { @MainActor [weak self] in
      for await state in stream {
        guard !Task.isCancelled else { break }
        guard let self else { break }
        // Read the live source of truth when available so buffered stream snapshots can never
        // overwrite a newer state (e.g. cold-launch `SilenceAnchorAlarmIntent` flipping `isMuted`).
        let effectiveState = self.currentStateProvider?() ?? state
        await self.handleState(effectiveState)
      }
    }
  }

  func stop() {
    isStarted = false
    stateUpdatesTask?.cancel()
    stateUpdatesTask = nil
    cancelHeartbeat()
  }

  /// Reconciles any pre-existing `ActivityKit` activities against `state` on cold boot:
  /// - `.inactive`: immediately ends all orphaned activities.
  /// - `.droppedPendingPosition` / `.dropped` / `.armed` / `.dragging`: reattaches to the most
  ///   recent live activity, ends duplicates and terminated activities, and recreates/renews
  ///   if needed while in the foreground.
  func reconcileActivities(for state: AnchorState) async {
    await enqueue { controller in
      await controller.performReconcileActivities(for: state)
    }
  }

  /// Processes an incoming `AnchorState` snapshot through the serialized controller pipeline.
  func handleState(_ state: AnchorState) async {
    // Evaluate throttle/inactive no-ops synchronously when idle so 1 Hz GPS fixes do not
    // allocate a serialized `Task` or build a throwaway `ContentState`.
    if pendingOperation == nil, case .skip = resolveHandleStateDecision(for: state) {
      latestState = state
      return
    }
    await enqueue { controller in
      await controller.performHandleState(state)
    }
  }

  /// Flushes the latest anchor state through the serialized ActivityKit pipeline and awaits
  /// completion of any resulting `Activity.update(...)` call.
  ///
  /// Used by non-foreground `LiveActivityIntent` handlers (e.g. `SilenceAnchorAlarmIntent`)
  /// so the Lock Screen UI reflects `isMuted == true` before `perform()` returns and iOS can
  /// re-suspend the process.
  func synchronizeCurrentState() async {
    await enqueue { controller in
      let state = controller.currentStateProvider?() ?? controller.latestState
      await controller.performHandleState(state)
    }
  }

  /// Synchronous entry point called when `SillageApp` transitions to `scenePhase == .active`.
  func handleDidBecomeActive() {
    Task { @MainActor [weak self] in
      await self?.refreshForForeground()
    }
  }

  /// Async foreground check: renews Live Activities that have ended (8 h limit) or reached 7 h 30 min,
  /// starts a deferred activity if started in the background, or clears a `.stale` banner.
  func refreshForForeground() async {
    await enqueue { controller in
      await controller.performRefreshForForeground()
    }
  }

  /// Best-effort cleanup called synchronously from `AppDelegate.applicationWillTerminate(_:)`.
  /// iOS kills the process immediately once `willTerminate` returns (and never invokes it on OOM),
  /// so the 8-minute `staleDate` remains the true crash/OOM safety net.
  func handleApplicationWillTerminate() {
    stop()

    var uniqueIDs = Set(client.existingActivities().map(\.id))
    if let activeSession {
      uniqueIDs.insert(activeSession.activityID)
    }
    let activityIDsToEnd = Array(uniqueIDs)

    activeSession = nil
    lastPublished = nil
    currentWatchSessionId = nil

    guard !activityIDsToEnd.isEmpty else { return }
    let client = self.client
    Task(priority: .userInitiated) {
      for id in activityIDsToEnd {
        await client.endActivity(
          id: id,
          finalContentState: nil,
          staleDate: nil,
          dismissalPolicy: .immediate
        )
      }
    }
  }

  // MARK: - Serialized Pipeline

  private func enqueue(
    _ work: @escaping @MainActor (AnchorLiveActivityController) async -> Void
  ) async {
    let previous = pendingOperation
    pendingOperationID &+= 1
    let opID = pendingOperationID
    let task = Task { @MainActor [weak self] in
      await previous?.value
      guard let self else { return }
      await work(self)
      if self.pendingOperationID == opID {
        self.pendingOperation = nil
      }
    }
    pendingOperation = task
    await task.value
  }

  // MARK: - Core Transitions (Always Invoked Inside `enqueue`)

  private func performReconcileActivities(for state: AnchorState) async {
    latestState = state
    hasReconciled = true

    let existing = client.existingActivities()

    guard Self.isLiveActivityEligible(state.status) else {
      await clearSessionAndEndActivities(existing.map(\.id))
      return
    }

    let liveActivities = existing
      .filter { $0.state.isLive }
      .sorted { $0.attributes.startedAt > $1.attributes.startedAt }
    let nonLiveActivities = existing.filter { !$0.state.isLive }

    let primary = liveActivities.first
    let redundantIDs = liveActivities.dropFirst().map(\.id) + nonLiveActivities.map(\.id)
    await endActivitiesImmediately(redundantIDs)

    if let primary {
      currentWatchSessionId = primary.attributes.sessionId
      let currentDate = now()
      let reattached = ActiveActivitySession(
        activityID: primary.id,
        sessionId: primary.attributes.sessionId,
        startedAt: primary.attributes.startedAt
      )
      if needsRenewal(startedAt: primary.attributes.startedAt, at: currentDate) {
        await renewActivity(replacing: reattached, for: state, at: currentDate)
      } else {
        activeSession = reattached
        await pushUpdate(for: state, session: reattached, at: currentDate)
      }
    } else {
      activeSession = nil
      lastPublished = nil
      if currentWatchSessionId == nil {
        currentWatchSessionId = UUID()
      }
      creationSuppressed = false
      if isAppActive() {
        startNewActivityIfPossible(for: state, at: now())
      }
    }
  }

  private func performHandleState(_ state: AnchorState) async {
    let previousStatus = latestState.status
    let decision = resolveHandleStateDecision(for: state)
    latestState = state

    switch decision {
    case .skip:
      return

    case .reconcile:
      await performReconcileActivities(for: state)

    case .clearInactive:
      var idsToEnd = Set(client.existingActivities().map(\.id))
      if let activeSession {
        idsToEnd.insert(activeSession.activityID)
      }
      await clearSessionAndEndActivities(Array(idsToEnd))

    case .updateSessionMetadata:
      applyEligibleSessionMetadata(previousStatus: previousStatus, nextStatus: state.status)

    case .prepareAndStartIfPossible(let currentDate):
      applyEligibleSessionMetadata(previousStatus: previousStatus, nextStatus: state.status)
      if activeSession == nil, !creationSuppressed, isAppActive() {
        startNewActivityIfPossible(for: state, at: currentDate)
      }

    case .renewForArming(let session, let currentDate):
      applyEligibleSessionMetadata(previousStatus: previousStatus, nextStatus: state.status)
      await renewActivity(
        replacing: session,
        for: state,
        at: currentDate,
        reason: .armingFreshWindow,
        forceUpdateOnFallback: true
      )

    case .publishUpdate(let session, let currentDate):
      applyEligibleSessionMetadata(previousStatus: previousStatus, nextStatus: state.status)
      await pushUpdate(
        for: state,
        session: session,
        at: currentDate
      )
    }
  }

  private func applyEligibleSessionMetadata(
    previousStatus: AnchorStatus,
    nextStatus: AnchorStatus
  ) {
    if currentWatchSessionId == nil {
      currentWatchSessionId = UUID()
      creationSuppressed = false
    } else if !Self.isArmedOrDragging(previousStatus) && Self.isArmedOrDragging(nextStatus) {
      // Arming (or entering dragging) always gets a fresh attempt even if the user dismissed
      // or failed creation while the anchor was only dropped in the same session.
      creationSuppressed = false
    }
  }

  private func performRefreshForForeground() async {
    if !hasReconciled {
      await performReconcileActivities(for: latestState)
      return
    }

    // Re-evaluate permission and foreground creation whenever the user returns to the app.
    creationSuppressed = false

    let existing = client.existingActivities()

    guard Self.isLiveActivityEligible(latestState.status) else {
      var idsToEnd = Set(existing.map(\.id))
      if let activeSession {
        idsToEnd.insert(activeSession.activityID)
      }
      await clearSessionAndEndActivities(Array(idsToEnd))
      return
    }

    let currentDate = now()

    if let session = activeSession,
       let descriptor = existing.first(where: { $0.id == session.activityID }),
       descriptor.state.isLive {
      let otherIDs = existing.filter { $0.id != session.activityID }.map(\.id)
      await endActivitiesImmediately(otherIDs)

      if needsRenewal(startedAt: session.startedAt, at: currentDate) {
        await renewActivity(
          replacing: session,
          for: latestState,
          at: currentDate,
          forceUpdateOnFallback: descriptor.state == .stale
        )
      } else if descriptor.state == .stale {
        await pushUpdate(for: latestState, session: session, at: currentDate)
      }
      return
    }

    // Active session is missing, ended (8-hour iOS cap), or dismissed: clean up and reattach/recreate.
    let liveActivities = existing
      .filter { $0.state.isLive }
      .sorted { $0.attributes.startedAt > $1.attributes.startedAt }
    let nonLiveActivities = existing.filter { !$0.state.isLive }

    await endActivitiesImmediately(nonLiveActivities.map(\.id))

    if let candidate = liveActivities.first {
      await endActivitiesImmediately(liveActivities.dropFirst().map(\.id))
      currentWatchSessionId = currentWatchSessionId ?? candidate.attributes.sessionId

      let reattached = ActiveActivitySession(
        activityID: candidate.id,
        sessionId: candidate.attributes.sessionId,
        startedAt: candidate.attributes.startedAt
      )
      if needsRenewal(startedAt: candidate.attributes.startedAt, at: currentDate) {
        await renewActivity(replacing: reattached, for: latestState, at: currentDate)
      } else {
        activeSession = reattached
        await pushUpdate(for: latestState, session: reattached, at: currentDate)
      }
      return
    }

    activeSession = nil
    lastPublished = nil
    cancelHeartbeat()
    if currentWatchSessionId == nil {
      currentWatchSessionId = UUID()
    }
    if isAppActive() {
      startNewActivityIfPossible(for: latestState, at: currentDate)
    }
  }

  private func performHeartbeat(expectedToken: UInt64) async {
    guard expectedToken == heartbeatToken else { return }
    guard let session = activeSession else { return }
    guard Self.isLiveActivityEligible(latestState.status) else {
      cancelHeartbeat()
      return
    }

    // If iOS already ended/purged the activity (8-hour limit or user dismissal), stop heartbeats
    // and suppress 1 Hz recreation until the user returns to foreground.
    guard let descriptor = client.existingActivities().first(where: { $0.id == session.activityID }),
          descriptor.state.isLive else {
      Logger.anchor.info("⚓️ Anchor Live Activity \(session.activityID, privacy: .public) is missing or no longer live; pausing heartbeat until foreground.")
      activeSession = nil
      lastPublished = nil
      creationSuppressed = true
      cancelHeartbeat()
      return
    }

    await pushUpdate(for: latestState, session: session, at: now())
  }

  // MARK: - ActivityKit Helpers

  private enum RenewalReason {
    case approachingDurationLimit
    case armingFreshWindow

    var logDescription: String {
      switch self {
      case .approachingDurationLimit:
        return "ahead of 8-hour limit"
      case .armingFreshWindow:
        return "for fresh 8-hour armed watch window"
      }
    }
  }

  /// Proactively replaces an existing live activity (aging `>= 7 h 30 min`, or arming after
  /// `>= 15 min` in `.dropped`) by creating the replacement first and ending the old activity
  /// only after creation succeeds (zero visual gap, and keeps the still-live activity intact
  /// if `requestActivity` fails or the app leaves foreground).
  private func renewActivity(
    replacing existingSession: ActiveActivitySession,
    for state: AnchorState,
    at currentDate: Date,
    reason: RenewalReason = .approachingDurationLimit,
    forceUpdateOnFallback: Bool = false
  ) async {
    let canAttemptRenewal = isAppActive()
      && client.areActivitiesEnabled
      && AnchorLiveActivityContentBuilder.makeContentState(from: state, startedAt: currentDate) != nil

    if canAttemptRenewal {
      Logger.anchor.info("⚓️ Renewing anchor Live Activity \(reason.logDescription, privacy: .public).")
      if startNewActivityIfPossible(for: state, at: currentDate) {
        await endActivitiesImmediately([existingSession.activityID])
        return
      }
    }

    // Renewal skipped or failed: keep already-attached session untouched (pushing an update when
    // stale or when a critical state transition such as arming must be reflected immediately),
    // or reattach the still-live candidate so we never drop an active Live Activity.
    if activeSession?.activityID == existingSession.activityID {
      if forceUpdateOnFallback {
        await pushUpdate(for: state, session: existingSession, at: currentDate)
      }
      return
    }
    activeSession = existingSession
    await pushUpdate(for: state, session: existingSession, at: currentDate)
  }

  @discardableResult
  private func startNewActivityIfPossible(for state: AnchorState, at currentDate: Date) -> Bool {
    guard client.areActivitiesEnabled else {
      if !creationSuppressed {
        Logger.anchor.info("⚓️ Live Activities disabled by user; skipping anchor Live Activity creation.")
      }
      creationSuppressed = true
      return false
    }

    guard let watch = state.activeWatch,
          let contentState = AnchorLiveActivityContentBuilder.makeContentState(
            from: state,
            startedAt: currentDate
          ) else {
      return false
    }

    let sessionId = currentWatchSessionId ?? UUID()
    currentWatchSessionId = sessionId
    let attributes = AnchorLiveActivityAttributes(sessionId: sessionId, startedAt: currentDate)
    let staleDate = currentDate.addingTimeInterval(Self.staleInterval)

    do {
      let activityID = try client.requestActivity(
        attributes: attributes,
        contentState: contentState,
        staleDate: staleDate
      )
      let previousAttention = lastPublished?.isInAttentionZone ?? false
      activeSession = ActiveActivitySession(
        activityID: activityID,
        sessionId: sessionId,
        startedAt: currentDate
      )
      lastPublished = makeSnapshot(
        state: state,
        watch: watch,
        contentState: contentState,
        publishedAt: currentDate,
        wasInAttentionZone: previousAttention
      )
      creationSuppressed = false
      rescheduleHeartbeat()
      Logger.anchor.info("⚓️ Started anchor Live Activity \(activityID, privacy: .public).")
      return true
    } catch {
      // Suppress retries across 1 Hz GPS fixes; foreground return or a new session retries cleanly.
      // Intentionally leaves any existing `activeSession` and heartbeat untouched on renewal failure.
      creationSuppressed = true
      Logger.anchor.error("⚓️ Failed to start anchor Live Activity: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  private func pushUpdate(
    for state: AnchorState,
    session: ActiveActivitySession,
    at currentDate: Date
  ) async {
    guard let watch = state.activeWatch,
          let contentState = AnchorLiveActivityContentBuilder.makeContentState(
            from: state,
            startedAt: session.startedAt
          ) else {
      return
    }
    let staleDate = currentDate.addingTimeInterval(Self.staleInterval)
    let updated = await client.updateActivity(
      id: session.activityID,
      contentState: contentState,
      staleDate: staleDate
    )
    guard updated else {
      // Activity disappeared or transitioned to `.ended` before this update: clear session and
      // suppress 1 Hz recreation (e.g. if the user manually swiped it away while in foreground).
      Logger.anchor.info("⚓️ Anchor Live Activity \(session.activityID, privacy: .public) is no longer live during update; pausing until foreground.")
      activeSession = nil
      lastPublished = nil
      creationSuppressed = true
      cancelHeartbeat()
      return
    }
    let previousAttention = lastPublished?.isInAttentionZone ?? false
    lastPublished = makeSnapshot(
      state: state,
      watch: watch,
      contentState: contentState,
      publishedAt: currentDate,
      wasInAttentionZone: previousAttention
    )
    rescheduleHeartbeat()
  }

  private func clearSessionAndEndActivities(_ ids: [String]) async {
    cancelHeartbeat()
    activeSession = nil
    lastPublished = nil
    currentWatchSessionId = nil
    creationSuppressed = false
    await endActivitiesImmediately(ids)
  }

  private func endActivitiesImmediately(_ ids: [String]) async {
    for id in ids {
      await client.endActivity(
        id: id,
        finalContentState: nil,
        staleDate: nil,
        dismissalPolicy: .immediate
      )
    }
  }

  // MARK: - Heartbeat Scheduling

  private func rescheduleHeartbeat() {
    cancelHeartbeat()
    guard activeSession != nil else { return }

    heartbeatToken &+= 1
    let expectedToken = heartbeatToken
    let clock = self.clock
    let interval = Self.heartbeatInterval

    heartbeatTask = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: interval)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      guard let self else { return }
      await self.enqueue { controller in
        await controller.performHeartbeat(expectedToken: expectedToken)
      }
    }
  }

  private func cancelHeartbeat() {
    heartbeatToken &+= 1
    heartbeatTask?.cancel()
    heartbeatTask = nil
  }

  // MARK: - Throttling & Eligibility Rules

  private static func isLiveActivityEligible(_ status: AnchorStatus) -> Bool {
    switch status {
    case .droppedPendingPosition, .dropped, .armed, .dragging:
      return true
    case .inactive:
      return false
    }
  }

  private static func isArmedOrDragging(_ status: AnchorStatus) -> Bool {
    status == .armed || status == .dragging
  }

  private func needsRenewal(startedAt: Date, at currentDate: Date) -> Bool {
    currentDate.timeIntervalSince(startedAt) >= Self.renewalThreshold
  }

  private func needsArmingRenewal(
    from previousStatus: AnchorStatus,
    to nextStatus: AnchorStatus,
    startedAt: Date,
    at currentDate: Date
  ) -> Bool {
    let wasDropped = previousStatus == .dropped || previousStatus == .droppedPendingPosition
    guard wasDropped, nextStatus == .armed else { return false }
    return currentDate.timeIntervalSince(startedAt) >= Self.armingRenewalMinimumAge
  }

  private enum HandleStateDecision {
    case skip
    case reconcile
    case clearInactive
    case updateSessionMetadata
    case prepareAndStartIfPossible(Date)
    case renewForArming(ActiveActivitySession, Date)
    case publishUpdate(ActiveActivitySession, Date)
  }

  /// Single source of truth deciding how `handleState(_:)` and `performHandleState(_:)` process
  /// an incoming `AnchorState`. Kept strictly pure (no mutations) so `handleState(_:)` can safely
  /// take the synchronous `.skip` fast-path whenever `pendingOperation == nil`.
  private func resolveHandleStateDecision(for state: AnchorState) -> HandleStateDecision {
    if !hasReconciled {
      return .reconcile
    }

    let previousStatus = latestState.status

    guard Self.isLiveActivityEligible(state.status) else {
      // Once reconciled and already inactive with no attached session, avoid querying ActivityKit
      // (`existingActivities()`) on 1 Hz GPS fixes during normal navigation or setup.
      if activeSession == nil && !Self.isLiveActivityEligible(previousStatus) {
        return .skip
      }
      return .clearInactive
    }

    let needsNewWatchSession = currentWatchSessionId == nil
    let resetsCreationSuppression =
      !needsNewWatchSession && !Self.isArmedOrDragging(previousStatus) && Self.isArmedOrDragging(state.status)

    let currentDate = now()

    guard let session = activeSession else {
      // Even when `!isAppActive()`, transitions that initialize `currentWatchSessionId` or reset
      // `creationSuppressed` must still flow into `performHandleState` to persist those flags.
      if !needsNewWatchSession && !resetsCreationSuppression && (creationSuppressed || !isAppActive()) {
        return .skip
      }
      return .prepareAndStartIfPossible(currentDate)
    }

    if let publishedStatus = lastPublished?.status,
       needsArmingRenewal(
         from: publishedStatus,
         to: state.status,
         startedAt: session.startedAt,
         at: currentDate
       ) {
      return .renewForArming(session, currentDate)
    }

    guard let watch = state.activeWatch else {
      return (needsNewWatchSession || resetsCreationSuppression)
        ? .updateSessionMetadata
        : .skip
    }

    // Check throttle eligibility in O(1) before `makeContentState` so discarded 1 Hz fixes do not
    // project the 16-point swing trail and vessel ENU coordinates unnecessarily.
    guard shouldPublishUpdate(state: state, watch: watch, at: currentDate) else {
      return (needsNewWatchSession || resetsCreationSuppression)
        ? .updateSessionMetadata
        : .skip
    }

    return .publishUpdate(session, currentDate)
  }

  private func shouldPublishUpdate(
    state: AnchorState,
    watch: AnchorWatch,
    at currentDate: Date
  ) -> Bool {
    guard let last = lastPublished else {
      return true
    }

    // Immediate critical transitions (never throttled).
    if state.status != last.status { return true }
    let dragReason = AnchorLiveActivityContentBuilder.mapWatchStatus(
      status: state.status,
      triggerReason: state.triggerReason
    )?.dragReason
    if dragReason != last.dragReason { return true }
    let signalHealth = AnchorLiveActivityContentBuilder.mapSignalHealth(from: state)
    if signalHealth != last.signalHealth { return true }
    if state.isMuted != last.isMuted { return true }
    if watch.radius != last.radius { return true }
    if Self.anchorCoordinateChanged(watch.coordinate, last.anchorCoordinate) { return true }

    let nextAttention = Self.nextAttentionZoneState(
      status: state.status,
      distance: state.currentDistance,
      radius: watch.radius,
      wasInAttentionZone: last.isInAttentionZone
    )
    // Bypass throttle only on entering the attention zone (>= 75% R); retreating inside the
    // circle is non-urgent and rides the normal 30 s / 3 m throttle with a 65% exit hysteresis.
    if nextAttention && !last.isInAttentionZone { return true }

    // Publish immediately when GPS fix availability toggles (`nil -> non-nil` first fix, or
    // `non-nil -> nil` fix loss during `.dragging` so the stale vessel marker clears immediately).
    let currentVesselCoord = state.latestFix?.coordinate
    if (last.vesselCoordinate == nil) != (currentVesselCoord == nil) {
      return true
    }

    // Quiet-watch throttled update: require both >= 30 s elapsed and >= 3 m geodesic displacement.
    let elapsed = currentDate.timeIntervalSince(last.publishedAt)
    guard elapsed >= Self.minimumThrottledUpdateInterval || elapsed < 0 else {
      return false
    }

    guard let lastVesselCoord = last.vesselCoordinate,
          let currentVesselCoord,
          let displacement = lastVesselCoord.geodesicDistance(to: currentVesselCoord) else {
      return false
    }

    return displacement >= Self.movementThreshold
  }

  private func makeSnapshot(
    state: AnchorState,
    watch: AnchorWatch,
    contentState: AnchorLiveActivityAttributes.ContentState,
    publishedAt: Date,
    wasInAttentionZone: Bool
  ) -> PublishedSnapshot {
    PublishedSnapshot(
      status: state.status,
      dragReason: contentState.watchStatus.dragReason,
      signalHealth: contentState.signalHealth,
      isMuted: state.isMuted,
      radius: watch.radius,
      anchorCoordinate: watch.coordinate,
      vesselCoordinate: state.latestFix?.coordinate,
      isInAttentionZone: Self.nextAttentionZoneState(
        status: state.status,
        distance: state.currentDistance,
        radius: watch.radius,
        wasInAttentionZone: wasInAttentionZone
      ),
      publishedAt: publishedAt
    )
  }

  private static func nextAttentionZoneState(
    status: AnchorStatus,
    distance: Measurement<UnitLength>?,
    radius: Measurement<UnitLength>,
    wasInAttentionZone: Bool
  ) -> Bool {
    guard status == .armed, let distance else { return false }
    let zero = Measurement<UnitLength>(value: 0, unit: .meters)
    guard radius > zero else { return false }
    let thresholdFraction = wasInAttentionZone ? attentionExitRadiusFraction : attentionEnterRadiusFraction
    return distance >= radius * thresholdFraction
  }

  private static func anchorCoordinateChanged(
    _ lhs: CLLocationCoordinate2D?,
    _ rhs: CLLocationCoordinate2D?
  ) -> Bool {
    switch (lhs, rhs) {
    case (.none, .none):
      return false
    case (.some(let a), .some(let b)):
      return a.latitude != b.latitude || a.longitude != b.longitude
    case (.some, .none), (.none, .some):
      return true
    }
  }
}

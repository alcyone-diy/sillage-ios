//
//  AnchorViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation
import Observation
import OSLog

public enum AnchorPresentationState: Sendable, Equatable {
  case setup
  case droppedPendingPosition
  case dropped
  case armed
  case alarm(reason: AnchorAlarmReason)

  /// `true` while the anchor watch is actively monitoring or alarming (`.armed` or `.alarm`).
  public var isArmedOrAlarming: Bool {
    switch self {
    case .armed, .alarm:
      return true
    case .setup, .droppedPendingPosition, .dropped:
      return false
    }
  }

  /// `true` whenever an anchor watch alarm is active (regardless of reason).
  public var isAlarm: Bool {
    if case .alarm = self { return true }
    return false
  }
}

@Observable
@MainActor
final class AnchorViewModel {
  
  private let anchorService: AnchorService
  
  // MARK: - UI Configuration & Transient State
  
  private(set) var configuredRadius: Measurement<UnitLength> {
    didSet {
      guard oldValue != configuredRadius else { return }
      publishSetupPreview()
    }
  }
  private(set) var anchorDropError: String?
  
  /// Indicates whether the UI is currently in manual anchor position adjustment mode.
  var isAdjustingAnchor: Bool = false {
    didSet {
      updateLocationUpdatesState()
      publishSetupPreview()
    }
  }

  /// Technical Design Choice: Ephemeral Preparation Mode
  /// Indicates whether the UI is in full-screen drop anchor confirmation mode.
  /// Strictly transient in-memory state that defaults to `false` and is never persisted across app launches.
  var isPreparingDropAnchor: Bool = false {
    didSet {
      updateLocationUpdatesState()
      publishSetupPreview()
    }
  }

  /// Technical Design Choice: Lifecycle-bound location update token control
  /// When setup mode or drop anchor preparation is activated by the UI, `startSetupLocationUpdates()` requests location updates.
  /// When both are inactive, `stopSetupLocationUpdates()` releases the token, preventing high-frequency GPS battery drain.
  var isSetupModeActive: Bool = false {
    didSet {
      updateLocationUpdatesState()
      publishSetupPreview()
    }
  }

  /// Technical Design Choice: Ephemeral Setup Visual State
  /// Indicates whether the UI is in any setup/preparation mode (manual position adjustment,
  /// setup panel active, or full-screen drop confirmation) where setup visuals (anchor point & alarm limit circle)
  /// should be rendered on the chart.
  public var isDisplayingSetupVisuals: Bool {
    isSetupModeActive || isPreparingDropAnchor || isAdjustingAnchor
  }

  private func updateLocationUpdatesState() {
    if isDisplayingSetupVisuals {
      anchorService.startSetupLocationUpdates()
    } else {
      anchorService.stopSetupLocationUpdates()
    }
  }

  /// Publishes transient setup state onto `AnchorService` so chart ViewModels can render setup visuals
  /// and suspend camera follow without holding a reference to `AnchorViewModel`.
  private func publishSetupPreview() {
    guard isDisplayingSetupVisuals else {
      anchorService.setSetupPreview(nil)
      return
    }
    anchorService.setSetupPreview(
      AnchorSetupPreview(
        radius: configuredRadius,
        isAdjustingAnchor: isAdjustingAnchor,
        isPreparingDropAnchor: isPreparingDropAnchor
      )
    )
  }
  
  // MARK: - Reactive UI State Properties
  
  private(set) var status: AnchorStatus = .inactive
  private(set) var currentDistance: Measurement<UnitLength>?
  private(set) var sog: Measurement<UnitSpeed>?
  private(set) var gpsAccuracy: Measurement<UnitLength>?
  private(set) var initialAccuracy: Measurement<UnitLength>?
  private(set) var anchorCoordinate: CLLocationCoordinate2D?
  private(set) var isAlertSilenced: Bool = false
  /// `true` when the positioning stream currently reports degraded GPS accuracy during an active watch.
  private(set) var isSensorDegraded: Bool = false
  /// No fresh GPS fix for a while while armed or alarming: the UI warns before the silence alarm.
  private(set) var isSignalUncertain: Bool = false
  /// Peak distance/accuracy observed during the current alarm episode (decoupled from `status`).
  private(set) var alarmPeaks: AnchorAlarmPeaks = AnchorAlarmPeaks()
  /// Non-nil while an active alarm is confirming consecutive accurate fixes back inside the guard circle.
  private(set) var autoResolveProgress: AnchorAutoResolveProgress?

  /// Active alarm reason derived directly from `status` (never drifts out of sync).
  var alarmReason: AnchorAlarmReason? {
    status.alarmReason
  }
  
  /// Single source of truth for the non-alarm amber accuracy warning banner threshold on `AnchorAlarmView`.
  static let degradedAccuracyBannerThreshold = Measurement<UnitLength>(value: 15.0, unit: .meters)

  /// `true` only when the active anchor alarm is a physical distance violation (or debug drag
  /// simulation), so GPS-only alarms (`.poorAccuracy`, `.gpsSignalLost`) do not color an in-circle
  /// distance readout red.
  var isDistanceExceeded: Bool {
    alarmReason?.isDistanceViolation ?? false
  }

  var alarmReasonDescription: String? {
    alarmReasonDescription(locale: .autoupdatingCurrent)
  }

  func alarmReasonDescription(locale: Locale) -> String? {
    guard let reason = alarmReason else { return nil }
    switch reason {
    case .distanceExceeded(let triggerDistance, let radius):
      let maxDistance = alarmPeaks.maxDistance ?? triggerDistance
      let distStr = maxDistance.marineAnchorDistanceFormatted(locale: locale)
      let radStr = radius.marineAnchorDistanceFormatted(locale: locale)
      return String(localized: "Safety radius exceeded (max \(distStr) / \(radStr))")
    case .poorAccuracy(let triggerAccuracy, let requiredAccuracy):
      let maxAccuracy = alarmPeaks.maxAccuracy ?? triggerAccuracy
      let accStr = maxAccuracy.marineAnchorDistanceFormatted(locale: locale)
      let reqStr = requiredAccuracy.marineAnchorDistanceFormatted(locale: locale)
      return String(localized: "Insufficient GPS accuracy (max \(accStr), required <= \(reqStr))")
    case .gpsSignalLost:
      return String(localized: "GPS signal lost")
    case .debugSimulation:
      return String(localized: "Manual debug simulation")
    }
  }

  /// Secondary GPS degradation notice surfaced while a confirmed `.drag` alarm remains primary.
  var dragDegradedGpsDescription: String? {
    dragDegradedGpsDescription(locale: .autoupdatingCurrent)
  }

  func dragDegradedGpsDescription(locale: Locale) -> String? {
    guard alarmReason?.kind == .drag,
          let accuracy = gpsAccuracy,
          isSensorDegraded || accuracy > AnchorEvaluator.requiredAccuracy(for: configuredRadius) else {
      return nil
    }
    let accStr = accuracy.marineAnchorDistanceFormatted(locale: locale)
    return String(localized: "GPS accuracy degraded (±\(accStr))")
  }

  /// Localized countdown describing how many consecutive valid fixes remain before the active alarm auto-clears.
  var autoResolveDescription: String? {
    guard let reason = alarmReason,
          let progress = autoResolveProgress,
          progress.currentFixes > 0 else {
      return nil
    }
    let remaining = progress.remainingFixes
    switch reason.kind {
    case .drag:
      if remaining == 1 {
        return String(localized: "Back in safety zone — 1 fix left")
      }
      return String(localized: "Back in safety zone — \(remaining) fixes left")
    case .gpsDegraded, .gpsLost:
      if remaining == 1 {
        return String(localized: "Signal restored — 1 fix left")
      }
      return String(localized: "Signal restored — \(remaining) fixes left")
    }
  }

  /// Compact auto-resolve status sized for the silenced-alarm capsule on narrow 375 pt iPhones.
  var compactAutoResolveDescription: String? {
    guard let reason = alarmReason,
          let progress = autoResolveProgress,
          progress.currentFixes > 0 else {
      return nil
    }
    switch reason.kind {
    case .drag:
      return String(localized: "In zone — \(progress.currentFixes)/\(progress.requiredFixes)")
    case .gpsDegraded, .gpsLost:
      return String(localized: "GPS OK — \(progress.currentFixes)/\(progress.requiredFixes)")
    }
  }

  /// Locale-aware subtitle for the silenced-alarm capsule (`AnchoringStatusCapsuleView`).
  /// Surfaces GPS silence (`isSignalUncertain`) ahead of any stale return countdown, never claims
  /// "outside zone" when the vessel is inside `configuredRadius`, and respects metric/imperial units.
  func silencedCapsuleSubtitle(locale: Locale = .autoupdatingCurrent) -> String? {
    guard status.isAlarm else { return nil }
    if isSignalUncertain {
      return String(localized: "Waiting for GPS...")
    }
    if let autoResolveDesc = compactAutoResolveDescription {
      return autoResolveDesc
    }
    if let degradedDesc = dragDegradedGpsDescription(locale: locale) {
      return degradedDesc
    }
    if isDistanceExceeded, let dist = currentDistance, dist > configuredRadius {
      let overshoot = dist - configuredRadius
      let targetUnit: UnitLength = locale.measurementSystem == .metric ? .meters : .feet
      if overshoot.converted(to: targetUnit).value.rounded(.toNearestOrEven) >= 1.0 {
        let formatted = overshoot.marineAnchorDistanceFormatted(locale: locale)
        return String(localized: "+\(formatted) outside zone")
      }
    }
    return alarmReasonDescription(locale: locale)
  }
  
  /// Localized title for the Anchor Watch panel navigation bar.
  var panelTitle: LocalizedStringResource {
    switch state {
    case .setup: return "Anchor Setup"
    case .droppedPendingPosition: return "Waiting for GPS..."
    case .dropped: return "Anchor Dropped"
    case .armed: return "Alarm Armed"
    case .alarm(let reason):
      switch reason.kind {
      case .drag: return "DRAGGING ALERT"
      case .gpsDegraded: return "GPS DEGRADED"
      case .gpsLost: return "GPS LOST"
      }
    }
  }

  /// Localized headline for the full-screen critical alert (`AnchorAlertView`).
  var fullScreenAlertTitle: LocalizedStringResource {
    switch alarmReason?.kind {
    case .gpsDegraded: return "GPS DEGRADED"
    case .gpsLost: return "GPS LOST"
    case .drag, .none: return "DRAGGING ANCHOR"
    }
  }

  /// Localized title for the silenced-alarm capsule beneath the HUD (`AnchoringStatusCapsuleView`).
  var silencedCapsuleTitle: LocalizedStringResource {
    switch alarmReason?.kind {
    case .gpsDegraded: return "GPS DEGRADED"
    case .gpsLost: return "GPS LOST"
    case .drag, .none: return "Anchor Dragging"
    }
  }

  var state: AnchorPresentationState {
    switch status {
    case .armed:
      return .armed
    case .alarm(let reason):
      return .alarm(reason: reason)
    case .dropped:
      return .dropped
    case .droppedPendingPosition:
      return .droppedPendingPosition
    case .inactive:
      return .setup
    }
  }
  
  // MARK: - Internal UI Permission State
  
  var permissionGateType: PermissionGateType? = nil
  @ObservationIgnored
  private var pendingGateType: PermissionGateType? = nil
  @ObservationIgnored
  private var pendingAction: (@MainActor () -> Void)? = nil
  
  @ObservationIgnored
  private var stateObservationTask: Task<Void, Never>?
  
  // MARK: - Initialization
  
  init(anchorService: AnchorService) {
    self.anchorService = anchorService
    let initial = anchorService.currentState
    self.configuredRadius = initial.activeWatch?.radius ?? anchorService.defaultRadius
    applyState(initial)
    
    startObservingService()
  }
  
  private func startObservingService() {
    stateObservationTask?.cancel()
    stateObservationTask = Task { @MainActor [weak self] in
      guard let anchorService = self?.anchorService else { return }
      for await state in anchorService.stateUpdates {
        guard !Task.isCancelled else { break }
        self?.applyState(state)
      }
    }
  }
  
  private func applyState(_ state: Sillage.AnchorState) {
    let incomingCoordinate = state.activeWatch?.coordinate
    let coordinateChanged =
      self.anchorCoordinate?.latitude != incomingCoordinate?.latitude ||
      self.anchorCoordinate?.longitude != incomingCoordinate?.longitude

    // Discard any queued arm action if the watch leaves `.dropped` or its coordinate changes.
    if state.status != .dropped || coordinateChanged {
      cancelPendingAction()
    }

    // Guard each `@Observable` write so 1 Hz GPS fixes at anchor only invalidate views observing properties
    // that actually changed (in particular `status` and `isAlertSilenced` read by `ContentView`).
    if self.status != state.status {
      self.status = state.status
    }
    // Mask stale `currentDistance` and `sog` (`---`) as soon as `isSignalUncertain` activates (`10 s` silence)
    // so anchor UIs never display frozen reassuring telemetry while awaiting a fix (`SAFETY_INVARIANTS.md` §1 & §2).
    let effectiveDistance = state.isSignalUncertain ? nil : state.currentDistance
    if self.currentDistance != effectiveDistance {
      self.currentDistance = effectiveDistance
    }
    let incomingSog = state.isSignalUncertain ? nil : state.latestFix?.speedOverGround
    if self.sog != incomingSog {
      self.sog = incomingSog
    }
    if self.gpsAccuracy != state.gpsAccuracy {
      self.gpsAccuracy = state.gpsAccuracy
    }
    let incomingInitialAccuracy = state.activeWatch?.initialAccuracy
    if self.initialAccuracy != incomingInitialAccuracy {
      self.initialAccuracy = incomingInitialAccuracy
    }
    if coordinateChanged {
      self.anchorCoordinate = incomingCoordinate
    }
    if self.isAlertSilenced != state.isMuted {
      self.isAlertSilenced = state.isMuted
    }
    if self.isSensorDegraded != state.isSensorDegraded {
      self.isSensorDegraded = state.isSensorDegraded
    }
    if self.isSignalUncertain != state.isSignalUncertain {
      self.isSignalUncertain = state.isSignalUncertain
    }
    if self.alarmPeaks != state.alarmPeaks {
      self.alarmPeaks = state.alarmPeaks
    }
    if self.autoResolveProgress != state.autoResolveProgress {
      self.autoResolveProgress = state.autoResolveProgress
    }

    let resolvedRadius = state.activeWatch?.radius ?? anchorService.defaultRadius
    if self.configuredRadius != resolvedRadius {
      self.configuredRadius = resolvedRadius
    }
  }
  
  isolated deinit {
    stateObservationTask?.cancel()
  }
  
  // MARK: - User Intents
  
  /// Performs an anchor drop at any time using the best available fix (enforcing 60s TTL).
  /// If GPS fix is unavailable (nil), transitions to `.droppedPendingPosition` state until the first GPS fix arrives.
  func dropAnchor() {
    let fix = anchorService.bestAvailableFix
    self.anchorDropError = nil
    cancelPendingAction()
    
    if let fix = fix {
      Logger.anchor.info("Anchor drop requested with available fix at (\(fix.coordinate.latitude, privacy: .public), \(fix.coordinate.longitude, privacy: .public)).")
      anchorService.drop(
        coordinate: fix.coordinate,
        radius: configuredRadius,
        initialAccuracy: fix.horizontalAccuracy
      )
    } else {
      Logger.anchor.warning("Anchor drop requested without immediate GPS fix. Pending position lock.")
      anchorService.drop(coordinate: nil, radius: configuredRadius)
    }
  }

  /// Cancels a pending drop whose GPS coordinate has not been locked yet (`.droppedPendingPosition`).
  func cancelDrop() {
    Logger.anchor.info("Canceling anchor drop before arming.")
    clearAnchorSession()
  }

  /// Weighs an already set anchor (`.dropped`), clearing the active watch and returning to `.setup`.
  func weighAnchor() {
    Logger.anchor.info("Weighing anchor and clearing active watch.")
    clearAnchorSession()
  }

  private func clearAnchorSession() {
    self.anchorDropError = nil
    cancelPendingAction()
    anchorService.clear()
  }

  /// Technical Design Choice: Locale-Aware Round Stepping & Domain Bounds
  /// Enforces clean, natural steps (5m in metric, 10ft in US/UK imperial) with round min/max bounds
  /// (10m - 500m in metric, 30ft - 1600ft in feet) while maintaining single-source Measurement<UnitLength> domain state.
  private static let minRadiusMetric = Measurement<UnitLength>(value: 10.0, unit: .meters)
  private static let maxRadiusMetric = Measurement<UnitLength>(value: 500.0, unit: .meters)

  private static let minRadiusImperial = Measurement<UnitLength>(value: 30.0, unit: .feet)
  private static let maxRadiusImperial = Measurement<UnitLength>(value: 1600.0, unit: .feet)

  func incrementRadius(locale: Locale = .autoupdatingCurrent) {
    let isMetric = locale.measurementSystem == .metric
    let stepUnit: UnitLength = isMetric ? .meters : .feet
    let stepValue: Double = isMetric ? 5.0 : 10.0
    let minBound = isMetric ? Self.minRadiusMetric : Self.minRadiusImperial
    let maxBound = isMetric ? Self.maxRadiusMetric : Self.maxRadiusImperial

    let currentVal = configuredRadius.converted(to: stepUnit).value
    let roundedCurrent = (currentVal / stepValue).rounded() * stepValue
    let newVal = roundedCurrent + stepValue
    let candidateRadius = Measurement(value: newVal, unit: stepUnit)

    let clampedRadius = min(max(candidateRadius, minBound), maxBound)
    updateRadius(to: clampedRadius)
  }

  func decrementRadius(locale: Locale = .autoupdatingCurrent) {
    let isMetric = locale.measurementSystem == .metric
    let stepUnit: UnitLength = isMetric ? .meters : .feet
    let stepValue: Double = isMetric ? 5.0 : 10.0
    let minBound = isMetric ? Self.minRadiusMetric : Self.minRadiusImperial
    let maxBound = isMetric ? Self.maxRadiusMetric : Self.maxRadiusImperial

    let currentVal = configuredRadius.converted(to: stepUnit).value
    let roundedCurrent = (currentVal / stepValue).rounded() * stepValue
    let newVal = roundedCurrent - stepValue
    let candidateRadius = Measurement(value: newVal, unit: stepUnit)

    let clampedRadius = min(max(candidateRadius, minBound), maxBound)
    updateRadius(to: clampedRadius)
  }
  
  private func updateRadius(to newRadius: Measurement<UnitLength>) {
    // Update the service before mutating `configuredRadius` so `didSet`'s preview broadcast
    // already carries the updated watch radius and never bounces back to the old radius in `applyState`.
    anchorService.defaultRadius = newRadius
    if anchorService.status != .inactive {
      anchorService.update(radius: newRadius)
    }
    self.configuredRadius = newRadius
  }
  
  func armAlarm() {
    guard let coord = anchorCoordinate ?? anchorService.activeWatch?.coordinate else {
      Logger.anchor.warning("Cannot arm alarm: Anchor position has not locked yet.")
      return
    }
    Logger.anchor.info("Arming anchor alarm from ViewModel.")
    anchorService.arm(coordinate: coord, radius: configuredRadius)
  }
  
  func requestArmAlarm(in service: PermissionService) {
    guard anchorCoordinate != nil || anchorService.activeWatch?.coordinate != nil else {
      Logger.anchor.warning("Cannot request arm alarm: Anchor position has not locked yet.")
      return
    }

    let status = service.notificationStatus
    if status == .authorized {
      self.armAlarm()
    } else {
      let gateType: PermissionGateType = .notification(trigger: .anchorAlarm)
      self.pendingAction = { [weak self] in self?.armAlarm() }
      self.pendingGateType = gateType
      self.permissionGateType = gateType
    }
  }
  
  func finalizePendingAction() {
    let action = pendingAction
    cancelPendingAction()

    guard let action,
          anchorService.status == .dropped,
          anchorService.activeWatch?.coordinate != nil else {
      return
    }
    action()
  }

  /// Executes or discards the deferred arm action when the permission sheet closes, depending on authorization status.
  func handlePermissionSheetDismissed(in service: PermissionService) {
    guard let gate = pendingGateType else {
      cancelPendingAction()
      return
    }
    if gate.currentStatus(in: service) == .authorized {
      finalizePendingAction()
    } else {
      cancelPendingAction()
    }
  }

  /// Clears any deferred permission-gated arm action and closes the permission gate sheet.
  func cancelPendingAction() {
    pendingAction = nil
    pendingGateType = nil
    if permissionGateType != nil {
      permissionGateType = nil
    }
  }
  
  func disarmAlarm() {
    Logger.anchor.info("Disarming anchor alarm from ViewModel.")
    cancelPendingAction()
    anchorService.disarm()
  }
  
  func silenceAlert() {
    Logger.anchor.info("Silencing anchor alert from ViewModel.")
    anchorService.silenceAlarm()
  }
  
  func unSilenceAlert() {
    Logger.anchor.info("Unsilencing anchor alert from ViewModel.")
    anchorService.unSilenceAlarm()
  }

  /// Technical Design Choice: Domain Isolation for Position Adjustment
  /// `AnchorViewModel` manages the UI mode flag and forwards confirmed coordinates to `AnchorService`.
  /// It does not perform map telemetry math (distance/bearing to map center), keeping it strictly decoupled from ChartViewModel.
  func startAdjustingAnchor() {
    Logger.anchor.info("Starting manual anchor position adjustment mode.")
    self.isAdjustingAnchor = true
  }

  func confirmAdjustAnchor(to newCoordinate: CLLocationCoordinate2D) {
    Logger.anchor.info("Confirming manual anchor position adjustment to (\(newCoordinate.latitude, privacy: .public), \(newCoordinate.longitude, privacy: .public)).")
    cancelPendingAction()
    anchorService.adjustAnchorPosition(to: newCoordinate)
    self.isAdjustingAnchor = false
  }

  func cancelAdjustAnchor() {
    Logger.anchor.info("Canceling manual anchor position adjustment.")
    self.isAdjustingAnchor = false
  }

  /// Technical Design Choice: Full-Screen Drop Anchor Preparation Flow
  /// Activates the full-screen preparation mode, displaying the anchor marker over the vessel
  /// and presenting MarineActionConfirmationCard while command panel is dismissed.
  func startPreparingDropAnchor() {
    Logger.anchor.info("Starting full-screen drop anchor preparation mode.")
    self.isPreparingDropAnchor = true
  }

  func confirmDropAnchor() {
    Logger.anchor.info("Confirming drop anchor from full-screen confirmation overlay.")
    dropAnchor()
    self.isPreparingDropAnchor = false
  }

  func cancelPreparingDropAnchor() {
    Logger.anchor.info("Canceling full-screen drop anchor preparation mode.")
    self.isPreparingDropAnchor = false
  }
}

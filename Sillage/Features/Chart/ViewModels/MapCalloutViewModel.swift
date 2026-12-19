//
//  MapCalloutViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import CoreLocation
import OSLog

/// Manages the state and telemetry calculation for the map target callout overlay.
/// Geographic coordinate is fixed or dragged, with native MapLibre GPU pin rendering.
/// Enforces strict Swift 6 MainActor isolation.
@Observable
@MainActor
final class MapCalloutViewModel {
  
  var isCalloutVisible: Bool = false
  var isPointInfoPresented: Bool = false
  #if DEBUG
  /// Optional sheet detent override used by `ScreenshotShotDriver` so `07-point-info` opens fully expanded.
  var debugPreferredPointInfoDetent: PresentationDetent? = nil
  #endif
  var activeError: Error? = nil
  var pendingGoToWaypointID: String? = nil
  var targetCoordinate: CLLocationCoordinate2D? = nil
  /// Magnetically snapped chart target (saved waypoint or displayed route point).
  /// Single source of truth for both magnetic lock state (pull offset, hysteresis, inertia capture, zoom retention)
  /// and saved-waypoint identity (`targetWaypointID`).
  var snappedTarget: MagneticSnapTarget? = nil
  /// Saved waypoint identifier when `snappedTarget` is a saved waypoint, or `nil` for a route point or open water.
  var targetWaypointID: String? {
    get { snappedTarget?.waypointID }
    set { snappedTarget = newValue.map { .waypoint($0) } }
  }
  var isCentering: Bool = false
  var aimingCoordinate: CLLocationCoordinate2D? = nil
  /// Screen-space magnetic pull offset applied to the SwiftUI reticle while panning near a snapped target.
  /// Always `.zero` when no target is magnetically snapped.
  private(set) var reticleVisualOffset: CGSize = .zero
  
  // MARK: - Point Information (Ephemeris & Magnetism)
  
  var sunEphemeris: SunEphemeris? = nil
  var magneticDeclination: Measurement<UnitAngle>? = nil
  var isPointInfoLoading: Bool = false
  
  private let astronomicalService: AstronomicalService
  private let magneticDeclinationService: MagneticDeclinationService
  private var pointInfoFetchTask: TaskCancellable? = nil

  init(
    astronomicalService: AstronomicalService = AstronomicalService(),
    magneticDeclinationService: MagneticDeclinationService = MagneticDeclinationService()
  ) {
    self.astronomicalService = astronomicalService
    self.magneticDeclinationService = magneticDeclinationService
  }

  /// Formatted coordinate string for UI presentation without altering raw coordinate precision.
  var formattedCoordinate: String? {
    targetCoordinate?.formatted(.marineCoordinate)
  }

  /// Dynamic conversion instruction for the magnetic declination section footer.
  var magneticDeclinationFooterText: String? {
    magneticDeclination?.marineDeclinationConversionFooter
  }
  
  /// Starts crosshair aiming under the user's finger during a long press gesture
  /// and immediately presents the callout dialog.
  func startAimingPreview(
    at coordinate: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil
  ) {
    self.targetCoordinate = coordinate
    self.snappedTarget = snappedTarget
    self.aimingCoordinate = coordinate
    self.isCentering = false
    self.reticleVisualOffset = .zero
    self.isCalloutVisible = true
    syncPointInformationForNewTarget(immediate: true)
  }

  /// Convenience overload when starting preview aiming on a saved waypoint.
  func startAimingPreview(at coordinate: CLLocationCoordinate2D, waypointID: String?) {
    startAimingPreview(at: coordinate, snappedTarget: waypointID.map { .waypoint($0) })
  }

  /// Updates preview aiming location as the user drags their finger before release.
  /// Preserves existing point info to prevent skeleton flashing while aiming settles.
  func updateAimingPreview(
    at coordinate: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil
  ) {
    self.targetCoordinate = coordinate
    self.snappedTarget = snappedTarget
    self.aimingCoordinate = coordinate
    self.reticleVisualOffset = .zero
    syncPointInformationForNewTarget(immediate: false)
  }

  /// Convenience overload when updating preview aiming on a saved waypoint.
  func updateAimingPreview(at coordinate: CLLocationCoordinate2D, waypointID: String?) {
    updateAimingPreview(at: coordinate, snappedTarget: waypointID.map { .waypoint($0) })
  }

  /// Cancels preview aiming and resets aiming state.
  func cancelAimingPreview() {
    pointInfoFetchTask?.cancel()
    pointInfoFetchTask = nil
    self.aimingCoordinate = nil
    self.isCentering = false
    self.reticleVisualOffset = .zero
    self.isPointInfoPresented = false
    self.isCalloutVisible = false
    self.activeError = nil
    self.pendingGoToWaypointID = nil
    self.targetCoordinate = nil
    self.snappedTarget = nil
    self.sunEphemeris = nil
    self.magneticDeclination = nil
    self.isPointInfoLoading = false
  }

  /// Begins targeting a map location (or snapped waypoint/route point) with crosshair aiming.
  /// - Parameters:
  ///   - coordinate: Geographic coordinate touch point (or exact snapped coordinate).
  ///   - snappedTarget: Optional magnetically snapped target (saved waypoint or displayed route point).
  ///   - needsCentering: True if MapLibre must fly the camera to center this point.
  func beginAiming(
    at coordinate: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil,
    needsCentering: Bool
  ) {
    self.targetCoordinate = coordinate
    self.snappedTarget = snappedTarget
    self.aimingCoordinate = needsCentering ? coordinate : nil
    self.isCentering = needsCentering
    self.reticleVisualOffset = .zero
    self.isCalloutVisible = true
    syncPointInformationForNewTarget(immediate: !needsCentering)
  }

  /// Convenience overload when beginning aiming on a saved waypoint.
  func beginAiming(
    at coordinate: CLLocationCoordinate2D,
    waypointID: String?,
    needsCentering: Bool
  ) {
    beginAiming(
      at: coordinate,
      snappedTarget: waypointID.map { .waypoint($0) },
      needsCentering: needsCentering
    )
  }

  /// Finalizes the centering flight once the camera has arrived at the screen center.
  func completeCentering(
    at mapCenter: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil
  ) {
    self.aimingCoordinate = nil
    self.isCentering = false
    self.reticleVisualOffset = .zero
    self.targetCoordinate = mapCenter
    self.snappedTarget = snappedTarget
    syncPointInformationForNewTarget(immediate: true)
  }

  /// Convenience overload when completing centering on a saved waypoint.
  func completeCentering(at mapCenter: CLLocationCoordinate2D, waypointID: String?) {
    completeCentering(at: mapCenter, snappedTarget: waypointID.map { .waypoint($0) })
  }

  /// Interrupts the centering flight (e.g. user dragged the map mid-flight or window resized).
  func interruptCentering(
    at mapCenter: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil,
    visualOffset: CGSize = .zero
  ) {
    self.aimingCoordinate = nil
    self.isCentering = false
    self.reticleVisualOffset = snappedTarget != nil ? visualOffset : .zero
    self.targetCoordinate = mapCenter
    self.snappedTarget = snappedTarget
    syncPointInformationForNewTarget(immediate: false)
  }

  /// Convenience overload when interrupting centering on a saved waypoint.
  func interruptCentering(
    at mapCenter: CLLocationCoordinate2D,
    waypointID: String?,
    visualOffset: CGSize = .zero
  ) {
    interruptCentering(
      at: mapCenter,
      snappedTarget: waypointID.map { .waypoint($0) },
      visualOffset: visualOffset
    )
  }

  /// Updates target coordinate, optional magnetically snapped target, and reticle visual offset during chart panning.
  /// Enforces that `reticleVisualOffset` resets to `.zero` whenever no target is snapped.
  func updateTarget(
    coordinate: CLLocationCoordinate2D,
    snappedTarget: MagneticSnapTarget? = nil,
    visualOffset: CGSize = .zero
  ) {
    self.targetCoordinate = coordinate
    self.snappedTarget = snappedTarget
    self.reticleVisualOffset = snappedTarget != nil ? visualOffset : .zero
    syncPointInformationForNewTarget(immediate: false)
  }

  /// Convenience overload when updating target on a saved waypoint.
  func updateTarget(
    coordinate: CLLocationCoordinate2D,
    waypointID: String?,
    visualOffset: CGSize = .zero
  ) {
    updateTarget(
      coordinate: coordinate,
      snappedTarget: waypointID.map { .waypoint($0) },
      visualOffset: visualOffset
    )
  }

  /// Updates only the screen-space magnetic visual offset at display refresh rate without retriggering point info fetches.
  func updateReticleVisualOffset(_ offset: CGSize) {
    let resolvedOffset = snappedTarget != nil ? offset : .zero
    if self.reticleVisualOffset != resolvedOffset {
      self.reticleVisualOffset = resolvedOffset
    }
  }
  
  /// Presents the contextual point information dialog.
  func presentPointInfo(for date: Date = Date()) {
    self.isPointInfoPresented = true
    fetchPointInformation(for: date)
  }

  /// Dismisses the contextual point information dialog.
  func dismissPointInfo() {
    pointInfoFetchTask?.cancel()
    pointInfoFetchTask = nil
    self.isPointInfoPresented = false
    self.isPointInfoLoading = false
    self.sunEphemeris = nil
    self.magneticDeclination = nil
  }

  /// Suspends active aiming/centering and transient alerts when pushing Measure Distance on top
  /// of the callout sheet, preserving `isCalloutVisible`, `targetCoordinate`, and `snappedTarget`
  /// (including `targetWaypointID`) so tapping Back restores the exact callout the user came from.
  func suspendForMeasure() {
    guard isCalloutVisible else { return }
    dismissPointInfo()
    self.aimingCoordinate = nil
    self.isCentering = false
    self.reticleVisualOffset = .zero
    self.pendingGoToWaypointID = nil
    self.activeError = nil
  }

  /// Dismisses the callout only when transient state is active, avoiding redundant `@Observable` writes when idle.
  func dismissIfNeeded() {
    guard isCalloutVisible || isPointInfoPresented || aimingCoordinate != nil || pendingGoToWaypointID != nil || activeError != nil else {
      return
    }
    dismiss()
  }

  /// Dismisses the callout overlay and its associated dialogs.
  func dismiss() {
    pointInfoFetchTask?.cancel()
    pointInfoFetchTask = nil
    self.isCalloutVisible = false
    self.isPointInfoPresented = false
    self.activeError = nil
    self.pendingGoToWaypointID = nil
    self.snappedTarget = nil
    self.aimingCoordinate = nil
    self.isCentering = false
    self.reticleVisualOffset = .zero
    self.sunEphemeris = nil
    self.magneticDeclination = nil
    self.isPointInfoLoading = false
  }

  /// Synchronizes point information state when targeting a new location.
  /// Refetches ephemeris and declination if point info is open, or resets state cleanly if closed.
  private func syncPointInformationForNewTarget(
    for date: Date = Date(),
    immediate: Bool = false
  ) {
    if isPointInfoPresented {
      fetchPointInformation(for: date, immediate: immediate)
    } else {
      pointInfoFetchTask?.cancel()
      pointInfoFetchTask = nil
      self.sunEphemeris = nil
      self.magneticDeclination = nil
      self.isPointInfoLoading = false
    }
  }

  /// Fetches astronomical ephemeris and magnetic declination in parallel for the current target coordinate.
  /// Preserves existing values during recalculation to prevent skeleton placeholder flashing.
  /// Throttles periodic updates during continuous map gestures (every 150ms) and reads the latest coordinate on wake-up.
  func fetchPointInformation(
    for date: Date = Date(),
    immediate: Bool = false
  ) {
    guard isPointInfoPresented, targetCoordinate != nil else {
      pointInfoFetchTask?.cancel()
      pointInfoFetchTask = nil
      sunEphemeris = nil
      magneticDeclination = nil
      isPointInfoLoading = false
      return
    }

    // Only display loading placeholder if no prior values exist yet (initial presentation)
    if sunEphemeris == nil && magneticDeclination == nil {
      self.isPointInfoLoading = true
      if immediate || pointInfoFetchTask == nil {
        pointInfoFetchTask?.cancel()
        pointInfoFetchTask = nil
        startPointInfoCalculationTask(date: date, delay: nil)
      }
      return
    }

    if immediate {
      pointInfoFetchTask?.cancel()
      pointInfoFetchTask = nil
      startPointInfoCalculationTask(date: date, delay: nil)
      return
    }

    // Throttled periodic update during active scrolling: if a task is already running,
    // let it complete. When it wakes up, it reads the latest targetCoordinate.
    guard pointInfoFetchTask == nil else { return }

    startPointInfoCalculationTask(date: date, delay: .milliseconds(150))
  }

  private func startPointInfoCalculationTask(date: Date, delay: Duration?) {
    // Services are bound locally and `self` is only reached through synchronous `self?.` calls, so this catch-up
    // loop, which runs for as long as the user keeps dragging, never retains the ViewModel across an `await`.
    let astroService = self.astronomicalService
    let magService = self.magneticDeclinationService
    pointInfoFetchTask = TaskCancellable(Task { [weak self] in
      if let delay {
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
      }

      // Loop to guarantee catching up with any coordinate updates that arrived while calculating
      while !Task.isCancelled {
        guard let coordinate = self?.pointInfoTargetCoordinate else { break }

        async let ephemeris = astroService.calculateEphemeris(
          for: coordinate,
          date: date,
          timeZone: .current
        )
        async let declination = magService.calculateDeclination(for: coordinate, date: date)

        let (ephemResult, declResult) = await (ephemeris, declination)

        guard !Task.isCancelled,
              self?.applyPointInfo(ephemeris: ephemResult, declination: declResult, computedFor: coordinate) == true
        else { break }

        // Throttle subsequent calculations during continuous dragging to 150ms
        try? await Task.sleep(for: .milliseconds(150))
      }

      guard !Task.isCancelled, let self else { return }
      self.isPointInfoLoading = false
      self.pointInfoFetchTask = nil
    })
  }

  /// Publishes a computed result and returns `true` when the target moved meanwhile (trailing-edge catch-up).
  /// A synchronous helper so the strong `self` it needs never spans the loop's throttling sleep.
  private func applyPointInfo(
    ephemeris: SunEphemeris?,
    declination: Measurement<UnitAngle>?,
    computedFor coordinate: CLLocationCoordinate2D
  ) -> Bool {
    sunEphemeris = ephemeris
    magneticDeclination = declination
    isPointInfoLoading = false
    guard let latestCoordinate = targetCoordinate else { return false }
    return latestCoordinate.latitude != coordinate.latitude || latestCoordinate.longitude != coordinate.longitude
  }

  /// Valid target coordinate while point information is presented, `nil` otherwise (ends the catch-up loop).
  private var pointInfoTargetCoordinate: CLLocationCoordinate2D? {
    guard isPointInfoPresented, let coordinate = targetCoordinate,
          CLLocationCoordinate2DIsValid(coordinate) else { return nil }
    return coordinate
  }
  
  /// Calculates the Great Circle initial bearing from the vessel to the target coordinate.
  /// - Parameter vesselCoordinate: The current coordinate of the vessel.
  /// - Returns: Compass bearing as a `Measurement<UnitAngle>`, or `nil` if telemetry is incomplete.
  func bearing(from vesselCoordinate: CLLocationCoordinate2D?) -> Measurement<UnitAngle>? {
    guard let vessel = vesselCoordinate, let target = targetCoordinate else { return nil }
    return vessel.greatCircleBearing(to: target)
  }
  
  /// Calculates the physical distance from the vessel to the target coordinate.
  /// - Parameter vesselCoordinate: The current coordinate of the vessel.
  /// - Returns: Physical distance as a `Measurement<UnitLength>`, or `nil` if telemetry is incomplete.
  func distance(from vesselCoordinate: CLLocationCoordinate2D?) -> Measurement<UnitLength>? {
    guard let vessel = vesselCoordinate, let target = targetCoordinate else { return nil }
    return vessel.geodesicDistance(to: target)
  }

  // MARK: - Navigation & Draft Actions

  /// Requests toggling Go To navigation for `waypointID`.
  /// When starting a new Go To while another Go To or route is active, stages `pendingGoToWaypointID`
  /// for user confirmation instead of silently replacing the navigation in progress.
  func requestDestinationToggle(
    waypointID: String,
    isCurrentTarget: Bool,
    activeNavigationService: ActiveNavigationService
  ) async {
    if !isCurrentTarget && activeNavigationService.willReplaceNavigation(forGoTo: waypointID) {
      pendingGoToWaypointID = waypointID
      return
    }
    await performDestinationToggle(
      waypointID: waypointID,
      isCurrentTarget: isCurrentTarget,
      replacingActiveNavigation: false,
      activeNavigationService: activeNavigationService
    )
  }

  /// Confirms replacing the active route or Go To leg with the pending (or explicitly captured) waypoint.
  ///
  /// Why `waypointID` is accepted explicitly: SwiftUI's `.alert(isPresented:presenting:)` invokes the
  /// binding setter (clearing `pendingGoToWaypointID` to `nil`) before the confirmation button's `Task`
  /// runs, so callers pass the `presenting:` value captured by the alert.
  func confirmReplaceDestination(
    waypointID: String? = nil,
    activeNavigationService: ActiveNavigationService
  ) async {
    guard let resolvedWaypointID = waypointID ?? pendingGoToWaypointID else { return }
    pendingGoToWaypointID = nil
    await performDestinationToggle(
      waypointID: resolvedWaypointID,
      isCurrentTarget: false,
      replacingActiveNavigation: true,
      activeNavigationService: activeNavigationService
    )
  }

  /// Stops the currently active Go To leg and dismisses the callout on success.
  func clearActiveDestination(activeNavigationService: ActiveNavigationService) async {
    do {
      Logger.navigation.info("Stopping Go To from map callout")
      try await activeNavigationService.stopGoTo()
      dismiss()
    } catch {
      activeError = error
    }
  }

  /// Builds a waypoint creation draft payload for the current target coordinate using the next default name.
  /// Returns `nil` when no valid target coordinate is active.
  func makeWaypointDraft(using waypointService: WaypointService) async -> CoordinateWrapper? {
    guard let targetCoord = targetCoordinate, CLLocationCoordinate2DIsValid(targetCoord) else { return nil }
    let defaultName = await waypointService.generateDefaultName()
    Logger.navigation.info("Initiating waypoint creation draft from map target")
    return CoordinateWrapper(coordinate: targetCoord, defaultName: defaultName)
  }

  private func performDestinationToggle(
    waypointID: String,
    isCurrentTarget: Bool,
    replacingActiveNavigation: Bool,
    activeNavigationService: ActiveNavigationService
  ) async {
    do {
      if isCurrentTarget {
        Logger.navigation.info("Stopping Go To waypoint ID: \(waypointID, privacy: .public)")
        try await activeNavigationService.stopGoTo()
      } else {
        Logger.navigation.info("Setting destination waypoint ID: \(waypointID, privacy: .public)")
        try await activeNavigationService.setDestination(
          waypointID: waypointID,
          replacingActiveNavigation: replacingActiveNavigation
        )
      }
      dismiss()
    } catch {
      activeError = error
    }
  }
}

//
//  InstrumentDampingService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-23.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
// Why: needed only for `CLLocationCoordinate2D.latitude/.longitude` (MemberImportVisibility is on).
import CoreLocation
import OSLog
import Observation

/// Domain layer service responsible for ingesting raw GPS data (`PositioningService`),
/// applying maritime-specific damping/smoothing filters,
/// and emitting a UI-ready state (`InstrumentState`).
// ARCHITECTURE: Domain-Driven Design & Swift 6 Concurrency
// We use a @MainActor @Observable final class.
// This ensures that all UI-bound telemetry mutations occur safely on the main thread,
// satisfying Swift 6 strict concurrency checks without the overhead of an isolated Actor.
@MainActor
@Observable
final class InstrumentDampingService<C: Clock & Sendable> where C.Duration == Duration {
  public private(set) var state: InstrumentState? {
    didSet {
      if let state = state {
        for continuation in continuations.values {
          continuation.yield(state)
        }
      }
    }
  }
  
  // ARCHITECTURE: Multicast AsyncStream Factory
  // We maintain a registry of continuations to allow multiple subscribers (like various ViewModels)
  // to independently observe the same Domain Service without stealing events from one another.
  @ObservationIgnored private var continuations = [UUID: AsyncStream<InstrumentState>.Continuation]()
  
  private let positioningService: PositioningService
  public var cogDampingDuration: TimeInterval = 2.0
  private let clock: C
  private let dateProvider: @Sendable () -> Date
  
  @ObservationIgnored private var locationUpdatesTask: Task<Void, Never>?
  @ObservationIgnored private var locationUpdateToken: (any LocationUpdateToken)?
  // Single watchdog loop covering both the stationary timeout (SOG/COG dropped) and the stale-stream timeout.
  // Why one loop instead of chained sleeps: the distance filter can change while it waits (a route starts), so the
  // conditions are re-evaluated from absolute instants at every wake-up rather than from relative delays.
  @ObservationIgnored private var watchdogTask: Task<Void, Never>?
  @ObservationIgnored private var gpsState: GPSState = .lost
  
  @ObservationIgnored private var courseState: CourseState = .stopped
  
  // Time-based circular buffer to compute a stable vector average.
  @ObservationIgnored private var courseOverGroundBuffer: [(timestamp: C.Instant, cosX: Double, sinY: Double)] = []
  
  // Pre-computed in sensor base units (`.metersPerSecond`, `.meters`) so 1 Hz fix and watchdog
  // evaluations compare `Measurement` instances directly without per-tick unit conversions.
  private let cutOffSpeed = Measurement(value: 0.5, unit: UnitSpeed.knots).converted(to: .metersPerSecond)
  private let resumeSpeed = Measurement(value: 1.0, unit: UnitSpeed.knots).converted(to: .metersPerSecond)
  private let minimumSpeedForTimeout = Measurement(value: 0.1, unit: UnitSpeed.metersPerSecond)

  private let distanceUpdateThreshold = Measurement(value: 1.0, unit: UnitLength.meters)
  private let speedUpdateThreshold = Measurement(value: 0.1, unit: UnitSpeed.knots).converted(to: .metersPerSecond)
  private let courseUpdateThreshold = Measurement(value: 1.0, unit: UnitAngle.degrees)
  private let timeUpdateThreshold: TimeInterval = 1.0
  
  @ObservationIgnored private var lastSmoothedCourseOverGround: Measurement<UnitAngle>?
  @ObservationIgnored private var speedOverGround: Measurement<UnitSpeed>?
  @ObservationIgnored private var lastUpdateTime: C.Instant?

  /// Maximum age of a fix, and maximum silence of an unfiltered stream, before the GPS is declared `.stale`.
  /// Fixed on purpose: 15 s is ~46 m blind at 6 kn, and a computed value is meaningless when SOG is nil or ~0.
  private let staleThreshold: Duration
  private let watchdogTickInterval: Duration

  /// The last *fresh* fix with its monotonic reception instant. A fix replayed from the CoreLocation cache never
  /// replaces it, so it can never act as a heartbeat. One optional for the three values on purpose: they share a
  /// lifecycle and must be written and cleared together, which a single optional guarantees by construction.
  private struct FreshFix {
    let fix: NavigationFix
    let instant: C.Instant
    /// Reset by every fresh fix: the vessel has already been declared stopped for this fix.
    var isStationaryApplied = false
  }
  @ObservationIgnored private var lastFreshFix: FreshFix?
  /// When the stream was first seen unfiltered. Silence is measured from `max(lastFreshFix.instant, unfilteredSince)`
  /// so that starting a route on a motionless boat (no fix for minutes under a distance filter) leaves CoreLocation
  /// a full `staleThreshold` to prove it is alive before being declared stale.
  @ObservationIgnored private var unfilteredSince: C.Instant?
  
  init(
    positioningService: PositioningService,
    clock: C,
    staleThreshold: Duration = .seconds(15),
    watchdogTickInterval: Duration = .seconds(1),
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.positioningService = positioningService
    self.clock = clock
    self.staleThreshold = staleThreshold
    self.watchdogTickInterval = watchdogTickInterval
    self.dateProvider = dateProvider
  }
  
  isolated deinit {
    locationUpdatesTask?.cancel()
    watchdogTask?.cancel()
    for continuation in continuations.values {
      continuation.finish()
    }
    continuations.removeAll()
  }
  
  public func observeState(replayCurrent: Bool = true) -> AsyncStream<InstrumentState> {
    AsyncStream { continuation in
      let id = UUID()
      self.continuations[id] = continuation
      
      // Yield current state snapshot immediately upon subscription unless the caller already hydrated synchronously.
      if replayCurrent, let currentState = self.state {
        continuation.yield(currentState)
      }
      
      continuation.onTermination = { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          self?.continuations.removeValue(forKey: id)
        }
      }
    }
  }
  
  func start() {
    guard locationUpdatesTask == nil else { return }
    locationUpdateToken = positioningService.requestLocationUpdates()
    locationUpdatesTask = Task { [weak self] in
      guard let stream = self?.positioningService.locationUpdates else { return }
      
      for await positioningState in stream {
        guard !Task.isCancelled, let self = self else { break }
        
        switch positioningState {
        case .active(let fix):
          self.processFix(fix, reportedState: .active)
        case .degraded(let fix):
          self.processFix(fix, reportedState: .degraded)
        case .lost:
          self.gpsState = .lost
          self.handleLostSignal()
        }
      }
    }
  }
  
  func stop() {
    locationUpdatesTask?.cancel()
    locationUpdatesTask = nil
    
    locationUpdateToken?.invalidate()
    locationUpdateToken = nil
    
    cancelWatchdog()
    
    for continuation in continuations.values {
      continuation.finish()
    }
    continuations.removeAll()
  }

  /// Asks the positioning service for an unfiltered stream on behalf of `owner` (or releases it).
  /// Why: the stale-stream watchdog is only armed while the stream is unfiltered, because under a distance filter
  /// CoreLocation is legitimately silent for a stationary vessel. Active routes and Go To need it to be reliable.
  func setHeartbeatRequested(_ requested: Bool, for owner: String) {
    if requested {
      positioningService.requestDistanceFilter(.unfiltered, for: owner)
    } else {
      positioningService.removeDistanceFilter(for: owner)
    }
  }
  
  private func processFix(_ fix: NavigationFix, reportedState: GPSState) {
    // 0. Intrinsic freshness. CoreLocation may replay a cached fix (wake-up, signal resume, cold start) whose own
    // timestamp is already old: it is emitted (no silent filtering) but flagged `.stale`, and it never re-arms the
    // heartbeat nor brings the state back to `.active`.
    if isOutdated(fix) {
      handleOutdatedFix(fix)
      return
    }

    self.gpsState = reportedState
    lastFreshFix = FreshFix(fix: fix, instant: clock.now)
    trackFilterState()

    // 1. Movement Hysteresis
    if let speed = fix.speedOverGround {
      if courseState == .active && speed < cutOffSpeed {
        courseState = .stopped
        Logger.navigation.debug("Vessel stopped. Speed \(speed.value, format: .fixed(precision: 1)) below cutoff threshold.")
        clearCourseOverGround()
      } else if courseState == .stopped && speed >= resumeSpeed {
        courseState = .active
        Logger.navigation.debug("Vessel moving. Speed \(speed.value, format: .fixed(precision: 1)) above resume threshold.")
      }
    }
    
    var finalCourseOverGround = lastSmoothedCourseOverGround
    
    // 2. Course Over Ground (COG) Smoothing via Vector Circular Average
    if courseState == .active {
      if cogDampingDuration <= 0 {
        // Damping bypassed: pass raw fix COG directly, unified in `.degrees` so downstream
        // 1 Hz consumers never incur unit conversions.
        courseOverGroundBuffer.removeAll()
        finalCourseOverGround = fix.courseOverGround.map {
          $0.unit == .degrees ? $0 : $0.converted(to: .degrees)
        }
        lastSmoothedCourseOverGround = finalCourseOverGround
      } else {
        let now = clock.now
        courseOverGroundBuffer.removeAll { $0.timestamp.duration(to: now) > .seconds(cogDampingDuration) }
        
        if let course = fix.courseOverGround {
          let radians = MeasurementMathBoundary.radians(from: course)
          courseOverGroundBuffer.append((timestamp: now, cosX: cos(radians), sinY: sin(radians)))
        }
        
        if courseOverGroundBuffer.isEmpty {
          // Why: once every buffered course has aged out without a fresh valid COG,
          // report invalid rather than freezing the previous heading indefinitely.
          finalCourseOverGround = nil
          lastSmoothedCourseOverGround = nil
        } else {
          var sumX = 0.0
          var sumY = 0.0
          for item in courseOverGroundBuffer {
            sumX += item.cosX
            sumY += item.sinY
          }
          
          let count = Double(courseOverGroundBuffer.count)
          let meanX = sumX / count
          let meanY = sumY / count
          let resultantMagnitude = hypot(meanX, meanY)

          if resultantMagnitude < 1e-6 {
            // Opposite courses cancelled out; return nil rather than defaulting to 000°
            finalCourseOverGround = nil
            lastSmoothedCourseOverGround = nil
          } else {
            var smoothedDegrees = atan2(meanY, meanX) * MeasurementMathBoundary.degreesPerRadian
            if smoothedDegrees < 0 { smoothedDegrees += 360.0 }
            // Guard against tiny negative values rounding to 360.0 or IEEE-754 `-0.0`.
            if smoothedDegrees >= 360.0 { smoothedDegrees -= 360.0 }
            if smoothedDegrees == 0 { smoothedDegrees = 0.0 }

            finalCourseOverGround = Measurement(value: smoothedDegrees, unit: .degrees)
            lastSmoothedCourseOverGround = finalCourseOverGround
          }
        }
      }
    }
    
    speedOverGround = fix.speedOverGround
    
    let finalCourseState: CourseState = (courseState == .active && finalCourseOverGround == nil) ? .invalid : courseState
    
    let newState = InstrumentState(
      coordinate: fix.coordinate,
      horizontalAccuracy: fix.horizontalAccuracy,
      smoothedSOG: speedOverGround,
      smoothedCOG: finalCourseOverGround,
      courseState: finalCourseState,
      gpsState: self.gpsState,
      sensorTimestamp: fix.timestamp,
      systemDate: dateProvider()
    )
    
    // 3. UI Throttling
    if shouldUpdateState(newState) {
      self.state = newState
      self.lastUpdateTime = clock.now
    }
    
    // 4. Stationary / stale watchdog (re-armed by every fresh fix).
    ensureWatchdogRunning()
  }

  private func isOutdated(_ fix: NavigationFix) -> Bool {
    // A timestamp in the future (clock skew) gives a negative age and is treated as fresh.
    Duration.seconds(dateProvider().timeIntervalSince(fix.timestamp)) >= staleThreshold
  }

  private func handleOutdatedFix(_ fix: NavigationFix) {
    Logger.navigation.warning("Outdated fix received (cached by CoreLocation). Flagging GPS as stale.")
    cancelWatchdog()
    lastFreshFix = nil
    unfilteredSince = nil
    self.gpsState = .stale
    speedOverGround = nil
    courseState = .stopped
    clearCourseOverGround()

    let newState = InstrumentState(
      coordinate: fix.coordinate,
      horizontalAccuracy: fix.horizontalAccuracy,
      smoothedSOG: nil,
      smoothedCOG: nil,
      courseState: .stopped,
      gpsState: .stale,
      sensorTimestamp: fix.timestamp,
      systemDate: dateProvider()
    )
    if shouldUpdateState(newState) {
      self.state = newState
      self.lastUpdateTime = clock.now
    }
  }

  // MARK: - Watchdog

  private func cancelWatchdog() {
    watchdogTask?.cancel()
    watchdogTask = nil
  }

  private func ensureWatchdogRunning() {
    guard watchdogTask == nil else { return }
    let clock = self.clock
    watchdogTask = Task { @MainActor [weak self, clock] in
      while !Task.isCancelled {
        // `self` is only held for the synchronous evaluation, never across the suspension.
        guard let wakeInstant = self?.evaluateWatchdog() else { return }
        do {
          try await clock.sleep(until: wakeInstant, tolerance: nil)
        } catch {
          return
        }
      }
    }
  }

  private func trackFilterState() {
    if positioningService.currentDistanceFilter == .unfiltered {
      if unfilteredSince == nil { unfilteredSince = clock.now }
    } else {
      unfilteredSince = nil
    }
  }

  /// Evaluates the stationary and stale conditions from absolute instants and returns the next wake-up,
  /// or `nil` when the loop must end (state is `.stale` / `.lost`, or no fresh fix to watch).
  private func evaluateWatchdog() -> C.Instant? {
    // `.lost` is the more severe state and is never overwritten; a stale or lost stream needs no more ticks
    // (the next fresh fix restarts the loop).
    guard gpsState == .active || gpsState == .degraded, let freshFix = lastFreshFix else {
      watchdogTask = nil
      return nil
    }
    let lastFresh = freshFix.instant

    trackFilterState()
    let now = clock.now

    var staleDeadline: C.Instant?
    if let since = unfilteredSince {
      let deadline = max(lastFresh, since).advanced(by: staleThreshold)
      if now >= deadline {
        markStale(lastFix: freshFix.fix)
        watchdogTask = nil
        return nil
      }
      staleDeadline = deadline
    }

    var wake = now.advanced(by: watchdogTickInterval)
    if !freshFix.isStationaryApplied {
      let stationaryDeadline = lastFresh.advanced(by: stationaryTimeout(for: freshFix.fix))
      if now >= stationaryDeadline {
        applyStationary(lastFix: freshFix.fix)
      } else {
        wake = min(wake, stationaryDeadline)
      }
    }
    if let staleDeadline { wake = min(wake, staleDeadline) }
    return wake
  }

  /// Delay without a fix after which the vessel is considered stopped (SOG dropped), adapted to the distance filter.
  private func stationaryTimeout(for fix: NavigationFix) -> Duration {
    guard let speed = fix.speedOverGround else { return .seconds(10) }
    switch positioningService.currentDistanceFilter {
    case .distance(let filter):
      let effectiveSpeed = max(speed, minimumSpeedForTimeout)
      let sogMPS = effectiveSpeed.unit == .metersPerSecond
        ? effectiveSpeed.value
        : effectiveSpeed.converted(to: .metersPerSecond).value
      let filterMeters = filter.unit == .meters
        ? filter.value
        : filter.converted(to: .meters).value
      return .seconds(min(max((filterMeters / sogMPS) * 1.5, 4.0), 20.0))
    case .unfiltered:
      // Without a distance filter fixes keep flowing even when stationary, so no filter-derived delay applies:
      // use the floor so a stalled stream is detected as quickly as the finest filtered case.
      return .seconds(4.0)
    }
  }
  
  private func shouldUpdateState(_ newState: InstrumentState) -> Bool {
    guard let currentState = state else { return true }
    if currentState.courseState != newState.courseState { return true }
    // Why: a recovery fix identical to the frozen one (same position, same speed) must still lift `.stale`/`.lost`.
    if currentState.gpsState != newState.gpsState { return true }
    if let lastUpdate = lastUpdateTime, lastUpdate.duration(to: clock.now) < .seconds(timeUpdateThreshold) { return false }
    
    if let curCoord = currentState.coordinate, let newCoord = newState.coordinate {
      // Why: spherical Haversine is precise enough for a few-metre UI refresh threshold and keeps
      // CoreLocation objects out of the Services layer (no CLLocation allocation per fix).
      if curCoord.haversineDistance(to: newCoord) >= distanceUpdateThreshold { return true }
    } else if currentState.coordinate?.latitude != newState.coordinate?.latitude || currentState.coordinate?.longitude != newState.coordinate?.longitude {
      return true
    }
    
    if let newSOG = newState.smoothedSOG, let currentSOG = currentState.smoothedSOG {
      let speedDelta = newSOG >= currentSOG ? newSOG - currentSOG : currentSOG - newSOG
      if speedDelta >= speedUpdateThreshold { return true }
    } else if newState.smoothedSOG != currentState.smoothedSOG { return true }
    
    if let newCOG = newState.smoothedCOG, let currentCOG = currentState.smoothedCOG {
      let deltaDegrees = MeasurementMathBoundary.degrees(from: newCOG - currentCOG)
      let diffDegrees = abs(deltaDegrees).truncatingRemainder(dividingBy: 360)
      let shortestArc = Measurement<UnitAngle>(value: diffDegrees > 180 ? 360 - diffDegrees : diffDegrees, unit: .degrees)
      if shortestArc >= courseUpdateThreshold { return true }
    } else if newState.smoothedCOG != currentState.smoothedCOG { return true }
    
    return false
  }
  
  /// Clears both the circular averaging window and the cached heading so no invalidating path
  /// (signal loss, stale fix, stationary timeout, or speed-hysteresis stop) can emit a frozen COG
  /// or pollute the next circular average upon GPS/movement recovery (`SAFETY_INVARIANTS.md` §2).
  private func clearCourseOverGround() {
    courseOverGroundBuffer.removeAll()
    lastSmoothedCourseOverGround = nil
  }

  private func handleLostSignal() {
    Logger.navigation.info("GPS Signal lost. Nullifying telemetry and forcing vessel to stopped state.")
    // Why: a pending watchdog evaluation must not re-emit a state carrying a frozen position after `.lost`.
    cancelWatchdog()
    lastFreshFix = nil
    unfilteredSince = nil
    self.speedOverGround = nil
    self.courseState = .stopped
    clearCourseOverGround()
    
    let newState = InstrumentState(
      coordinate: self.state?.coordinate,
      horizontalAccuracy: self.state?.horizontalAccuracy,
      smoothedSOG: nil,
      smoothedCOG: nil,
      courseState: .stopped,
      gpsState: self.gpsState,
      sensorTimestamp: self.state?.sensorTimestamp ?? dateProvider(),
      systemDate: dateProvider()
    )
    
    self.state = newState
    self.lastUpdateTime = clock.now
  }

  private func applyStationary(lastFix fix: NavigationFix) {
    Logger.navigation.info("Stationary timeout triggered. Forcing vessel to stopped state.")
    lastFreshFix?.isStationaryApplied = true
    self.speedOverGround = nil
    self.courseState = .stopped
    clearCourseOverGround()
    
    let newState = InstrumentState(
      coordinate: fix.coordinate,
      horizontalAccuracy: fix.horizontalAccuracy,
      smoothedSOG: nil,
      smoothedCOG: nil,
      courseState: self.courseState,
      gpsState: self.gpsState,
      sensorTimestamp: fix.timestamp,
      systemDate: dateProvider()
    )
    
    self.state = newState
    self.lastUpdateTime = clock.now
  }

  /// Fresh-fix silence on an unfiltered stream: the position and speed are frozen, never to be shown as live.
  private func markStale(lastFix fix: NavigationFix) {
    // Why the last fresh fix and not `self.state`: the UI throttle may have swallowed the latest fix, so the published
    // state can lag behind the real last measurement (position, accuracy and sensor time).
    Logger.navigation.warning("GPS stream silent for too long on an unfiltered stream. Flagging GPS as stale.")
    self.gpsState = .stale
    self.speedOverGround = nil
    self.courseState = .stopped
    clearCourseOverGround()

    let newState = InstrumentState(
      coordinate: fix.coordinate,
      horizontalAccuracy: fix.horizontalAccuracy,
      smoothedSOG: nil,
      smoothedCOG: nil,
      courseState: .stopped,
      gpsState: .stale,
      sensorTimestamp: fix.timestamp,
      systemDate: dateProvider()
    )

    self.state = newState
    self.lastUpdateTime = clock.now
  }
}

extension InstrumentDampingService where C == ContinuousClock {
  convenience init(positioningService: PositioningService) {
    self.init(
      positioningService: positioningService,
      clock: ContinuousClock()
    )
  }
}

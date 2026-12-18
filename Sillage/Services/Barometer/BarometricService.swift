//
//  BarometricService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog
import Observation

@Observable
@MainActor
public final class BarometricService {
  
  // MARK: - State (Exposed)
  
  public private(set) var currentPressure: Measurement<UnitPressure>?
  public private(set) var trend1Hour: Measurement<UnitPressure>?
  public private(set) var trend3Hours: Measurement<UnitPressure>?
  public private(set) var sensorState: SensorHealth = .idle
  public private(set) var activeAlarm: WeatherAlarmLevel?
  public private(set) var lastHistoryUpdate: Date = .distantPast
  
  private var maxDrop1Hour: Measurement<UnitPressure>?
  private var maxDrop3Hours: Measurement<UnitPressure>?
  // MARK: - Dependencies
  
  private let historyStore: BarometricHistoryStore
  private let preferencesService: PreferencesServiceProtocol
  private let notificationService: NotificationService
  private let permissionService: PermissionServiceProtocol
  private let altimeter: any AltimeterProvider
  private let sampleProcessor: BarometricSampleProcessor
  
  private var lastNotifiedAlarmLevel: WeatherAlarmLevel?
  
  // MARK: - Internal State
  
  /// Monotonic session identifier to discard stale sensor callbacks after stop/restart
  private var activeSessionID: UInt64 = 0
  
  /// Monotonic generation counter to preserve ordering of barometer offset updates
  private var offsetGeneration: UInt64 = 0
  
  @ObservationIgnored
  nonisolated(unsafe) private var streamContinuation: AsyncStream<AltimeterUpdate>.Continuation?
  
  @ObservationIgnored
  nonisolated(unsafe) private var sessionControlTask: Task<Void, Never>?
  
  @ObservationIgnored
  nonisolated(unsafe) private var offsetSyncTask: Task<Void, Never>?
  
  init(
    historyStore: BarometricHistoryStore,
    preferencesService: PreferencesServiceProtocol,
    notificationService: NotificationService,
    permissionService: PermissionServiceProtocol,
    altimeter: any AltimeterProvider,
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.historyStore = historyStore
    self.preferencesService = preferencesService
    self.notificationService = notificationService
    self.permissionService = permissionService
    self.altimeter = altimeter
    self.sampleProcessor = BarometricSampleProcessor(
      historyStore: historyStore,
      initialOffset: preferencesService.barometerOffset,
      dateProvider: dateProvider
    )
    
    observeAlarmToggle()
    observeBarometerOffset()
  }
  
  deinit {
    streamContinuation?.finish()
    sessionControlTask?.cancel()
    offsetSyncTask?.cancel()
  }
  
  private func observeAlarmToggle() {
    // Request permission immediately if the alarm is already ON at launch
    if preferencesService.isBaroAlarmEnabled {
      let permissionService = self.permissionService
      Task { @MainActor in
        _ = await permissionService.requestNotificationAuthorization()
      }
    }
    
    withObservationTracking {
      _ = preferencesService.isBaroAlarmEnabled
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        // The recursive call will handle the initial check again when re-arming
        self.observeAlarmToggle()
      }
    }
  }
  
  private func observeBarometerOffset() {
    withObservationTracking {
      _ = preferencesService.barometerOffset
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.offsetGeneration &+= 1
        let generation = self.offsetGeneration
        let newOffset = self.preferencesService.barometerOffset
        let processor = self.sampleProcessor
        self.offsetSyncTask?.cancel()
        self.offsetSyncTask = Task(priority: .utility) { [weak self] in
          guard self != nil else { return }
          await processor.updateOffset(newOffset, generation: generation)
        }
        self.observeBarometerOffset()
      }
    }
  }
  
  /// Awaits any in-flight `barometerOffset` observation propagation to `sampleProcessor` for deterministic tests.
  func waitForPendingOffsetSync() async {
    // Yield once on MainActor so the synchronously enqueued `withObservationTracking` task assigns `offsetSyncTask`.
    await Task.yield()
    while let task = offsetSyncTask {
      let awaitedGeneration = offsetGeneration
      await task.value
      if offsetGeneration == awaitedGeneration {
        break
      }
    }
  }

  // MARK: - Operations
  
  /// Retrieves the barometric history for the specified number of past hours.
  public func getHistoryReadings(lastHours: Int) async -> [BarometricReading] {
    return await historyStore.getReadings(for: lastHours)
  }
  
  /// Retrieves the barometric history for the specified date interval.
  public func getHistoryReadings(in interval: DateInterval) async throws -> [BarometricReading] {
    return try await historyStore.getReadings(in: interval)
  }
  
  public func startUpdates() {
    guard sensorState == .idle || sensorState == .degraded else {
      Logger.barometer.debug("Update already in progress. Ignoring start request.")
      return
    }
    
    guard altimeter.isAvailable else {
      sensorState = .degraded
      Logger.barometer.error("Altimeter is not available on this device.")
      return
    }
    
    activeSessionID &+= 1
    let sessionID = activeSessionID
    offsetGeneration &+= 1
    let currentOffsetGeneration = offsetGeneration
    let initialOffset = preferencesService.barometerOffset
    let lastPublishedPressure = currentPressure
    
    sensorState = .calibrating
    
    streamContinuation?.finish()
    let (stream, continuation) = AsyncStream<AltimeterUpdate>.makeStream(bufferingPolicy: .unbounded)
    streamContinuation = continuation
    
    let processor = self.sampleProcessor
    sessionControlTask?.cancel()
    sessionControlTask = Task(priority: .utility) { [weak self] in
      await processor.startSession(
        sessionID: sessionID,
        stream: stream,
        initialOffset: initialOffset,
        offsetGeneration: currentOffsetGeneration,
        lastPublishedPressure: lastPublishedPressure,
        onEvent: { [weak self] event in
          self?.applyProcessorEvent(event)
        }
      )
    }
    
    Logger.barometer.info("Starting barometric altimeter updates.")
    
    // Enqueue directly into the AsyncStream from CoreMotion's background queue with zero MainActor hops.
    altimeter.startUpdates { update in
      continuation.yield(update)
    }
  }
  
  public func stopUpdates() {
    Logger.barometer.info("Stopping barometric altimeter updates.")
    activeSessionID &+= 1
    let invalidatedSessionID = activeSessionID
    streamContinuation?.finish()
    streamContinuation = nil
    altimeter.stopUpdates()
    sensorState = .idle
    
    let processor = self.sampleProcessor
    sessionControlTask?.cancel()
    sessionControlTask = Task(priority: .utility) {
      await processor.stopSession(sessionID: invalidatedSessionID)
    }
  }
  
  // MARK: - Processor Event Handling
  
  private func applyProcessorEvent(_ event: BarometricProcessorEvent) {
    switch event {
    case .sensorUpdate(let sessionID, let newSensorState, let newPressure):
      guard activeSessionID == sessionID else { return }
      if let newPressure, currentPressure != newPressure {
        currentPressure = newPressure
      }
      if let newSensorState, sensorState != newSensorState {
        sensorState = newSensorState
      }
      
    case .trendUpdate(let sessionID, let snapshot):
      guard activeSessionID == sessionID else { return }
      if trend3Hours != snapshot.trend3Hours {
        trend3Hours = snapshot.trend3Hours
      }
      if trend1Hour != snapshot.trend1Hour {
        trend1Hour = snapshot.trend1Hour
      }
      maxDrop3Hours = snapshot.maxDrop3Hours
      maxDrop1Hour = snapshot.maxDrop1Hour
      evaluateAlarms()
      lastHistoryUpdate = snapshot.timestamp
    }
  }
  
  private func evaluateAlarms() {
    guard preferencesService.isBaroAlarmEnabled else {
      activeAlarm = nil
      lastNotifiedAlarmLevel = nil
      return
    }
    
    let d1 = maxDrop1Hour
    let d3 = maxDrop3Hours
    
    if d1 == nil && d3 == nil {
      activeAlarm = nil
      return
    }
    
    switch preferencesService.baroAlarmSensitivity {
    case .high:
      if let d1 = d1, d1 <= .highFastDropThreshold {
        activeAlarm = .squall
      } else if let d3 = d3, d3 <= .vigilanceThreshold {
        activeAlarm = .vigilance
      } else {
        activeAlarm = nil
      }
    case .medium:
      guard let d3 = d3 else {
        activeAlarm = nil
        return
      }
      activeAlarm = d3 <= .galeThreshold ? .gale : nil
    case .low:
      guard let d3 = d3 else {
        activeAlarm = nil
        return
      }
      activeAlarm = d3 <= .stormThreshold ? .storm : nil
    }
    
    if let newAlarm = activeAlarm, newAlarm != lastNotifiedAlarmLevel {
      lastNotifiedAlarmLevel = newAlarm
      
      let title = String(localized: "Weather Alarm: \(newAlarm.localizedName)")
      let body = String(localized: "A rapid pressure drop has been detected. Prepare for worsening conditions.")
      let identifier = NotificationIntent.barometerDrop.rawValue
      let notificationService = self.notificationService

      Task {
        do {
          try await notificationService.sendNotification(title: title, body: body, identifier: identifier, delay: nil)
        } catch {
          Logger.system.error("Failed to trigger barometer notification: \(error.localizedDescription, privacy: .public)")
        }
      }
    } else if activeAlarm == nil {
      lastNotifiedAlarmLevel = nil
    }
  }
}

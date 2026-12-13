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
  private let dateProvider: @Sendable () -> Date
  
  private var lastNotifiedAlarmLevel: WeatherAlarmLevel?
  
  // MARK: - Internal State
  
  /// Temporary buffer for the 2-minute moving average (moving window)
  private var microBuffer: [(timestamp: Date, pressure: Measurement<UnitPressure>)] = []
  
  /// Defines the duration of the micro-window for smoothing wave noise (120 seconds)
  private let microWindowDuration: TimeInterval = 120
  
  /// Tracks the last time data was saved to the store to throttle disk I/O
  private var lastSaveTimestamp: Date = .distantPast
  
  /// Monotonic session identifier to discard stale sensor callbacks after stop/restart
  private var activeSessionID: UInt64 = 0
  
  @ObservationIgnored
  nonisolated(unsafe) private var persistenceTask: Task<Void, Never>?
  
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
    self.dateProvider = dateProvider
    
    observeAlarmToggle()
  }
  
  deinit {
    persistenceTask?.cancel()
  }
  
  private func observeAlarmToggle() {
    // Request permission immediately if the alarm is already ON at launch
    if preferencesService.isBaroAlarmEnabled {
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
    
    sensorState = .calibrating
    microBuffer.removeAll()
    lastSaveTimestamp = .distantPast
    
    Logger.barometer.info("Starting barometric altimeter updates.")
    
    altimeter.startUpdates { [weak self] update in
      guard let self else { return }
      
      switch update {
      case .failure(let error):
        Logger.barometer.error("Altimeter error: \(error.localizedDescription, privacy: .public)")
        Task { @MainActor [weak self] in
          guard let self, self.activeSessionID == sessionID else { return }
          self.sensorState = .degraded
        }
      case .pressure(let rawPressure):
        // Route the background callback back to the MainActor securely
        Task { @MainActor [weak self] in
          guard let self, self.activeSessionID == sessionID else { return }
          self.processRawPressure(rawPressure, sessionID: sessionID)
        }
      }
    }
  }
  
  public func stopUpdates() {
    Logger.barometer.info("Stopping barometric altimeter updates.")
    activeSessionID &+= 1
    persistenceTask?.cancel()
    persistenceTask = nil
    altimeter.stopUpdates()
    sensorState = .idle
    microBuffer.removeAll()
  }
  
  // MARK: - Data Processing
  
  private func processRawPressure(_ rawPressure: Measurement<UnitPressure>, sessionID: UInt64) {
    guard activeSessionID == sessionID else { return }
    let now = dateProvider()
    
    // Convert to hectopascals immediately to establish a single base unit
    let pressureHPa = rawPressure.converted(to: .hectopascals)
    let offsetMeasurement = preferencesService.barometerOffset
    let correctedPressure = pressureHPa + offsetMeasurement
    
    // Upstream validation: discard aberrant sensor glitches outside physical meteorological bounds
    guard correctedPressure >= .minimumPlausiblePressure && correctedPressure <= .maximumPlausiblePressure else {
      Logger.barometer.warning("Ignoring aberrant barometric reading outside plausible range [800, 1100] hPa: \(correctedPressure.description, privacy: .public)")
      return
    }
    
    // Add to micro-buffer
    microBuffer.append((timestamp: now, pressure: correctedPressure))
    
    // Prune data older than 2 minutes to maintain the moving window
    let cutoff = now.addingTimeInterval(-microWindowDuration)
    microBuffer = microBuffer.filter { $0.timestamp >= cutoff }
    
    // Calculate moving average to smooth out wave noise (micro-fluctuations in altitude).
    // Uses simple Double addition to avoid high-frequency Measurement allocations.
    let sum = microBuffer.reduce(0.0) { $0 + $1.pressure.value }
    let averageValue = sum / Double(microBuffer.count)
    let averagePressure = Measurement(value: averageValue, unit: UnitPressure.hectopascals)
    
    // Expose the smoothed value to the UI using a deadband filter to prevent UI fatigue and CPU drain
    let deadbandHPa: Double = 0.05
    
    if let currentHPa = currentPressure?.converted(to: .hectopascals).value {
      if abs(averageValue - currentHPa) >= deadbandHPa {
        currentPressure = averagePressure
      }
    } else {
      currentPressure = averagePressure
    }
    
    if sensorState != .active {
      sensorState = .active
    }
    
    // Write to the persistence layer ONLY once every 2 minutes or on the first recorded point
    if lastSaveTimestamp == .distantPast || now.timeIntervalSince(lastSaveTimestamp) >= microWindowDuration {
      let reading = BarometricReading(timestamp: now, pressure: averagePressure)
      let store = self.historyStore
      
      persistenceTask?.cancel()
      persistenceTask = Task(priority: .medium) { [weak self] in
        await store.add(reading: reading)
        guard !Task.isCancelled, let self else { return }
        await self.updateTrend()
      }
      
      lastSaveTimestamp = now
    }
  }
  
  private func updateTrend() async {
    // 3 hours = 10800 seconds
    let duration3h: TimeInterval = 3 * 3600
    let readings3h = await historyStore.getReadings(for: 3)
    
    // Atomically derive 1-hour readings from the 3-hour snapshot to prevent data races
    let now = dateProvider()
    let cutoff1h = now.addingTimeInterval(-3600)
    let readings1h = readings3h.filter { $0.timestamp >= cutoff1h }
    let duration1h: TimeInterval = 3600
    
    // Update the visual trend on the MainActor
    self.trend3Hours = LinearRegressionCalculator.calculateTrend(from: readings3h, over: duration3h)
    self.trend1Hour = LinearRegressionCalculator.calculateTrend(from: readings1h, over: duration1h)
    
    // Calculate the absolute maximum drops for safety alarms
    self.maxDrop3Hours = PressureDropCalculator.calculateMaxDrop(from: readings3h)
    self.maxDrop1Hour = PressureDropCalculator.calculateMaxDrop(from: readings1h)
    
    self.evaluateAlarms()
    self.lastHistoryUpdate = now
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

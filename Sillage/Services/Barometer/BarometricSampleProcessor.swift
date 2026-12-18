//
//  BarometricSampleProcessor.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import OSLog

/// Event emitted by `BarometricSampleProcessor` to `@MainActor` `BarometricService`
/// only when UI-visible state, sensor health, or persisted trend data actually changes.
enum BarometricProcessorEvent: Sendable {
  case sensorUpdate(
    sessionID: UInt64,
    sensorState: SensorHealth?,
    currentPressure: Measurement<UnitPressure>?
  )
  case trendUpdate(
    sessionID: UInt64,
    snapshot: BarometricTrendSnapshot
  )
}

/// Fixed-overhead circular buffer maintaining a rolling time window of barometric samples
/// with an O(1) sliding sum and periodic exact re-summation to eliminate floating-point drift.
struct BarometricSampleRingBuffer: Sendable {
  private struct Sample: Sendable {
    let timestamp: Date
    let pressureHPa: Double
  }

  private var storage: [Sample?]
  private var head: Int = 0
  private(set) var count: Int = 0
  private var runningSumHPa: Double = 0
  private var lastResumTimestamp: Date = .distantPast

  init(initialCapacity: Int = 128) {
    let capacity = max(16, initialCapacity)
    self.storage = Array(repeating: nil, count: capacity)
  }

  var isEmpty: Bool { count == 0 }

  mutating func removeAll() {
    let capacity = storage.count
    for index in 0..<count {
      storage[(head + index) % capacity] = nil
    }
    head = 0
    count = 0
    runningSumHPa = 0
    lastResumTimestamp = .distantPast
  }

  /// Appends a sample, evicts samples older than `windowDuration`, and re-sums exactly
  /// every `windowDuration` to guarantee zero cumulative IEEE-754 drift over 24/7 operation.
  mutating func append(
    pressureHPa: Double,
    at timestamp: Date,
    windowDuration: TimeInterval
  ) -> Double {
    let cutoff = timestamp.addingTimeInterval(-windowDuration)

    // Guard against rare backwards wall-clock adjustments before appending so front-eviction invariants hold.
    let isOutOfOrder: Bool
    if count > 0, let newest = storage[(head + count - 1) % storage.count] {
      isOutOfOrder = timestamp < newest.timestamp
    } else {
      isOutOfOrder = false
    }

    if count == storage.count {
      grow()
    }

    let tail = (head + count) % storage.count
    storage[tail] = Sample(timestamp: timestamp, pressureHPa: pressureHPa)
    count += 1
    runningSumHPa += pressureHPa

    if isOutOfOrder {
      pruneNonMonotonic(cutoff: cutoff, maxTimestamp: timestamp)
      recomputeExactSum()
      lastResumTimestamp = timestamp
    } else {
      let capacity = storage.count
      while count > 0, let oldest = storage[head], oldest.timestamp < cutoff {
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
        runningSumHPa -= oldest.pressureHPa
      }

      if count == 0 {
        runningSumHPa = 0
      } else if lastResumTimestamp == .distantPast {
        lastResumTimestamp = timestamp
      } else if timestamp.timeIntervalSince(lastResumTimestamp) >= windowDuration {
        // Exact re-summation every 120 s prevents floating-point drift from long-running add/subtract cycles.
        recomputeExactSum()
        lastResumTimestamp = timestamp
      }
    }

    return runningSumHPa / Double(count)
  }

  private mutating func grow() {
    let oldCapacity = storage.count
    let newCapacity = oldCapacity * 2
    var newStorage = Array<Sample?>(repeating: nil, count: newCapacity)
    for index in 0..<count {
      newStorage[index] = storage[(head + index) % oldCapacity]
    }
    storage = newStorage
    head = 0
  }

  private mutating func pruneNonMonotonic(cutoff: Date, maxTimestamp: Date) {
    let capacity = storage.count
    var kept: [Sample] = []
    kept.reserveCapacity(count)
    for index in 0..<count {
      let slot = (head + index) % capacity
      // Discard both expired entries and pre-resync "future" entries beyond `maxTimestamp`
      // so monotonic front-eviction invariants hold on subsequent ticks.
      if let sample = storage[slot], sample.timestamp >= cutoff && sample.timestamp <= maxTimestamp {
        kept.append(sample)
      }
      storage[slot] = nil
    }
    kept.sort { $0.timestamp < $1.timestamp }
    head = 0
    count = kept.count
    for (index, sample) in kept.enumerated() {
      storage[index] = sample
    }
  }

  private mutating func recomputeExactSum() {
    let capacity = storage.count
    var exactSum: Double = 0
    for index in 0..<count {
      if let sample = storage[(head + index) % capacity] {
        exactSum += sample.pressureHPa
      }
    }
    runningSumHPa = exactSum
  }
}

/// Dedicated background actor processing 1 Hz barometric samples off `@MainActor`.
/// Maintains the 120-second smoothing ring buffer, deadband filter, and 2-minute persistence cadence,
/// only waking `@MainActor` when sensor health changes, pressure crosses the deadband, or trends update.
actor BarometricSampleProcessor {
  private static let microWindowDuration: TimeInterval = 120
  private static let deadband = Measurement(value: 0.05, unit: UnitPressure.hectopascals)
  private static let negativeDeadband = Measurement(value: -0.05, unit: UnitPressure.hectopascals)

  private let historyStore: BarometricHistoryStore
  private let dateProvider: @Sendable () -> Date

  private var activeSessionID: UInt64 = 0
  private var sensorState: SensorHealth = .idle
  private var ringBuffer = BarometricSampleRingBuffer(initialCapacity: 128)
  private var lastPublishedPressure: Measurement<UnitPressure>?
  private var lastSaveTimestamp: Date = .distantPast
  private var barometerOffset: Measurement<UnitPressure>
  private var appliedOffsetGeneration: UInt64 = 0

  private var streamTask: Task<Void, Never>?

  init(
    historyStore: BarometricHistoryStore,
    initialOffset: Measurement<UnitPressure>,
    dateProvider: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.historyStore = historyStore
    self.barometerOffset = initialOffset.converted(to: .hectopascals)
    self.dateProvider = dateProvider
  }

  deinit {
    streamTask?.cancel()
  }

  func updateOffset(_ offset: Measurement<UnitPressure>, generation: UInt64) {
    guard generation >= appliedOffsetGeneration else { return }
    appliedOffsetGeneration = generation
    barometerOffset = offset.converted(to: .hectopascals)
  }

  /// Starts consuming sensor updates off `@MainActor` so 1 Hz samples never wake the main thread.
  func startSession(
    sessionID: UInt64,
    stream: AsyncStream<AltimeterUpdate>,
    initialOffset: Measurement<UnitPressure>,
    offsetGeneration: UInt64,
    lastPublishedPressure: Measurement<UnitPressure>?,
    onEvent: @escaping @MainActor @Sendable (BarometricProcessorEvent) -> Void
  ) {
    guard sessionID > activeSessionID else { return }

    streamTask?.cancel()
    activeSessionID = sessionID
    sensorState = .calibrating
    ringBuffer.removeAll()
    lastSaveTimestamp = .distantPast
    self.lastPublishedPressure = lastPublishedPressure?.converted(to: .hectopascals)
    updateOffset(initialOffset, generation: offsetGeneration)

    // With `[weak self]`, the Task body runs nonisolated on the cooperative pool (never @MainActor,
    // even under SWIFT_APPROACHABLE_CONCURRENCY = YES) and hops onto this actor in `handleUpdate`.
    streamTask = Task(priority: .utility) { [weak self] in
      for await update in stream {
        guard !Task.isCancelled, let self else { break }
        await self.handleUpdate(update, sessionID: sessionID, onEvent: onEvent)
      }
    }
  }

  func stopSession(sessionID: UInt64) {
    guard sessionID >= activeSessionID else { return }
    activeSessionID = sessionID
    streamTask?.cancel()
    streamTask = nil
    sensorState = .idle
    ringBuffer.removeAll()
    lastSaveTimestamp = .distantPast
  }

  // MARK: - Sample Processing

  private func handleUpdate(
    _ update: AltimeterUpdate,
    sessionID: UInt64,
    onEvent: @escaping @MainActor @Sendable (BarometricProcessorEvent) -> Void
  ) async {
    guard activeSessionID == sessionID else { return }

    switch update {
    case .failure(let error):
      Logger.barometer.error("Altimeter error: \(error.localizedDescription, privacy: .public)")
      guard sensorState != .degraded else { return }
      sensorState = .degraded
      await onEvent(.sensorUpdate(sessionID: sessionID, sensorState: .degraded, currentPressure: nil))

    case .pressure(let rawPressure):
      await processRawPressure(rawPressure, sessionID: sessionID, onEvent: onEvent)
    }
  }

  private func processRawPressure(
    _ rawPressure: Measurement<UnitPressure>,
    sessionID: UInt64,
    onEvent: @escaping @MainActor @Sendable (BarometricProcessorEvent) -> Void
  ) async {
    let now = dateProvider()

    let pressureHPa = rawPressure.unit == .hectopascals
      ? rawPressure
      : rawPressure.converted(to: .hectopascals)
    let correctedPressure = pressureHPa + barometerOffset

    // Upstream validation: discard aberrant sensor glitches outside physical meteorological bounds.
    guard correctedPressure >= .minimumPlausiblePressure && correctedPressure <= .maximumPlausiblePressure else {
      Logger.barometer.warning(
        "Ignoring aberrant barometric reading outside plausible range [800, 1100] hPa: \(correctedPressure.description, privacy: .public)"
      )
      return
    }

    let averageHPa = ringBuffer.append(
      pressureHPa: correctedPressure.value,
      at: now,
      windowDuration: Self.microWindowDuration
    )
    let averagePressure = Measurement(value: averageHPa, unit: UnitPressure.hectopascals)

    let publishedPressure: Measurement<UnitPressure>?
    if let lastPublished = lastPublishedPressure {
      let delta = averagePressure - lastPublished
      if delta >= Self.deadband || delta <= Self.negativeDeadband {
        lastPublishedPressure = averagePressure
        publishedPressure = averagePressure
      } else {
        publishedPressure = nil
      }
    } else {
      lastPublishedPressure = averagePressure
      publishedPressure = averagePressure
    }

    let newSensorState: SensorHealth?
    if sensorState != .active {
      sensorState = .active
      newSensorState = .active
    } else {
      newSensorState = nil
    }

    // Include `now < lastSaveTimestamp` so a backwards clock adjustment never stalls persistence or weather alarms.
    let shouldPersist = lastSaveTimestamp == .distantPast
      || now.timeIntervalSince(lastSaveTimestamp) >= Self.microWindowDuration
      || now < lastSaveTimestamp

    // Notify @MainActor immediately on sensor state transitions or deadband crossings so UI
    // and health status never wait for SQLite persistence.
    if newSensorState != nil || publishedPressure != nil {
      await onEvent(
        .sensorUpdate(
          sessionID: sessionID,
          sensorState: newSensorState,
          currentPressure: publishedPressure
        )
      )
    }

    guard shouldPersist, activeSessionID == sessionID, !Task.isCancelled else { return }

    lastSaveTimestamp = now
    let reading = BarometricReading(timestamp: now, pressure: averagePressure)
    // Keep insert and trend computation combined under the same `now` anchor; splitting them into
    // separate `add` + `computeRecentTrends` calls would advance the 3h cache coverage past `now`
    // under a live `Date.now` clock and force a full SQLite re-read every 2 minutes.
    let snapshot = await historyStore.recordAndComputeTrends(reading: reading, at: now)

    guard activeSessionID == sessionID, !Task.isCancelled else { return }
    await onEvent(.trendUpdate(sessionID: sessionID, snapshot: snapshot))
  }
}

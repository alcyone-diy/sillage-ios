//
//  BarometricHistoryStore.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import GRDB
import OSLog

/// Computed barometric trends and maximum pressure drops derived off `@MainActor`.
public struct BarometricTrendSnapshot: Sendable, Equatable {
  public let trend1Hour: Measurement<UnitPressure>?
  public let trend3Hours: Measurement<UnitPressure>?
  public let maxDrop1Hour: Measurement<UnitPressure>?
  public let maxDrop3Hours: Measurement<UnitPressure>?
  public let timestamp: Date

  public init(
    trend1Hour: Measurement<UnitPressure>?,
    trend3Hours: Measurement<UnitPressure>?,
    maxDrop1Hour: Measurement<UnitPressure>?,
    maxDrop3Hours: Measurement<UnitPressure>?,
    timestamp: Date
  ) {
    self.trend1Hour = trend1Hour
    self.trend3Hours = trend3Hours
    self.maxDrop1Hour = maxDrop1Hour
    self.maxDrop3Hours = maxDrop3Hours
    self.timestamp = timestamp
  }
}

/// Actor responsible for thread-safe storage and persistence of barometric history in SQLite using GRDB.
/// Maintains a 3-hour rolling in-memory cache (~90 readings) to serve trend calculations without repeated
/// SQLite reads, and throttles 7-day retention pruning to once per hour.
public actor BarometricHistoryStore {
  private static let recentCacheDuration: TimeInterval = 3 * 3600
  private static let oneHourDuration: TimeInterval = 3600
  private static let threeHoursDuration: TimeInterval = 3 * 3600

  private let databaseManager: DatabaseManager
  private let maxHistoryDuration: TimeInterval
  private let retentionPruneInterval: TimeInterval
  private let dateProvider: @Sendable () -> Date

  /// Chronologically sorted sliding 3-hour cache (`nil` when cold or invalidated).
  private var recentReadingsCache: [BarometricReading]?
  /// Earliest Unix timestamp (`timeIntervalSince1970`) guaranteed to be completely loaded in `recentReadingsCache`.
  /// Stored in 1970-epoch seconds to match SQLite `timestamp_unix` bit-for-bit without 1-ULP Date round-trip drift.
  private var recentCacheCoverageStartUnix: Double?
  /// Monotonic counter invalidating in-flight hydration reads or suspended inserts across `await`.
  private var cacheMutationGeneration: UInt64 = 0
  /// Last timestamp when the 7-day SQLite retention `DELETE` ran.
  private var lastRetentionPruneDate: Date = .distantPast

  private var effectiveCacheDuration: TimeInterval {
    min(Self.recentCacheDuration, maxHistoryDuration)
  }

  /// Initializes the store with a GRDB `DatabaseManager` instance.
  /// - Parameters:
  ///   - databaseManager: The database manager coordinating SQLite transactions.
  ///   - maxHistoryDuration: The maximum duration of data to retain (defaults to 7 days / 168 hours).
  ///   - retentionPruneInterval: Minimum interval between SQLite retention `DELETE` sweeps (defaults to 1 hour).
  ///   - dateProvider: Closure providing the current time (defaults to Date.now).
  public init(
    databaseManager: DatabaseManager,
    maxHistoryDuration: TimeInterval = 7 * 24 * 3600,
    retentionPruneInterval: TimeInterval = 3600,
    dateProvider: @escaping @Sendable () -> Date = { Date.now }
  ) {
    self.databaseManager = databaseManager
    self.maxHistoryDuration = maxHistoryDuration
    self.retentionPruneInterval = retentionPruneInterval
    self.dateProvider = dateProvider
  }

  /// Adds a new reading to the database, periodically prunes readings older than `maxHistoryDuration`
  /// (at most once per `retentionPruneInterval`), and updates the 3-hour RAM cache.
  /// - Parameter reading: The new `BarometricReading` to persist.
  public func add(reading: BarometricReading) async {
    await add(reading: reading, now: dateProvider())
  }

  /// Persists a reading and computes 1h/3h trends and max drops off `@MainActor` using the 3-hour RAM cache.
  public func recordAndComputeTrends(
    reading: BarometricReading,
    at referenceDate: Date? = nil
  ) async -> BarometricTrendSnapshot {
    // Anchor both insert cache-pruning and trend lookup to the same timestamp so an advancing
    // wall clock (`Date.now`) between `add` and `computeRecentTrends` never triggers a cache miss.
    let effectiveNow = referenceDate ?? dateProvider()
    await add(reading: reading, now: effectiveNow)
    return await computeRecentTrends(at: effectiveNow)
  }

  private func add(reading: BarometricReading, now: Date) async {
    let maxDuration = maxHistoryDuration
    let shouldPrune = lastRetentionPruneDate == .distantPast
      || now.timeIntervalSince(lastRetentionPruneDate) >= retentionPruneInterval
      || now < lastRetentionPruneDate
    let cutoffUnix = now.addingTimeInterval(-maxDuration).timeIntervalSince1970
    let record = BarometricReadingRecord(domainModel: reading)

    // Bump before suspending so any concurrent cold-cache hydration cannot overwrite this insert,
    // and capture generation so any concurrent clear/delete invalidates the RAM cache on resume.
    cacheMutationGeneration &+= 1
    let generationBeforeWrite = cacheMutationGeneration

    do {
      try await databaseManager.write { db in
        try record.insert(db)
        if shouldPrune {
          // Prune older points at most once per hour instead of scanning the table every 2 minutes.
          try BarometricReadingRecord
            .filter(BarometricReadingRecord.Columns.timestampUnix < cutoffUnix)
            .deleteAll(db)
        }
      }
      if shouldPrune {
        lastRetentionPruneDate = now
      }
      if cacheMutationGeneration != generationBeforeWrite {
        // Another mutation (e.g. clearAll/deleteReadings) ran while suspended on SQLite write;
        // drop the RAM cache rather than risk reinserting a deleted reading.
        invalidateCache()
      } else {
        cacheMutationGeneration &+= 1
        updateRecentCacheAfterInsert(reading, now: now)
      }
    } catch {
      Logger.barometer.error("Failed to persist barometric reading to database: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Computes 1h/3h linear regression trends and maximum pressure drops off `@MainActor`.
  public func computeRecentTrends(at referenceDate: Date? = nil) async -> BarometricTrendSnapshot {
    let now = referenceDate ?? dateProvider()
    let interval3h = DateInterval(start: now.addingTimeInterval(-Self.threeHoursDuration), end: now)

    let readings3h: [BarometricReading]
    do {
      readings3h = try await getReadings(in: interval3h, anchorNow: now)
    } catch {
      Logger.barometer.error("Failed to fetch barometric history for trend calculation: \(error.localizedDescription, privacy: .public)")
      readings3h = []
    }

    let cutoff1hUnix = now.addingTimeInterval(-Self.oneHourDuration).timeIntervalSince1970
    let startIndex1h = lowerBoundIndex(in: readings3h, forUnix: cutoff1hUnix)
    let readings1h = startIndex1h < readings3h.count ? Array(readings3h[startIndex1h...]) : []

    let trend3Hours = LinearRegressionCalculator.calculateTrend(from: readings3h, over: Self.threeHoursDuration)
    let trend1Hour = LinearRegressionCalculator.calculateTrend(from: readings1h, over: Self.oneHourDuration)
    let maxDrop3Hours = PressureDropCalculator.calculateMaxDrop(from: readings3h)
    let maxDrop1Hour = PressureDropCalculator.calculateMaxDrop(from: readings1h)

    return BarometricTrendSnapshot(
      trend1Hour: trend1Hour,
      trend3Hours: trend3Hours,
      maxDrop1Hour: maxDrop1Hour,
      maxDrop3Hours: maxDrop3Hours,
      timestamp: now
    )
  }

  /// Deletes all barometric readings from SQLite and invalidates the 3-hour RAM cache.
  public func clearAll() async throws {
    invalidateCache()
    try await databaseManager.write { db in
      _ = try BarometricReadingRecord.deleteAll(db)
    }
    invalidateCache()
  }

  /// Deletes barometric readings strictly older than `cutoff` and invalidates the 3-hour RAM cache.
  public func deleteReadings(olderThan cutoff: Date) async throws {
    invalidateCache()
    let cutoffUnix = cutoff.timeIntervalSince1970
    try await databaseManager.write { db in
      _ = try BarometricReadingRecord
        .filter(BarometricReadingRecord.Columns.timestampUnix < cutoffUnix)
        .deleteAll(db)
    }
    invalidateCache()
  }

  /// Invalidates the in-memory 3-hour cache so the next recent read re-hydrates from SQLite.
  public func invalidateCache() {
    cacheMutationGeneration &+= 1
    recentReadingsCache = nil
    recentCacheCoverageStartUnix = nil
  }

  /// Retrieves all readings recorded within the specified arbitrary `DateInterval`.
  /// Enables seamless querying for custom intervals (e.g. historical scrolling).
  /// - Parameter interval: The date interval to fetch readings for.
  /// - Returns: An array of `BarometricReading` ordered chronologically.
  public func getReadings(in interval: DateInterval) async throws -> [BarometricReading] {
    try await getReadings(in: interval, anchorNow: dateProvider())
  }

  /// Retrieves all readings recorded within the specified number of past hours.
  /// Convenience helper maintaining backward compatibility for fixed lookback windows (e.g. 1h, 3h, 24h).
  /// - Parameter lastHours: The number of hours to look back.
  /// - Returns: An array of `BarometricReading` matching the timeframe.
  public func getReadings(for lastHours: Int) async -> [BarometricReading] {
    let now = dateProvider()
    let cutoff = now.addingTimeInterval(-Double(lastHours) * 3600)
    let interval = DateInterval(start: cutoff, end: now)

    do {
      return try await getReadings(in: interval, anchorNow: now)
    } catch {
      Logger.barometer.error("Failed to fetch barometric history for last \(lastHours)h: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  // MARK: - Private 3-Hour RAM Cache Helpers

  private func getReadings(in interval: DateInterval, anchorNow: Date) async throws -> [BarometricReading] {
    if let cached = try await loadOrSliceRecentCache(for: interval, anchorNow: anchorNow) {
      return cached
    }

    let startUnix = interval.start.timeIntervalSince1970
    let endUnix = interval.end.timeIntervalSince1970

    return try await databaseManager.reader.read { db in
      let records = try BarometricReadingRecord
        .filter(BarometricReadingRecord.Columns.timestampUnix >= startUnix && BarometricReadingRecord.Columns.timestampUnix <= endUnix)
        .order(BarometricReadingRecord.Columns.timestampUnix.asc)
        .fetchAll(db)
      return records.map { $0.domainModel }
    }
  }

  private func loadOrSliceRecentCache(
    for interval: DateInterval,
    anchorNow: Date
  ) async throws -> [BarometricReading]? {
    let cacheCutoffUnix = anchorNow.addingTimeInterval(-effectiveCacheDuration).timeIntervalSince1970
    let intervalStartUnix = interval.start.timeIntervalSince1970

    // Only serve from the rolling 3h RAM cache when the requested interval sits within it.
    guard intervalStartUnix >= cacheCutoffUnix else {
      return nil
    }

    if var cache = recentReadingsCache, let coverageStartUnix = recentCacheCoverageStartUnix {
      if intervalStartUnix >= coverageStartUnix {
        if cacheCutoffUnix > coverageStartUnix {
          pruneCache(&cache, olderThanUnix: cacheCutoffUnix)
          recentCacheCoverageStartUnix = cacheCutoffUnix
          recentReadingsCache = cache
        }
        return slice(cache, in: interval)
      }
    }

    // Hydrate the full rolling 3h window once from SQLite; subsequent 1h/3h queries hit RAM.
    let generationBeforeRead = cacheMutationGeneration

    let loaded = try await databaseManager.reader.read { db in
      let records = try BarometricReadingRecord
        .filter(BarometricReadingRecord.Columns.timestampUnix >= cacheCutoffUnix)
        .order(BarometricReadingRecord.Columns.timestampUnix.asc)
        .fetchAll(db)
      return records.map { $0.domainModel }
    }

    if cacheMutationGeneration == generationBeforeRead {
      recentReadingsCache = loaded
      recentCacheCoverageStartUnix = cacheCutoffUnix
    }

    return slice(loaded, in: interval)
  }

  private func updateRecentCacheAfterInsert(_ reading: BarometricReading, now: Date) {
    guard var cache = recentReadingsCache, let coverageStartUnix = recentCacheCoverageStartUnix else {
      return
    }

    let cacheCutoffUnix = now.addingTimeInterval(-effectiveCacheDuration).timeIntervalSince1970
    let effectiveCoverageStartUnix = max(coverageStartUnix, cacheCutoffUnix)

    if effectiveCoverageStartUnix > coverageStartUnix {
      pruneCache(&cache, olderThanUnix: effectiveCoverageStartUnix)
      recentCacheCoverageStartUnix = effectiveCoverageStartUnix
    }

    if reading.timestamp.timeIntervalSince1970 >= effectiveCoverageStartUnix {
      insertSorted(reading, into: &cache)
    }

    recentReadingsCache = cache
  }

  /// First index `i` where `readings[i].timestamp.timeIntervalSince1970 >= targetUnix`.
  private func lowerBoundIndex(in readings: [BarometricReading], forUnix targetUnix: Double) -> Int {
    var low = 0
    var high = readings.count
    while low < high {
      let mid = low + (high - low) / 2
      if readings[mid].timestamp.timeIntervalSince1970 < targetUnix {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low
  }

  /// First index `i` where `readings[i].timestamp.timeIntervalSince1970 > targetUnix`.
  private func upperBoundIndex(in readings: [BarometricReading], forUnix targetUnix: Double) -> Int {
    var low = 0
    var high = readings.count
    while low < high {
      let mid = low + (high - low) / 2
      if readings[mid].timestamp.timeIntervalSince1970 <= targetUnix {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low
  }

  private func slice(_ readings: [BarometricReading], in interval: DateInterval) -> [BarometricReading] {
    let startIndex = lowerBoundIndex(in: readings, forUnix: interval.start.timeIntervalSince1970)
    let endIndex = upperBoundIndex(in: readings, forUnix: interval.end.timeIntervalSince1970)
    guard startIndex < endIndex else { return [] }
    return Array(readings[startIndex..<endIndex])
  }

  private func insertSorted(_ reading: BarometricReading, into readings: inout [BarometricReading]) {
    let readingUnix = reading.timestamp.timeIntervalSince1970
    if let last = readings.last, readingUnix >= last.timestamp.timeIntervalSince1970 {
      readings.append(reading)
      return
    }
    let index = upperBoundIndex(in: readings, forUnix: readingUnix)
    readings.insert(reading, at: index)
  }

  private func pruneCache(_ readings: inout [BarometricReading], olderThanUnix cutoffUnix: Double) {
    let firstValidIndex = lowerBoundIndex(in: readings, forUnix: cutoffUnix)
    if firstValidIndex > 0 {
      readings.removeFirst(firstValidIndex)
    }
  }
}

//
//  BarometricHistoryStoreTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-25.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import GRDB
import Synchronization
@testable import Sillage

private final class StoreTestDateBox: Sendable {
  let mutex: Mutex<Date>
  init(_ date: Date) { self.mutex = Mutex(date) }
  var value: Date {
    get { mutex.withLock { $0 } }
    set { mutex.withLock { $0 = newValue } }
  }
}

@MainActor
@Suite("Barometric History Store Tests")
final class BarometricHistoryStoreTests {
  let dbManager: DatabaseManager
  let store: BarometricHistoryStore
  
  init() throws {
    dbManager = try DatabaseManager.inMemory()
    store = BarometricHistoryStore(databaseManager: dbManager)
  }
  
  @Test("Add and retrieve readings over 7 days")
  func testAddAndRetrieveReadingsAcross7Days() async throws {
    let now = Date.now
    
    let reading1h = BarometricReading(
      timestamp: now.addingTimeInterval(-3600),
      pressure: Measurement(value: 1013.25, unit: .hectopascals)
    )
    let reading12h = BarometricReading(
      timestamp: now.addingTimeInterval(-12 * 3600),
      pressure: Measurement(value: 1015.0, unit: .hectopascals)
    )
    let reading6Days = BarometricReading(
      timestamp: now.addingTimeInterval(-6 * 24 * 3600),
      pressure: Measurement(value: 1008.5, unit: .hectopascals)
    )
    
    await store.add(reading: reading6Days)
    await store.add(reading: reading12h)
    await store.add(reading: reading1h)
    
    let all7Days = await store.getReadings(for: 7 * 24)
    #expect(all7Days.count == 3)
    #expect(all7Days[0].pressure.value == 1008.5)
    #expect(all7Days[1].pressure.value == 1015.0)
    #expect(all7Days[2].pressure.value == 1013.25)
    
    let last24h = await store.getReadings(for: 24)
    #expect(last24h.count == 2)
  }
  
  @Test("Automatic pruning retains 7 days and deletes older points")
  func testAutomaticPruningRetains7DaysAndRemovesOlder() async throws {
    let now = Date.now
    
    let reading8DaysAgo = BarometricReading(
      timestamp: now.addingTimeInterval(-8 * 24 * 3600),
      pressure: Measurement(value: 1020.0, unit: .hectopascals)
    )
    let reading6DaysAgo = BarometricReading(
      timestamp: now.addingTimeInterval(-6 * 24 * 3600),
      pressure: Measurement(value: 1012.0, unit: .hectopascals)
    )
    let readingRecent = BarometricReading(
      timestamp: now.addingTimeInterval(-60),
      pressure: Measurement(value: 1014.0, unit: .hectopascals)
    )
    
    // Insert older point directly into SQLite to simulate existing pre-cutoff record
    try await dbManager.write { db in
      let oldRecord = BarometricReadingRecord(domainModel: reading8DaysAgo)
      try oldRecord.insert(db)
    }
    
    // Adding new points triggers automatic pruning of anything older than 7 days
    await store.add(reading: reading6DaysAgo)
    await store.add(reading: readingRecent)
    
    let storedReadings = await store.getReadings(for: 10 * 24)
    #expect(storedReadings.count == 2)
    #expect(!storedReadings.contains(where: { $0.pressure.value == 1020.0 }))
    #expect(storedReadings.contains(where: { $0.pressure.value == 1012.0 }))
    #expect(storedReadings.contains(where: { $0.pressure.value == 1014.0 }))
  }
  
  @Test("Query custom DateInterval")
  func testQueryCustomDateInterval() async throws {
    let now = Date.now
    let t1 = now.addingTimeInterval(-5 * 3600)
    let t2 = now.addingTimeInterval(-3 * 3600)
    let t3 = now.addingTimeInterval(-1 * 3600)
    
    await store.add(reading: BarometricReading(timestamp: t1, pressure: Measurement(value: 1000.0, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: t2, pressure: Measurement(value: 1005.0, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: t3, pressure: Measurement(value: 1010.0, unit: .hectopascals)))
    
    let interval = DateInterval(start: now.addingTimeInterval(-4 * 3600), end: now.addingTimeInterval(-2 * 3600))
    let results = try await store.getReadings(in: interval)
    
    #expect(results.count == 1)
    #expect(results.first?.pressure.value == 1005.0)
  }

  @Test("3-hour RAM cache serves recent reads without SQLite queries and invalidates on clear or delete")
  func testThreeHourRAMCacheAndInvalidation() async throws {
    let nowBox = StoreTestDateBox(Date(timeIntervalSince1970: 1_700_000_000))
    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: { nowBox.value })

    let t0 = nowBox.value
    let r1 = BarometricReading(timestamp: t0.addingTimeInterval(-3600), pressure: Measurement(value: 1014.0, unit: .hectopascals))
    let r2 = BarometricReading(timestamp: t0, pressure: Measurement(value: 1012.0, unit: .hectopascals))

    await localStore.add(reading: r1)
    await localStore.add(reading: r2)

    // First 3h read hydrates the RAM cache
    let hydrated = await localStore.getReadings(for: 3)
    #expect(hydrated.count == 2)

    // Delete all rows directly in SQLite to prove subsequent 3h reads and trend calculations come from RAM cache
    try await localDB.write { db in
      _ = try BarometricReadingRecord.deleteAll(db)
    }

    let cachedReadings = await localStore.getReadings(for: 3)
    #expect(cachedReadings.count == 2)

    let snapshot = await localStore.computeRecentTrends(at: t0)
    let drop1h = try #require(snapshot.maxDrop1Hour?.converted(to: .hectopascals).value)
    #expect(abs(drop1h - (-2.0)) < 1e-6)

    // Explicit invalidation forces re-hydration from SQLite (now empty)
    await localStore.invalidateCache()
    let afterInvalidation = await localStore.getReadings(for: 3)
    #expect(afterInvalidation.isEmpty)

    // Re-populate and verify clearAll() and deleteReadings(olderThan:) both invalidate the cache
    await localStore.add(reading: r1)
    await localStore.add(reading: r2)
    #expect((await localStore.getReadings(for: 3)).count == 2)

    try await localStore.deleteReadings(olderThan: t0.addingTimeInterval(-1800))
    let afterPartialDelete = await localStore.getReadings(for: 3)
    #expect(afterPartialDelete.count == 1)
    #expect(afterPartialDelete.first?.pressure.value == 1012.0)

    try await localStore.clearAll()
    #expect((await localStore.getReadings(for: 3)).isEmpty)
  }

  @Test("7-day retention DELETE is throttled to at most once per hour")
  func testRetentionPruningThrottledToOncePerHour() async throws {
    let nowBox = StoreTestDateBox(Date(timeIntervalSince1970: 1_700_000_000))
    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: { nowBox.value })

    // First add performs initial retention sweep at t0
    await localStore.add(
      reading: BarometricReading(timestamp: nowBox.value, pressure: Measurement(value: 1013.0, unit: .hectopascals))
    )

    // Inject an 8-day-old record directly into SQLite after the initial sweep
    let staleRecord = BarometricReadingRecord(
      domainModel: BarometricReading(
        timestamp: nowBox.value.addingTimeInterval(-8 * 24 * 3600),
        pressure: Measurement(value: 999.0, unit: .hectopascals)
      )
    )
    try await localDB.write { db in
      try staleRecord.insert(db)
    }

    // Add 30 minutes later: within 1-hour throttle window, so retention DELETE must NOT run yet
    nowBox.value = nowBox.value.addingTimeInterval(30 * 60)
    await localStore.add(
      reading: BarometricReading(timestamp: nowBox.value, pressure: Measurement(value: 1012.5, unit: .hectopascals))
    )
    let countBeforeHour = try await localDB.reader.read { db in
      try BarometricReadingRecord.fetchCount(db)
    }
    #expect(countBeforeHour == 3)

    // Add 31 more minutes later (61 min since initial sweep): retention DELETE MUST run now
    nowBox.value = nowBox.value.addingTimeInterval(31 * 60)
    await localStore.add(
      reading: BarometricReading(timestamp: nowBox.value, pressure: Measurement(value: 1012.0, unit: .hectopascals))
    )
    let remainingPressures = try await localDB.reader.read { db in
      try BarometricReadingRecord.fetchAll(db).map(\.pressureHPa)
    }
    #expect(!remainingPressures.contains(999.0))
    #expect(remainingPressures.count == 3)
  }

  @Test("Cold cache slice includes freshly inserted reading even when 1970 round-trip rounds up by 1 ULP")
  func testColdCacheSliceIncludesReadingWithUpward1970RoundTripULP() async throws {
    // Locate a realistic fractional Date whose Date -> timeIntervalSince1970 -> Date round-trip
    // rounds upward by 1 ULP (~120-238 ns), mirroring ~25% of real Date() timestamps.
    var probe = Date(timeIntervalSinceReferenceDate: 800_000_000.1234567)
    var foundUpwardULP = false
    for _ in 0..<100 {
      let roundTripped = Date(timeIntervalSince1970: probe.timeIntervalSince1970)
      if roundTripped > probe {
        foundUpwardULP = true
        break
      }
      probe = Date(timeIntervalSinceReferenceDate: probe.timeIntervalSinceReferenceDate.nextUp)
    }
    try #require(foundUpwardULP)
    let roundedUpDate = probe

    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: { roundedUpDate })

    let earlier = BarometricReading(
      timestamp: roundedUpDate.addingTimeInterval(-1800),
      pressure: Measurement(value: 1016.0, unit: .hectopascals)
    )
    let latest = BarometricReading(
      timestamp: roundedUpDate,
      pressure: Measurement(value: 1012.5, unit: .hectopascals)
    )

    // Add earlier reading, then persist latest + compute trends on a cold cache
    await localStore.add(reading: earlier)
    let snapshot = await localStore.recordAndComputeTrends(reading: latest, at: roundedUpDate)

    let drop1h = try #require(snapshot.maxDrop1Hour?.converted(to: .hectopascals).value)
    #expect(abs(drop1h - (-3.5)) < 1e-6)

    let cached3h = await localStore.getReadings(for: 3)
    #expect(cached3h.count == 2)
  }

  @Test("Concurrent add and clearAll never leave a ghost reading in the 3-hour RAM cache")
  func testConcurrentAddAndClearAllKeepsCacheConsistentWithSQLite() async throws {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: { t0 })

    // Warm the 3h cache before interleaving concurrent add/clear/read tasks
    _ = await localStore.getReadings(for: 3)

    for iteration in 0..<20 {
      let reading = BarometricReading(
        timestamp: t0.addingTimeInterval(-Double(iteration)),
        pressure: Measurement(value: 1013.0 + Double(iteration) * 0.1, unit: .hectopascals)
      )

      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          await localStore.add(reading: reading)
        }
        group.addTask {
          try await localStore.clearAll()
        }
        group.addTask {
          _ = await localStore.getReadings(for: 3)
        }
        try await group.waitForAll()
      }

      // RAM-served 3h view MUST exactly match SQLite ground truth after every interleaved batch.
      let storeReadings = await localStore.getReadings(for: 3)
      let dbReadings = try await localDB.reader.read { db in
        try BarometricReadingRecord
          .order(BarometricReadingRecord.Columns.timestampUnix.asc)
          .fetchAll(db)
          .map(\.domainModel)
      }
      #expect(storeReadings == dbReadings)
    }
  }

  @Test("recordAndComputeTrends hits the 3-hour RAM cache under a strictly advancing wall clock")
  func testRecordAndComputeTrendsHitsRAMCacheUnderAdvancingClock() async throws {
    // Simulate real `Date.now` advancing on every call to `dateProvider()`.
    let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
    let clockBox = StoreTestDateBox(baseTime)
    let advancingDateProvider: @Sendable () -> Date = {
      clockBox.mutex.withLock { current in
        current = current.addingTimeInterval(0.01)
        return current
      }
    }

    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: advancingDateProvider)

    // 1. First recordAndComputeTrends hydrates the 3h RAM cache with an earlier peak reading
    let t0 = baseTime.addingTimeInterval(-1800)
    let r0 = BarometricReading(timestamp: t0, pressure: Measurement(value: 1018.0, unit: .hectopascals))
    _ = await localStore.recordAndComputeTrends(reading: r0, at: baseTime)

    // 2. Delete r0 directly in SQLite (bypassing store) to prove the next recordAndComputeTrends
    //    uses the warm 3h RAM cache rather than re-reading SQLite.
    try await localDB.write { db in
      _ = try BarometricReadingRecord.deleteAll(db)
    }

    // 3. Call recordAndComputeTrends with an explicit T0 captured BEFORE `dateProvider()` advances
    //    (mirroring BarometricSampleProcessor capturing T0 before hopping to BarometricHistoryStore).
    let capturedT0 = baseTime.addingTimeInterval(120)
    clockBox.value = capturedT0.addingTimeInterval(0.05)
    let r1 = BarometricReading(timestamp: capturedT0, pressure: Measurement(value: 1014.0, unit: .hectopascals))
    let snapshot = await localStore.recordAndComputeTrends(reading: r1, at: capturedT0)

    // If a cache miss occurred, r0 (deleted from SQLite) would be gone and maxDrop1Hour would be nil.
    let drop1h = try #require(snapshot.maxDrop1Hour?.converted(to: .hectopascals).value)
    #expect(abs(drop1h - (-4.0)) < 1e-6)

    // 4. Also verify the default `at: nil` path under a live advancing clock hits the RAM cache
    //    (r0 is still absent from SQLite, so peak 1018.0 hPa can only come from RAM).
    let nextTime = capturedT0.addingTimeInterval(120)
    clockBox.value = nextTime
    let r2 = BarometricReading(timestamp: nextTime, pressure: Measurement(value: 1013.0, unit: .hectopascals))
    let defaultAnchorSnapshot = await localStore.recordAndComputeTrends(reading: r2)

    let drop1hDefaultAnchor = try #require(defaultAnchorSnapshot.maxDrop1Hour?.converted(to: .hectopascals).value)
    #expect(abs(drop1hDefaultAnchor - (-5.0)) < 1e-6)
  }
}

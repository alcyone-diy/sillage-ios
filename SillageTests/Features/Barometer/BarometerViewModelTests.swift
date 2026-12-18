//
//  BarometerViewModelTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-25.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import Synchronization
import Clocks
@testable import Sillage

@MainActor
@Suite("Barometer View Model Tests", .serialized)
final class BarometerViewModelTests {
  final class TestDateBox: Sendable {
    let mutex: Mutex<Date>
    init(initialDate: Date) {
      self.mutex = Mutex(initialDate)
    }
  }
  
  let isolatedDefaults: IsolatedUserDefaults
  let dbManager: DatabaseManager
  let store: BarometricHistoryStore
  let preferencesService: PreferencesService
  let notificationService: LocalNotificationService
  let permissionService: PermissionService
  let positioningService: CoreLocationPositioningService
  let barometricService: BarometricService
  let testClock: TestClock<Duration>
  let simulatedNow: TestDateBox
  let viewModel: BarometerViewModel
  
  init() throws {
    let clock = TestClock()
    let nowBox = TestDateBox(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
    self.testClock = clock
    self.simulatedNow = nowBox
    let dateProvider: @Sendable () -> Date = { nowBox.mutex.withLock { $0 } }
    
    let isolated = IsolatedUserDefaults(prefix: "BarometerViewModelTests")
    self.isolatedDefaults = isolated
    
    dbManager = try DatabaseManager.inMemory()
    store = BarometricHistoryStore(databaseManager: dbManager, dateProvider: dateProvider)
    let prefs = PreferencesService(defaults: isolated.defaults)
    prefs.clearAll()
    preferencesService = prefs
    notificationService = LocalNotificationService()
    positioningService = CoreLocationPositioningService(initialAccuracyMode: .best)
    permissionService = PermissionService(
      positioningService: positioningService,
      notificationService: notificationService
    )
    barometricService = BarometricService(
      historyStore: store,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      altimeter: MockAltimeterProvider(),
      dateProvider: dateProvider
    )
    self.viewModel = BarometerViewModel(
      service: barometricService,
      preferencesService: preferencesService,
      clock: clock,
      dateProvider: dateProvider
    )
  }
  
  @Test("Debounced refresh cancels preceding rapid requests")
  func testDebouncedRefreshCancelsPrecedingRequests() async throws {
    let now = simulatedNow.mutex.withLock { $0 }
    
    // Add readings at -1h and -5h
    let r1 = BarometricReading(timestamp: now.addingTimeInterval(-3600), pressure: Measurement(value: 1010.0, unit: .hectopascals))
    let r2 = BarometricReading(timestamp: now.addingTimeInterval(-5 * 3600), pressure: Measurement(value: 1015.0, unit: .hectopascals))
    
    await store.add(reading: r2)
    await store.add(reading: r1)
    
    // Trigger rapid debounced calls
    let intervalOld = DateInterval(start: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(-4 * 3600))
    let intervalRecent = DateInterval(start: now.addingTimeInterval(-2 * 3600), end: now)
    
    viewModel.refreshHistoryDebounced(in: intervalOld)
    viewModel.refreshHistoryDebounced(in: intervalRecent)
    
    // Virtual advance through test clock to trigger debounce timer deterministically
    await testClock.advance(by: .milliseconds(150))
    
    // Deterministically await completion of the active fetch task
    await viewModel.waitUntilIdle()
    
    // Only the second request (intervalRecent with r1) should have been loaded
    #expect(viewModel.history24h.count == 1)
    #expect(viewModel.history24h.first?.pressure.value == 1010.0)
  }
  
  @Test("Latest timestamp remains anchored to current time when querying past history")
  func testLatestTimestampRemainsAnchoredToPresentWhenLoadingPastHistory() async throws {
    let now = simulatedNow.mutex.withLock { $0 }
    let anchorBeforeQuery = viewModel.latestTimestamp
    
    // Add readings 4 days in the past
    let pastDate = now.addingTimeInterval(-4 * 24 * 3600)
    let pastReading = BarometricReading(timestamp: pastDate, pressure: Measurement(value: 1013.25, unit: .hectopascals))
    await store.add(reading: pastReading)
    
    // Query historical window from 5 days ago to 3 days ago
    let pastInterval = DateInterval(
      start: now.addingTimeInterval(-5 * 24 * 3600),
      end: now.addingTimeInterval(-3 * 24 * 3600)
    )
    await viewModel.refreshHistory(in: pastInterval)
    
    // The chart data should be populated with the past reading
    #expect(viewModel.chartData.count == 1)
    if let firstTimestamp = viewModel.chartData.first?.reading.timestamp {
      #expect(abs(firstTimestamp.timeIntervalSince(pastDate)) < 0.01)
    }
    
    // Crucially, latestTimestamp MUST NOT be shifted to the past date
    #expect(viewModel.latestTimestamp == anchorBeforeQuery)
  }
  
  @Test("Update latest timestamp refreshes anchor to current time")
  func testUpdateLatestTimestampRefreshesAnchor() async throws {
    let before = simulatedNow.mutex.withLock { $0 }
    #expect(viewModel.latestTimestamp == before)
    
    let advancedDate = before.addingTimeInterval(3600)
    simulatedNow.mutex.withLock { $0 = advancedDate }
    viewModel.updateLatestTimestamp()
    
    #expect(viewModel.latestTimestamp == advancedDate)
  }
  
  @Test("Chart domain respects minimum 5 hPa span and centers appropriately")
  func testChartDomainMinimumSpan() async throws {
    let now = simulatedNow.mutex.withLock { $0 }
    
    // Add two readings close to each other (1012.0 and 1013.0 hPa -> range 1.0 hPa < 5.0 hPa)
    let r1 = BarometricReading(timestamp: now.addingTimeInterval(-3600), pressure: Measurement(value: 1012.0, unit: .hectopascals))
    let r2 = BarometricReading(timestamp: now.addingTimeInterval(-1800), pressure: Measurement(value: 1013.0, unit: .hectopascals))
    
    await store.add(reading: r1)
    await store.add(reading: r2)
    await viewModel.refreshHistory(lastHours: 24)
    
    let domain = viewModel.chartDomain
    // Center is 1012.5, min should be 1010.0, max should be 1015.0
    #expect(abs(domain.lowerBound - 1010.0) < 0.001)
    #expect(abs(domain.upperBound - 1015.0) < 0.001)
  }
  
  @Test("Chart domain expands monotonically during scrolling (upper bound never decreases, lower bound never increases)")
  func testChartDomainExpandsMonotonicallyDuringScrolling() async throws {
    let now = simulatedNow.mutex.withLock { $0 }
    let localDB = try DatabaseManager.inMemory()
    let localStore = BarometricHistoryStore(databaseManager: localDB, dateProvider: { now })
    let localService = BarometricService(
      historyStore: localStore,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      altimeter: MockAltimeterProvider(),
      dateProvider: { now }
    )
    let localVM = BarometerViewModel(
      service: localService,
      preferencesService: preferencesService,
      clock: testClock,
      dateProvider: { now }
    )
    
    // Slice 1: Initial Today readings (1010 to 1014 hPa -> domain [1009.5, 1014.5])
    let rToday1 = BarometricReading(timestamp: now.addingTimeInterval(-3600), pressure: Measurement(value: 1010.0, unit: .hectopascals))
    let rToday2 = BarometricReading(timestamp: now.addingTimeInterval(-1800), pressure: Measurement(value: 1014.0, unit: .hectopascals))
    await localStore.add(reading: rToday1)
    await localStore.add(reading: rToday2)
    
    let intervalToday = DateInterval(start: now.addingTimeInterval(-24 * 3600), end: now)
    await localVM.refreshHistory(in: intervalToday)
    
    let domain1 = localVM.chartDomain
    #expect(abs(domain1.lowerBound - 1009.5) < 0.001)
    #expect(abs(domain1.upperBound - 1014.5) < 0.001)
    
    // Slice 2: Scroll to Low-pressure depression window at D-3 (995 to 1005 hPa -> slice domain [994.0, 1006.0])
    let d3Date = now.addingTimeInterval(-3 * 24 * 3600)
    let rD3Low = BarometricReading(timestamp: d3Date.addingTimeInterval(-3600), pressure: Measurement(value: 995.0, unit: .hectopascals))
    let rD3High = BarometricReading(timestamp: d3Date, pressure: Measurement(value: 1005.0, unit: .hectopascals))
    await localStore.add(reading: rD3Low)
    await localStore.add(reading: rD3High)
    
    let intervalD3 = DateInterval(start: d3Date.addingTimeInterval(-24 * 3600), end: d3Date)
    await localVM.refreshHistory(in: intervalD3)
    
    let domain2 = localVM.chartDomain
    // Lower bound decreased (expanded), upper bound must not decrease (stays 1014.5)
    #expect(abs(domain2.lowerBound - 994.0) < 0.001)
    #expect(abs(domain2.upperBound - 1014.5) < 0.001)
    
    // Slice 3: Scroll to High-pressure anticyclone window at D-1 (1020 to 1030 hPa -> slice domain [1019.0, 1031.0])
    let d1Date = now.addingTimeInterval(-24 * 3600)
    let rD1Low = BarometricReading(timestamp: d1Date.addingTimeInterval(-3600), pressure: Measurement(value: 1020.0, unit: .hectopascals))
    let rD1High = BarometricReading(timestamp: d1Date.addingTimeInterval(-60), pressure: Measurement(value: 1030.0, unit: .hectopascals))
    await localStore.add(reading: rD1Low)
    await localStore.add(reading: rD1High)
    
    let intervalD1 = DateInterval(start: d1Date.addingTimeInterval(-24 * 3600), end: d1Date)
    await localVM.refreshHistory(in: intervalD1)
    
    let domain3 = localVM.chartDomain
    // Lower bound must not increase (stays 994.0), upper bound increased (expanded to 1031.0)
    #expect(abs(domain3.lowerBound - 994.0) < 0.001)
    #expect(abs(domain3.upperBound - 1031.0) < 0.001)
    
    // Slice 4: Scroll back to Today (1010 to 1014 hPa)
    await localVM.refreshHistory(in: intervalToday)
    let domain4 = localVM.chartDomain
    // Domain envelope remains expanded to the maximum envelope discovered
    #expect(abs(domain4.lowerBound - 994.0) < 0.001)
    #expect(abs(domain4.upperBound - 1031.0) < 0.001)
  }

  @Test("ChartDataPoint uses deterministic unique IDs across refreshes and duplicate timestamps")
  func testChartDataPointDeterministicIDsAndPrecomputedPressure() async throws {
    let now = simulatedNow.mutex.withLock { $0 }
    let t1 = now.addingTimeInterval(-3600)
    let t2 = now.addingTimeInterval(-1800)

    await store.add(reading: BarometricReading(timestamp: t1, pressure: Measurement(value: 1012.4, unit: .hectopascals)))
    // Duplicate timestamp at t1 must still get a distinct deterministic ID.
    await store.add(reading: BarometricReading(timestamp: t1, pressure: Measurement(value: 1012.6, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: t2, pressure: Measurement(value: 1015.2, unit: .hectopascals)))

    await viewModel.refreshFullHistory()
    let firstPass = viewModel.chartData
    #expect(firstPass.count == 3)
    #expect(Set(firstPass.map(\.id)).count == 3)
    #expect(firstPass[0].id == BarometerViewModel.ChartDataPoint.PointID(timestamp: firstPass[0].reading.timestamp, duplicateIndex: 0))
    #expect(firstPass[1].id == BarometerViewModel.ChartDataPoint.PointID(timestamp: firstPass[1].reading.timestamp, duplicateIndex: 1))
    #expect(abs(firstPass[0].pressureHPa - 1012.4) < 0.001)
    #expect(abs(firstPass[2].pressureHPa - 1015.2) < 0.001)

    // Refreshing again preserves the exact same deterministic IDs so Swift Charts does not recreate marks.
    await viewModel.refreshFullHistory()
    #expect(viewModel.chartData.map(\.id) == firstPass.map(\.id))
  }

  @Test("updateVisibleWindow uses binary search and skips redundant domain writes when envelope does not expand")
  func testUpdateVisibleWindowBinarySearchAndNoOpGuard() async throws {
    let now = simulatedNow.mutex.withLock { $0 }

    // Recent 24h: 1010–1014 hPa -> initial domain [1009.5, 1014.5]
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-3600), pressure: Measurement(value: 1010.0, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-1800), pressure: Measurement(value: 1014.0, unit: .hectopascals)))
    // 2 days ago: 1011–1013 hPa (inside initial envelope)
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-2 * 24 * 3600 + 3600), pressure: Measurement(value: 1011.0, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-2 * 24 * 3600 + 7200), pressure: Measurement(value: 1013.0, unit: .hectopascals)))
    // 4 days ago: 990–992 hPa (expands lower bound)
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-4 * 24 * 3600 + 3600), pressure: Measurement(value: 990.0, unit: .hectopascals)))
    await store.add(reading: BarometricReading(timestamp: now.addingTimeInterval(-4 * 24 * 3600 + 7200), pressure: Measurement(value: 992.0, unit: .hectopascals)))

    await viewModel.refreshFullHistory()
    let initialDomain = viewModel.chartDomain
    #expect(abs(initialDomain.lowerBound - 1009.5) < 0.001)
    #expect(abs(initialDomain.upperBound - 1014.5) < 0.001)

    // Scrolling over 2 days ago stays inside [1009.5, 1014.5] and must NOT notify chartDomain observers.
    let invalidatedOnNoOp = Mutex(false)
    withObservationTracking {
      _ = viewModel.chartDomain
    } onChange: {
      invalidatedOnNoOp.withLock { $0 = true }
    }
    viewModel.updateVisibleWindow(start: now.addingTimeInterval(-2 * 24 * 3600), duration: 24 * 3600)
    #expect(!invalidatedOnNoOp.withLock { $0 })
    #expect(viewModel.chartDomain == initialDomain)

    // Scrolling over 4 days ago expands the lower bound and MUST notify chartDomain observers.
    let invalidatedOnExpand = Mutex(false)
    withObservationTracking {
      _ = viewModel.chartDomain
    } onChange: {
      invalidatedOnExpand.withLock { $0 = true }
    }
    viewModel.updateVisibleWindow(start: now.addingTimeInterval(-4 * 24 * 3600), duration: 24 * 3600)
    #expect(invalidatedOnExpand.withLock { $0 })
    #expect(viewModel.chartDomain.lowerBound < 990.0)
    #expect(abs(viewModel.chartDomain.upperBound - 1014.5) < 0.001)
  }
}


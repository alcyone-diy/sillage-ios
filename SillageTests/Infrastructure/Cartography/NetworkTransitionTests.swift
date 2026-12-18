//
//  NetworkTransitionTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-07-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@MainActor
private final class MockReconnectNetworkMonitor: NetworkMonitorServiceProtocol {
  var isConnected: Bool
  private(set) var isSubscribed = false
  private var continuation: AsyncStream<Bool>.Continuation?

  init(initialConnected: Bool) {
    self.isConnected = initialConnected
  }

  func connectionStream() -> AsyncStream<Bool> {
    AsyncStream { [weak self] continuation in
      guard let self else {
        continuation.finish()
        return
      }
      self.continuation = continuation
      self.isSubscribed = true
      continuation.yield(self.isConnected)
    }
  }

  func emit(_ connected: Bool) {
    isConnected = connected
    continuation?.yield(connected)
  }

  func finish() {
    continuation?.finish()
  }
}

@MainActor
@Suite("Network Transition Tests")
struct NetworkTransitionTests {

  @Test("Initial online snapshot does not trigger a reconnect reload")
  func testInitialOnlineDoesNotTriggerReload() async {
    let monitor = MockReconnectNetworkMonitor(initialConnected: true)
    var reloadCount = 0

    let task = MapLibreView.observeReconnects(from: monitor) {
      reloadCount += 1
    }
    defer { task.cancel() }

    #expect(monitor.isSubscribed)
    monitor.finish()
    await task.value

    #expect(reloadCount == 0)
  }

  @Test("Online -> offline -> online transition triggers exactly one reconnect reload")
  func testOfflineToOnlineTransitionTriggersReload() async {
    let monitor = MockReconnectNetworkMonitor(initialConnected: true)
    var reloadCount = 0

    let task = MapLibreView.observeReconnects(from: monitor) {
      reloadCount += 1
    }
    defer { task.cancel() }

    #expect(monitor.isSubscribed)
    monitor.emit(false)
    monitor.emit(true)
    monitor.emit(true)
    monitor.finish()
    await task.value

    #expect(reloadCount == 1)
  }

  @Test("Starting offline then coming online triggers a reconnect reload")
  func testStartingOfflineThenConnectingTriggersReload() async {
    let monitor = MockReconnectNetworkMonitor(initialConnected: false)
    var reloadCount = 0

    let task = MapLibreView.observeReconnects(from: monitor) {
      reloadCount += 1
    }
    defer { task.cancel() }

    #expect(monitor.isSubscribed)
    monitor.emit(true)
    monitor.finish()
    await task.value

    #expect(reloadCount == 1)
  }

  @Test("Multiple offline/online cycles trigger one reconnect reload per reconnection")
  func testMultipleOfflineOnlineCyclesTriggerMultipleReloads() async {
    let monitor = MockReconnectNetworkMonitor(initialConnected: true)
    var reloadCount = 0

    let task = MapLibreView.observeReconnects(from: monitor) {
      reloadCount += 1
    }
    defer { task.cancel() }

    #expect(monitor.isSubscribed)
    monitor.emit(false)
    monitor.emit(true)
    monitor.emit(false)
    monitor.emit(true)
    monitor.finish()
    await task.value

    #expect(reloadCount == 2)
  }

  @Test("Reconnect skips MapLibre reload for local MBTiles when OpenSeaMap overlay is disabled")
  func testShouldReloadStyleOnReconnect_skipsLocalMBTilesWithoutOverlay() {
    let localURL = URL(fileURLWithPath: "/tmp/coastal-chart.mbtiles")
    #expect(
      MapLibreView.shouldReloadStyleOnReconnect(
        chartSource: .localMBTiles(url: localURL),
        isOpenSeaMapOverlayEnabled: false
      ) == false
    )
  }

  @Test("Reconnect reloads MapLibre for local MBTiles when OpenSeaMap overlay is enabled")
  func testShouldReloadStyleOnReconnect_reloadsLocalMBTilesWithOverlay() {
    let localURL = URL(fileURLWithPath: "/tmp/coastal-chart.mbtiles")
    #expect(
      MapLibreView.shouldReloadStyleOnReconnect(
        chartSource: .localMBTiles(url: localURL),
        isOpenSeaMapOverlayEnabled: true
      ) == true
    )
  }

  @Test("Reconnect reloads MapLibre for remote chart sources and nil source")
  func testShouldReloadStyleOnReconnect_reloadsRemoteAndNilSources() {
    #expect(
      MapLibreView.shouldReloadStyleOnReconnect(
        chartSource: .remoteGeoGarage(clientID: "client", layerID: "shom"),
        isOpenSeaMapOverlayEnabled: false
      ) == true
    )
    #expect(
      MapLibreView.shouldReloadStyleOnReconnect(
        chartSource: .openSeaMap,
        isOpenSeaMapOverlayEnabled: false
      ) == true
    )
    #expect(
      MapLibreView.shouldReloadStyleOnReconnect(
        chartSource: nil,
        isOpenSeaMapOverlayEnabled: false
      ) == true
    )
  }
}

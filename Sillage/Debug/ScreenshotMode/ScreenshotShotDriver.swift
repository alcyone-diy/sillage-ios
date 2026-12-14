//
//  ScreenshotShotDriver.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation
import CoreLocation
import OSLog
import SwiftUI

/// Applies the exact UI state required by a `ScreenshotShotRequest` once `ContentView` mounts,
/// then signals readiness to an external capture script via `readyFilePath`.
@MainActor
enum ScreenshotShotDriver {

  static func apply(
    request: ScreenshotShotRequest,
    chartViewModel: ChartViewModel,
    chartCatalogService: ChartCatalogService,
    panelManagerViewModel: PanelManagerViewModel,
    routeService: RouteService,
    offlineSelectionViewModel: OfflineSelectionViewModel,
    savedTrackDisplayViewModel: SavedTrackDisplayViewModel,
    barometerViewModel: BarometerViewModel
  ) async {
    let shot = request.shot
    let camera = shot.camera

    Logger.system.notice("📸 Applying screenshot shot '\(request.shotID, privacy: .public)' (\(shot.type.rawValue, privacy: .public)) for \(request.config.locale, privacy: .public).")

    // Give MapLibre time to mount and attach its `cameraMoveStream` subscriber.
    try? await Task.sleep(for: .milliseconds(450))
    guard !Task.isCancelled else { return }

    switch shot.type {
    case .navigation:
      // Active Go To (with locked `originCoordinate`) is cold-hydrated from SQLite before startup,
      // avoiding `.fitBounds` camera animations and guaranteeing deterministic non-zero XTE immediately.
      if savedTrackDisplayViewModel.displayedTrackSessionID != request.config.track.id {
        do {
          try await savedTrackDisplayViewModel.loadAndDisplaySavedTrack(sessionID: request.config.track.id)
        } catch {
          Logger.system.error("📸 Failed to load wake track '\(request.config.track.id, privacy: .public)': \(error.localizedDescription, privacy: .public)")
        }
      }
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)

    case .anchor:
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)
      panelManagerViewModel.openAnchorAlarmPanel()
      try? await Task.sleep(for: .milliseconds(550))
      guard !Task.isCancelled else { return }
      if let anchorCoord = shot.anchor?.clCoordinate {
        // Place the anchor and swing circle centered cleanly in the upper chart half above the `.medium` sheet.
        chartViewModel.positionCoordinateAtScreenFraction(anchorCoord, yFraction: 0.28)
      }

    case .routeBuilder:
      let targetAim = shot.aimAt?.clCoordinate ?? camera.clCoordinate
      chartViewModel.centerCamera(on: targetAim, zoom: camera.zoom)
      chartViewModel.updateCenterCoordinateImmediately(targetAim)
      chartViewModel.routeBuilderViewModel.start(
        routeService: routeService,
        onCancel: {},
        onSaved: { _ in }
      )
      for point in shot.points ?? [] {
        chartViewModel.routeBuilderViewModel.addPoint(at: point.clCoordinate)
      }
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      chartViewModel.centerCamera(on: targetAim, zoom: camera.zoom)
      chartViewModel.updateCenterCoordinateImmediately(targetAim)

    case .barometer:
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)
      barometerViewModel.startUpdates()
      await barometerViewModel.refreshFullHistory()
      guard !Task.isCancelled else { return }
      panelManagerViewModel.commandPath = [.baroAlarm]
      panelManagerViewModel.openPanel(.command)

    case .measure:
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      if let pinA = shot.pinA?.clCoordinate, let pinB = shot.pinB?.clCoordinate {
        chartViewModel.measureToolViewModel.start(at: pinA, initialEnd: pinB)
      }

    case .offline:
      offlineSelectionViewModel.selectedLayerID = chartCatalogService.currentGeoGarageLayerID ?? ""
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      offlineSelectionViewModel.startNewSelection(initialBounds: shot.bounds?.geographicBounds)
      // Wait past `OfflineSelectionViewModel`'s 300 ms area calculation debounce so the card shows NM² instead of loading text.
      try? await Task.sleep(for: .milliseconds(550))

    case .pointInfo:
      let targetCoord = shot.target?.clCoordinate ?? camera.clCoordinate
      chartViewModel.centerCamera(on: camera.clCoordinate, zoom: camera.zoom)
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      chartViewModel.calloutViewModel.debugPreferredPointInfoDetent = .large
      chartViewModel.calloutViewModel.beginAiming(at: targetCoord, needsCentering: false)
      chartViewModel.calloutViewModel.presentPointInfo()
      // Wait for WMM-2025 magnetic declination and solar ephemeris calculations to finish.
      for _ in 0..<25 {
        if chartViewModel.calloutViewModel.magneticDeclination != nil,
           chartViewModel.calloutViewModel.sunEphemeris != nil {
          break
        }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }

    guard !Task.isCancelled else { return }

    // Wait for SwiftUI sheet animations, remote tile downloads, and MapLibre final frame rendering.
    await waitForChartTilesRendered(chartViewModel: chartViewModel, shotID: request.shotID)
    guard !Task.isCancelled else { return }

    if let readyPath = request.readyFilePath {
      do {
        try "ready\n".write(toFile: readyPath, atomically: true, encoding: .utf8)
      } catch {
        Logger.system.error("📸 Failed to write screenshot ready signal to \(readyPath, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
    Logger.system.notice("📸 Screenshot shot '\(request.shotID, privacy: .public)' ready.")
  }

  /// Waits until MapLibre reports a fully rendered frame with the base raster mounted and zero
  /// in-flight GeoGarage tile requests continuously for 500 ms (capped at 18 s).
  private static func waitForChartTilesRendered(
    chartViewModel: ChartViewModel,
    shotID: String
  ) async {
    // Allow camera moves and sheet presentations to kick off any new tile requests before polling.
    try? await Task.sleep(for: .milliseconds(400))
    guard !Task.isCancelled else { return }

    let clock = ContinuousClock()
    let start = clock.now
    let timeout: Duration = .seconds(18)
    let requiredStableWindow: Duration = .milliseconds(500)
    var stableSince: ContinuousClock.Instant? = nil

    while !Task.isCancelled {
      let now = clock.now
      let isRendered = chartViewModel.debugIsMapFullyRendered
      let inFlight = TileProxyURLProtocol.debugInFlightRequestCount

      if isRendered && inFlight == 0 {
        if let since = stableSince {
          if (now - since) >= requiredStableWindow {
            let elapsed = now - start
            let elapsedMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            Logger.chart.notice("📸 All chart tiles loaded and rendered for '\(shotID, privacy: .public)' (\(elapsedMs, privacy: .public) ms).")
            return
          }
        } else {
          stableSince = now
        }
      } else {
        stableSince = nil
      }

      if (now - start) >= timeout {
        Logger.chart.warning("📸 Timed out waiting for chart tiles on '\(shotID, privacy: .public)' (fullyRendered=\(isRendered, privacy: .public), inFlight=\(inFlight, privacy: .public)).")
        return
      }

      try? await Task.sleep(for: .milliseconds(100))
    }
  }
}
#endif

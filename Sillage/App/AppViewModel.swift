//
//  AppViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog
import CoreLocation

public struct CoordinateWrapper: Identifiable, Hashable, Equatable {
  public let id: UUID
  public let coordinate: CLLocationCoordinate2D
  public let defaultName: String?
  
  public init(id: UUID = UUID(), coordinate: CLLocationCoordinate2D, defaultName: String?) {
    self.id = id
    self.coordinate = coordinate
    self.defaultName = defaultName
  }
}


@Observable
@MainActor
final class AppViewModel {
  private var preferencesService: PreferencesServiceProtocol
  private let chartImportService: ChartImportService
  private let anchorService: AnchorService?

  var importError: ChartImportError?
  var showImportError: Bool = false
  
  var waypointDraft: CoordinateWrapper?

  /// Owns the waypoint editor across sheet/panel transitions and map position adjustment.
  /// Why here: the chart only needs the decoupled `WaypointEditPreview` published on `WaypointService`,
  /// so chart ViewModels must never hold a reference to another ViewModel.
  var activeWaypointDetailViewModel: WaypointDetailViewModel? {
    didSet {
      guard oldValue !== activeWaypointDetailViewModel else { return }
      oldValue?.endEditPreview()
    }
  }

  var pendingNotificationIntent: NotificationIntent?

  var isGloveModeEnabled: Bool {
    didSet {
      preferencesService.gloveModeEnabled = isGloveModeEnabled
    }
  }

  var marineUIStyle: MarineUIStyle {
    return isGloveModeEnabled ? .gloveMode : .standard
  }

  var marineTheme: MarineTheme {
    return isGloveModeEnabled ? .gloveMode : .standard
  }

  init(
    preferencesService: PreferencesServiceProtocol,
    chartImportService: ChartImportService? = nil,
    anchorService: AnchorService? = nil
  ) {
    self.preferencesService = preferencesService
    self.chartImportService = chartImportService ?? ChartImportService()
    self.anchorService = anchorService
    self.isGloveModeEnabled = preferencesService.gloveModeEnabled
  }

  /// Prepares and owns a fresh `WaypointDetailViewModel` for a new waypoint draft session.
  /// Owned here so the draft survives map position adjustment without duplicating state in a lazy SwiftUI container.
  @discardableResult
  func prepareWaypointDraftViewModel(
    for item: CoordinateWrapper,
    waypointService: WaypointService
  ) -> WaypointDetailViewModel {
    let newVM = WaypointDetailViewModel(
      waypointService: waypointService,
      defaultName: item.defaultName,
      initialCoordinate: item.coordinate
    )
    activeWaypointDetailViewModel = newVM
    return newVM
  }

  func handleIncomingURL(_ url: URL) {
    Task { [weak self] in
      await self?.processIncomingURL(url)
    }
  }

  func processIncomingURL(_ url: URL) async {
    // OAuth callback (HTTPS / Associated Domains): ASWebAuthenticationSession intercepts it itself.
    // If it still lands here (link opened by hand), it is not a chart to import: no import error.
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    if components?.scheme?.lowercased() == "https",
       components?.host == AppConstants.GeoGarage.oauthCallbackHost,
       components?.path == AppConstants.GeoGarage.oauthCallbackPath {
      Logger.network.info("Ignoring OAuth callback URL delivered outside the authentication session.")
      return
    }
    do {
      try await chartImportService.handleIncomingURL(url)
    } catch let error as ChartImportError {
      self.importError = error
      self.showImportError = true
    } catch {
      self.importError = .moveFailed(error)
      self.showImportError = true
    }
  }

  private var deferredIntent: NotificationIntent?
  var isReady: Bool = false

  @MainActor
  func handleNotification(identifier: String) {
    guard let intent = NotificationIntent(rawValue: identifier) else { return }
    // CRITICAL MARINE SAFETY: Lock-screen / background silence actions must cut the anchor siren
    // immediately as soon as services are ready, even when no UI scene has mounted (`isReady == false`).
    if intent == .anchorActionSilence {
      executeIntent(intent)
      return
    }
    if isReady {
      executeIntent(intent)
    } else {
      deferredIntent = intent
    }
  }

  @MainActor
  func processDeferredIntent() {
    if let intent = deferredIntent {
      executeIntent(intent)
      deferredIntent = nil
    }
  }
  
  @MainActor
  private func executeIntent(_ intent: NotificationIntent) {
    if intent == .anchorActionSilence {
      Logger.anchor.info("⚓️ Silence action handled by AppViewModel.")
      anchorService?.silenceAlarm()
      return
    }
    self.pendingNotificationIntent = intent
  }

}

//
//  DebugViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation
import UIKit
import Observation
import OSLog

@Observable
@MainActor
final class DebugViewModel {
  private let keychainManager: any KeychainManaging

  init(keychainManager: any KeychainManaging) {
    self.keychainManager = keychainManager
  }
  
  func invalidateGeoGarageToken() async {
    do {
      try await keychainManager.save(token: "invalid_debug_token", for: GeoGarageKeychainKeys.accessToken)
      // An invalid access token is refreshed silently: simulating an expired session also requires
      // corrupting the refresh token.
      try await keychainManager.save(token: "invalid_debug_refresh_token", for: GeoGarageKeychainKeys.refreshToken)
    } catch {
      Logger.system.error("Failed to corrupt GeoGarage debug tokens in Keychain: \(error.localizedDescription, privacy: .public)")
    }
  }
  
  func scheduleDebugBarometerNotification(permissionService: PermissionServiceProtocol, notificationService: NotificationService) async throws {
    // Check current status
    let currentStatus = permissionService.notificationStatus
    
    if currentStatus == .denied {
      throw NotificationError.permissionDenied
    }
    
    // Request if not determined
    if currentStatus != .authorized {
      let granted = await permissionService.requestNotificationAuthorization()
      guard granted else {
        throw NotificationError.permissionDenied
      }
    }
    
    // Actually schedule
    try await notificationService.sendNotification(
      title: "DEBUG: Weather Alarm",
      body: "A rapid pressure drop has been detected (Debug).",
      identifier: NotificationIntent.barometerDrop.rawValue,
      delay: 5.0
    )
  }
  
  func scheduleDebugAnchorNotification(
    permissionService: PermissionServiceProtocol,
    anchorService: AnchorService
  ) async throws {
    let granted = await permissionService.requestCriticalNotificationAuthorization()
    guard granted else {
      throw NotificationError.permissionDenied
    }
    // Best-effort AlarmKit permission request (iOS 26+) so locking the phone during the 5 s
    // countdown exercises the real production AlarmKit full-screen path.
    _ = await permissionService.requestAlarmAuthorization()

    anchorService.alarmAudioService.prepareAudioSession()

    Task { @MainActor [weak anchorService] in
      let bgToken = BackgroundTaskRunner.acquireToken(name: "DebugAnchorAlarm")
      defer {
        bgToken.invalidate()
      }

      do {
        try await Task.sleep(for: .seconds(5))
        guard let anchorService = anchorService else { return }
        // Route strictly through `simulateDebugDragging()` -> `AnchorAlertOrchestrator` so
        // foreground uses in-app siren + notification while locked iOS 26+ uses AlarmKit without
        // firing a duplicate notification or a competing AVAudioEngine siren.
        anchorService.simulateDebugDragging()
      } catch {
        Logger.anchor.info("Debug anchor alarm task cancelled: \(error.localizedDescription, privacy: .public)")
      }
    }
  }


  // MARK: - GPS Accuracy (Debug)

  func setGPSAccuracyMode(_ mode: GPSAccuracyMode, appEnvironment: AppEnvironment) {
    appEnvironment.updateGPSAccuracy(to: mode)
  }

  func setPausesLocationUpdatesAutomatically(_ pauses: Bool, appEnvironment: AppEnvironment) {
    appEnvironment.updatePausesLocationUpdatesAutomatically(to: pauses)
  }

  func getPausesLocationUpdatesAutomatically(in appEnvironment: AppEnvironment) -> Bool {
    guard case .ready(let container) = appEnvironment.state else { return false }
    return container.developerSettingsService.pausesLocationUpdatesAutomatically
  }

  // MARK: - Developer Settings (Debug)

  func setCOGSOGSource(_ source: COGSOGCalculationSource, appEnvironment: AppEnvironment) {
    guard case .ready(let container) = appEnvironment.state else { return }
    container.developerSettingsService.cogSogCalculationSource = source
  }

  func setNoiseMultiplier(_ multiplier: Double, appEnvironment: AppEnvironment) {
    guard case .ready(let container) = appEnvironment.state else { return }
    container.developerSettingsService.noiseMultiplier = multiplier
  }

  func setVelocityWindowDuration(_ duration: TimeInterval, appEnvironment: AppEnvironment) {
    guard case .ready(let container) = appEnvironment.state else { return }
    container.developerSettingsService.velocityWindowDuration = duration
  }

  func setCOGDampingDuration(_ duration: TimeInterval, appEnvironment: AppEnvironment) {
    guard case .ready(let container) = appEnvironment.state else { return }
    container.developerSettingsService.cogDampingDuration = duration
  }

  func resetDeveloperSettings(appEnvironment: AppEnvironment) {
    guard case .ready(let container) = appEnvironment.state else { return }
    container.developerSettingsService.resetAllToDefaults()
    container.positioningService.setPausesLocationUpdatesAutomatically(false)
  }
}
#endif


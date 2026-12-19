//
//  PermissionService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import UserNotifications
import CoreMotion
import Observation
import OSLog
import UIKit

/// `PermissionService` acts as the single source of truth for all system permissions.
/// **IMPORTANT ARCHITECTURAL RULE:**
/// This service must NEVER be used to hide or block business logic that could otherwise function in a degraded mode.
/// For example, viewing offline charts does not strictly require GPS; the UI should adapt (e.g. hiding the user location puck)
/// rather than completely blocking access if location permissions are denied.
/// Use this service strictly to drive explicit permission workflows (like `PermissionGateView`) and informative UI components.
@Observable
@MainActor
final class PermissionService: PermissionServiceProtocol {
    
    public private(set) var locationStatus: PermissionStatus = .unknown
    public private(set) var notificationStatus: PermissionStatus = .unknown
    public private(set) var criticalAlertStatus: NotificationAlertCapabilityStatus = .unknown
    public private(set) var timeSensitiveStatus: NotificationAlertCapabilityStatus = .unknown
    public private(set) var alarmStatus: AlarmAuthorizationStatus = .unsupported
    public private(set) var motionStatus: PermissionStatus = .unknown
    
    typealias SettingsURLOpener = @MainActor (URL) async -> Bool

    private let positioningService: PositioningService
    private let notificationService: NotificationService
    private let authorizationProvider: any NotificationAuthorizationProviding
    private let alarmAuthorizationProvider: any AlarmAuthorizationProviding
    private let urlOpener: SettingsURLOpener
    
    private var isRequestingLocation = false
    private var isRequestingNotification = false
    private var isRequestingAlarm = false
    private var hasAttemptedCriticalAlertRequest = false
    #if DEBUG
    private var isForcedAuthorizedForScreenshots = false
    #endif
    
    @ObservationIgnored
    nonisolated(unsafe) private var locationObservationTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var lifecycleObservationTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var alarmObservationTask: Task<Void, Never>?
    
    init(
      positioningService: PositioningService,
      notificationService: NotificationService,
      authorizationProvider: any NotificationAuthorizationProviding = SystemNotificationAuthorizationProvider(),
      alarmAuthorizationProvider: any AlarmAuthorizationProviding = SystemAlarmAuthorizationProvider(),
      urlOpener: @escaping SettingsURLOpener = { url in
        await UIApplication.shared.open(url)
      }
    ) {
        self.positioningService = positioningService
        self.notificationService = notificationService
        self.authorizationProvider = authorizationProvider
        self.alarmAuthorizationProvider = alarmAuthorizationProvider
        self.urlOpener = urlOpener
        
        // Sync initialization for statuses that don't require async
        refreshMotionStatus()
        refreshAlarmStatus()
        updateLocationStatus(from: positioningService.currentAuthorizationStatus)
        
        Task { [weak self] in
            await self?.checkInitialStatuses()
        }
        
        observeLocationStatus()
        observeAlarmStatus()
        observeAppLifecycle()
    }
    
    deinit {
        locationObservationTask?.cancel()
        lifecycleObservationTask?.cancel()
        alarmObservationTask?.cancel()
    }
    
    private func observeAppLifecycle() {
        lifecycleObservationTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.willEnterForegroundNotification) {
                await self?.checkInitialStatuses()
            }
        }
    }
    
    private func checkInitialStatuses() async {
        refreshMotionStatus()
        refreshAlarmStatus()
        await refreshNotificationStatuses()
    }

    private func refreshAlarmStatus() {
        #if DEBUG
        if isForcedAuthorizedForScreenshots { return }
        #endif
        self.alarmStatus = alarmAuthorizationProvider.currentAuthorizationStatus
    }

    private func observeAlarmStatus() {
        let stream = alarmAuthorizationProvider.authorizationUpdates()
        alarmObservationTask = Task { @MainActor [weak self] in
            for await status in stream {
                guard !Task.isCancelled, let self else { break }
                #if DEBUG
                if self.isForcedAuthorizedForScreenshots { continue }
                #endif
                self.alarmStatus = status
            }
        }
    }

    private func refreshMotionStatus() {
        #if DEBUG
        if isForcedAuthorizedForScreenshots { return }
        #endif
        let motionAuth = CMMotionActivityManager.authorizationStatus()
        switch motionAuth {
        case .notDetermined: self.motionStatus = .notDetermined
        case .restricted, .denied: self.motionStatus = .denied
        case .authorized: self.motionStatus = .authorized
        @unknown default: self.motionStatus = .unknown
        }
    }

    private func refreshNotificationStatuses() async {
        #if DEBUG
        if isForcedAuthorizedForScreenshots { return }
        #endif
        let settings = await authorizationProvider.notificationSettings()
        #if DEBUG
        if isForcedAuthorizedForScreenshots { return }
        #endif
        applyNotificationSettings(settings)
    }

    private func applyNotificationSettings(_ settings: NotificationSettingsSnapshot) {
        self.notificationStatus = mapAuthorizationStatus(settings.authorizationStatus)
        self.criticalAlertStatus = mapNotificationSetting(settings.criticalAlertSetting)
        self.timeSensitiveStatus = mapNotificationSetting(settings.timeSensitiveSetting)
    }

    private func mapAuthorizationStatus(_ status: UNAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized, .provisional, .ephemeral:
            return .authorized
        @unknown default:
            return .unknown
        }
    }

    private func mapNotificationSetting(_ setting: UNNotificationSetting) -> NotificationAlertCapabilityStatus {
        switch setting {
        case .notSupported:
            return .notSupported
        case .disabled:
            return .disabled
        case .enabled:
            return .enabled
        @unknown default:
            return .unknown
        }
    }

    private func isNotificationAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            return false
        }
    }
    
    private func observeLocationStatus() {
        locationObservationTask = Task { [weak self] in
            guard let stream = self?.positioningService.authorizationStatusStream else { return }
            for await status in stream {
                guard !Task.isCancelled, let self = self else { break }
                self.updateLocationStatus(from: status)
            }
        }
    }
    
    private func updateLocationStatus(from status: PositioningAuthorizationStatus) {
        switch status {
        case .notDetermined:
            self.locationStatus = .notDetermined
        case .restricted, .denied:
            self.locationStatus = .denied
        case .authorizedAlways, .authorizedWhenInUse:
            self.locationStatus = .authorized
        case .unknown:
            self.locationStatus = .unknown
        }
    }
    
    public func requestLocationAuthorization() async {
        guard !isRequestingLocation else { return }
        guard locationStatus == .notDetermined else {
            if locationStatus == .denied {
                openSystemSettings()
            }
            return
        }
        
        isRequestingLocation = true
        defer { isRequestingLocation = false }
        
        positioningService.requestAuthorization()
    }
    
    public func requestNotificationAuthorization() async -> Bool {
        guard !isRequestingNotification else { return false }

        if notificationStatus == .authorized {
            return true
        }

        if notificationStatus == .denied {
            openNotificationSettings()
            return false
        }

        isRequestingNotification = true
        defer { isRequestingNotification = false }

        do {
            let granted = try await authorizationProvider.requestAuthorization(options: [.alert, .sound, .badge])
            if granted {
                Logger.system.info("User granted local notification permissions.")
            } else {
                Logger.system.warning("User denied local notification permissions.")
            }
            await refreshNotificationStatuses()
            return granted
        } catch {
            Logger.system.error("Failed to request notification auth: \(error.localizedDescription, privacy: .public)")
            self.notificationStatus = .denied
            return false
        }
    }

    public func requestCriticalNotificationAuthorization() async -> Bool {
        guard !isRequestingNotification else { return false }

        let currentSettings = await authorizationProvider.notificationSettings()
        applyNotificationSettings(currentSettings)

        if currentSettings.authorizationStatus == .denied {
            openNotificationSettings()
            return false
        }

        if isNotificationAuthorized(currentSettings.authorizationStatus) {
            if currentSettings.criticalAlertSetting == .enabled {
                return true
            }
            // Avoid repeating failing criticalAlert XPC requests on every arm when the entitlement is unsupported or already attempted this session.
            if currentSettings.criticalAlertSetting == .notSupported || hasAttemptedCriticalAlertRequest {
                return true
            }
        }
        // Note: When `.notDetermined`, iOS reports `criticalAlertSetting == .notSupported` even if the entitlement IS provisioned.
        // We therefore still attempt `.criticalAlert` once on first prompt (falling back cleanly if unentitled) so Critical Alerts work automatically once Apple grants the entitlement.

        isRequestingNotification = true
        defer { isRequestingNotification = false }
        hasAttemptedCriticalAlertRequest = true

        do {
            let granted = try await authorizationProvider.requestAuthorization(options: [.alert, .sound, .badge, .criticalAlert])
            if granted {
                Logger.system.info("User granted critical notification permissions.")
            } else {
                Logger.system.warning("User denied critical notification permissions.")
            }
            await refreshNotificationStatuses()
            return granted
        } catch {
            Logger.system.warning("Failed critical notification auth request (likely missing entitlement): \(error.localizedDescription, privacy: .public). Falling back to standard notifications.")
            if isNotificationAuthorized(currentSettings.authorizationStatus) {
                await refreshNotificationStatuses()
                return true
            }
            do {
                let granted = try await authorizationProvider.requestAuthorization(options: [.alert, .sound, .badge])
                await refreshNotificationStatuses()
                return granted
            } catch {
                Logger.system.error("Failed standard notification auth fallback: \(error.localizedDescription, privacy: .public)")
                self.notificationStatus = .denied
                return false
            }
        }
    }
    
    /// Requests `AlarmKit` authorization on iOS 26+ when still `.notDetermined`.
    /// Never opens System Settings automatically and never blocks arming if denied or unsupported.
    public func requestAlarmAuthorization() async -> Bool {
        guard !isRequestingAlarm else { return false }

        refreshAlarmStatus()
        switch alarmStatus {
        case .authorized:
            return true
        case .unsupported, .denied:
            return false
        case .notDetermined:
            break
        }

        isRequestingAlarm = true
        defer { isRequestingAlarm = false }

        do {
            let updatedStatus = try await alarmAuthorizationProvider.requestAuthorization()
            self.alarmStatus = updatedStatus
            if updatedStatus == .authorized {
                Logger.system.info("User granted AlarmKit system alarm permissions.")
                return true
            } else {
                Logger.system.warning("AlarmKit system alarm permission not granted (status: \(String(describing: updatedStatus), privacy: .public)).")
                return false
            }
        } catch {
            Logger.system.error("Failed to request AlarmKit authorization: \(error.localizedDescription, privacy: .public)")
            refreshAlarmStatus()
            return self.alarmStatus == .authorized
        }
    }

    @ObservationIgnored
    private var motionActivityManager: CMMotionActivityManager?
    
    public func requestMotionAuthorization() async {
        guard motionStatus == .notDetermined else {
            if motionStatus == .denied {
                openSystemSettings()
            }
            return
        }
        
        let manager = CMMotionActivityManager()
        self.motionActivityManager = manager
        
        let now = Date()
        manager.queryActivityStarting(from: now, to: now, to: .main) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let authStatus = CMMotionActivityManager.authorizationStatus()
                switch authStatus {
                case .notDetermined:
                    self.motionStatus = .notDetermined
                case .restricted, .denied:
                    self.motionStatus = .denied
                case .authorized:
                    self.motionStatus = .authorized
                @unknown default:
                    self.motionStatus = .unknown
                }
                self.motionActivityManager = nil
            }
        }
    }
    
    public func openSystemSettings() {
      let opener = urlOpener
      Task { @MainActor in
        await Self.openSettingsURL(UIApplication.openSettingsURLString, using: opener)
      }
    }

    public func openNotificationSettings() {
      let opener = urlOpener
      Task { @MainActor in
        let opened = await Self.openSettingsURL(UIApplication.openNotificationSettingsURLString, using: opener)
        if !opened {
          await Self.openSettingsURL(UIApplication.openSettingsURLString, using: opener)
        }
      }
    }

    @discardableResult
    private static func openSettingsURL(_ urlString: String, using opener: SettingsURLOpener) async -> Bool {
      guard let url = URL(string: urlString) else {
        Logger.system.warning("Invalid system settings URL string: \(urlString, privacy: .public)")
        return false
      }
      let opened = await opener(url)
      if !opened {
        Logger.system.warning("Failed to open system settings URL: \(urlString, privacy: .public)")
      }
      return opened
    }

    #if DEBUG
    func forceAuthorizedForSimulatedSensors(gps: Bool, baro: Bool) {
        guard gps || baro else { return }
        isForcedAuthorizedForScreenshots = true
        lifecycleObservationTask?.cancel()
        alarmObservationTask?.cancel()
        self.notificationStatus = .authorized
        self.criticalAlertStatus = .enabled
        self.timeSensitiveStatus = .enabled
        if #available(iOS 26.0, *) {
            self.alarmStatus = .authorized
        } else {
            self.alarmStatus = .unsupported
        }
        if gps {
            locationObservationTask?.cancel()
            self.locationStatus = .authorized
        }
        if baro {
            self.motionStatus = .authorized
        }
    }
    #endif
}

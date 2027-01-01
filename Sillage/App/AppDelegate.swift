//
//  AppDelegate.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import UIKit
import UserNotifications
import MapLibre
import OSLog
import SillageLiveActivityShared

@MainActor
class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

  static var isRunningUnitTests: Bool {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  }

  private var pendingNotificationID: String?
  private var pendingIncomingURL: URL?
  private var backingEnvironment: AppEnvironment?

  /// Single source of truth for `AppEnvironment`, owned by `AppDelegate` so headless background
  /// wake-ups (e.g. `handleEventsForBackgroundURLSession`, notification actions, CoreLocation)
  /// always have a live environment without relying on SwiftUI view mounting.
  /// Allocated lazily so unit test host launches never instantiate `AppEnvironment` unless accessed.
  var environment: AppEnvironment {
    if let backingEnvironment {
      return backingEnvironment
    }
    let created = AppEnvironment()
    backingEnvironment = created
    return created
  }

  override init() {
    super.init()
  }

  init(environment: AppEnvironment) {
    self.backingEnvironment = environment
    super.init()
  }

  func startOrRetryBootstrap() {
    Task { @MainActor [weak self] in
      await self?.bootstrapEnvironmentAndDrainNotifications()
    }
  }

  func bootstrapEnvironmentAndDrainNotifications() async {
    await environment.bootstrap()
    guard case .ready(let container) = environment.state else { return }
    if let pendingID = pendingNotificationID {
      pendingNotificationID = nil
      container.appViewModel.handleNotification(identifier: pendingID)
    }
    if let pendingURL = pendingIncomingURL {
      pendingIncomingURL = nil
      await container.appViewModel.processIncomingURL(pendingURL)
    }
  }

  /// Registers the synchronous `LiveActivityIntent` command bridge so a Lock Screen silence tap
  /// during cold launch never races ahead of app initialization.
  func registerLiveActivityCommandHandler() {
    AnchorLiveActivityCommandBridge.register(
      AnchorLiveActivityCommandHandler { [weak self] in
        self?.environment
      }
    )
  }

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    // Registers TileProxyURLProtocol globally (URLSession.shared / NSURLConnection) as a fallback
    // alongside the explicit MLNNetworkConfiguration.sessionConfiguration injection in AppEnvironment.
    // TileProxyURLProtocol.canInit(with:) strictly filters for "tiles.geogarage.com" and skips
    // requests already tagged by TileProxyManager.
    URLProtocol.registerClass(TileProxyURLProtocol.self)

    // Critical: The delegate must be assigned before the app finishes launching
    // so that iOS knows how to route foreground notifications.
    UNUserNotificationCenter.current().delegate = self

    if !Self.isRunningUnitTests {
      // Must run synchronously before returning `true` so `SilenceAnchorAlarmIntent.perform()`
      // always finds a registered handler even on cold launch from the Lock Screen.
      registerLiveActivityCommandHandler()
      startOrRetryBootstrap()
    }
    return true
  }

  func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
    guard !Self.isRunningUnitTests else { return }
    handleProtectedDataAvailabilityChange()
  }

  /// Single entry point called both when `applicationProtectedDataDidBecomeAvailable(_:)` fires while
  /// running and when `SillageApp` transitions to `scenePhase == .active` (covering unlock while suspended).
  func handleProtectedDataAvailabilityChange() {
    guard !Self.isRunningUnitTests else { return }
    Task { @MainActor [weak self] in
      await self?.processProtectedDataAvailabilityChange()
    }
  }

  func processProtectedDataAvailabilityChange() async {
    guard let backingEnvironment, backingEnvironment.canAccessProtectedData else { return }
    if case .error = backingEnvironment.state {
      guard backingEnvironment.didFailWhileProtectedDataUnavailable else { return }
      Logger.system.info("Protected data became available after a locked bootstrap failure; retrying bootstrap.")
      await bootstrapEnvironmentAndDrainNotifications()
    } else {
      await backingEnvironment.handleProtectedDataDidBecomeAvailable()
    }
  }

  func applicationWillTerminate(_ application: UIApplication) {
    guard !Self.isRunningUnitTests else { return }
    // Handle termination synchronously on MainActor: iOS kills the process immediately once
    // willTerminate returns, so async notification sequences would be cut off before executing.
    performTerminationWarning()
  }

  private func performTerminationWarning() {
    Logger.system.info("performTerminationWarning called.")
    guard let backingEnvironment, case .ready(let container) = backingEnvironment.state else { return }
    // Flush any pending throttled auto-follow camera state before process termination (covers App Switcher
    // force-quits that transition `.active -> .inactive -> willTerminate` without passing through `.background`).
    container.chartViewModel.flushPendingCameraSaveIfNeeded()
    container.anchorLiveActivityController.handleApplicationWillTerminate()
    let trackService = container.trackRecordingService
    let isTracking: Bool = {
      switch trackService.state {
      case .recording, .paused, .waitingForFix: return true
      case .idle, .saving: return false
      }
    }()

    let isAnchoring = container.anchorViewModel.status != .inactive

    if isTracking || isAnchoring {
      let permissionService = container.permissionService
      let isCriticalAuthorized = permissionService.criticalAlertStatus == .enabled
      // Require explicit `.enabled` so `.unknown` during early app termination never sends an unauthorized `.timeSensitive` alert.
      let isTimeSensitiveAuthorized = permissionService.timeSensitiveStatus == .enabled
      let content = LocalNotificationService.makeNotificationContent(
        title: String(localized: "Sillage Terminated"),
        body: String(localized: "The application has been closed by iOS. Active services (like tracking or anchor watch) have been stopped."),
        identifier: NotificationIntent.appTerminated.rawValue,
        isCritical: true,
        isCriticalAuthorized: isCriticalAuthorized,
        isTimeSensitiveAuthorized: isTimeSensitiveAuthorized
      )

      // Note: This XPC call to UNUserNotificationCenter suffers from a race condition
      // during a crash or OOM kill (willTerminate is not even called for OOM).
      // This is a "Best Effort" for explicit user force-quits.
      let request = UNNotificationRequest(identifier: NotificationIntent.appTerminated.rawValue, content: content, trigger: nil)
      UNUserNotificationCenter.current().add(request) { error in
        if let error = error {
          Logger.system.error("Failed to send termination warning: \(error.localizedDescription, privacy: .public)")
        } else {
          Logger.system.info("Termination warning notification sent.")
        }
      }
    }
  }

  // MARK: - Background URLSession Events

  func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    Logger.caas.info("AppDelegate: handleEventsForBackgroundURLSession for \(identifier, privacy: .public)")
    let mainActorCompletion: @MainActor () -> Void = {
      completionHandler()
    }
    if identifier == GeoGarageChartDownloader.backgroundSessionIdentifier {
      environment.registerBackgroundURLSessionCompletionHandler(mainActorCompletion)
    } else {
      Logger.caas.warning("AppDelegate: Unrecognized background URLSession identifier \(identifier, privacy: .public); invoking completion handler immediately.")
      mainActorCompletion()
    }
  }

  // Ensures the notification banner and sound trigger even if the app is currently open and active on the screen.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound, .badge]
  }

  func routeIncomingURL(_ url: URL) {
    if case .ready(let container) = environment.state {
      container.appViewModel.handleIncomingURL(url)
    } else {
      pendingIncomingURL = url
    }
  }

  func routeNotificationIdentifier(_ targetIdentifier: String) {
    if case .ready(let container) = environment.state {
      container.appViewModel.handleNotification(identifier: targetIdentifier)
    } else if targetIdentifier == NotificationIntent.anchorActionSilence.rawValue {
      // Never defer a Lock Screen silence into `pendingNotificationID`, which would run only
      // after `resumeAlarmAlertIfNeeded()` has already re-triggered a phantom siren / AlarmKit alarm.
      switch environment.state {
      case .uninitialized, .bootstrapping:
        environment.markPendingAnchorSilenceCommand()
      case .ready, .error:
        break
      }
    } else {
      pendingNotificationID = targetIdentifier
    }
  }

  /// Resolves a `UNNotificationResponse` on `@MainActor`.
  /// Non-foreground `anchorActionSilence` actions await bootstrap and Live Activity synchronization
  /// before returning so iOS cannot suspend the background process mid-bootstrap or leave a stale
  /// Lock Screen Silence button.
  func handleNotificationResponse(identifier: String, actionIdentifier: String) async {
    let targetIdentifier = (actionIdentifier != UNNotificationDefaultActionIdentifier && actionIdentifier != UNNotificationDismissActionIdentifier) ? actionIdentifier : identifier
    if targetIdentifier == NotificationIntent.anchorActionSilence.rawValue {
      await AnchorLiveActivityCommandHandler.silenceAnchorAlarm(
        in: environment,
        source: "LockScreenNotificationSilenceAction"
      )
      return
    }
    routeNotificationIdentifier(targetIdentifier)
  }

  // Handles the user tapping on a notification or pressing an action button
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse
  ) async {
    let identifier = response.notification.request.identifier
    let actionIdentifier = response.actionIdentifier
    await handleNotificationResponse(identifier: identifier, actionIdentifier: actionIdentifier)
  }
}

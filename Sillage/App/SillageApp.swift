//
//  SillageApp.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-03-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import OSLog
import SwiftUI
import MapLibre

@main
struct SillageApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      Group {
        if AppDelegate.isRunningUnitTests {
          // Prevent the host app from booting MapLibre and live services during unit tests
          // so background tile, database, or sensor activity cannot race with isolated tests.
          EmptyView()
        } else {
          appContent
        }
      }
      // Attached at the WindowGroup root (above SplashView) so cold-launch URLs such as
      // `sillage://anchor` or incoming `.mbtiles` files are captured and buffered while
      // `AppEnvironment` is still bootstrapping.
      .onOpenURL { url in
        guard !AppDelegate.isRunningUnitTests else { return }
        appDelegate.routeIncomingURL(url)
      }
    }
    .onChange(of: scenePhase) { oldPhase, newPhase in
      guard !AppDelegate.isRunningUnitTests else { return }
      switch newPhase {
      case .active:
        appDelegate.handleProtectedDataAvailabilityChange()
        if case .ready(let container) = appDelegate.environment.state {
          container.anchorLiveActivityController.handleDidBecomeActive()
          container.chartOverlayViewModel.resumeFromBackground()
          container.chartViewModel.resumeFromBackground()
        }
      case .background:
        if case .ready(let container) = appDelegate.environment.state {
          container.chartOverlayViewModel.pauseForBackground()
          container.chartViewModel.pauseForBackground()
        }
        performEmergencySave()
      case .inactive where oldPhase == .background:
        // Rehydrate synchronously at `willEnterForeground` so the very first frame rendered during
        // the foreground transition is already up to date, without touching `.active -> .inactive`
        // (Control Center / notification banners).
        if case .ready(let container) = appDelegate.environment.state {
          container.chartOverlayViewModel.resumeFromBackground()
          container.chartViewModel.resumeFromBackground()
        }
      case .inactive:
        break
      @unknown default:
        break
      }
    }
  }

  private var appContent: some View {
    let environment = appDelegate.environment
    return Group {
      switch environment.state {
      case .uninitialized, .bootstrapping, .error:
        SplashView(state: environment.state) {
          appDelegate.startOrRetryBootstrap()
        }
      case .ready(let container):
        MainAppView(
          trackService: container.trackService,
          checklistCatalogService: container.checklistCatalogService,
          checklistSessionService: container.checklistSessionService
        )
        .onAppear {
          container.appViewModel.isReady = true
          container.appViewModel.processDeferredIntent()
          if scenePhase == .background {
            container.chartOverlayViewModel.pauseForBackground()
            container.chartViewModel.pauseForBackground()
          } else {
            container.chartOverlayViewModel.resumeFromBackground()
            container.chartViewModel.resumeFromBackground()
          }
        }
        .appContainerEnvironment(container)
      }
    }
    .environment(environment)
    .onAppear {
      // CRITICAL MARINE SAFETY: The screen must NEVER automatically go to sleep while Sillage is open.
      // No other service or ViewModel is allowed to reset `isIdleTimerDisabled` to `false`.
      UIApplication.shared.isIdleTimerDisabled = true
    }
  }
  
  @MainActor
  private func performEmergencySave() {
    guard case .ready(let container) = appDelegate.environment.state else { return }
    let anchorService = container.anchorService
    // Always flush the anchor FIFO (including a just-enqueued `clear()` / `.inactive` write);
    // an empty queue resumes immediately with negligible overhead.
    BackgroundTaskRunner.execute(name: "EmergencyAnchorFlush", priority: .high) { [weak anchorService] in
      await anchorService?.emergencyFlushAsync()
    }
    let trackService = container.trackRecordingService
    switch trackService.state {
    case .recording, .paused, .waitingForFix:
      BackgroundTaskRunner.execute(name: "EmergencyTrackFlush", priority: .high) { [weak trackService] in
        await trackService?.emergencyFlushAsync()
      }
    case .idle, .saving:
      return
    }
  }
}

struct MainAppView: View {
  let trackService: TrackService
  let checklistCatalogService: ChecklistCatalogService
  let checklistSessionService: ChecklistSessionService

  @Environment(AppViewModel.self) private var appViewModel

  @AppStorage("hasAcceptedDisclaimer") private var hasAcceptedDisclaimer = false

  var body: some View {
    Group {
      if hasAcceptedDisclaimer {
        ContentView(
          trackService: trackService,
          checklistCatalogService: checklistCatalogService,
          checklistSessionService: checklistSessionService
        )
      } else {
        DisclaimerView()
      }
    }
    .environment(\.marineTheme, appViewModel.marineTheme)
  }
}

extension View {
  /// Injects every `@Observable` service and ViewModel from `AppContainer` into the SwiftUI environment.
  @MainActor
  func appContainerEnvironment(_ container: AppEnvironment.AppContainer) -> some View {
    self
      .environment(container.appViewModel)
      .environment(container.chartViewModel)
      .environment(container.chartOverlayViewModel)
      .environment(container.savedTrackDisplayViewModel)
      .environment(container.activeTrackViewModel)
      .environment(container.barometerViewModel)
      .environment(container.anchorViewModel)
      .environment(container.activeRouteAlertViewModel)
      .environment(container.trackRecordingService)
      .environment(container.waypointService)
      .environment(container.routeService)
      .environment(container.activeNavigationService)
      .environment(container.instrumentDampingService)
      .environment(container.chartCatalogService)
      .environment(container.geoGarageSessionService)
      .environment(container.preferencesService)
      .environment(container.permissionService)
      .environment(container.offlineSelectionViewModel)
      .environment(container.messageService)
      .environment(container.geoGarageAuthService)
      .environment(container.secondaryTelemetryViewModel)
      .environment(container.networkMonitorService)
      .defaultAppStorage(container.userDefaults)
  }

  /// Re-injects the full app environment inside modal `.sheet` closures.
  /// Why: `PresentationHostingController.bridgedPresentation` evaluates the sheet graph before ancestor
  /// `@Observable` environment values bridge across presentation boundaries on some OS runtimes.
  @ViewBuilder
  @MainActor
  func appEnvironmentServices(_ appEnvironment: AppEnvironment) -> some View {
    if case .ready(let container) = appEnvironment.state {
      self
        .appContainerEnvironment(container)
        .environment(appEnvironment)
        .environment(\.marineTheme, container.appViewModel.marineTheme)
    } else {
      self
        .environment(appEnvironment)
        .onAppear {
          Logger.system.fault("appEnvironmentServices invoked before AppEnvironment reached .ready")
          assertionFailure("appEnvironmentServices invoked before AppEnvironment reached .ready")
        }
    }
  }
}

//
//  AlarmKitPoCTriggerRunner.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation

/// Orchestrates armed PoC trigger contexts (immediate foreground, delayed UIKit background task,
/// and next background GPS wake-up fix) and owns the RAII `BackgroundMonitoringToken` lease.
///
/// Safety guarantees (`SAFETY_INVARIANTS.md` §1 & `AGENTS.md` §11):
/// - Retains `DefaultBackgroundMonitoringService` for the exact lifetime of its monitoring token.
/// - Invalidates and nils `backgroundMonitoringToken` before releasing the service.
/// - Uses a monotonic `triggerGeneration` so a cancelled task's `defer` can never revoke a newly
///   armed trigger's monitoring token or status banner.
/// - Releases all tasks and background GPS privileges in `isolated deinit`.
@MainActor
final class AlarmKitPoCTriggerRunner {
  static let gpsOwnerIdentifier = "AlarmKitPoC"

  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let applicationStateLabel: @MainActor () -> String
  private let acquireBackgroundTask: @MainActor (String) -> BackgroundTaskToken?

  private var pendingTriggerTask: Task<Void, Never>?
  private var triggerGeneration: UInt64 = 0
  // Retained alongside `backgroundMonitoringToken` because `MonitoringToken` holds only a weak reference
  // to `DefaultBackgroundMonitoringService`, which owns the underlying location/background tokens.
  private var backgroundMonitoringService: DefaultBackgroundMonitoringService?
  private var backgroundMonitoringToken: (any BackgroundMonitoringToken)?

  var hasPendingWork: Bool {
    pendingTriggerTask != nil || backgroundMonitoringToken != nil
  }

  init(
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init,
    applicationStateLabel: @escaping @MainActor () -> String = {
      AlarmKitPoCDiagnostics.currentApplicationStateLabel()
    },
    acquireBackgroundTask: @escaping @MainActor (String) -> BackgroundTaskToken? = {
      BackgroundTaskRunner.acquireToken(name: $0)
    }
  ) {
    self.clock = clock
    self.now = now
    self.applicationStateLabel = applicationStateLabel
    self.acquireBackgroundTask = acquireBackgroundTask
  }

  isolated deinit {
    pendingTriggerTask?.cancel()
    releaseBackgroundMonitoringToken()
  }

  func arm(
    context: AlarmKitPoCLaunchContext,
    delaySeconds: Int,
    positioningService: any PositioningService,
    prepareAudioSession: @MainActor () -> Void,
    onStatusChange: @escaping @MainActor (String?) -> Void,
    onLog: @escaping @MainActor (_ category: String, _ message: String) -> Void,
    onFire: @escaping @MainActor (_ triggerOrigin: String) async -> Void
  ) {
    _ = cancel()
    triggerGeneration &+= 1
    let generation = triggerGeneration

    switch context {
    case .immediateForeground:
      onStatusChange("Scheduling immediately...")
      pendingTriggerTask = Task { @MainActor [weak self] in
        await onFire("foreground")
        guard let self, self.triggerGeneration == generation else { return }
        self.pendingTriggerTask = nil
        onStatusChange(nil)
      }

    case .delayedBackgroundTask:
      onStatusChange("Armed (BG task in \(delaySeconds) s — lock iPhone now)")
      prepareAudioSession()
      let clock = self.clock
      let acquireBackgroundTask = self.acquireBackgroundTask
      let applicationStateLabel = self.applicationStateLabel

      pendingTriggerTask = Task { @MainActor [weak self] in
        let bgToken = acquireBackgroundTask("AlarmKitPoCDelay")
        defer { bgToken?.invalidate() }
        do {
          try await clock.sleep(for: .seconds(delaySeconds))
        } catch {
          return
        }
        guard !Task.isCancelled, self?.triggerGeneration == generation else { return }
        let appState = applicationStateLabel()
        onLog("BG", "Delayed BG task fired after \(delaySeconds) s (appState=\(appState))")
        await onFire("delayedBGTask(\(appState))")
        guard let self, self.triggerGeneration == generation else { return }
        self.pendingTriggerTask = nil
        onStatusChange(nil)
      }

    case .nextBackgroundGPSFix:
      // Acquire an explicit RAII background monitoring lease with `.unfiltered` so CoreLocation
      // wakes the app in the background on real fixes; always released when fired or cancelled.
      acquireBackgroundMonitoring(using: positioningService)
      prepareAudioSession()

      let targetDate = now().addingTimeInterval(TimeInterval(delaySeconds))
      onStatusChange("Armed for BG GPS fix after \(delaySeconds) s — lock iPhone now")
      onLog("GPS", "Acquired BG location token (.unfiltered). Waiting \(delaySeconds) s then firing on next GPS fix.")

      let stream = positioningService.locationUpdates
      let nowProvider = self.now
      let applicationStateLabel = self.applicationStateLabel

      pendingTriggerTask = Task { @MainActor [weak self] in
        defer {
          if let self, self.triggerGeneration == generation {
            self.releaseBackgroundMonitoringToken()
            self.pendingTriggerTask = nil
            onStatusChange(nil)
          }
        }
        var skippedCount = 0
        for await state in stream {
          guard !Task.isCancelled, self?.triggerGeneration == generation else { break }
          let fix: NavigationFix?
          switch state {
          case .active(let activeFix):
            fix = activeFix
          case .degraded(let degradedFix):
            fix = degradedFix
          case .lost(let error):
            onLog("GPS", "GPS lost while armed: \(error.localizedDescription)")
            fix = nil
          }
          guard let fix else { continue }

          let currentDate = nowProvider()
          let remaining = targetDate.timeIntervalSince(currentDate)
          if remaining > 0 {
            skippedCount += 1
            if skippedCount == 1 || skippedCount % 5 == 0 {
              let appState = applicationStateLabel()
              onLog(
                "GPS",
                "Fix #\(skippedCount) received (\(Int(ceil(remaining))) s remaining, appState=\(appState))"
              )
            }
            continue
          }

          let appState = applicationStateLabel()
          let accuracyMeters = Int(fix.horizontalAccuracy.converted(to: .meters).value.rounded())
          let fixAge = String(format: "%.1f", currentDate.timeIntervalSince(fix.timestamp))
          onLog(
            "GPS",
            "BG GPS wake-up fix matched (appState=\(appState), ±\(accuracyMeters) m, fixAge=\(fixAge) s). Scheduling AlarmKit..."
          )
          await onFire("bgGPS(\(appState))")
          break
        }
      }
    }
  }

  @discardableResult
  func cancel() -> Bool {
    let hadPending = hasPendingWork
    triggerGeneration &+= 1
    pendingTriggerTask?.cancel()
    pendingTriggerTask = nil
    releaseBackgroundMonitoringToken()
    return hadPending
  }

  /// Retains the `DefaultBackgroundMonitoringService` instance for the full lifetime of its token
  /// so `allowsBackgroundLocationUpdates` stays active and `removeDistanceFilter(for:)` runs on release.
  func acquireBackgroundMonitoring(using positioningService: any PositioningService) {
    releaseBackgroundMonitoringToken()
    let service = DefaultBackgroundMonitoringService(positioningService: positioningService)
    backgroundMonitoringService = service
    backgroundMonitoringToken = service.startMonitoring(
      ownerIdentifier: Self.gpsOwnerIdentifier,
      distanceFilter: .unfiltered
    )
  }

  func releaseBackgroundMonitoringToken() {
    // Explicitly invalidate and nil the token BEFORE releasing the service (never rely on ARC property order).
    backgroundMonitoringToken?.invalidate()
    backgroundMonitoringToken = nil
    backgroundMonitoringService = nil
  }
}
#endif

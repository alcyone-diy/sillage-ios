//
//  MapCalloutViewTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import SwiftUI
import Testing
import UIKit
@testable import Sillage

@MainActor
@Suite("MapCalloutView Sheet Layout", .serialized)
struct MapCalloutViewTests {

  private struct HostView: View {
    let appViewModel: AppViewModel
    let chartViewModel: ChartViewModel
    let waypointService: WaypointService
    let activeNavigationService: ActiveNavigationService
    let instrumentDampingService: InstrumentDampingService<ContinuousClock>
    let panelManager: PanelManagerViewModel

    var body: some View {
      MapCalloutView(
        calloutViewModel: chartViewModel.calloutViewModel,
        chartViewModel: chartViewModel
      )
      .environment(\.marineTheme, appViewModel.marineTheme)
      .environment(appViewModel)
      .environment(waypointService)
      .environment(activeNavigationService)
      .environment(instrumentDampingService)
      .environment(panelManager)
    }
  }

  private struct SheetSnapshot: CustomStringConvertible {
    let sheetHeight: CGFloat
    let navBarMaxYInSheet: CGFloat
    let rootSafeAreaTop: CGFloat

    func isApproximatelyEqual(to other: SheetSnapshot, tolerance: CGFloat = 0.5) -> Bool {
      abs(sheetHeight - other.sheetHeight) <= tolerance
        && abs(navBarMaxYInSheet - other.navBarMaxYInSheet) <= tolerance
        && abs(rootSafeAreaTop - other.rootSafeAreaTop) <= tolerance
    }

    var description: String {
      "sheetHeight=\(sheetHeight) navBarMaxY=\(navBarMaxYInSheet) rootSafeTop=\(rootSafeAreaTop)"
    }
  }

  private final class AppearanceHostingController<Content: View>: UIHostingController<Content> {
    var hasAppeared = false

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      hasAppeared = true
    }
  }

  @MainActor
  private struct TestHarness {
    let appViewModel: AppViewModel
    let chartViewModel: ChartViewModel
    let window: UIWindow
    let hostVC: AppearanceHostingController<HostView>

    func tearDown() {
      window.isHidden = true
      window.rootViewController = nil
    }
  }

  // Must exceed MapCalloutView's 350 ms top-inset settlement delay so late adjustments are captured.
  private static let settleStabilityDuration: Duration = .milliseconds(500)
  // Allow a 2 pt tolerance for MapCalloutView's 1 pt detent deadband and @2x/@3x pixel rounding.
  private static let heightTolerance: CGFloat = 2.0

  private func makeHarness() async throws -> TestHarness {
    let positioningService = MockPositioningService()
    let preferencesService = MockPreferencesService()
    let notificationService = MockNotificationService()
    let permissionService = PermissionService(
      positioningService: positioningService,
      notificationService: notificationService
    )
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(
      positioningService: positioningService
    )
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: notificationService,
      permissionService: permissionService,
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: RouteService(databaseManager: db),
      instrumentDampingService: instrumentDampingService
    )
    let chartViewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )
    let appViewModel = AppViewModel(preferencesService: preferencesService)
    let panelManager = PanelManagerViewModel()

    let windowScene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let window = UIWindow(windowScene: windowScene)
    window.frame = windowScene.coordinateSpace.bounds
    let hostVC = AppearanceHostingController(
      rootView: HostView(
        appViewModel: appViewModel,
        chartViewModel: chartViewModel,
        waypointService: waypointService,
        activeNavigationService: activeNavigationService,
        instrumentDampingService: instrumentDampingService,
        panelManager: panelManager
      )
    )
    window.rootViewController = hostVC
    window.makeKeyAndVisible()
    hostVC.view.layoutIfNeeded()

    let clock = ContinuousClock()
    let appearDeadline = clock.now + .seconds(3)
    while !hostVC.hasAppeared && clock.now < appearDeadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    try await Task.sleep(for: .milliseconds(100))

    return TestHarness(
      appViewModel: appViewModel,
      chartViewModel: chartViewModel,
      window: window,
      hostVC: hostVC
    )
  }

  private func inspectPresentedSheet(from rootVC: UIViewController) -> SheetSnapshot? {
    guard let presented = rootVC.presentedViewController,
          !presented.isBeingPresented,
          !presented.isBeingDismissed,
          let sheetView = presented.view else { return nil }
    sheetView.layoutIfNeeded()
    let navController = findNavigationController(in: presented)
    let navBar = navController?.navigationBar
    let navBarFrame = navBar.map { $0.convert($0.bounds, to: sheetView) } ?? .zero
    let rootVCInNav = navController?.topViewController
    let rootSafeTop = rootVCInNav?.view.safeAreaInsets.top ?? sheetView.safeAreaInsets.top
    guard sheetView.bounds.height > 0, navBarFrame.maxY > 0, rootSafeTop > 0 else { return nil }

    return SheetSnapshot(
      sheetHeight: sheetView.bounds.height,
      navBarMaxYInSheet: navBarFrame.maxY,
      rootSafeAreaTop: rootSafeTop
    )
  }

  private func waitForSettledSheet(
    from rootVC: UIViewController,
    context: String,
    stabilityDuration: Duration = settleStabilityDuration,
    timeout: Duration = TestWait.safetyTimeout
  ) async throws -> SheetSnapshot {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    var lastSnapshot: SheetSnapshot? = nil
    var stableSince: ContinuousClock.Instant? = nil

    while clock.now < deadline {
      if let current = inspectPresentedSheet(from: rootVC) {
        if let previous = lastSnapshot, current.isApproximatelyEqual(to: previous) {
          if let since = stableSince, clock.now - since >= stabilityDuration {
            return current
          }
        } else {
          lastSnapshot = current
          stableSince = clock.now
        }
      } else {
        lastSnapshot = nil
        stableSince = nil
      }
      try await Task.sleep(for: .milliseconds(40))
    }

    let debugState: String
    if let presented = rootVC.presentedViewController {
      debugState = "presented=\(type(of: presented)) isBeingPresented=\(presented.isBeingPresented) isBeingDismissed=\(presented.isBeingDismissed) height=\(presented.view?.bounds.height ?? -1)"
    } else {
      debugState = "presented=nil"
    }
    return try #require(
      inspectPresentedSheet(from: rootVC),
      "Timed out waiting for sheet to settle (\(context)): \(debugState), lastSnapshot=\(String(describing: lastSnapshot))"
    )
  }

  private func waitForDismissal(
    from rootVC: UIViewController,
    timeout: Duration = TestWait.safetyTimeout
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
      if rootVC.presentedViewController == nil {
        // Give SwiftUI's sheet presentation host a brief turn to deliver `onDismiss` before re-presenting.
        try await Task.sleep(for: .milliseconds(150))
        return
      }
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(rootVC.presentedViewController == nil, "Timed out waiting for callout sheet to dismiss")
  }

  private func findNavigationController(in vc: UIViewController) -> UINavigationController? {
    if let nav = vc as? UINavigationController { return nav }
    for child in vc.children {
      if let found = findNavigationController(in: child) {
        return found
      }
    }
    return nil
  }

  private func expectNavBarAligned(_ snapshot: SheetSnapshot, context: String) {
    #expect(
      snapshot.navBarMaxYInSheet > 0,
      "\(context): expected positive navBarMaxYInSheet (\(snapshot))"
    )
    #expect(
      abs(snapshot.rootSafeAreaTop - snapshot.navBarMaxYInSheet) <= 1.0,
      "\(context): expected rootSafeAreaTop to match navBarMaxYInSheet (\(snapshot))"
    )
  }

  @Test("Reopening callout after disabling Glove Mode keeps normal height and top spacing")
  func reopenAfterDisablingGloveMode() async throws {
    let harness = try await makeHarness()
    defer { harness.tearDown() }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)

    // Baseline: fresh open in Standard Mode
    harness.appViewModel.isGloveModeEnabled = false
    harness.chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    let baseline = try await waitForSettledSheet(from: harness.hostVC, context: "baseline")
    expectNavBarAligned(baseline, context: "baseline")

    harness.chartViewModel.calloutViewModel.dismiss()
    try await waitForDismissal(from: harness.hostVC)

    // 1. Activate Glove Mode and 2. open callout dialog
    harness.appViewModel.isGloveModeEnabled = true
    harness.chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    let gloveSnapshot = try await waitForSettledSheet(from: harness.hostVC, context: "glove mode")
    expectNavBarAligned(gloveSnapshot, context: "glove mode")

    // 3. Close callout dialog
    harness.chartViewModel.calloutViewModel.dismiss()
    try await waitForDismissal(from: harness.hostVC)

    // 4. Deactivate Glove Mode and 5. reopen callout dialog
    harness.appViewModel.isGloveModeEnabled = false
    harness.chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    let afterDisable = try await waitForSettledSheet(from: harness.hostVC, context: "after disabling Glove Mode")
    expectNavBarAligned(afterDisable, context: "after disabling Glove Mode")

    harness.chartViewModel.calloutViewModel.dismiss()
    try await waitForDismissal(from: harness.hostVC)

    #expect(
      gloveSnapshot.sheetHeight > baseline.sheetHeight + 20.0,
      "Expected Glove Mode sheet (\(gloveSnapshot)) to be taller than baseline (\(baseline))"
    )
    #expect(
      abs(afterDisable.sheetHeight - baseline.sheetHeight) <= Self.heightTolerance,
      "Expected sheet height after disabling Glove Mode (\(afterDisable)) to match baseline (\(baseline))"
    )
    #expect(
      abs(afterDisable.rootSafeAreaTop - baseline.rootSafeAreaTop) <= 1.0,
      "Expected safeAreaTop after disabling Glove Mode (\(afterDisable)) to match baseline (\(baseline))"
    )
    #expect(
      abs(afterDisable.navBarMaxYInSheet - baseline.navBarMaxYInSheet) <= 1.0,
      "Expected navBarMaxY after disabling Glove Mode (\(afterDisable)) to match baseline (\(baseline))"
    )
  }

  @Test("Measure Tool push/pop and standalone presentation keep consistent sheet height and bar alignment")
  func measureToolPushPopAndStandalone() async throws {
    let harness = try await makeHarness()
    defer { harness.tearDown() }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)

    // Open callout, push Measure Tool, then pop back to callout
    harness.appViewModel.isGloveModeEnabled = false
    harness.chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    let baseline = try await waitForSettledSheet(from: harness.hostVC, context: "measure baseline")

    harness.chartViewModel.startMeasuring(from: coord)
    let pushedMeasure = try await waitForSettledSheet(from: harness.hostVC, context: "pushed Measure Tool")
    expectNavBarAligned(pushedMeasure, context: "pushed Measure Tool")

    harness.chartViewModel.stopMeasuring()
    let afterMeasurePop = try await waitForSettledSheet(from: harness.hostVC, context: "after popping Measure Tool")
    expectNavBarAligned(afterMeasurePop, context: "after popping Measure Tool")

    harness.chartViewModel.calloutViewModel.dismiss()
    try await waitForDismissal(from: harness.hostVC)

    // Open Measure Tool standalone (without callout)
    harness.chartViewModel.startMeasuring(from: coord)
    let standaloneMeasure = try await waitForSettledSheet(from: harness.hostVC, context: "standalone Measure Tool")
    expectNavBarAligned(standaloneMeasure, context: "standalone Measure Tool")

    harness.chartViewModel.dismissTransientTools()
    try await waitForDismissal(from: harness.hostVC)

    #expect(
      pushedMeasure.sheetHeight < baseline.sheetHeight,
      "Expected pushed Measure Tool (\(pushedMeasure)) to be shorter than callout (\(baseline))"
    )
    #expect(
      abs(afterMeasurePop.sheetHeight - baseline.sheetHeight) <= Self.heightTolerance,
      "Expected sheet height after popping Measure Tool (\(afterMeasurePop)) to match baseline (\(baseline))"
    )
    #expect(
      abs(standaloneMeasure.sheetHeight - pushedMeasure.sheetHeight) <= Self.heightTolerance,
      "Expected standalone Measure Tool (\(standaloneMeasure)) to match pushed Measure Tool (\(pushedMeasure))"
    )
  }

  @Test("Popping Point Information after expanding to large detent restores callout height and bar alignment")
  func pointInfoPopRestoresCalloutHeight() async throws {
    let harness = try await makeHarness()
    defer { harness.tearDown() }

    let coord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15)

    harness.appViewModel.isGloveModeEnabled = false
    harness.chartViewModel.calloutViewModel.beginAiming(at: coord, needsCentering: false)
    let baseline = try await waitForSettledSheet(from: harness.hostVC, context: "point info baseline")

    // Present Point Information and expand sheet to `.large`
    harness.chartViewModel.calloutViewModel.presentPointInfo()
    let pointInfoInitial = try await waitForSettledSheet(from: harness.hostVC, context: "point info initial")
    if let sheetController = harness.hostVC.presentedViewController?.sheetPresentationController {
      sheetController.animateChanges {
        sheetController.selectedDetentIdentifier = .large
      }
    }
    let expandedPointInfo = try await waitForSettledSheet(from: harness.hostVC, context: "point info expanded")

    // Pop back to callout
    harness.chartViewModel.calloutViewModel.dismissPointInfo()
    let afterPointInfoPop = try await waitForSettledSheet(from: harness.hostVC, context: "after popping Point Information")
    expectNavBarAligned(afterPointInfoPop, context: "after popping expanded Point Information")

    harness.chartViewModel.calloutViewModel.dismiss()
    try await waitForDismissal(from: harness.hostVC)

    #expect(
      expandedPointInfo.sheetHeight > pointInfoInitial.sheetHeight + 100.0,
      "Expected Point Information sheet to expand to large detent (\(expandedPointInfo) vs \(pointInfoInitial))"
    )
    #expect(
      abs(afterPointInfoPop.sheetHeight - baseline.sheetHeight) <= Self.heightTolerance,
      "Expected sheet height after popping Point Information (\(afterPointInfoPop)) to match baseline (\(baseline))"
    )
    #expect(
      abs(afterPointInfoPop.rootSafeAreaTop - baseline.rootSafeAreaTop) <= 1.0,
      "Expected safeAreaTop after popping Point Information (\(afterPointInfoPop)) to match baseline (\(baseline))"
    )
  }
}

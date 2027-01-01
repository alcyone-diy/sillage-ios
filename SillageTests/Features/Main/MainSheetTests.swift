//
//  MainSheetTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("MainSheet Presentation Resolution")
struct MainSheetTests {

  @Test
  func resolveActiveSheetReturnsNilWhenNoModalIsActive() {
    let sheet = ContentView.resolveActiveSheet(
      permissionGate: nil,
      waypointDraft: nil,
      isChecklistsPresented: false
    )
    #expect(sheet == nil)
  }

  @Test
  func resolveActiveSheetYieldsNilImmediatelyWhenAnchorAlertIsPresented() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: draft,
        isChecklistsPresented: true,
        isAnchorAlertPresented: true
      ) == nil
    )
  }

  @Test
  func resolveActiveSheetMapsEachIndividualModal() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: nil,
        isChecklistsPresented: false
      ) == .permissionGate(gate)
    )
    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: draft,
        isChecklistsPresented: false
      ) == .waypointDraft(draft)
    )
    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: nil,
        isChecklistsPresented: true
      ) == .activeChecklists
    )
  }

  @Test
  func resolveActiveSheetEnforcesDeterministicPriority() {
    let gate: PermissionGateType = .location(trigger: .mapTracking)
    let draft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )

    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: gate,
        waypointDraft: draft,
        isChecklistsPresented: true
      ) == .permissionGate(gate)
    )
    #expect(
      ContentView.resolveActiveSheet(
        permissionGate: nil,
        waypointDraft: draft,
        isChecklistsPresented: true
      ) == .waypointDraft(draft)
    )
  }

  @Test
  func dismissSheetClearsOnlyMatchingState() throws {
    var gate: PermissionGateType? = .location(trigger: .mapTracking)
    var draft: CoordinateWrapper? = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Port"
    )
    var dismissedChecklistsCount = 0

    ContentView.dismissSheet(
      .permissionGate(.location(trigger: .mapTracking)),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(gate == nil)
    #expect(draft != nil)
    #expect(dismissedChecklistsCount == 0)

    let activeDraft = try #require(draft)
    ContentView.dismissSheet(
      .waypointDraft(activeDraft),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(draft == nil)
    #expect(dismissedChecklistsCount == 0)

    ContentView.dismissSheet(
      .activeChecklists,
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(dismissedChecklistsCount == 1)
  }

  @Test
  func dismissSheetIgnoresStalePermissionGateOrWaypointDraftIdentity() {
    let newerGate: PermissionGateType = .motion
    let olderGate: PermissionGateType = .location(trigger: .mapTracking)
    let newerDraft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20),
      defaultName: "Newer"
    )
    let olderDraft = CoordinateWrapper(
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15),
      defaultName: "Older"
    )

    var gate: PermissionGateType? = newerGate
    var draft: CoordinateWrapper? = newerDraft
    var dismissedChecklistsCount = 0

    ContentView.dismissSheet(
      .permissionGate(olderGate),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(gate == newerGate)

    ContentView.dismissSheet(
      .waypointDraft(olderDraft),
      permissionGate: &gate,
      waypointDraft: &draft,
      onDismissChecklists: { dismissedChecklistsCount += 1 }
    )
    #expect(draft == newerDraft)
    #expect(dismissedChecklistsCount == 0)
  }

  @Test
  func mainSheetIdentifiersAreDistinctAcrossCasesAndDrafts() {
    let gateA = ContentView.MainSheet.permissionGate(.location(trigger: .mapTracking))
    let gateB = ContentView.MainSheet.permissionGate(.motion)
    let draftA = ContentView.MainSheet.waypointDraft(
      CoordinateWrapper(coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15), defaultName: "A")
    )
    let draftB = ContentView.MainSheet.waypointDraft(
      CoordinateWrapper(coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.15), defaultName: "B")
    )
    let checklists = ContentView.MainSheet.activeChecklists

    let ids = Set([gateA.id, gateB.id, draftA.id, draftB.id, checklists.id])
    #expect(ids.count == 5)
  }

  @Test
  func commandSheetYieldsImmediatelyWhenAnchorAlertEscalatesFromSilencedDragging() {
    // 1. GPS alarm silenced (`status == .dragging`, `isAlertSilenced == true`): alert cover hidden, Command Panel sheet allowed.
    let silencedAlertActive = ContentView.isAnchorAlertPresented(status: .dragging, isAlertSilenced: true)
    #expect(silencedAlertActive == false)
    #expect(
      ContentView.isCommandSheetPresented(
        isLocalSheetPresented: true,
        isAnchorAlertPresented: silencedAlertActive
      ) == true
    )

    // 2. Escalation to `.distanceExceeded` flips `isAlertSilenced` back to `false` while `status` stays `.dragging`:
    //    alert cover activates AND Command Panel sheet yields on the same render pass so UIKit never blocks the alert.
    let escalatedAlertActive = ContentView.isAnchorAlertPresented(status: .dragging, isAlertSilenced: false)
    #expect(escalatedAlertActive == true)
    #expect(
      ContentView.isCommandSheetPresented(
        isLocalSheetPresented: true,
        isAnchorAlertPresented: escalatedAlertActive
      ) == false
    )
  }

  @Test
  func floatingCardImportAlertAndNotificationIntentsYieldWhenAnchorAlertIsActive() {
    // 1. iPad / foldable floating card unmounts immediately while `AnchorAlertView` is active.
    #expect(
      ContentView.isFloatingCardPresented(
        presentation: .floatingCard,
        activePanel: .command,
        isAnchorAlertPresented: false
      ) == true
    )
    #expect(
      ContentView.isFloatingCardPresented(
        presentation: .floatingCard,
        activePanel: .command,
        isAnchorAlertPresented: true
      ) == false
    )
    #expect(
      ContentView.isFloatingCardPresented(
        presentation: .nativeSheet,
        activePanel: .command,
        isAnchorAlertPresented: false
      ) == false
    )

    // 2. Root chart import alert yields immediately while `AnchorAlertView` is active.
    #expect(ContentView.isImportErrorAlertPresented(showImportError: true, isAnchorAlertPresented: false) == true)
    #expect(ContentView.isImportErrorAlertPresented(showImportError: true, isAnchorAlertPresented: true) == false)

    // 3. Notification / Live Activity deep-links (including `.barometerDrop`) never arm a panel beneath `AnchorAlertView`.
    for intent in [NotificationIntent.anchorDragging, .anchorWatch, .anchorGPSDegraded, .barometerDrop] {
      #expect(ContentView.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: true) == false)
      #expect(ContentView.shouldDispatchNotificationIntent(intent, isAnchorAlertPresented: false) == true)
    }
  }

  @Test
  func rootHUDConfirmationAndAlertsYieldImmediatelyWhenAnchorAlertIsActive() {
    let silencedAlertActive = ContentView.isAnchorAlertPresented(status: .dragging, isAlertSilenced: true)
    let activeAlert = ContentView.isAnchorAlertPresented(status: .dragging, isAlertSilenced: false)

    // 1. VitalTelemetryHUD reset confirmation dialog yields on the same render pass as `AnchorAlertView`.
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      VitalTelemetryHUD.isResetConfirmationPresented(
        showResetConfirmation: false,
        isSuppressed: false
      ) == false
    )

    // 2. RouteBuilderHUD discard and save-error alerts yield on the same render pass as `AnchorAlertView`.
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      RouteBuilderHUD.isDiscardConfirmationPresented(
        showDiscardConfirmation: false,
        isSuppressed: false
      ) == false
    )

    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: true,
        isSuppressed: silencedAlertActive
      ) == true
    )
    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: true,
        isSuppressed: activeAlert
      ) == false
    )
    #expect(
      RouteBuilderHUD.isSaveErrorAlertPresented(
        hasSaveError: false,
        isSuppressed: false
      ) == false
    )

    // 3. Silenced anchor-drag status capsule is visible only when dragging has been silenced.
    #expect(ContentView.isSilencedAnchorDragBannerVisible(status: .dragging, isAlertSilenced: true) == true)
    #expect(ContentView.isSilencedAnchorDragBannerVisible(status: .dragging, isAlertSilenced: false) == false)
    #expect(ContentView.isSilencedAnchorDragBannerVisible(status: .armed, isAlertSilenced: true) == false)
    #expect(ContentView.isSilencedAnchorDragBannerVisible(status: .inactive, isAlertSilenced: false) == false)
  }
}

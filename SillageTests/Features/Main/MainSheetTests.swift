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
}

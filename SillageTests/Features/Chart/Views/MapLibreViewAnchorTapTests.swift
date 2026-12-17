//
//  MapLibreViewAnchorTapTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("MapLibreView Anchor Icon Tap Tests")
struct MapLibreViewAnchorTapTests {

  private let anchorCoordinate = CLLocationCoordinate2D(latitude: 43.2965, longitude: 5.3698)
  private let anchorScreenPoint = CGPoint(x: 200, y: 300)

  private func makeAnchor(
    status: AnchorVisualStatus = .dropped,
    coordinate: CLLocationCoordinate2D? = nil
  ) -> AnchorVisualState {
    AnchorVisualState(
      status: status,
      pointCoordinate: coordinate ?? anchorCoordinate,
      radius: Measurement(value: 30, unit: .meters),
      vesselCoordinate: nil
    )
  }

  @Test("Standard and Glove Mode hit radii govern anchor tap detection")
  func hitRadiusRespectsGloveMode() {
    let standardRadius = MarineTheme.standard.metrics.mapHandleHitRadius // 36pt
    let gloveRadius = MarineTheme.gloveMode.metrics.mapHandleHitRadius   // 48pt
    let anchor = makeAnchor(status: .dropped)

    // Direct hit on center
    #expect(
      MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: anchor,
        interactionState: .browsing,
        hitRadius: standardRadius,
        project: { _ in anchorScreenPoint }
      )
    )

    // Exact boundary of standard radius -> hit
    #expect(
      MapLibreView.isAnchorIconHit(
        at: CGPoint(x: anchorScreenPoint.x + standardRadius, y: anchorScreenPoint.y),
        anchor: anchor,
        interactionState: .browsing,
        hitRadius: standardRadius,
        project: { _ in anchorScreenPoint }
      )
    )

    // 44pt away: misses in standard mode (36pt), hits in Glove Mode (48pt)
    let gloveReachPoint = CGPoint(x: anchorScreenPoint.x + 44, y: anchorScreenPoint.y)
    #expect(
      !MapLibreView.isAnchorIconHit(
        at: gloveReachPoint,
        anchor: anchor,
        interactionState: .browsing,
        hitRadius: standardRadius,
        project: { _ in anchorScreenPoint }
      )
    )
    #expect(
      MapLibreView.isAnchorIconHit(
        at: gloveReachPoint,
        anchor: anchor,
        interactionState: .browsing,
        hitRadius: gloveRadius,
        project: { _ in anchorScreenPoint }
      )
    )

    // Beyond Glove Mode radius -> miss
    #expect(
      !MapLibreView.isAnchorIconHit(
        at: CGPoint(x: anchorScreenPoint.x + gloveRadius + 1, y: anchorScreenPoint.y),
        anchor: anchor,
        interactionState: .browsing,
        hitRadius: gloveRadius,
        project: { _ in anchorScreenPoint }
      )
    )
  }

  @Test("Only dropped anchor statuses (.dropped, .armed, .dragging) are tappable; .setup and nil are ignored")
  func anchorStatusFiltering() {
    let hitRadius = MarineTheme.standard.metrics.mapHandleHitRadius

    for status in [AnchorVisualStatus.dropped, .armed, .dragging] {
      #expect(
        MapLibreView.isAnchorIconHit(
          at: anchorScreenPoint,
          anchor: makeAnchor(status: status),
          interactionState: .browsing,
          hitRadius: hitRadius,
          project: { _ in anchorScreenPoint }
        )
      )
    }

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: makeAnchor(status: .setup),
        interactionState: .browsing,
        hitRadius: hitRadius,
        project: { _ in anchorScreenPoint }
      )
    )

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: nil,
        interactionState: .browsing,
        hitRadius: hitRadius,
        project: { _ in anchorScreenPoint }
      )
    )
  }

  @Test("Anchor tap is accepted in browsing and callout modes, and blocked in active tools and Focus Mode")
  func interactionStateGating() {
    let hitRadius = MarineTheme.standard.metrics.mapHandleHitRadius
    let anchor = makeAnchor(status: .armed)

    for allowedState in [ChartInteractionState.browsing, .callout] {
      #expect(
        MapLibreView.isAnchorIconHit(
          at: anchorScreenPoint,
          anchor: anchor,
          interactionState: allowedState,
          hitRadius: hitRadius,
          project: { _ in anchorScreenPoint }
        )
      )
    }

    let blockedStates: [ChartInteractionState] = [
      .measuring,
      .selectingOfflineRegion,
      .adjustingAnchor,
      .preparingDropAnchor,
      .pickingPosition(snapsToWaypoints: false),
      .pickingPosition(snapsToWaypoints: true),
      .buildingRoute
    ]

    for blockedState in blockedStates {
      #expect(
        !MapLibreView.isAnchorIconHit(
          at: anchorScreenPoint,
          anchor: anchor,
          interactionState: blockedState,
          hitRadius: hitRadius,
          project: { _ in anchorScreenPoint }
        )
      )
    }
  }

  @Test("Invalid coordinates, negative hit radius, and non-finite projections return false")
  func defensiveGeometryGuards() {
    let hitRadius = MarineTheme.standard.metrics.mapHandleHitRadius

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: makeAnchor(status: .dropped, coordinate: kCLLocationCoordinate2DInvalid),
        interactionState: .browsing,
        hitRadius: hitRadius,
        project: { _ in anchorScreenPoint }
      )
    )

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: makeAnchor(status: .dropped),
        interactionState: .browsing,
        hitRadius: -1,
        project: { _ in anchorScreenPoint }
      )
    )

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: makeAnchor(status: .dropped),
        interactionState: .browsing,
        hitRadius: hitRadius,
        project: { _ in CGPoint(x: CGFloat.nan, y: 300) }
      )
    )

    #expect(
      !MapLibreView.isAnchorIconHit(
        at: anchorScreenPoint,
        anchor: makeAnchor(status: .dropped),
        interactionState: .browsing,
        hitRadius: hitRadius,
        project: { _ in CGPoint(x: 200, y: CGFloat.infinity) }
      )
    )
  }
}

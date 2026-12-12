//
//  MapControlsLayoutTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

/// Screen values are the ones the iPhone Duo simulator reports.
@MainActor
final class MapControlsLayoutTests: XCTestCase {
  private let allControls = Set(MapControl.allCases)

  private func outerScreen(statusHeight: CGFloat = 174) -> MapControlsLayout.Screen {
    MapControlsLayout.Screen(
      size: CGSize(width: 466, height: 678),
      leadingInset: 0,
      trailingInset: 84,
      bottomInset: 34,
      occlusions: [CGRect(x: 382, y: 0, width: 84, height: statusHeight)],
      folds: [],
      isFoldable: false
    )
  }

  private func layout(
    _ screen: MapControlsLayout.Screen,
    controls: Set<MapControl>? = nil,
    diameter: CGFloat = 66,
    topLimit: CGFloat = 80,
    bottomClearance: CGFloat = 0
  ) -> MapControlsLayout? {
    MapControlsLayout(
      screen: screen,
      controls: controls ?? allControls,
      diameter: diameter,
      spacing: 16,
      topLimit: topLimit,
      bottomClearance: bottomClearance
    )
  }

  func testOuterScreen_AllControlsStackInSideColumn() throws {
    let centers = try XCTUnwrap(layout(outerScreen())).centers

    XCTAssertEqual(centers.count, 5)
    XCTAssertTrue(centers.values.allSatisfy { $0.x == 418 })
    XCTAssertEqual(centers[.command]?.y, 611)
    XCTAssertEqual(centers[.checklist]?.y, 283)
  }

  func testLiveActivity_OnlyLastControlLeavesColumn_PermanentOnesDoNotMove() throws {
    let before = try XCTUnwrap(layout(outerScreen())).centers
    let after = try XCTUnwrap(layout(outerScreen(statusHeight: 264))).centers

    for control in [MapControl.command, .location, .compass, .route] {
      XCTAssertEqual(after[control], before[control])
    }
    XCTAssertEqual(after[.checklist], CGPoint(x: 333, y: 611))
  }

  func testLiveActivity_StandardSizeStillFitsInColumn() throws {
    let centers = try XCTUnwrap(layout(outerScreen(statusHeight: 264), diameter: 44)).centers

    XCTAssertTrue(centers.values.allSatisfy { $0.x == 418 })
  }

  func testRegularPhone_KeepsDefaultLayout() {
    var screen = outerScreen()
    screen.size = CGSize(width: 402, height: 874)
    screen.trailingInset = 0
    screen.occlusions = []

    XCTAssertNil(layout(screen))
  }

  func testButtonWiderThanColumn_KeepsDefaultLayout() {
    XCTAssertNil(layout(outerScreen(), diameter: 90))
  }

  func testLeadingColumn_IsUsedWhenTheSystemPutsItThere() throws {
    var screen = outerScreen()
    screen.leadingInset = 84
    screen.trailingInset = 0
    screen.occlusions = [CGRect(x: 0, y: 0, width: 84, height: 174)]

    let centers = try XCTUnwrap(layout(screen)).centers
    XCTAssertTrue(centers.values.allSatisfy { $0.x == 48 })
  }

  func testUnfoldedPortrait_StacksOnTrailingEdge_AndAvoidsFold() throws {
    let fold = CGRect(x: 0, y: 700, width: 669, height: 40)
    let screen = MapControlsLayout.Screen(
      size: CGSize(width: 669, height: 951),
      leadingInset: 0,
      trailingInset: 0,
      bottomInset: 34,
      occlusions: [CGRect(x: 525, y: 0, width: 144, height: 82)],
      folds: [fold],
      isFoldable: true
    )

    let centers = try XCTUnwrap(layout(screen, topLimit: 200)).centers
    XCTAssertEqual(centers.count, 5)
    XCTAssertTrue(centers.values.allSatisfy { $0.x == 620 })
    for center in centers.values {
      XCTAssertFalse(fold.intersects(CGRect(x: center.x - 33, y: center.y - 33, width: 66, height: 66)))
    }
  }

  func testActionCard_ControlsSitAboveIt() throws {
    let centers = try XCTUnwrap(
      layout(outerScreen(), controls: [.location, .compass], bottomClearance: 210)
    ).centers

    XCTAssertEqual(centers[.location]?.y, 678 - 210 - 16 - 33)
  }
}

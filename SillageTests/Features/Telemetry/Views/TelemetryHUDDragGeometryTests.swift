//
//  TelemetryHUDDragGeometryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

@MainActor
final class TelemetryHUDDragGeometryTests: XCTestCase {

  private func makeGeometry() -> TelemetryHUDDragGeometry {
    let geometry = TelemetryHUDDragGeometry()
    geometry.hudFrame = CGRect(x: 0, y: 0, width: 375, height: 120)
    geometry.hudCellFrames = [
      "SOG": CGRect(x: 0, y: 10, width: 88, height: 44),
      "COG": CGRect(x: 96, y: 10, width: 88, height: 44),
      // Left behind by an instrument now in the tray (frames are never purged).
      "XTE": CGRect(x: 192, y: 10, width: 88, height: 44),
    ]
    geometry.trayFrame = CGRect(x: 0, y: 140, width: 375, height: 100)
    return geometry
  }

  func testTarget_OverHUDCell_ReturnsCell() {
    let geometry = makeGeometry()
    XCTAssertEqual(geometry.target(at: CGPoint(x: 120, y: 30), hudCellIDs: ["SOG", "COG"]), .cell("COG"))
  }

  func testTarget_OverStaleFrameOfTrayInstrument_ReturnsHUD() {
    let geometry = makeGeometry()
    XCTAssertEqual(geometry.target(at: CGPoint(x: 200, y: 30), hudCellIDs: ["SOG", "COG"]), .hud)
  }

  func testTarget_InGapBetweenCells_ReturnsHUD() {
    let geometry = makeGeometry()
    XCTAssertEqual(geometry.target(at: CGPoint(x: 92, y: 30), hudCellIDs: ["SOG", "COG"]), .hud)
  }

  func testTarget_OverTray_ReturnsTray() {
    let geometry = makeGeometry()
    XCTAssertEqual(geometry.target(at: CGPoint(x: 50, y: 180), hudCellIDs: ["SOG", "COG"]), .tray)
  }

  func testTarget_OverChart_ReturnsNil() {
    let geometry = makeGeometry()
    XCTAssertNil(geometry.target(at: CGPoint(x: 50, y: 400), hudCellIDs: ["SOG", "COG"]))
  }

  func testTarget_WithoutAnyFrame_ReturnsNil() {
    XCTAssertNil(TelemetryHUDDragGeometry().target(at: .zero, hudCellIDs: ["SOG"]))
  }

  func testNearestHUDCell_InGapBetweenCells_ReturnsClosestActiveCell() {
    let geometry = makeGeometry()
    // SOG center is x=44, COG center is x=140; x=90 is closer to SOG, x=94 is closer to COG.
    XCTAssertEqual(geometry.nearestHUDCell(to: CGPoint(x: 90, y: 30), hudCellIDs: ["SOG", "COG"]), "SOG")
    XCTAssertEqual(geometry.nearestHUDCell(to: CGPoint(x: 94, y: 30), hudCellIDs: ["SOG", "COG"]), "COG")
  }

  func testNearestHUDCell_IgnoresStaleFramesNotInActiveIDs() {
    let geometry = makeGeometry()
    // XTE frame is at x=192..280, but XTE is not active so COG must win.
    XCTAssertEqual(geometry.nearestHUDCell(to: CGPoint(x: 220, y: 30), hudCellIDs: ["SOG", "COG"]), "COG")
  }
}

//
//  TelemetryMetricOrderingTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

final class TelemetryMetricOrderingTests: XCTestCase {
  private let list: [TelemetryMetric] = [.sog, .cog, .btw, .rng]

  func testMoveTowardsStartTakesTargetPosition() {
    XCTAssertEqual(list.telemetryMoving(.rng, onto: .sog), [.rng, .sog, .cog, .btw])
  }

  func testMoveTowardsEndTakesTargetPosition() {
    XCTAssertEqual(list.telemetryMoving(.sog, onto: .rng), [.cog, .btw, .rng, .sog])
  }

  func testMoveOntoItselfOrUnknownIsNoOp() {
    XCTAssertEqual(list.telemetryMoving(.cog, onto: .cog), list)
    XCTAssertEqual(list.telemetryMoving(.xte, onto: .cog), list)
    XCTAssertEqual(list.telemetryMoving(.cog, onto: .xte), list)
  }

  func testMoveNeverLosesNorDuplicates() {
    for a in list {
      for b in list {
        XCTAssertEqual(Set(list.telemetryMoving(a, onto: b)), Set(list))
        XCTAssertEqual(list.telemetryMoving(a, onto: b).count, list.count)
      }
    }
  }

  func testInsertBeforeTarget() {
    XCTAssertEqual(list.telemetryInserting(.xte, before: .cog), [.sog, .xte, .cog, .btw, .rng])
    XCTAssertEqual(list.telemetryInserting(.xte, before: .sog), [.xte, .sog, .cog, .btw, .rng])
  }

  func testInsertAtEndWhenNoTargetOrUnknownTarget() {
    XCTAssertEqual(list.telemetryInserting(.xte, before: nil), list + [.xte])
    XCTAssertEqual(list.telemetryInserting(.xte, before: .ttg), list + [.xte])
  }

  func testInsertExistingIsNoOp() {
    XCTAssertEqual(list.telemetryInserting(.cog, before: .sog), list)
  }

  func testRemoveClosesUp() {
    XCTAssertEqual(list.telemetryRemoving(.cog), [.sog, .btw, .rng])
    XCTAssertEqual(list.telemetryRemoving(.xte), list)
    XCTAssertEqual([TelemetryMetric.sog].telemetryRemoving(.sog), [])
  }
}

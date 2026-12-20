//
//  MarineCoordinateMaskStripTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

@MainActor
@Suite("MarineCoordinateMaskStrip Tests")
struct MarineCoordinateMaskStripTests {

  private let sampleFrames: [Int: CGRect] = [
    0: CGRect(x: 0, y: 0, width: 32, height: 46),
    1: CGRect(x: 35, y: 0, width: 32, height: 46),
    2: CGRect(x: 84, y: 0, width: 32, height: 46),
    3: CGRect(x: 119, y: 0, width: 32, height: 46),
    4: CGRect(x: 162, y: 0, width: 32, height: 46),
    5: CGRect(x: 197, y: 0, width: 32, height: 46),
    6: CGRect(x: 232, y: 0, width: 32, height: 46)
  ]

  @Test func directHitInsideTileReturnsExactSlot() {
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 100, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 2)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 250, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 6)
  }

  @Test func touchInGapOrPunctuationSnapsToNearestTile() {
    // Midpoints: slot 1 midX = 51, slot 2 midX = 100 (midpoint between them = 75.5)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 70, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 1)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 80, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 2)
    // Decimal dot gap between slot 3 (midX = 135) and slot 4 (midX = 178)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 155, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 3)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 158, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 4)
  }

  @Test func touchBeyondStripEdgesClampsToFirstOrLastSlot() {
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: -20, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 350, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == 6)
  }

  @Test func fallsBackToProportionalMappingBeforeGeometryMeasurement() {
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 0, tileFrames: [:], stripWidth: 280, slotCount: 7) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 140, tileFrames: [:], stripWidth: 280, slotCount: 7) == 3)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 280, tileFrames: [:], stripWidth: 280, slotCount: 7) == 6)

    // With 1 leading placeholder (Latitude aligned to 8 Longitude columns):
    // column 0 (placeholder) and column 1 (slot 0) both resolve to slot 0; later columns shift by -1.
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: [:], stripWidth: 320, slotCount: 7, leadingPlaceholderCount: 1) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 60, tileFrames: [:], stripWidth: 320, slotCount: 7, leadingPlaceholderCount: 1) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 100, tileFrames: [:], stripWidth: 320, slotCount: 7, leadingPlaceholderCount: 1) == 1)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 310, tileFrames: [:], stripWidth: 320, slotCount: 7, leadingPlaceholderCount: 1) == 6)

    // Negative placeholder counts clamp safely to 0.
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 0, tileFrames: [:], stripWidth: 280, slotCount: 7, leadingPlaceholderCount: -2) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 140, tileFrames: [:], stripWidth: 280, slotCount: 7, leadingPlaceholderCount: -2) == 3)
  }

  @Test func tapInLeadingPlaceholderRegionWithMeasuredFramesSelectsFirstSlot() {
    // Latitude frames shifted right by one placeholder column (35 pt).
    let shiftedFrames = sampleFrames.mapValues { $0.offsetBy(dx: 35, dy: 0) }
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: shiftedFrames, stripWidth: 305, slotCount: 7, leadingPlaceholderCount: 1) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 50, tileFrames: shiftedFrames, stripWidth: 305, slotCount: 7, leadingPlaceholderCount: 1) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 80, tileFrames: shiftedFrames, stripWidth: 305, slotCount: 7, leadingPlaceholderCount: 1) == 1)
  }

  @Test func proportionalFallbackClampsOutOfBoundsAndExtremeRatiosSafely() {
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: -50, tileFrames: [:], stripWidth: 280, slotCount: 7) == 0)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 500, tileFrames: [:], stripWidth: 280, slotCount: 7) == 6)
    // Tiny positive stripWidth produces a huge or infinite x / stripWidth ratio that must clamp instead of trapping.
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 100, tileFrames: [:], stripWidth: .leastNonzeroMagnitude, slotCount: 7) == 6)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: -100, tileFrames: [:], stripWidth: .leastNonzeroMagnitude, slotCount: 7) == 0)
  }

  @Test func ignoresDegenerateFramesAndStaleIndicesBeyondSlotCount() {
    let degenerateOnly: [Int: CGRect] = [
      0: CGRect(x: 0, y: 0, width: 0, height: 46),
      1: CGRect(x: 35, y: 0, width: 0, height: 46)
    ]
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 140, tileFrames: degenerateOnly, stripWidth: 280, slotCount: 7) == 3)

    var withStaleTail = sampleFrames
    withStaleTail[7] = CGRect(x: 267, y: 0, width: 32, height: 46)
    withStaleTail[8] = CGRect(x: 302, y: 0, width: 32, height: 46)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 280, tileFrames: withStaleTail, stripWidth: 340, slotCount: 7) == 6)
  }

  @Test func rejectsInvalidInputsGracefully() {
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: sampleFrames, stripWidth: 270, slotCount: 0) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: .nan, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: .infinity, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: -.infinity, tileFrames: sampleFrames, stripWidth: 270, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: [:], stripWidth: 0, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: [:], stripWidth: -10, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: [:], stripWidth: .infinity, slotCount: 7) == nil)
    #expect(MarineCoordinateMaskStrip.slotIndex(atX: 10, tileFrames: [:], stripWidth: .nan, slotCount: 7) == nil)
  }

  // MARK: - Scrub Axis Lock

  @Test func scrubAxisRemainsUndecidedBelowThreshold() {
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: 7.9, height: 0),
        threshold: 8
      ) == .undecided
    )
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: -4, height: 7.5),
        threshold: 8
      ) == .undecided
    )
  }

  @Test func scrubAxisLocksHorizontalOrVerticalOnFirstThresholdCrossing() {
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: 8, height: 3),
        threshold: 8
      ) == .horizontalScrub
    )
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: -12, height: 12),
        threshold: 8
      ) == .horizontalScrub
    )
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: 4, height: -9),
        threshold: 8
      ) == .verticalScroll
    )
  }

  @Test func scrubAxisLockDoesNotFlipAfterVerticalOrHorizontalDrift() {
    // Once locked into horizontal scrubbing, vertical finger drift must not abort scrubbing.
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .horizontalScrub,
        translation: CGSize(width: 10, height: 60),
        threshold: 8
      ) == .horizontalScrub
    )
    // Once locked into vertical scrolling, diagonal curving must not accidentally hijack the cursor.
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .verticalScroll,
        translation: CGSize(width: 80, height: 12),
        threshold: 8
      ) == .verticalScroll
    )
  }

  @Test func scrubAxisRejectsNonFiniteInputs() {
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: CGFloat.nan, height: 10),
        threshold: 8
      ) == .undecided
    )
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: 10, height: CGFloat.infinity),
        threshold: 8
      ) == .undecided
    )
    #expect(
      MarineCoordinateMaskStrip.resolveScrubAxis(
        current: .undecided,
        translation: CGSize(width: 10, height: 0),
        threshold: -1
      ) == .undecided
    )
  }
}

//
//  FloatingCardLayoutTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Testing
@testable import Sillage

struct FloatingCardLayoutTests {
  private let layout = FloatingCardLayout(availableHeight: 1000)

  @Test func mediumIsHalfTheRoom() {
    #expect(layout.mediumHeight == 500)
    #expect(layout.largeHeight == 1000)
  }

  /// A zero-height window (transient resize) must not produce negative heights.
  @Test func emptyRoomKeepsHeightsNonNegative() {
    let empty = FloatingCardLayout(availableHeight: -10)
    #expect(empty.mediumHeight == 0)
    #expect(empty.largeHeight == 0)
  }

  @Test func heightFollowsTheFingerBetweenMediumAndLarge() {
    #expect(layout.geometry(from: .large, translation: 100) == (900, 0))
    #expect(layout.geometry(from: .medium, translation: -300) == (800, 0))
    #expect(layout.geometry(from: .large, translation: -50) == (1000, 0))
  }

  /// Below medium the card slides down towards closing instead of squeezing its content.
  @Test func cardSlidesDownBelowMedium() {
    #expect(layout.geometry(from: .medium, translation: 120) == (500, 120))
  }

  @Test func slowReleaseSettlesOnTheNearestDetent() {
    #expect(layout.settle(from: .medium, translation: 50, velocity: 0) == .medium)
    #expect(layout.settle(from: .medium, translation: -300, velocity: 0) == .large)
    #expect(layout.settle(from: .large, translation: 300, velocity: 0) == .medium)
  }

  /// Like the iPhone sheet: a slow swipe down from medium closes once it passes the close threshold.
  @Test func slowSwipeDownFromMediumCloses() {
    #expect(layout.settle(from: .medium, translation: 200, velocity: 0) == nil)
    #expect(layout.settle(from: .medium, translation: 100, velocity: 0) == .medium)
  }

  @Test func quickUpwardFlickCountsEvenWithLittleTravel() {
    #expect(layout.settle(from: .medium, translation: -20, velocity: -2000) == .large)
  }

  /// Swiping down from any screen must close the panel in one gesture, also from the large detent with little travel.
  @Test func quickDownwardFlickClosesFromEveryDetent() {
    let velocity = MarineTheme.Metrics.floatingCardCloseVelocity
    for detent in FloatingCardDetent.allCases {
      #expect(layout.settle(from: detent, translation: 40, velocity: velocity) == nil)
    }
  }

  /// Just under the close speed, a release from large lands on medium instead of closing.
  @Test func downwardReleaseBelowCloseSpeedFromLargeLandsOnMedium() {
    let velocity = MarineTheme.Metrics.floatingCardCloseVelocity - 1
    #expect(layout.settle(from: .large, translation: 100, velocity: velocity) == .medium)
  }

  @Test func quickUpwardFlickNeverCloses() {
    #expect(layout.settle(from: .medium, translation: -40, velocity: -6000) == .large)
  }
}

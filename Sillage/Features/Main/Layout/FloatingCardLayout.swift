//
//  FloatingCardLayout.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics

/// Resting heights of the floating Command Panel card (iPad), the same two as the iPhone system sheet.
/// Why no collapsed bar as in Maps: the Command Panel is a menu opened for one action, not a persistent search card,
/// so a swipe down closes it like the iPhone sheet instead of parking a title bar over the chart.
enum FloatingCardDetent: Equatable, CaseIterable {
  case medium
  case large
}

/// Heights of the floating card and how a drag moves it between them or closes it.
struct FloatingCardLayout: Equatable {
  let mediumHeight: CGFloat
  let largeHeight: CGFloat

  /// Seconds of the release velocity added to the finger travel, so a quick flick counts even when the finger moved
  /// little.
  static let projectionDuration: CGFloat = 0.2

  /// - Parameter availableHeight: room for the card between its top and bottom margins.
  init(availableHeight: CGFloat) {
    largeHeight = max(availableHeight, 0)
    mediumHeight = largeHeight * MarineTheme.Metrics.floatingCardMediumFraction
  }

  func height(for detent: FloatingCardDetent) -> CGFloat {
    switch detent {
    case .medium: mediumHeight
    case .large: largeHeight
    }
  }

  /// Card geometry while a finger drags it `translation` points down (negative: up) from `detent`.
  /// Between medium and large the height follows the finger; below medium the whole card slides down (towards
  /// closing) instead of squeezing its content.
  func geometry(from detent: FloatingCardDetent, translation: CGFloat) -> (height: CGFloat, offset: CGFloat) {
    let target = height(for: detent) - translation
    return (min(max(target, mediumHeight), largeHeight), max(mediumHeight - target, 0))
  }

  /// Where the card rests after a drag released with this travel and velocity (points, points per second, positive
  /// down). `nil` closes the panel: a quick downward flick from any detent, or a drag that would take the card well
  /// below its medium height.
  func settle(from detent: FloatingCardDetent, translation: CGFloat, velocity: CGFloat) -> FloatingCardDetent? {
    if velocity >= MarineTheme.Metrics.floatingCardCloseVelocity { return nil }
    let projected = height(for: detent) - (translation + velocity * Self.projectionDuration)
    if projected < mediumHeight * MarineTheme.Metrics.floatingCardCloseThreshold { return nil }
    return abs(projected - largeHeight) < abs(projected - mediumHeight) ? .large : .medium
  }
}

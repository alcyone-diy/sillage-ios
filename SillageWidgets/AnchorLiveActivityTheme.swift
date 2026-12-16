//
//  AnchorLiveActivityTheme.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SillageLiveActivityShared
import SwiftUI
import WidgetKit

/// Visual urgency tier driving Live Activity night-OLED tokens across iPhone, StandBy, and Watch.
enum AnchorLiveActivitySeverity: Equatable, Sendable {
  case nominal
  case caution
  case critical

  static func resolve(
    for state: AnchorLiveActivityAttributes.ContentState,
    isStale: Bool
  ) -> AnchorLiveActivitySeverity {
    // Dragging stays critical even when the siren is muted or the display is stale so
    // an active drag alarm can never be visually downgraded.
    if state.watchStatus.isDragging {
      return .critical
    }
    if isStale || state.signalHealth != .nominal || state.isApproachingLimit {
      return .caution
    }
    return .nominal
  }
}

/// Dedicated marine night-OLED palette for `SillageWidgets`.
///
/// Intentionally separate from `MarineTheme.dayColors.anchorArmed` (`#2C3E50`), which
/// disappears against dark Lock Screen and OLED surfaces. Adapts automatically to
/// `widgetRenderingMode` (StandBy Night Mode / tinted Lock Screen) and `isLuminanceReduced`
/// (Always-On Display in a dark cabin).
struct AnchorLiveActivityPalette: Sendable {
  // Dedicated high-legibility night OLED pigments (never raw day navy #2C3E50).
  private static let obsidianBackground = Color(red: 0.043, green: 0.075, blue: 0.118) // #0B131E
  private static let crimsonAlertBackground = Color(red: 0.180, green: 0.031, blue: 0.039) // #2E080A
  private static let armedSeaCyan = Color(red: 0.220, green: 0.831, blue: 0.780) // #38D4C7
  private static let cautionAmber = Color(red: 0.961, green: 0.651, blue: 0.137) // #F5A623
  private static let criticalCoralRed = Color(red: 1.000, green: 0.271, blue: 0.227) // #FF453A
  private static let nightOffWhite = Color(red: 0.957, green: 0.969, blue: 0.980) // #F4F7FA
  private static let nightSlateSecondary = Color(red: 0.624, green: 0.690, blue: 0.769) // #9FB0C4

  let severity: AnchorLiveActivitySeverity
  let isFullColor: Bool
  let isLuminanceReduced: Bool

  init(
    severity: AnchorLiveActivitySeverity,
    renderingMode: WidgetRenderingMode,
    isLuminanceReduced: Bool
  ) {
    self.severity = severity
    self.isFullColor = renderingMode == .fullColor
    self.isLuminanceReduced = isLuminanceReduced
  }

  /// Dark neutral tint for armed watch and deep crimson alert wash for dragging (muted or not).
  static func backgroundTint(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> Color {
    state.watchStatus.isDragging ? crimsonAlertBackground : obsidianBackground
  }

  /// Foreground color for system Live Activity controls over the dark background tint.
  static var systemActionForeground: Color {
    nightOffWhite
  }

  var statusAccent: Color {
    guard isFullColor else {
      return .primary
    }
    let base: Color
    switch severity {
    case .nominal:
      base = Self.armedSeaCyan
    case .caution:
      base = Self.cautionAmber
    case .critical:
      base = Self.criticalCoralRed
    }
    guard isLuminanceReduced else { return base }
    switch severity {
    case .nominal:
      return base.opacity(0.68)
    case .caution:
      return base.opacity(0.74)
    case .critical:
      return base.opacity(0.86)
    }
  }

  var primaryText: Color {
    guard isFullColor else {
      return isLuminanceReduced ? .primary.opacity(0.78) : .primary
    }
    return isLuminanceReduced ? Self.nightOffWhite.opacity(0.76) : Self.nightOffWhite
  }

  var secondaryText: Color {
    guard isFullColor else {
      return .secondary
    }
    return isLuminanceReduced ? Self.nightSlateSecondary.opacity(0.62) : Self.nightSlateSecondary
  }

  var distanceForeground: Color {
    switch severity {
    case .nominal:
      return primaryText
    case .caution, .critical:
      return statusAccent
    }
  }

  // MARK: - Mini-Radar Tokens

  var radarWellFill: Color {
    guard isFullColor, !isLuminanceReduced else {
      return .clear
    }
    return Color.white.opacity(0.045)
  }

  var radarOuterRingStroke: Color {
    guard isFullColor else {
      return .primary.opacity(isLuminanceReduced ? 0.14 : 0.22)
    }
    return Color.white.opacity(isLuminanceReduced ? 0.12 : 0.16)
  }

  var radarSwingCircleFill: Color {
    guard isFullColor, !isLuminanceReduced else {
      return .clear
    }
    return statusAccent.opacity(severity == .critical ? 0.10 : 0.07)
  }

  var radarSwingCircleStroke: Color {
    statusAccent.opacity(isLuminanceReduced ? 0.72 : 0.92)
  }

  var radarAnchorCross: Color {
    primaryText.opacity(isLuminanceReduced ? 0.72 : 0.88)
  }

  var radarSwingTrail: Color {
    statusAccent.opacity(0.55)
  }

  var radarAccuracyHaloFill: Color {
    guard isFullColor, !isLuminanceReduced else {
      return .clear
    }
    return statusAccent.opacity(0.16)
  }

  var radarAccuracyHaloStroke: Color {
    statusAccent.opacity(isLuminanceReduced ? 0.35 : 0.48)
  }

  var radarVesselFill: Color {
    severity == .critical ? statusAccent : primaryText
  }

  var radarVesselStroke: Color {
    severity == .critical ? primaryText : statusAccent
  }

  var radarClampIndicator: Color {
    statusAccent
  }

  // MARK: - Banners & Action Controls

  var staleBannerForeground: Color {
    guard isFullColor else {
      return .primary
    }
    return isLuminanceReduced ? Self.cautionAmber.opacity(0.75) : Self.cautionAmber
  }

  var staleBannerBackground: Color {
    guard !isLuminanceReduced else {
      return .clear
    }
    guard isFullColor else {
      return .primary.opacity(0.14)
    }
    return Self.cautionAmber.opacity(0.16)
  }

  var staleBannerBorder: Color {
    staleBannerForeground.opacity(isLuminanceReduced ? 0.35 : 0.45)
  }

  var silenceButtonBackground: Color {
    guard !isLuminanceReduced else {
      return .clear
    }
    guard isFullColor else {
      return .primary.opacity(0.20)
    }
    return Self.criticalCoralRed
  }

  var silenceButtonForeground: Color {
    guard isFullColor else {
      return .primary
    }
    return isLuminanceReduced ? Self.criticalCoralRed.opacity(0.85) : .white
  }

  var silenceButtonBorder: Color {
    guard isLuminanceReduced || !isFullColor else {
      return .clear
    }
    return silenceButtonForeground.opacity(0.55)
  }
}

/// Shared semantic presentation copy & icons derived from `AnchorLiveActivityAttributes.ContentState`.
enum AnchorLiveActivityPresentation {
  static func statusSymbolName(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> String {
    state.watchStatus.isDragging ? "exclamationmark.triangle.fill" : "anchor"
  }

  static func statusTitle(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> LocalizedStringKey {
    if state.watchStatus.isDragging {
      return state.isMuted ? "DRAGGING — Siren muted" : "DRAGGING"
    }
    return "ANCHOR WATCH"
  }

  /// Concise status title for Apple Watch `.small` (which has no full stale banner).
  static func compactStatusTitle(
    for state: AnchorLiveActivityAttributes.ContentState,
    isStale: Bool
  ) -> LocalizedStringKey {
    if state.watchStatus.isDragging {
      return "DRAGGING"
    }
    if isStale {
      return "Display paused"
    }
    return "ANCHOR WATCH"
  }

  /// Concise status title for Dynamic Island Expanded leading (where `AnchorStaleBannerView`
  /// already surfaces stale status below, avoiding duplicate "Display paused" text).
  static func expandedStatusTitle(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> LocalizedStringKey {
    state.watchStatus.isDragging ? "DRAGGING" : "ANCHOR WATCH"
  }

  static func dragReasonText(
    for reason: AnchorLiveActivityAttributes.ContentState.DragReason
  ) -> LocalizedStringKey {
    switch reason {
    case .distanceExceeded:
      return "Outside safety radius"
    case .poorAccuracy:
      return "Poor GPS accuracy"
    case .gpsSignalLost:
      return "GPS signal lost"
    case .debugSimulation:
      return "Debug simulation"
    }
  }

  /// Contextual secondary status message (drag reason, signal health warning, or caution zone).
  static func secondaryStatusText(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> LocalizedStringKey? {
    if case .dragging(let reason) = state.watchStatus {
      return dragReasonText(for: reason)
    }
    switch state.signalHealth {
    case .uncertain:
      return "GPS waiting"
    case .degraded:
      return "GPS degraded"
    case .nominal:
      return state.isApproachingLimit ? "Near limit" : nil
    }
  }

  static func accessibilityStatusLabel(
    for state: AnchorLiveActivityAttributes.ContentState
  ) -> LocalizedStringKey {
    state.watchStatus.isDragging ? "Anchor dragging" : "Anchor watch"
  }
}

//
//  AnchorLiveActivityWidget.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import ActivityKit
import AppIntents
import Foundation
import SillageLiveActivityShared
import SwiftUI
import WidgetKit

/// Anchor watch Live Activity widget supporting Lock Screen, StandBy, Dynamic Island
/// (Compact, Minimal, Expanded), Always-On Display, and Apple Watch Smart Stack (`.small`).
struct AnchorLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    let deepLinkURL = AnchorLiveActivityDeepLink.anchorURL()
    return ActivityConfiguration(for: AnchorLiveActivityAttributes.self) { context in
      AnchorLiveActivityLockScreenView(
        state: context.state,
        isStale: context.isStale
      )
      .widgetURL(deepLinkURL)
      .activityBackgroundTint(AnchorLiveActivityPalette.backgroundTint(for: context.state))
      .activitySystemActionForegroundColor(AnchorLiveActivityPalette.systemActionForeground)
    } dynamicIsland: { context in
      let keylinePalette = AnchorLiveActivityPalette(
        severity: AnchorLiveActivitySeverity.resolve(for: context.state, isStale: context.isStale),
        renderingMode: .fullColor,
        isLuminanceReduced: false
      )
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          AnchorDynamicIslandExpandedLeadingView(
            state: context.state,
            isStale: context.isStale
          )
        }
        DynamicIslandExpandedRegion(.trailing) {
          AnchorDynamicIslandExpandedTrailingView(
            state: context.state,
            isStale: context.isStale
          )
        }
        DynamicIslandExpandedRegion(.bottom) {
          AnchorDynamicIslandExpandedBottomView(
            state: context.state,
            isStale: context.isStale
          )
        }
      } compactLeading: {
        AnchorDynamicIslandCompactLeadingView(
          state: context.state,
          isStale: context.isStale
        )
      } compactTrailing: {
        AnchorDynamicIslandCompactTrailingView(
          state: context.state,
          isStale: context.isStale
        )
      } minimal: {
        AnchorDynamicIslandMinimalView(
          state: context.state,
          isStale: context.isStale
        )
      }
      .keylineTint(keylinePalette.statusAccent)
      .widgetURL(deepLinkURL)
    }
    .supplementalActivityFamilies([.small])
  }
}

// MARK: - Dynamic Island Compact & Minimal

private struct AnchorDynamicIslandCompactLeadingView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: AnchorLiveActivityPresentation.statusSymbolName(for: state))
        .font(.system(.callout, weight: .semibold))
      if AnchorLiveActivityPresentation.showsAlarmOffIndicator(for: state) {
        Image(systemName: "bell.slash.fill")
          .font(.system(size: 9, weight: .semibold))
      }
    }
    .foregroundStyle(palette.statusAccent)
    .widgetAccentable()
    .dynamicTypeSize(.large)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        AnchorLiveActivityPresentation.accessibilityStatusLabel(for: state),
        bundle: .sillageLiveActivityShared
      )
    )
  }
}

private struct AnchorDynamicIslandCompactTrailingView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.locale) private var locale
  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  var body: some View {
    Group {
      if state.watchStatus == .droppedPendingPosition && state.distance == nil {
        Text("GPS", bundle: .sillageLiveActivityShared)
      } else {
        // Omit thousands grouping so four-digit imperial values (e.g. "1600 ft") fit cleanly
        // inside the compact Dynamic Island trailing pill without ellipsis truncation.
        Text(AnchorLiveActivityFormatters.compactAnchorDistance(state.distance, locale: locale))
      }
    }
    .font(.caption.weight(.semibold))
    .monospacedDigit()
    .foregroundStyle(palette.distanceForeground(for: state))
    .lineLimit(1)
    .minimumScaleFactor(0.6)
    .allowsTightening(true)
    .widgetAccentable(state.isDistanceAlert || state.isApproachingLimit)
    .dynamicTypeSize(.large)
  }
}

private struct AnchorDynamicIslandMinimalView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  private var ringProgress: CGFloat {
    guard state.watchStatus.isArmedOrAlarming else {
      return 0.0
    }
    if state.watchStatus.isAlarm {
      return 1.0
    }
    guard let ratio = state.distanceRadiusRatio else {
      return 0.0
    }
    return CGFloat(min(max(ratio, 0.0), 1.0))
  }

  var body: some View {
    ZStack {
      if state.watchStatus.isArmedOrAlarming {
        Circle()
          .stroke(palette.statusAccent.opacity(0.24), lineWidth: 2)
      } else {
        Circle()
          .stroke(
            palette.statusAccent.opacity(0.55),
            style: StrokeStyle(lineWidth: 1.75, lineCap: .round, dash: [2.5, 2.5])
          )
      }

      if ringProgress > 0 {
        Circle()
          .trim(from: 0, to: ringProgress)
          .stroke(
            palette.statusAccent,
            style: StrokeStyle(lineWidth: 2, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
      }

      Image(systemName: AnchorLiveActivityPresentation.statusSymbolName(for: state))
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(palette.statusAccent)
    }
    .padding(2)
    .widgetAccentable()
    .dynamicTypeSize(.large)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        AnchorLiveActivityPresentation.accessibilityStatusLabel(for: state),
        bundle: .sillageLiveActivityShared
      )
    )
  }
}

// MARK: - Dynamic Island Expanded

private struct AnchorDynamicIslandExpandedLeadingView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: AnchorLiveActivityPresentation.statusSymbolName(for: state))
        .font(.caption.weight(.bold))
      Text(
        AnchorLiveActivityPresentation.expandedStatusTitle(for: state),
        bundle: .sillageLiveActivityShared
      )
      .font(.caption.weight(.bold))
      .lineLimit(1)
      .minimumScaleFactor(0.75)

      if state.watchStatus.isAlarm && state.isMuted {
        Image(systemName: "bell.slash.fill")
          .font(.caption2)
          .accessibilityLabel(Text("Siren muted", bundle: .sillageLiveActivityShared))
      } else if AnchorLiveActivityPresentation.showsAlarmOffIndicator(for: state) {
        Image(systemName: "bell.slash.fill")
          .font(.caption2)
          .accessibilityLabel(Text("Alarm off", bundle: .sillageLiveActivityShared))
      }
    }
    .foregroundStyle(palette.statusAccent)
    .widgetAccentable()
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
  }
}

private struct AnchorDynamicIslandExpandedTrailingView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.locale) private var locale
  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  private var showsRelativeFixTimer: Bool {
    state.lastFixDate != nil && state.signalHealth == .uncertain && !isStale && !isLuminanceReduced
  }

  var body: some View {
    HStack(spacing: 6) {
      // Hide GPS accuracy while the live relative timer is active so the narrow Dynamic Island
      // trailing region (~110 pt) never collides or truncates the ticking counter.
      if !showsRelativeFixTimer,
         let accuracyText = AnchorLiveActivityFormatters.gpsAccuracy(state.gpsAccuracy, locale: locale) {
        Text(accuracyText)
          .font(.caption2.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(palette.accuracyForeground(for: state))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .widgetAccentable(state.isAccuracyAlert || state.signalHealth == .degraded)
      }

      if let lastFixDate = state.lastFixDate {
        AnchorFixTimestampView(
          date: lastFixDate,
          signalHealth: state.signalHealth,
          isStale: isStale,
          isLuminanceReduced: isLuminanceReduced,
          palette: palette
        )
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
  }
}

private struct AnchorDynamicIslandExpandedBottomView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.isLuminanceReduced) private var isLuminanceReduced
  @Environment(\.widgetRenderingMode) private var renderingMode

  private var palette: AnchorLiveActivityPalette {
    AnchorLiveActivityPalette(
      severity: AnchorLiveActivitySeverity.resolve(for: state, isStale: isStale),
      renderingMode: renderingMode,
      isLuminanceReduced: isLuminanceReduced
    )
  }

  private var radarSize: CGFloat {
    isStale && state.canSilenceAlarm ? 56 : 64
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if isStale {
        AnchorStaleBannerView(
          watchStatus: state.watchStatus,
          palette: palette,
          isCompact: true
        )
      }

      HStack(alignment: .center, spacing: 12) {
        AnchorMiniRadarView(
          state: state,
          palette: palette,
          isSimplified: isLuminanceReduced
        )
        .frame(width: radarSize, height: radarSize)

        VStack(alignment: .leading, spacing: 4) {
          AnchorDistanceOverRadiusText(
            state: state,
            palette: palette,
            primaryFont: .title3.weight(.bold),
            secondaryFont: .footnote.weight(.semibold)
          )

          expandedStatusDetail

          if state.canSilenceAlarm {
            AnchorSilenceSirenButton(palette: palette, isCompact: true, minHeight: 34)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.top, 2)
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
  }

  @ViewBuilder
  private var expandedStatusDetail: some View {
    // Muted state is already surfaced via `bell.slash.fill` in `.leading`, leaving this full
    // row dedicated to the drag reason or GPS health status without truncation.
    if let secondaryStatus = AnchorLiveActivityPresentation.secondaryStatusText(for: state) {
      Text(secondaryStatus, bundle: .sillageLiveActivityShared)
        .font(.caption.weight(.semibold))
        .foregroundStyle(palette.statusAccent)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .widgetAccentable()
    }
  }
}

// MARK: - Xcode Previews

#if DEBUG
private extension AnchorLiveActivityAttributes {
  static let previewAttributes = AnchorLiveActivityAttributes(
    sessionId: UUID(),
    startedAt: Date(timeIntervalSince1970: 1_750_000_000)
  )
}

private extension AnchorLiveActivityAttributes.ContentState {
  static let previewDroppedPending = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .droppedPendingPosition,
    isMuted: false,
    signalHealth: .uncertain,
    distanceMeters: nil,
    radiusMeters: 35,
    gpsAccuracyMeters: nil,
    lastFixDate: nil,
    expiresAt: Date(timeIntervalSince1970: 1_750_028_800)
  )

  static let previewDropped = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .dropped,
    isMuted: false,
    signalHealth: .nominal,
    distanceMeters: 14,
    radiusMeters: 35,
    gpsAccuracyMeters: 4,
    lastFixDate: Date(timeIntervalSince1970: 1_750_003_600),
    expiresAt: Date(timeIntervalSince1970: 1_750_028_800),
    vesselEastRatio: 0.28,
    vesselNorthRatio: 0.28,
    swingTrail: [
      RadarPoint(eastRatio: 0.05, northRatio: 0.08),
      RadarPoint(eastRatio: 0.18, northRatio: 0.20)
    ]
  )

  static let previewNominal = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .armed,
    isMuted: false,
    signalHealth: .nominal,
    distanceMeters: 18,
    radiusMeters: 35,
    gpsAccuracyMeters: 4,
    lastFixDate: Date(timeIntervalSince1970: 1_750_003_600),
    expiresAt: Date(timeIntervalSince1970: 1_750_028_800),
    vesselEastRatio: 0.38,
    vesselNorthRatio: 0.34,
    swingTrail: [
      RadarPoint(eastRatio: -0.22, northRatio: 0.41),
      RadarPoint(eastRatio: -0.05, northRatio: 0.48),
      RadarPoint(eastRatio: 0.16, northRatio: 0.45),
      RadarPoint(eastRatio: 0.31, northRatio: 0.39)
    ]
  )

  static let previewDragging = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .alarm(reason: .distanceExceeded),
    isMuted: false,
    signalHealth: .nominal,
    distanceMeters: 62,
    radiusMeters: 35,
    gpsAccuracyMeters: 5,
    lastFixDate: Date(timeIntervalSince1970: 1_750_003_600),
    expiresAt: Date(timeIntervalSince1970: 1_750_028_800),
    vesselEastRatio: 1.45,
    vesselNorthRatio: -1.10,
    swingTrail: [
      RadarPoint(eastRatio: 0.25, northRatio: -0.15),
      RadarPoint(eastRatio: 0.58, northRatio: -0.40),
      RadarPoint(eastRatio: 0.92, northRatio: -0.68),
      RadarPoint(eastRatio: 1.20, northRatio: -0.92)
    ]
  )

  static let previewDraggingMuted = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .alarm(reason: .distanceExceeded),
    isMuted: true,
    signalHealth: .nominal,
    distanceMeters: 44,
    radiusMeters: 35,
    gpsAccuracyMeters: 4,
    lastFixDate: Date(timeIntervalSince1970: 1_750_003_600),
    expiresAt: Date(timeIntervalSince1970: 1_750_028_800),
    vesselEastRatio: 1.05,
    vesselNorthRatio: 0.72,
    swingTrail: [
      RadarPoint(eastRatio: 0.35, northRatio: 0.25),
      RadarPoint(eastRatio: 0.72, northRatio: 0.50)
    ]
  )

  static let previewImperial = AnchorLiveActivityAttributes.ContentState(
    watchStatus: .armed,
    isMuted: false,
    signalHealth: .uncertain,
    distanceMeters: 488, // ~1601 ft
    radiusMeters: 500,
    gpsAccuracyMeters: 6,
    lastFixDate: Date().addingTimeInterval(-25),
    expiresAt: Date().addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit),
    vesselEastRatio: -0.70,
    vesselNorthRatio: 0.68
  )
}

#Preview("Lock Screen", as: .content, using: AnchorLiveActivityAttributes.previewAttributes) {
  AnchorLiveActivityWidget()
} contentStates: {
  AnchorLiveActivityAttributes.ContentState.previewDroppedPending
  AnchorLiveActivityAttributes.ContentState.previewDropped
  AnchorLiveActivityAttributes.ContentState.previewNominal
  AnchorLiveActivityAttributes.ContentState.previewDragging
  AnchorLiveActivityAttributes.ContentState.previewDraggingMuted
  AnchorLiveActivityAttributes.ContentState.previewImperial
}

#Preview("Dynamic Island Compact", as: .dynamicIsland(.compact), using: AnchorLiveActivityAttributes.previewAttributes) {
  AnchorLiveActivityWidget()
} contentStates: {
  AnchorLiveActivityAttributes.ContentState.previewDroppedPending
  AnchorLiveActivityAttributes.ContentState.previewDropped
  AnchorLiveActivityAttributes.ContentState.previewNominal
  AnchorLiveActivityAttributes.ContentState.previewDragging
  AnchorLiveActivityAttributes.ContentState.previewImperial
}

#Preview("Dynamic Island Expanded", as: .dynamicIsland(.expanded), using: AnchorLiveActivityAttributes.previewAttributes) {
  AnchorLiveActivityWidget()
} contentStates: {
  AnchorLiveActivityAttributes.ContentState.previewDroppedPending
  AnchorLiveActivityAttributes.ContentState.previewDropped
  AnchorLiveActivityAttributes.ContentState.previewNominal
  AnchorLiveActivityAttributes.ContentState.previewDragging
  AnchorLiveActivityAttributes.ContentState.previewDraggingMuted
}

#Preview("Dynamic Island Minimal", as: .dynamicIsland(.minimal), using: AnchorLiveActivityAttributes.previewAttributes) {
  AnchorLiveActivityWidget()
} contentStates: {
  AnchorLiveActivityAttributes.ContentState.previewDroppedPending
  AnchorLiveActivityAttributes.ContentState.previewDropped
  AnchorLiveActivityAttributes.ContentState.previewNominal
  AnchorLiveActivityAttributes.ContentState.previewDragging
}
#endif

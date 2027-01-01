//
//  AnchorLiveActivityLockScreenView.swift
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

/// Root Lock Screen, StandBy, and Apple Watch Smart Stack presentation for the anchor Live Activity.
///
/// Adapts across `@Environment(\.activityFamily)` (`.small` for Apple Watch Smart Stack, `.medium`
/// for iPhone Lock Screen & StandBy), `@Environment(\.isLuminanceReduced)` (Always-On night cabins),
/// and `@Environment(\.widgetRenderingMode)` (StandBy Night Mode red tint / tinted Lock Screen).
struct AnchorLiveActivityLockScreenView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool

  @Environment(\.activityFamily) private var activityFamily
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
    switch activityFamily {
    case .small:
      AnchorWatchSmartStackView(
        state: state,
        isStale: isStale,
        palette: palette,
        isLuminanceReduced: isLuminanceReduced
      )
      // Apple Watch Smart Stack cards are ~56–60 pt tall on 40/41 mm watches; capping at `.large`
      // prevents the 3-line stack from clipping the footnote.
      .dynamicTypeSize(...DynamicTypeSize.large)
    default:
      AnchorLockScreenBannerView(
        state: state,
        isStale: isStale,
        palette: palette,
        isLuminanceReduced: isLuminanceReduced
      )
      // Lock Screen Live Activities have a strict ~160 pt height ceiling; capping Dynamic Type
      // prevents accessibility sizes from clipping the Silence Siren button.
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
  }
}

// MARK: - iPhone Lock Screen & StandBy (`.medium`)

private struct AnchorLockScreenBannerView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool
  let palette: AnchorLiveActivityPalette
  let isLuminanceReduced: Bool

  @Environment(\.locale) private var locale

  /// Compact the radar slightly when both the stale banner and Silence button are visible so the
  /// banner remains comfortably within iOS's 160 pt Live Activity height budget.
  private var radarSize: CGFloat {
    if isStale && state.canSilenceAlarm {
      return 60
    }
    if isStale || state.canSilenceAlarm {
      return 68
    }
    return 78
  }

  var body: some View {
    VStack(alignment: .leading, spacing: isStale && state.canSilenceAlarm ? 7 : 9) {
      if isStale {
        // Force single-line stale banner when the Silence button is also visible so total
        // height stays comfortably below iOS's 160 pt Lock Screen Live Activity cap.
        AnchorStaleBannerView(
          watchStatus: state.watchStatus,
          palette: palette,
          isCompact: state.canSilenceAlarm
        )
      }

      HStack(alignment: .center, spacing: 14) {
        AnchorMiniRadarView(
          state: state,
          palette: palette,
          isSimplified: isLuminanceReduced
        )
        .frame(width: radarSize, height: radarSize)

        VStack(alignment: .leading, spacing: 4) {
          headerRow

          AnchorDistanceOverRadiusText(
            state: state,
            palette: palette,
            primaryFont: .title2.weight(.bold),
            secondaryFont: .subheadline.weight(.semibold)
          )

          metadataRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      if state.canSilenceAlarm {
        AnchorSilenceSirenButton(
          palette: palette,
          isCompact: isStale,
          minHeight: isStale ? 36 : 44
        )
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, isStale && state.canSilenceAlarm ? 10 : 12)
  }

  private var headerRow: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: AnchorLiveActivityPresentation.statusSymbolName(for: state))
          .font(.caption.weight(.bold))
        Text(AnchorLiveActivityPresentation.statusTitle(for: state), bundle: .sillageLiveActivityShared)
          .font(.caption.weight(.bold))
          .lineLimit(1)
          .minimumScaleFactor(0.75)

        if AnchorLiveActivityPresentation.showsAlarmOffIndicator(for: state) {
          Image(systemName: "bell.slash.fill")
            .font(.caption2)
            .accessibilityLabel(Text("Alarm off", bundle: .sillageLiveActivityShared))
        }
      }
      .foregroundStyle(palette.statusAccent)
      .widgetAccentable()
      // Protect the status headline against WidgetKit's greedy `Text(date, style: .relative)` width.
      .layoutPriority(1)

      Spacer(minLength: 4)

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
  }

  @ViewBuilder
  private var metadataRow: some View {
    let accuracyText = AnchorLiveActivityFormatters.gpsAccuracy(state.gpsAccuracy, locale: locale)
    let secondaryStatus = AnchorLiveActivityPresentation.secondaryStatusText(for: state)

    if accuracyText != nil || secondaryStatus != nil {
      HStack(spacing: 8) {
        if let secondaryStatus {
          Text(secondaryStatus, bundle: .sillageLiveActivityShared)
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.statusAccent)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .widgetAccentable()
        }

        if let accuracyText {
          HStack(spacing: 3) {
            Image(systemName: "scope")
              .font(.caption2)
            Text(accuracyText)
              .font(.caption.weight(state.isAccuracyAlert ? .semibold : .medium))
              .monospacedDigit()
          }
          .foregroundStyle(palette.accuracyForeground(for: state))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .widgetAccentable(state.isAccuracyAlert || state.signalHealth == .degraded)
        }
      }
    }
  }
}

// MARK: - Apple Watch Smart Stack (`.small`)

private struct AnchorWatchSmartStackView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let isStale: Bool
  let palette: AnchorLiveActivityPalette
  let isLuminanceReduced: Bool

  @Environment(\.locale) private var locale

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      AnchorMiniRadarView(
        state: state,
        palette: palette,
        isSimplified: true
      )
      .frame(width: 42, height: 42)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Image(systemName: AnchorLiveActivityPresentation.statusSymbolName(for: state))
            .font(.caption2.weight(.bold))
          Text(
            AnchorLiveActivityPresentation.compactStatusTitle(for: state, isStale: isStale),
            bundle: .sillageLiveActivityShared
          )
          .font(.caption2.weight(.bold))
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

        AnchorDistanceOverRadiusText(
          state: state,
          palette: palette,
          primaryFont: .headline.weight(.bold),
          secondaryFont: .caption.weight(.semibold)
        )

        watchFootnote
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if state.canSilenceAlarm && !isLuminanceReduced {
        Button(intent: SilenceAnchorAlarmIntent()) {
          Image(systemName: "bell.slash.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(palette.silenceButtonForeground)
            .frame(width: 34, height: 34)
            .background(
              Circle()
                .fill(palette.silenceButtonBackground)
            )
            .overlay(
              Circle()
                .stroke(palette.silenceButtonBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .widgetAccentable()
        .accessibilityLabel(Text("Silence Siren", bundle: .sillageLiveActivityShared))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private var watchFootnote: some View {
    if isStale && state.watchStatus.isAlarm {
      Text("Display paused", bundle: .sillageLiveActivityShared)
        .font(.caption2.weight(.medium))
        .foregroundStyle(palette.staleBannerForeground)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    } else if let secondaryStatus = AnchorLiveActivityPresentation.secondaryStatusText(for: state) {
      // Show the alarm reason even when muted (muted state is already communicated by `bell.slash.fill` in the header).
      Text(secondaryStatus, bundle: .sillageLiveActivityShared)
        .font(.caption2.weight(.medium))
        .foregroundStyle(palette.statusAccent)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    } else if let accuracyText = AnchorLiveActivityFormatters.gpsAccuracy(state.gpsAccuracy, locale: locale) {
      Text(accuracyText)
        .font(.caption2.weight(state.isAccuracyAlert ? .semibold : .medium))
        .monospacedDigit()
        .foregroundStyle(palette.accuracyForeground(for: state))
        .lineLimit(1)
        .widgetAccentable(state.isAccuracyAlert || state.signalHealth == .degraded)
    }
  }
}

// MARK: - Shared Reusable Components (Lock Screen & Dynamic Island Expanded)

struct AnchorDistanceOverRadiusText: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let palette: AnchorLiveActivityPalette
  let primaryFont: Font
  let secondaryFont: Font

  @Environment(\.locale) private var locale

  var body: some View {
    let distanceText = AnchorLiveActivityFormatters.anchorDistance(state.distance, locale: locale)
    let radiusText = AnchorLiveActivityFormatters.anchorDistance(state.radius, locale: locale)

    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(distanceText)
        .font(primaryFont)
        .monospacedDigit()
        .foregroundStyle(palette.distanceForeground(for: state))
        .widgetAccentable(state.isDistanceAlert || state.isApproachingLimit)

      Text(verbatim: "/ \(radiusText)")
        .font(secondaryFont)
        .monospacedDigit()
        .foregroundStyle(palette.secondaryText)
    }
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    .allowsTightening(true)
    .accessibilityElement(children: .combine)
  }
}

struct AnchorFixTimestampView: View {
  let date: Date
  let signalHealth: AnchorLiveActivityAttributes.ContentState.SignalHealth
  let isStale: Bool
  let isLuminanceReduced: Bool
  let palette: AnchorLiveActivityPalette

  @Environment(\.timeZone) private var timeZone
  @Environment(\.calendar) private var calendar

  /// Only run a live relative timer when GNSS is uncertain and the screen is awake and fresh;
  /// calm watch and Always-On Display render a static `HH:mm` timestamp to avoid waking every second.
  private var showsRelativeCounter: Bool {
    signalHealth == .uncertain && !isStale && !isLuminanceReduced
  }

  var body: some View {
    // Place the icon after the trailing-aligned text so WidgetKit's greedy `Text(date, style: .relative)`
    // sits flush against the icon without opening an empty gap between icon and digits.
    HStack(spacing: 3) {
      if showsRelativeCounter {
        Text(date, style: .relative)
          .font(.caption2.weight(.semibold))
          .monospacedDigit()
          .multilineTextAlignment(.trailing)
          .frame(maxWidth: 72, alignment: .trailing)
      } else {
        Text(AnchorLiveActivityFormatters.fixTime(date, timeZone: timeZone, calendar: calendar))
          .font(.caption2.weight(.medium))
          .monospacedDigit()
          .fixedSize(horizontal: true, vertical: false)
      }

      Image(systemName: showsRelativeCounter ? "antenna.radiowaves.left.and.right" : "clock")
        .font(.caption2)
    }
    .foregroundStyle(showsRelativeCounter ? palette.statusAccent : palette.secondaryText)
    .lineLimit(1)
    .minimumScaleFactor(0.8)
  }
}

struct AnchorStaleBannerView: View {
  let watchStatus: AnchorLiveActivityAttributes.ContentState.WatchStatus
  let palette: AnchorLiveActivityPalette
  let isCompact: Bool

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "exclamationmark.circle.fill")
        .font(.caption2.weight(.bold))
      Text(
        AnchorLiveActivityPresentation.staleBannerText(for: watchStatus),
        bundle: .sillageLiveActivityShared
      )
        .font(.caption2.weight(.semibold))
        .lineLimit(isCompact ? 1 : 2)
        .minimumScaleFactor(0.75)
    }
    .foregroundStyle(palette.staleBannerForeground)
    .padding(.horizontal, 8)
    .padding(.vertical, isCompact ? 4 : 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(palette.staleBannerBackground)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .stroke(palette.staleBannerBorder, lineWidth: 1)
    )
    .widgetAccentable()
  }
}

struct AnchorSilenceSirenButton: View {
  let palette: AnchorLiveActivityPalette
  let isCompact: Bool
  var minHeight: CGFloat = 44

  var body: some View {
    Button(intent: SilenceAnchorAlarmIntent()) {
      HStack(spacing: 6) {
        Image(systemName: "bell.slash.fill")
          .font(isCompact ? .caption.weight(.bold) : .subheadline.weight(.bold))
        Text("Silence Siren", bundle: .sillageLiveActivityShared)
          .font(isCompact ? .caption.weight(.bold) : .subheadline.weight(.bold))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .foregroundStyle(palette.silenceButtonForeground)
      .frame(maxWidth: .infinity, minHeight: minHeight)
      .padding(.horizontal, 12)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(palette.silenceButtonBackground)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(palette.silenceButtonBorder, lineWidth: 1.25)
      )
    }
    .buttonStyle(.plain)
    .widgetAccentable()
  }
}

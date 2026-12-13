//
//  CalloutSheetComponents.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Content height and top safe area (navigation bar) of a callout sheet screen, kept apart because
/// only the content height is stable during push/pop transitions.
struct CalloutSheetGeometry: Equatable, Sendable {
  let contentHeight: CGFloat
  let topInset: CGFloat
}

/// Measures the sheet content so the shared callout/measure sheet sizes its `.height(...)` detent
/// without clipping.
struct CalloutMeasuredSheetContainer<Content: View>: View {
  @Environment(\.marineTheme) private var marineTheme

  /// Navigation bar inset once settled, as retained by the sheet owner.
  let settledTopInset: CGFloat
  let onGeometryChange: @MainActor (CalloutSheetGeometry) -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      content()
    }
    .padding(.horizontal, MarineTheme.Spacing.medium)
    .padding(.top, MarineTheme.Spacing.small)
    .padding(.bottom, MarineTheme.Spacing.medium)
    .frame(maxWidth: .infinity)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CalloutSheetGeometry.self) { proxy in
      CalloutSheetGeometry(contentHeight: proxy.size.height, topInset: proxy.safeAreaInsets.top)
    } action: { geometry in
      onGeometryChange(geometry)
    }
    // While a pop is in flight this container hugs its content below a still provisional bar, so
    // the content would arrive too high and then drop. Shift it to its settled place meanwhile.
    // `visualEffect` applies in the same layout pass and leaves the measurement above untouched.
    .visualEffect { [settledTopInset] effect, proxy in
      effect.offset(y: max(0, settledTopInset - proxy.safeAreaInsets.top))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(marineTheme.colors.panelBackground)
  }
}

/// Centered principal title/subtitle header shared by the callout and measure tool navigation bars.
struct CalloutNavigationPrincipalView: View {
  @Environment(\.marineTheme) private var marineTheme

  let title: Text
  var subtitle: Text? = nil

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.tiny / 2) {
      title
        .monospacedDigit()
        .marineFont(.headline)
        .foregroundColor(marineTheme.colors.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .transaction { $0.animation = nil }

      if let subtitle {
        subtitle
          .monospacedDigit()
          .marineFont(.caption)
          .foregroundColor(marineTheme.colors.textSecondary)
          .lineLimit(1)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
          .transaction { $0.animation = nil }
      }
    }
  }
}

/// Symmetric invisible trailing toolbar spacer matching the leading close button's visual width
/// so `UINavigationBar` keeps wide `.principal` titles and subtitles centered across Callout and Measure sheets.
struct CalloutTrailingBalanceToolbarItem: ToolbarContent {
  var body: some ToolbarContent {
    if #available(iOS 26.0, *) {
      ToolbarItem(placement: .topBarTrailing) {
        spacerView
      }
      .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .topBarTrailing) {
        spacerView
      }
    }
  }

  private var spacerView: some View {
    Color.clear
      .frame(width: MarineTheme.Metrics.systemBarButtonWidth, height: 1)
      .accessibilityHidden(true)
  }
}

/// Compact instrument card displaying a single nautical metric shared across Callout and Measure sheets.
struct CalloutTelemetryCard: View {
  @Environment(\.marineTheme) private var marineTheme

  let label: LocalizedStringKey
  let value: String?

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.tiny / 2) {
      Text(label)
        .marineFont(.instrumentLabel)
        .foregroundColor(marineTheme.colors.textSecondary)

      Text(verbatim: value ?? "---")
        .monospacedDigit()
        .marineFont(.instrumentData)
        .foregroundColor(value != nil ? marineTheme.colors.textPrimary : marineTheme.colors.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, MarineTheme.Spacing.small)
    .background(
      marineTheme.colors.surfaceBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
  }
}

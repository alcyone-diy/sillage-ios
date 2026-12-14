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

  @State private var measuredContentHeight: CGFloat = 0
  @State private var measuredTopInset: CGFloat = 0

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      content()
    }
    .padding(.horizontal, MarineTheme.Spacing.medium)
    .padding(.top, MarineTheme.Spacing.small)
    .padding(.bottom, MarineTheme.Spacing.medium)
    .frame(maxWidth: .infinity)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.height
    } action: { newHeight in
      measuredContentHeight = newHeight
      reportGeometry()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // Read `safeAreaInsets.top` on the full-height container (not the `.fixedSize` inner stack)
    // and apply the provisional-bar visual compensation at the same level so both inspect the
    // exact same proxy while `.background` stays anchored outside the offset.
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.safeAreaInsets.top
    } action: { newTopInset in
      measuredTopInset = newTopInset
      reportGeometry()
    }
    .modifier(CalloutTopInsetCompensationModifier(settledTopInset: settledTopInset))
    .background(marineTheme.colors.panelBackground)
  }

  private func reportGeometry() {
    guard measuredContentHeight > 0, measuredTopInset > 0 else { return }
    onGeometryChange(CalloutSheetGeometry(contentHeight: measuredContentHeight, topInset: measuredTopInset))
  }
}

/// Shifts sheet content down in the same layout pass whenever the navigation bar's live top inset
/// is temporarily below `settledTopInset` (e.g. during a pop), and interpolates smoothly when
/// `settledTopInset` itself is animated on settlement.
private struct CalloutTopInsetCompensationModifier: ViewModifier, Animatable {
  var settledTopInset: CGFloat

  var animatableData: CGFloat {
    get { settledTopInset }
    set { settledTopInset = newValue }
  }

  func body(content: Content) -> some View {
    content.visualEffect { [settledTopInset] effect, proxy in
      effect.offset(y: max(0, settledTopInset - proxy.safeAreaInsets.top))
    }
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

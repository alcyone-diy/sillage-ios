//
//  ActiveRouteStatusView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Transient chart banner raised when a route waypoint is passed or the route is completed.
/// Ongoing waypoint progress (`n/N`) lives in the `WPT` telemetry HUD instrument instead of a permanent sub-HUD pill,
/// keeping the chart ahead of the vessel clear.
@MainActor
struct ActiveRouteStatusView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(ActiveRouteAlertViewModel.self) private var alerts

  var body: some View {
    if let banner = alerts.banner {
      bannerView(banner)
    }
  }

  private func bannerView(_ banner: ActiveRouteAlertViewModel.Banner) -> some View {
    Button {
      alerts.dismiss()
    } label: {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
        Text(banner.title)
          .marineFont(.headline)
        Text(banner.detail)
          .marineFont(.body)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(MarineTheme.Spacing.medium)
      .frame(minHeight: marineTheme.minTouchTarget)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius))
      .overlay {
        // The arrival stands out from a simple passage.
        if banner.isFinal {
          RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius)
            .stroke(marineTheme.colors.primary, lineWidth: MarineTheme.Metrics.borderWidth * 2)
        }
      }
    }
    .buttonStyle(.plain)
    .foregroundStyle(.primary)
  }
}

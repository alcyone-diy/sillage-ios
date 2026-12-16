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

/// Anchor watch Live Activity widget.
/// Full marine night palette, vector mini-radar, Always-On, and Apple Watch layouts
/// are implemented in Phase 1.5; this scaffold validates target linkage and intent wiring.
struct AnchorLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    let deepLinkURL = AnchorLiveActivityDeepLink.anchorURL()
    return ActivityConfiguration(for: AnchorLiveActivityAttributes.self) { context in
      AnchorLiveActivityPlaceholderView(state: context.state)
        .widgetURL(deepLinkURL)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: context.state.watchStatus.isDragging ? "exclamationmark.triangle.fill" : "anchor")
        }
        DynamicIslandExpandedRegion(.trailing) {
          AnchorCompactDistanceView(distance: context.state.distance)
        }
        DynamicIslandExpandedRegion(.bottom) {
          if context.state.canSilenceAlarm {
            Button(intent: SilenceAnchorAlarmIntent()) {
              Text("Silence Siren", bundle: .sillageLiveActivityShared)
            }
          }
        }
      } compactLeading: {
        Image(systemName: context.state.watchStatus.isDragging ? "exclamationmark.triangle.fill" : "anchor")
      } compactTrailing: {
        AnchorCompactDistanceView(distance: context.state.distance)
      } minimal: {
        Image(systemName: context.state.watchStatus.isDragging ? "exclamationmark.triangle.fill" : "anchor")
      }
      .widgetURL(deepLinkURL)
    }
  }
}

private struct AnchorCompactDistanceView: View {
  let distance: Measurement<UnitLength>?
  @Environment(\.locale) private var locale

  var body: some View {
    Text(AnchorLiveActivityFormatters.anchorDistance(distance, locale: locale))
      .monospacedDigit()
  }
}

private struct AnchorLiveActivityPlaceholderView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  @Environment(\.locale) private var locale

  var body: some View {
    HStack {
      Text(statusTitle, bundle: .sillageLiveActivityShared)
        .font(.headline)
      Spacer()
      Text(
        AnchorLiveActivityFormatters.distanceOverRadius(
          distance: state.distance,
          radius: state.radius,
          locale: locale
        )
      )
      .monospacedDigit()
      if state.canSilenceAlarm {
        Button(intent: SilenceAnchorAlarmIntent()) {
          Text("Silence Siren", bundle: .sillageLiveActivityShared)
        }
      }
    }
    .padding()
  }

  private var statusTitle: LocalizedStringKey {
    if state.watchStatus.isDragging {
      return state.isMuted ? "DRAGGING — Siren muted" : "DRAGGING"
    }
    return "ANCHOR WATCH"
  }
}

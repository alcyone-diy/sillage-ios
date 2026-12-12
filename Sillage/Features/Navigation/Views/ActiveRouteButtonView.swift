//
//  ActiveRouteButtonView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Floating action button that appears when navigation along a route is in progress.
/// Displays an inner circular progress ring indicating the proportion of waypoints already reached
/// along the active route, matching `ActiveChecklistButtonView`.
@MainActor
struct ActiveRouteButtonView: View {
  @Environment(\.marineTheme) private var marineTheme

  let progress: Double
  let targetPosition: Int
  let pointCount: Int
  let action: () -> Void

  init(
    progress: Double = 0.0,
    targetPosition: Int = 1,
    pointCount: Int = 2,
    action: @escaping () -> Void = {}
  ) {
    self.progress = progress
    self.targetPosition = targetPosition
    self.pointCount = pointCount
    self.action = action
  }

  var body: some View {
    MarineProgressFAB(
      icon: .route,
      backgroundColor: marineTheme.colors.routeActive,
      progress: progress,
      action: action
    )
    .accessibilityLabel(String(localized: "Route in progress"))
    .accessibilityValue(String(localized: "Waypoint \(targetPosition) of \(pointCount)"))
  }
}

#Preview {
  VStack(spacing: 20) {
    ActiveRouteButtonView(progress: 0.25, targetPosition: 2, pointCount: 4)
    ActiveRouteButtonView(progress: 0.75, targetPosition: 4, pointCount: 4)
  }
  .padding()
  .background(Color.gray)
}

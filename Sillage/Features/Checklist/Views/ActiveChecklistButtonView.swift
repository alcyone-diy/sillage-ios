//
//  ActiveChecklistButtonView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-10-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Floating action button that appears when at least one checklist is in progress.
/// Displays an inner circular progress ring indicating the proportion of completed steps
/// across all in-progress checklists.
@MainActor
struct ActiveChecklistButtonView: View {
  @Environment(\.marineTheme) private var marineTheme

  let progress: Double
  let action: () -> Void

  init(progress: Double = 0.0, action: @escaping () -> Void = {}) {
    self.progress = progress
    self.action = action
  }

  var body: some View {
    MarineProgressFAB(
      icon: .checklist,
      backgroundColor: marineTheme.colors.caution,
      progress: progress,
      action: action
    )
    .accessibilityLabel(String(localized: "Checklists In Progress"))
    .accessibilityValue("\(Int((min(max(progress, 0.0), 1.0) * 100).rounded()))%")
  }
}

#Preview {
  VStack(spacing: 20) {
    ActiveChecklistButtonView(progress: 0.25)
    ActiveChecklistButtonView(progress: 0.75)
  }
  .padding()
  .background(Color.gray)
}

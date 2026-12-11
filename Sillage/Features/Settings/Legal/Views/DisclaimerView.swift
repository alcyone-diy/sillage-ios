//
//  DisclaimerView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct DisclaimerView: View {
  @Environment(PreferencesService.self) private var preferencesService
  @Environment(\.marineTheme) private var marineTheme
  @ScaledMetric(relativeTo: .largeTitle) private var warningIconSize: CGFloat = MarineTheme.Metrics.heroIconSize

  var body: some View {
    ScrollView {
      VStack(spacing: MarineTheme.Spacing.large) {
        Image(marineIcon: .warningFill)
          .resizable()
          .scaledToFit()
          .frame(width: warningIconSize, height: warningIconSize)
          .foregroundStyle(marineTheme.colors.warning)
          .padding(.top, MarineTheme.Spacing.extraLarge)
          .accessibilityHidden(true)

        Text(LegalDocument.navigationWarningTitle)
          .marineFont(.largeTitle)
          .fontWeight(.bold)
          .multilineTextAlignment(.center)
          .foregroundStyle(marineTheme.colors.textPrimary)

        Text(LegalDocument.navigationWarningText)
          .marineFont(.body)
          .multilineTextAlignment(.leading)
          .foregroundStyle(marineTheme.colors.textPrimary)
          .padding(MarineTheme.Spacing.medium)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            marineTheme.colors.surfaceBackground,
            in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
              .stroke(marineTheme.colors.border, lineWidth: MarineTheme.Metrics.borderWidth)
          )
      }
      .padding(MarineTheme.Spacing.medium)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(marineTheme.colors.panelBackground.ignoresSafeArea())
    .marineBottomActionBar {
      Button("I Accept") {
        preferencesService.hasAcceptedDisclaimer = true
      }
      .buttonStyle(MarineButtonStyle(.primary))
    }
  }
}

#Preview("Standard") {
  DisclaimerView()
    .environment(PreferencesService())
    .environment(\.marineTheme, .standard)
}

#Preview("Glove Mode") {
  DisclaimerView()
    .environment(PreferencesService())
    .environment(\.marineTheme, .gloveMode)
}

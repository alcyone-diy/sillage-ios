//
//  AnchoringStatusCapsuleView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Compact top-overlay status capsule displayed beneath the telemetry HUD while an active anchor alarm
/// has been temporarily silenced so the skipper can inspect the chart and jump straight to anchor controls.
struct AnchoringStatusCapsuleView: View {
  let onManageTap: () -> Void

  @Environment(AnchorViewModel.self) private var anchorViewModel
  @Environment(\.locale) private var locale
  @State private var isPulsing = false

  var body: some View {
    Button(action: onManageTap) {
      HStack(spacing: 12) {
        // Pulsing Red Status Indicator Dot
        ZStack {
          Circle()
            .fill(Color.red.opacity(0.35))
            .frame(width: 22, height: 22)
            .scaleEffect(isPulsing ? 1.4 : 1.0)
            .opacity(isPulsing ? 0.0 : 0.8)

          Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
        }

        VStack(alignment: .leading, spacing: 1) {
          Text(anchorViewModel.silencedCapsuleTitle)
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundColor(.primary)

          if let subtitle = anchorViewModel.silencedCapsuleSubtitle(locale: locale) {
            Text(subtitle)
              .font(.system(size: 11, weight: .semibold).monospacedDigit())
              .foregroundColor(.secondary)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
        }

        Spacer()

        // Compact Glass Action Pill
        HStack(spacing: 5) {
          Image(systemName: "slider.horizontal.3")
            .font(.system(size: 12, weight: .bold))
          Text("Manage")
            .font(.system(size: 13, weight: .bold, design: .rounded))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.08))
        .clipShape(Capsule())
        .foregroundColor(.primary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(.ultraThinMaterial)
      .clipShape(Capsule())
      .overlay(
        Capsule()
          .stroke(
            LinearGradient(
              colors: [Color.red.opacity(0.9), Color.orange.opacity(0.4)],
              startPoint: .leading,
              endPoint: .trailing
            ),
            lineWidth: 1.5
          )
      )
      .shadow(color: Color.black.opacity(0.2), radius: 8, x: 0, y: 4)
    }
    .onAppear {
      withAnimation(Animation.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
        isPulsing = true
      }
    }
  }
}

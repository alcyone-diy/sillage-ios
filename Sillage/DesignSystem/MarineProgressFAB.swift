//
//  MarineProgressFAB.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Circular floating action button with an inner progress ring (0.0 to 1.0).
/// Adapts its ring stroke and inset automatically to Glove Mode via `marineTheme`.
@MainActor
struct MarineProgressFAB: View {
  @Environment(\.marineTheme) private var marineTheme

  let icon: MarineIcon
  let backgroundColor: Color
  let progress: Double
  let action: () -> Void

  private var clampedProgress: Double {
    min(max(progress, 0.0), 1.0)
  }

  private var ringLineWidth: CGFloat {
    marineTheme.isGloveMode ? 3.0 : 2.0
  }

  private var ringOffset: CGFloat {
    marineTheme.isGloveMode ? 4.5 : 3.0
  }

  var body: some View {
    Button(action: action) {
      Image(marineIcon: icon)
        .marineFont(.title2)
        .foregroundColor(.white)
    }
    .buttonStyle(MarineFABStyle(backgroundColor: backgroundColor))
    .overlay {
      ZStack {
        Circle()
          .stroke(Color.white.opacity(0.3), lineWidth: ringLineWidth)

        Circle()
          .trim(from: 0, to: CGFloat(clampedProgress))
          .stroke(
            Color.white,
            style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
          .animation(.easeInOut(duration: 0.25), value: clampedProgress)
      }
      .padding(ringOffset)
      .allowsHitTesting(false)
    }
  }
}

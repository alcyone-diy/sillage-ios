//
//  MarineTextModifier.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Applies a semantic `MarineTextStyle` to a view.
/// Standard styles scale with iOS Dynamic Type and are invariant to `isGloveMode`;
/// compact instrument, HUD, and spotlight styles lock `.dynamicTypeSize(.large)` per `MarineTheme.fontSettings(for:)`.
/// Passing `nil` returns `content` untouched (strict no-op) so inherited environment fonts are preserved.
struct MarineTextModifier: ViewModifier {
  let style: MarineTextStyle?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let style {
      let settings = MarineTheme.fontSettings(for: style)
      // Embed any explicit weight inside the `Font` rather than chaining `.fontWeight(settings.weight)`:
      // `View.fontWeight(nil)` resets weight on `content` and silently swallows caller `.fontWeight(...)` / `.bold()`.
      let styled = content.font(Self.resolvedFont(for: settings))

      if settings.locksDynamicType {
        styled.dynamicTypeSize(.large)
      } else {
        styled
      }
    } else {
      content
    }
  }

  static func resolvedFont(for settings: MarineTheme.FontSettings) -> Font {
    let base: Font = switch settings.size {
    case .textStyle(let textStyle):
      if let weight = settings.weight {
        .system(textStyle, weight: weight)
      } else {
        .system(textStyle)
      }
    case .fixedPoints(let points):
      .system(size: points, weight: settings.weight ?? .regular)
    }
    return settings.usesMonospacedDigits ? base.monospacedDigit() : base
  }
}

extension View {
  func marineFont(_ style: MarineTextStyle?) -> some View {
    self.modifier(MarineTextModifier(style: style))
  }

  func marineSectionHeader() -> some View {
    self
      .marineFont(.footnote)
      .foregroundStyle(.secondary)
      .textCase(.uppercase)
  }
}

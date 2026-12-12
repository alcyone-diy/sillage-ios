//
//  MarineChartSection.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-29.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// The "Chart" section shared by the entity detail screens: visibility on the chart and centering on the entity.
/// Domain-agnostic on purpose: callers own what "visible" and "center" mean for their entity.
struct MarineChartSection: View {
  @Environment(\.marineTheme) private var marineTheme

  @Binding var isVisible: Bool
  /// Disables only the visibility toggle while keeping the center button active (e.g. when visibility is forced on).
  var isVisibilityDisabled: Bool = false
  /// Disables both controls while the caller is loading something (e.g. a track's points).
  var isBusy: Bool = false
  /// Optional explanation shown under the section (e.g. only one track can be displayed at a time).
  var footer: LocalizedStringKey?
  /// `nil` hides the center button (entity without a usable position yet, or being edited).
  var onCenter: (() -> Void)?

  var body: some View {
    Section {
      Toggle("Show on Chart", isOn: $isVisible)
        .marineFont(.body)
        .marineListCell()
        .tint(marineTheme.colors.primary)
        .disabled(isBusy || isVisibilityDisabled)

      if let onCenter {
        Button(action: onCenter) {
          Label("Center on Chart", systemImage: MarineIcon.crosshair.rawValue)
            .marineFont(.body)
        }
        .marineListCell()
        .disabled(isBusy)
      }
    } header: {
      Text("Chart").marineSectionHeader()
    } footer: {
      if let footer {
        Text(footer).marineFont(.caption)
      }
    }
  }
}

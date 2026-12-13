//
//  MarineUIStyle.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Defines the global interaction mode of the application.
/// `gloveMode` focuses strictly on motor ergonomics (minimum 66pt touch targets, larger hit radii,
/// and gesture thresholds) for use in degraded conditions (cold, moisture, wearing gloves).
/// Text readability is handled exclusively by iOS Dynamic Type, never by Glove Mode.
enum MarineUIStyle {
  case standard
  case gloveMode
}

/// The Single Source of Truth for "Sillage" typography.
/// Views must NEVER use `Font.system()` directly; they must always route through the `.marineFont()` modifier.
enum MarineTextStyle: CaseIterable {
  // MARK: - Standard Semantic Styles (Apple)
  // These styles react dynamically to iOS accessibility settings (Dynamic Type)
  // and remain invariant to Glove Mode.
  case largeTitle
  case title
  case title2
  case title3
  case headline
  case body
  case callout
  case subheadline
  case footnote
  case caption
  case caption2

  // MARK: - Marine Domain Specific Styles (HUD & Compact Instruments)
  // These styles are locked to `.dynamicTypeSize(.large)` so fixed-width HUD cells,
  // cockpit spotlight, and compact multi-column instrument overlays never overflow.
  // Standard screens (`List`/`Form` rows, sheets) must use semantic styles above with `.monospacedDigit()`.

  /// Used for dynamic sensor values (e.g., "12.4 kts", "345°").
  /// Automatically implements `.monospacedDigit()` to prevent horizontal visual jitter.
  case instrumentData

  /// Used for static descriptive labels (e.g., "SOG", "COG").
  /// Maintains a small size to prioritize the readability of the associated data.
  case instrumentLabel

  /// Telemetry HUD value (e.g., the "6.4" of "6.4 kts"). Fixed 28pt (`.title`), tabular digits.
  /// Why: readability without glasses was a product requirement; the HUD keeps a fixed size on purpose (see AGENTS.md exceptions).
  case hudValue

  /// Telemetry HUD unit (e.g., the "kts" of "6.4 kts"), smaller than `hudValue` and on the same baseline.
  case hudUnit

  /// Enlarged temporary spotlight value for at-a-glance cockpit reading. Fixed size, tabular digits.
  case spotlightValue

  /// Enlarged temporary spotlight unit, aligned on the baseline with `spotlightValue`.
  case spotlightUnit

  /// Enlarged temporary spotlight label (e.g., "SOG", "◀ XTE ▶").
  case spotlightLabel
}

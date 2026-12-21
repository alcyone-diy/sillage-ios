//
//  PhysicalSafeAreaKey.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-22.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

private struct PhysicalSafeAreaKey: EnvironmentKey {
  static let defaultValue: EdgeInsets = EdgeInsets()
}

private struct WindowControlsTopInsetKey: EnvironmentKey {
  static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
  var physicalSafeArea: EdgeInsets {
    get { self[PhysicalSafeAreaKey.self] }
    set { self[PhysicalSafeAreaKey.self] = newValue }
  }

  /// Room the iPadOS window controls take below the top safe area in the top-leading corner, `0` without them.
  /// Overlays pinned to the top pass it to `MarineTheme.Spacing.hudCardTopPadding(windowControlsInset:)`.
  var windowControlsTopInset: CGFloat {
    get { self[WindowControlsTopInsetKey.self] }
    set { self[WindowControlsTopInsetKey.self] = newValue }
  }
}

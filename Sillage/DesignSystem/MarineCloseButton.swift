//
//  MarineCloseButton.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// The close button of a navigation bar: the system one, so that it does not draw a shape inside the bar's own
/// glass shape, and so that iOS can move it into the iPhone Duo side column.
/// It keeps the system size in Glove Mode (see `MarineScreenActionsModifier`).
@MainActor
struct MarineCloseButton: View {
  let action: @MainActor () -> Void

  var body: some View {
    if #available(iOS 26.0, *) {
      Button(role: .close, action: action)
    } else {
      Button(action: action) {
        Label("Close", systemImage: MarineIcon.close.rawValue)
      }
    }
  }
}

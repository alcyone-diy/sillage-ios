//
//  ReplaceNavigationConfirmationModifier.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Identifies the navigation action that would replace the one currently in progress.
enum ReplaceNavigationKind: Sendable {
  case goTo
  case route

  var message: LocalizedStringKey {
    switch self {
    case .goTo:
      return "Starting Go To stops the navigation in progress."
    case .route:
      return "Starting this route stops the navigation in progress."
    }
  }
}

@MainActor
private struct ReplaceNavigationConfirmationModifier<Item>: ViewModifier {
  @Binding var item: Item?
  let kind: ReplaceNavigationKind
  let onConfirm: @MainActor (Item) -> Void

  func body(content: Content) -> some View {
    content.alert(
      "Replace Current Navigation?",
      isPresented: Binding(
        get: { item != nil },
        set: { if !$0 { item = nil } }
      ),
      presenting: item
    ) { pendingItem in
      Button("Replace", role: .destructive) {
        onConfirm(pendingItem)
      }
      Button("Cancel", role: .cancel) { }
    } message: { _ in
      Text(kind.message)
    }
  }
}

extension View {
  /// Prompts for confirmation before replacing an active navigation with a pending item.
  @MainActor
  func replaceNavigationConfirmation<Item>(
    item: Binding<Item?>,
    for kind: ReplaceNavigationKind,
    onConfirm: @escaping @MainActor (Item) -> Void
  ) -> some View {
    modifier(ReplaceNavigationConfirmationModifier(item: item, kind: kind, onConfirm: onConfirm))
  }

  /// Prompts for confirmation before replacing an active navigation.
  @MainActor
  func replaceNavigationConfirmation(
    isPresented: Binding<Bool>,
    for kind: ReplaceNavigationKind,
    onConfirm: @escaping @MainActor () -> Void
  ) -> some View {
    // Route through the item-based modifier so the alert title, buttons, and copy live in one place.
    replaceNavigationConfirmation(
      item: Binding<Void?>(
        get: { isPresented.wrappedValue ? () : nil },
        set: { isPresented.wrappedValue = ($0 != nil) }
      ),
      for: kind,
      onConfirm: { _ in onConfirm() }
    )
  }
}

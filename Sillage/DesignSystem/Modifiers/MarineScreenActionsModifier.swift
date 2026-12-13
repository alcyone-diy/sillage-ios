//
//  MarineScreenActionsModifier.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// An action a screen offers in its navigation bar.
struct MarineScreenAction {
  enum Role {
    case close
    case cancel
    case confirm
    case primary
  }

  let role: Role
  /// Text of a spelled-out button, and VoiceOver name of an icon-only one.
  let title: LocalizedStringKey
  let icon: MarineIcon
  var accessibilityTitle: LocalizedStringKey? = nil
  /// `true` for actions the navigation bar spells out, such as "Edit".
  var showsTitleInToolbar = false
  var tint: Color? = nil
  var isDisabled = false
  let perform: @MainActor () -> Void
}

/// Places the screen's own actions in the navigation bar, as system buttons.
///
/// Navigation bar buttons keep the system size in Glove Mode, below the 66 pt target (iOS caps them at about 48 pt
/// high). Why: the larger substitutes tried (a full width bottom bar, a floating round button) were too heavy for a
/// half-height sheet and hid content. Accepted trade-off: do not move these actions to the bottom bar.
/// Why system buttons: the bar draws its own glass shape, and iOS moves them into the iPhone Duo side column,
/// which it never does with a custom view.
/// A screen declares at most one action per role.
struct MarineScreenActionsModifier<Bar: View>: ViewModifier {
  let actions: [MarineScreenAction]
  let isBarPresented: Bool
  let bar: () -> Bar

  func body(content: Content) -> some View {
    content
      .toolbar {
        if let action = action(.close) {
          ToolbarItem(placement: .cancellationAction) {
            MarineCloseButton(action: action.perform)
          }
        }
        if let action = action(.cancel) {
          ToolbarItem(placement: .cancellationAction) {
            toolbarButton(for: action)
          }
        }
        if let action = action(.confirm) {
          ToolbarItem(placement: .confirmationAction) {
            toolbarButton(for: action)
          }
        }
        if let action = action(.primary) {
          // A spelled-out button stays horizontal unless told otherwise.
          if #available(iOS 27.1, *) {
            ToolbarItem(placement: .primaryAction) {
              toolbarButton(for: action)
            }
            .axisBehavior(.verticalPreferred)
          } else {
            ToolbarItem(placement: .primaryAction) {
              toolbarButton(for: action)
            }
          }
        }
      }
      .marineBottomActionBar(isPresented: isBarPresented) {
        bar()
      }
  }

  private func action(_ role: MarineScreenAction.Role) -> MarineScreenAction? {
    actions.first { $0.role == role }
  }

  private func toolbarButton(for action: MarineScreenAction) -> some View {
    systemButton(for: action)
      .tint(action.tint)
      .disabled(action.isDisabled)
      .accessibilityLabel(Text(action.accessibilityTitle ?? action.title))
  }

  @ViewBuilder
  private func systemButton(for action: MarineScreenAction) -> some View {
    if #available(iOS 26.0, *), action.role == .cancel {
      Button(role: .cancel, action: action.perform)
    } else if #available(iOS 26.0, *), action.role == .confirm {
      Button(role: .confirm, action: action.perform)
    } else if action.showsTitleInToolbar {
      // The icon is not shown here, but iOS needs one to move the button into the iPhone Duo side column.
      labelButton(for: action)
        .labelStyle(.titleOnly)
    } else {
      labelButton(for: action)
    }
  }

  private func labelButton(for action: MarineScreenAction) -> some View {
    Button(action: action.perform) {
      Label(action.title, systemImage: action.icon.rawValue)
    }
  }
}

extension View {
  /// Declares the screen's navigation actions, plus the content of its fixed bottom bar if it has one.
  /// `isBarPresented` shows or hides that content only; the actions are always available.
  func marineScreenActions<Bar: View>(
    _ actions: [MarineScreenAction],
    isBarPresented: Bool = true,
    @ViewBuilder bar: @escaping () -> Bar
  ) -> some View {
    modifier(MarineScreenActionsModifier(actions: actions, isBarPresented: isBarPresented, bar: bar))
  }

  /// Declares the screen's navigation actions.
  func marineScreenActions(_ actions: [MarineScreenAction]) -> some View {
    marineScreenActions(actions, isBarPresented: false) {
      EmptyView()
    }
  }
}

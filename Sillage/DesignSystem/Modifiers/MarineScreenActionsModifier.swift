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

/// An action a screen offers in its navigation bar (or, in Glove Mode, in its bottom bar).
struct MarineScreenAction {
  enum Role {
    case close
    case cancel
    case confirm
    case primary
  }

  let role: Role
  /// Text of the bottom bar button, and VoiceOver name of an icon-only toolbar button.
  let title: LocalizedStringKey
  let icon: MarineIcon
  var accessibilityTitle: LocalizedStringKey? = nil
  /// `true` for actions the navigation bar spells out, such as "Edit".
  var showsTitleInToolbar = false
  var tint: Color? = nil
  var isDisabled = false
  let perform: @MainActor () -> Void
}

/// Places the screen's own actions where they can be hit.
///
/// Why: iOS caps navigation bar buttons at about 48 pt high, whatever frame their label asks for, which is below
/// the 66 pt Glove Mode target. In Glove Mode the actions therefore move to the bottom bar; otherwise they stay
/// in the navigation bar. The system back button is left alone, so swipe back keeps working, and so is "Close"
/// (see its toolbar item below).
/// A screen declares at most one action per role.
struct MarineScreenActionsModifier<Bar: View>: ViewModifier {
  @Environment(\.marineTheme) private var marineTheme

  let actions: [MarineScreenAction]
  let isBarPresented: Bool
  let bar: () -> Bar

  private var barActions: [MarineScreenAction] {
    actions.filter { $0.role != .close }
  }

  private var movesToBar: Bool {
    marineTheme.isGloveMode && !barActions.isEmpty
  }

  func body(content: Content) -> some View {
    content
      .toolbar {
        // "Close" keeps the system size even in Glove Mode, below the 66 pt target. Why: the larger substitutes tried
        // (a full width bottom bar, a floating round button) were too heavy for a half-height sheet and hid content.
        // Accepted trade-off: do not move it back to the bottom bar.
        // Why the system button: the bar draws its own glass shape, so a custom disc shows as a button inside a
        // button, and iOS never moves a custom view into the iPhone Duo side column.
        if let action = action(.close) {
          ToolbarItem(placement: .cancellationAction) {
            if #available(iOS 26.0, *) {
              Button(role: .close, action: action.perform)
            } else {
              toolbarButton(for: action)
            }
          }
        }
        if !marineTheme.isGloveMode {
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
            ToolbarItem(placement: .primaryAction) {
              toolbarButton(for: action)
            }
          }
        }
      }
      .marineBottomActionBar(isPresented: isBarPresented || movesToBar) {
        if !movesToBar {
          bar()
        } else if isBarPresented {
          // One row, so that the screen's own buttons plus "Edit" do not eat a second 66 pt of a half-height sheet.
          HStack(alignment: .bottom, spacing: MarineTheme.Spacing.small) {
            VStack(spacing: MarineTheme.Spacing.small) {
              bar()
            }
            ForEach(barActions, id: \.role) { action in
              barButton(for: action)
                .fixedSize(horizontal: true, vertical: false)
            }
          }
        } else {
          HStack(spacing: MarineTheme.Spacing.small) {
            ForEach(barActions, id: \.role) { action in
              barButton(for: action)
            }
          }
        }
      }
  }

  private func action(_ role: MarineScreenAction.Role) -> MarineScreenAction? {
    actions.first { $0.role == role }
  }

  @ViewBuilder
  private func toolbarButton(for action: MarineScreenAction) -> some View {
    Button(action: action.perform) {
      if action.showsTitleInToolbar {
        Text(action.title)
          .foregroundStyle(action.tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground))
      } else {
        Image(marineIcon: action.icon)
          .foregroundStyle(action.tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground))
          .padding(MarineTheme.Spacing.small)
          .contentShape(Rectangle())
      }
    }
    .disabled(action.isDisabled)
    .accessibilityLabel(Text(action.accessibilityTitle ?? action.title))
  }

  private func barButton(for action: MarineScreenAction) -> some View {
    Button(action: action.perform) {
      HStack(spacing: MarineTheme.Spacing.small) {
        Image(marineIcon: action.icon)
        Text(action.title)
      }
    }
    .buttonStyle(MarineButtonStyle(action.role == .confirm ? .primary : .secondary))
    .disabled(action.isDisabled)
    .accessibilityLabel(Text(action.accessibilityTitle ?? action.title))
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

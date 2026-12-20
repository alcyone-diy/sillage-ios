//
//  MarineCoordinateMaskKeypad.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Dedicated 4×4 marine numeric keypad for the fixed-width coordinate mask editor.
///
/// Omits a decimal-separator key (decimal positions are fixed by the mask) and dedicates the trailing column
/// to grouped deletion (`Clear`, `⌫`) and axis navigation (`N · S` / `W · E`, `LON ↓` / `LAT ↑`), keeping
/// destructive `Clear` at the top corner away from lower-thumb reaches, with `◀` / `▶` cursor steppers
/// flanking `0`. Key height scales with `MarineTheme` (`50 pt` standard, `66 pt` in Glove Mode) and caps
/// Dynamic Type at `.xxxLarge` so all four columns remain legible without truncation on `375 pt` displays.
struct MarineCoordinateMaskKeypad: View {
  @Environment(\.marineTheme) private var marineTheme

  let activeAxis: CoordinateAxis
  let activeHemisphere: CoordinateHemisphere
  var isClearEnabled: Bool = true
  var canMoveLeft: Bool = true
  var canMoveRight: Bool = true

  let onDigit: (Int) -> Void
  /// Returns `true` when backspace actually erased a digit or stepped the cursor backward,
  /// allowing hold-to-repeat to stop cleanly at boundaries without phantom haptics.
  let onDeleteBackward: () -> Bool
  let onToggleHemisphere: () -> Void
  let onMoveLeft: () -> Void
  let onMoveRight: () -> Void
  let onClearAxis: () -> Void
  let onSwitchAxis: () -> Void

  // Monotonic counters drive `.sensoryFeedback` so consecutive presses of the same key (e.g. `0`, `0`, `⌫`)
  // always trigger tactile feedback without allocating UIKit feedback generators during view init.
  @State private var keyImpactCount: Int = 0
  @State private var selectionFeedbackCount: Int = 0
  @State private var isBackspacePressed: Bool = false
  @State private var didRepeatBackspace: Bool = false

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      HStack(spacing: MarineTheme.Spacing.small) {
        digitKey(1)
        digitKey(2)
        digitKey(3)
        clearKey
      }

      HStack(spacing: MarineTheme.Spacing.small) {
        digitKey(4)
        digitKey(5)
        digitKey(6)
        backspaceKey
      }

      HStack(spacing: MarineTheme.Spacing.small) {
        digitKey(7)
        digitKey(8)
        digitKey(9)
        hemisphereKey
      }

      HStack(spacing: MarineTheme.Spacing.small) {
        moveLeftKey
        digitKey(0)
        moveRightKey
        axisSwitchKey
      }
    }
    .sensoryFeedback(.impact(weight: .light), trigger: keyImpactCount)
    .sensoryFeedback(.selection, trigger: selectionFeedbackCount)
    // Why `.xxxLarge` rather than `.accessibility2`: keeps 4-column action labels (`Clear`/`Effacer`, `W · E`, `LON ↓`)
    // single-line inside fixed-height 50/66 pt keycaps on a 375 pt iPhone SE.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  // MARK: - Keys

  private func digitKey(_ digit: Int) -> some View {
    Button {
      keyImpactCount &+= 1
      onDigit(digit)
    } label: {
      Text(verbatim: "\(digit)")
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .digit))
  }

  private var backspaceKey: some View {
    Button {
      if didRepeatBackspace {
        didRepeatBackspace = false
        return
      }
      if onDeleteBackward() {
        keyImpactCount &+= 1
      }
    } label: {
      Image(systemName: "delete.left")
    }
    .buttonStyle(
      MarineCoordinateKeypadButtonStyle(variant: .utility) { pressed in
        if pressed {
          didRepeatBackspace = false
        }
        isBackspacePressed = pressed
      }
    )
    .task(id: isBackspacePressed) {
      if !isBackspacePressed {
        // Yield so a normal touch-up inside the Button consumes `didRepeatBackspace` synchronously first,
        // while a drag-out release (which skips `Button.action`) still resets the flag for future taps.
        await Task.yield()
        guard !Task.isCancelled else { return }
        didRepeatBackspace = false
        return
      }
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
      didRepeatBackspace = true
      while !Task.isCancelled {
        guard onDeleteBackward() else { break }
        keyImpactCount &+= 1
        try? await Task.sleep(for: .milliseconds(90))
      }
    }
    .accessibilityLabel("Delete")
  }

  private var hemisphereKey: some View {
    // Derive order from `CoordinateAxis.validHemispheres` (`N · S`, `W · E`) so West stays on the left
    // matching chart orientation and `MarineCoordinateSection`.
    let hemispheres = activeAxis.validHemispheres

    return Button {
      selectionFeedbackCount &+= 1
      onToggleHemisphere()
    } label: {
      HStack(spacing: MarineTheme.Spacing.tiny) {
        ForEach(Array(hemispheres.enumerated()), id: \.element.id) { offset, hemisphere in
          if offset > 0 {
            Text(verbatim: "·")
              .foregroundStyle(marineTheme.colors.inactive)
          }
          hemisphereSegment(hemisphere)
        }
      }
      .lineLimit(1)
      .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .utility))
    .accessibilityLabel("Toggle hemisphere")
  }

  private func hemisphereSegment(_ hemisphere: CoordinateHemisphere) -> some View {
    let isSelected = activeHemisphere == hemisphere
    return Text(verbatim: hemisphere.localizedSymbol)
      .fontWeight(isSelected ? .bold : .regular)
      .foregroundStyle(isSelected ? marineTheme.colors.primary : marineTheme.colors.inactive)
  }

  private var clearKey: some View {
    Button {
      keyImpactCount &+= 1
      onClearAxis()
    } label: {
      Text("Clear")
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .destructive))
    .disabled(!isClearEnabled)
    .accessibilityLabel(activeAxis == .latitude ? Text("Clear latitude") : Text("Clear longitude"))
  }

  private var moveLeftKey: some View {
    Button {
      selectionFeedbackCount &+= 1
      onMoveLeft()
    } label: {
      Image(systemName: "chevron.left")
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .utility))
    .disabled(!canMoveLeft)
    .accessibilityLabel("Previous digit")
  }

  private var moveRightKey: some View {
    Button {
      selectionFeedbackCount &+= 1
      onMoveRight()
    } label: {
      Image(systemName: "chevron.right")
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .utility))
    .disabled(!canMoveRight)
    .accessibilityLabel("Next digit")
  }

  private var axisSwitchKey: some View {
    let isLatitude = activeAxis == .latitude

    return Button {
      keyImpactCount &+= 1
      onSwitchAxis()
    } label: {
      HStack(spacing: MarineTheme.Spacing.tiny) {
        Text(isLatitude ? "LON" : "LAT")
        Image(systemName: isLatitude ? "arrow.down" : "arrow.up")
      }
      .lineLimit(1)
      .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
    }
    .buttonStyle(MarineCoordinateKeypadButtonStyle(variant: .axisSwitch))
    .accessibilityLabel(isLatitude ? Text("Switch to Longitude") : Text("Switch to Latitude"))
  }
}

// MARK: - Dedicated Keypad Button Style

private struct MarineCoordinateKeypadButtonStyle: ButtonStyle {
  enum Variant {
    case digit
    case utility
    case destructive
    case axisSwitch
  }

  let variant: Variant
  var onPressedChanged: ((Bool) -> Void)? = nil

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.marineTheme) private var marineTheme

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: MarineTheme.Metrics.cornerRadius,
      style: .continuous
    )
    let showKeycapShadow = variant == .digit && isEnabled && !configuration.isPressed

    configuration.label
      .marineFont(textStyle)
      .fontWeight(fontWeight)
      .monospacedDigit()
      .foregroundStyle(foregroundColor)
      .padding(.horizontal, MarineTheme.Spacing.tiny)
      .frame(maxWidth: .infinity)
      .frame(height: marineTheme.metrics.keypadKeyHeight)
      .background(backgroundColor(isPressed: configuration.isPressed), in: shape)
      .shadow(
        color: showKeycapShadow ? marineTheme.colors.shadow : .clear,
        radius: MarineTheme.Metrics.keypadKeyShadowRadius,
        y: MarineTheme.Metrics.keypadKeyShadowOffset
      )
      .contentShape(shape)
      .onChange(of: configuration.isPressed) { _, pressed in
        onPressedChanged?(pressed)
      }
  }

  private var textStyle: MarineTextStyle {
    switch variant {
    case .digit:
      return .title2
    case .utility:
      return .headline
    case .destructive, .axisSwitch:
      return .subheadline
    }
  }

  private var fontWeight: Font.Weight {
    switch variant {
    case .digit, .utility, .destructive:
      return .semibold
    case .axisSwitch:
      return .bold
    }
  }

  private func backgroundColor(isPressed: Bool) -> Color {
    guard isEnabled else { return marineTheme.colors.keypadDisabledBackground }
    switch variant {
    case .digit:
      return isPressed ? marineTheme.colors.keypadUtilityBackground : marineTheme.colors.keypadDigitBackground
    case .utility:
      return isPressed ? marineTheme.colors.keypadDigitBackground : marineTheme.colors.keypadUtilityBackground
    case .destructive:
      return isPressed
        ? marineTheme.colors.destructive.opacity(MarineTheme.Metrics.keypadPressedTintOpacity)
        : marineTheme.colors.destructiveBackground
    case .axisSwitch:
      return isPressed
        ? marineTheme.colors.primary.opacity(MarineTheme.Metrics.keypadPressedTintOpacity)
        : marineTheme.colors.secondaryActionBackground
    }
  }

  private var foregroundColor: Color {
    guard isEnabled else { return marineTheme.colors.inactive }
    switch variant {
    case .digit, .utility:
      return marineTheme.colors.textPrimary
    case .destructive:
      return marineTheme.colors.destructive
    case .axisSwitch:
      return marineTheme.colors.primary
    }
  }
}

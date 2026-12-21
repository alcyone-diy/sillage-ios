//
//  MarineCoordinateMaskEditorSheet.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import SwiftUI
import UIKit

/// Hardware-keyboard actions recognized by `MarineCoordinateMaskEditorSheet`.
enum CoordinateMaskKeyAction: Equatable, Sendable {
  case enterDigit(Int)
  case deleteBackward
  case moveLeft
  case moveRight
  case focusAxis(CoordinateAxis)
  case switchAxis
  case setHemisphere(CoordinateHemisphere)
  case confirm
  case cancel
  case copy
  case paste

  /// Only cursor stepping and deletion repeat when held; digits and one-shot actions ignore `.repeat`
  /// so resting a finger on a hardware key cannot overwrite multiple mask tiles or double-confirm.
  var allowsKeyRepeat: Bool {
    switch self {
    case .deleteBackward, .moveLeft, .moveRight:
      return true
    case .enterDigit, .focusAxis, .switchAxis, .setHemisphere, .confirm, .cancel, .copy, .paste:
      return false
    }
  }
}

/// Full-featured modal coordinate editor built around a fixed-width digit mask and dedicated 4×4 marine keypad.
///
/// Designed for rough-sea ergonomics on compact iPhone SE (`375 × 667 pt`) in Glove Mode (`66 pt` keys)
/// as well as rapid hardware-keyboard entry on iPad.
struct MarineCoordinateMaskEditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.marineTheme) private var marineTheme

  @State private var controller: MarineCoordinateMaskController
  private let onConfirm: (CLLocationCoordinate2D, CoordinateFormat) -> Void

  @FocusState private var isKeyboardFocused: Bool
  @State private var formatPickerHeight: CGFloat = 0
  @State private var isCopied: Bool = false
  @State private var copyActionCount: Int = 0
  @State private var pasteSuccessCount: Int = 0
  @State private var pasteErrorCount: Int = 0
  @State private var selectionFeedbackCount: Int = 0

  init(
    initialCoordinate: CLLocationCoordinate2D?,
    initialFormat: CoordinateFormat = .ddm,
    onConfirm: @escaping (CLLocationCoordinate2D, CoordinateFormat) -> Void
  ) {
    self._controller = State(
      wrappedValue: MarineCoordinateMaskController(
        initialCoordinate: initialCoordinate,
        format: initialFormat
      )
    )
    self.onConfirm = onConfirm
  }

  private var screenActions: [MarineScreenAction] {
    [
      MarineScreenAction(role: .cancel, title: "Cancel", icon: .close) {
        dismiss()
      },
      MarineScreenAction(
        role: .confirm,
        title: "Done",
        icon: .save,
        isDisabled: !controller.canConfirm
      ) {
        confirmSelection()
      }
    ]
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        ScrollViewReader { scrollProxy in
          ScrollView {
            VStack(spacing: MarineTheme.Spacing.small) {
              formatBar
              axisCard(for: .latitude)
                .id(Self.cardID(for: .latitude))
              axisCard(for: .longitude)
                .id(Self.cardID(for: .longitude))
            }
            .padding(.horizontal, MarineTheme.Spacing.medium)
            .padding(.vertical, MarineTheme.Spacing.small)
            .frame(maxWidth: MarineTheme.Metrics.modalContentMaxWidth)
            .frame(maxWidth: .infinity)
          }
          .scrollIndicators(.hidden)
          .onChange(of: controller.activeAxis) { _, newAxis in
            withAnimation(.easeInOut(duration: 0.25)) {
              scrollProxy.scrollTo(Self.cardID(for: newAxis), anchor: .center)
            }
          }
        }
        // Overlay toast avoids shifting the coordinate cards vertically under the user's fingers on Copy/Paste.
        .overlay(alignment: .bottom) {
          feedbackToast
            .padding(.horizontal, MarineTheme.Spacing.medium)
            .padding(.bottom, MarineTheme.Spacing.small)
            .animation(.easeInOut(duration: 0.2), value: isCopied)
            .animation(.easeInOut(duration: 0.2), value: controller.pasteFeedback)
            .allowsHitTesting(false)
        }

        Divider()

        MarineCoordinateMaskKeypad(
          activeAxis: controller.activeAxis,
          activeHemisphere: controller.hemisphere(for: controller.activeAxis),
          isClearEnabled: controller.hasAnyDigit(for: controller.activeAxis),
          canMoveLeft: canMoveCursorLeft,
          canMoveRight: canMoveCursorRight,
          onDigit: { digit in
            clearCopyBanner()
            controller.enterDigit(digit)
            isKeyboardFocused = true
          },
          onDeleteBackward: {
            clearCopyBanner()
            let didDelete = controller.deleteBackward()
            isKeyboardFocused = true
            return didDelete
          },
          onToggleHemisphere: {
            clearCopyBanner()
            controller.toggleActiveHemisphere()
            isKeyboardFocused = true
          },
          onMoveLeft: {
            controller.moveCursorLeft()
            isKeyboardFocused = true
          },
          onMoveRight: {
            controller.moveCursorRight()
            isKeyboardFocused = true
          },
          onClearAxis: {
            clearCopyBanner()
            controller.clearActiveAxis()
            isKeyboardFocused = true
          },
          onSwitchAxis: {
            controller.jumpToOtherAxis()
            isKeyboardFocused = true
          }
        )
        .padding(.horizontal, MarineTheme.Spacing.medium)
        .padding(.top, MarineTheme.Spacing.small)
        .padding(.bottom, MarineTheme.Spacing.medium)
        .frame(maxWidth: MarineTheme.Metrics.modalContentMaxWidth)
        .frame(maxWidth: .infinity)
        .background(marineTheme.colors.keypadTrayBackground.ignoresSafeArea(edges: .bottom))
      }
      .background(marineTheme.colors.panelBackground.ignoresSafeArea())
      .navigationTitle("Coordinates")
      .navigationBarTitleDisplayMode(.inline)
      .marineScreenActions(screenActions)
      // Enable immediate iPad hardware keyboard input without rendering a system focus ring around the sheet.
      .focusable()
      .focusEffectDisabled()
      .focused($isKeyboardFocused)
      .onAppear {
        isKeyboardFocused = true
      }
      .onKeyPress { keyPress in
        handleKeyPress(keyPress)
      }
    }
    // Why gated on `hasUnsavedChanges`: prevents rough-sea or scroll-induced swipe-down from silently discarding
    // typed digits, while keeping an untouched editor effortless to dismiss with a standard iOS swipe.
    .interactiveDismissDisabled(controller.hasUnsavedChanges)
    .sensoryFeedback(.impact(weight: .medium), trigger: copyActionCount)
    .sensoryFeedback(.success, trigger: pasteSuccessCount)
    .sensoryFeedback(.warning, trigger: pasteErrorCount)
    .sensoryFeedback(.selection, trigger: selectionFeedbackCount)
    .task(id: copyActionCount) {
      guard copyActionCount > 0 else { return }
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      isCopied = false
    }
    .task(id: controller.pasteAttemptCount) {
      guard controller.pasteAttemptCount > 0, controller.pasteFeedback != nil else { return }
      try? await Task.sleep(for: .seconds(2.5))
      guard !Task.isCancelled else { return }
      controller.clearPasteFeedback()
    }
  }

  // MARK: - Format Picker & Smart Paste

  private var formatBar: some View {
    HStack(spacing: MarineTheme.Spacing.medium) {
      Picker(
        "Coordinate format",
        selection: Binding(
          get: { controller.format },
          set: { selectFormat($0) }
        )
      ) {
        ForEach(CoordinateFormat.allCases) { option in
          Text(verbatim: option.shortPattern)
            .tag(option)
        }
      }
      .pickerStyle(.segmented)
      .controlSize(marineTheme.isGloveMode ? .large : .regular)
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.height
      } action: { height in
        if height > 0, abs(formatPickerHeight - height) > 0.5 {
          formatPickerHeight = height
        }
      }
      .accessibilityLabel("Coordinate format")

      pasteButton
    }
    // Why `.xxxLarge`: keeps the 3 format segments (`D° M' S"`) and the icon-only Paste button on one row at 375 pt.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  private var pasteButton: some View {
    // Why a plain button reading `UIPasteboard` rather than `UIPasteControl` / SwiftUI `PasteButton`:
    // the system secure paste control rendered dimmed and ignored taps in this sheet, even with text on the
    // pasteboard, so Paste never worked. Reading the pasteboard directly is silent for in-app copies; text from
    // another app may show the iOS "Allow Paste" prompt, which is better than a dead button.
    // Observed on iPhone and in the iOS 27.2 Simulator, where even a default `UIPasteControl` stayed dimmed here.
    let side = formatPickerHeight > 0 ? formatPickerHeight : marineTheme.metrics.pasteButtonFallbackHeight
    // Match the segmented picker silhouette: capsule with iOS 26 Liquid Glass, rounded rectangle before.
    let shape: AnyShape
    if #available(iOS 26.0, *) {
      shape = AnyShape(Capsule())
    } else {
      shape = AnyShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
    }

    return Button {
      pasteFromClipboard()
    } label: {
      Image(marineIcon: .paste)
        .marineFont(.body)
        .foregroundStyle(marineTheme.colors.onPrimary)
        .frame(width: side, height: side)
        .background(marineTheme.colors.primary, in: shape)
    }
    .buttonStyle(MarineButtonStyle(.custom))
    // After the style: the whole `minTouchTarget` frame (66 pt in Glove Mode) reacts, not only the visible pill.
    .contentShape(Rectangle())
    .accessibilityLabel("Paste coordinates")
  }

  @ViewBuilder
  private var feedbackToast: some View {
    if isCopied {
      toastPill(
        icon: .select,
        message: "Coordinates copied",
        tint: marineTheme.colors.primary
      )
    } else if let feedback = controller.pasteFeedback {
      switch feedback {
      case .pasted:
        toastPill(
          icon: .select,
          message: "Coordinates pasted",
          tint: marineTheme.colors.primary
        )
      case .invalidClipboard:
        toastPill(
          icon: .warningFill,
          message: "No valid coordinates in clipboard",
          tint: marineTheme.colors.error
        )
      }
    }
  }

  private func toastPill(icon: MarineIcon, message: LocalizedStringKey, tint: Color) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      Image(marineIcon: icon)
        .marineFont(.caption)
        .accessibilityHidden(true)
      Text(message)
        .marineFont(.caption)
        .fontWeight(.semibold)
        .lineLimit(2)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .multilineTextAlignment(.leading)
    }
    .foregroundStyle(tint)
    .padding(.horizontal, MarineTheme.Spacing.medium)
    .padding(.vertical, MarineTheme.Spacing.small)
    .background(marineTheme.colors.surfaceBackground, in: Capsule())
    .overlay {
      Capsule()
        .strokeBorder(marineTheme.colors.border, lineWidth: MarineTheme.Metrics.borderWidth)
    }
    .shadow(
      color: marineTheme.colors.shadow,
      radius: MarineTheme.Metrics.shadowRadius,
      y: MarineTheme.Metrics.shadowOffset
    )
    // Match the modal's Dynamic Type ceiling so long localized messages never cover the Longitude card.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }

  // MARK: - Axis Card

  private func axisCard(for axis: CoordinateAxis) -> some View {
    let isActive = controller.activeAxis == axis
    let error = controller.axisError(for: axis)
    let hasGhostZeros = controller.hasGhostZeros(for: axis)
    let hemisphere = controller.hemisphere(for: axis)
    let shape = RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)

    return VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.small) {
        axisTitleText(for: axis)
          .marineFont(.subheadline)
          .fontWeight(.semibold)
          .foregroundStyle(axisHeaderColor(isActive: isActive, hasError: error != nil))
          .lineLimit(1)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)

        if hasGhostZeros {
          Text("Trailing zeros")
            .marineFont(.caption2)
            .foregroundStyle(marineTheme.colors.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        }

        Spacer(minLength: MarineTheme.Spacing.tiny)

        // Display-only cardinal indicator: hemisphere toggling lives on the dedicated 66 pt keypad key so the
        // card header stays compact and both Latitude and Longitude remain visible together without scrolling.
        Text(verbatim: hemisphere.localizedSymbol)
          .marineFont(.headline)
          .fontWeight(.bold)
          .foregroundStyle(isActive ? marineTheme.colors.primary : marineTheme.colors.textPrimary)
      }
      .padding(.horizontal, MarineTheme.Spacing.tiny)
      .contentShape(Rectangle())
      .onTapGesture {
        clearCopyBanner()
        if !isActive {
          selectionFeedbackCount &+= 1
          controller.selectSlot(axis, index: 0)
        }
        isKeyboardFocused = true
      }

      MarineCoordinateMaskStrip(
        template: controller.template(for: axis),
        slots: controller.slots(for: axis),
        ghostZeroIndices: controller.ghostZeroIndices(for: axis),
        activeSlotIndex: isActive ? controller.cursor.index : nil,
        hasError: error != nil,
        onSelectSlot: { index in
          clearCopyBanner()
          controller.selectSlot(axis, index: index)
          isKeyboardFocused = true
        }
      )

      axisFooter(for: axis, isActive: isActive, error: error)
    }
    .padding(.horizontal, MarineTheme.Spacing.small)
    .padding(.vertical, MarineTheme.Spacing.small)
    .background(marineTheme.colors.surfaceBackground, in: shape)
    .overlay {
      if let borderColor = axisBorderColor(isActive: isActive, hasError: error != nil) {
        shape.strokeBorder(borderColor, lineWidth: MarineTheme.Metrics.activeBorderWidth)
      }
    }
    // Why `.xxxLarge`: on a 375 pt iPhone SE in French, `"Longitude"` + `"Zéros finaux"` + `"W"` crowd and
    // truncate above `.xxxLarge`; matching picker, strip, and keypad keeps the modal scale consistent.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  @ViewBuilder
  private func axisTitleText(for axis: CoordinateAxis) -> some View {
    if axis == .latitude {
      Text("Latitude")
    } else {
      Text("Longitude")
    }
  }

  @ViewBuilder
  private func axisFooter(
    for axis: CoordinateAxis,
    isActive: Bool,
    error: CoordinateValidationError?
  ) -> some View {
    if let error, let message = error.errorDescription {
      HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.tiny) {
        Image(marineIcon: .warningFill)
          .marineFont(.caption)
          .accessibilityHidden(true)
        Text(verbatim: message)
          .marineFont(.caption)
      }
      .foregroundStyle(marineTheme.colors.error)
    } else if !isActive && !controller.isAxisComplete(axis) {
      if controller.hasAnyDigit(for: axis) {
        Text("Incomplete — enter remaining digits")
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.textSecondary)
      } else if controller.isAxisComplete(controller.activeAxis) {
        Group {
          if axis == .latitude {
            Text("Latitude required")
          } else {
            Text("Longitude required")
          }
        }
        .marineFont(.caption)
        .foregroundStyle(marineTheme.colors.textSecondary)
      }
    }
  }

  // MARK: - Helpers & Actions

  private var canMoveCursorLeft: Bool {
    !(controller.cursor.axis == .latitude && controller.cursor.index == 0)
  }

  private var canMoveCursorRight: Bool {
    let lastLonIndex = controller.template(for: .longitude).slotCount - 1
    return !(controller.cursor.axis == .longitude && controller.cursor.index >= lastLonIndex)
  }

  private func axisHeaderColor(isActive: Bool, hasError: Bool) -> Color {
    if hasError {
      return marineTheme.colors.error
    }
    return isActive ? marineTheme.colors.primary : marineTheme.colors.textSecondary
  }

  private func axisBorderColor(isActive: Bool, hasError: Bool) -> Color? {
    if hasError {
      return marineTheme.colors.error
    }
    return isActive ? marineTheme.colors.primaryFaded : nil
  }

  private func selectFormat(_ newFormat: CoordinateFormat) {
    guard controller.format != newFormat else { return }
    clearCopyBanner()
    selectionFeedbackCount &+= 1
    controller.selectFormat(newFormat)
    isKeyboardFocused = true
  }

  private func copyCoordinateToClipboard() {
    guard let formatted = controller.formattedCoordinateForCopy else { return }
    UIPasteboard.general.string = formatted
    controller.clearPasteFeedback()
    isCopied = true
    copyActionCount &+= 1
    isKeyboardFocused = true
  }

  private func handlePastedStrings(_ items: [String]) {
    clearCopyBanner()
    let candidate = items.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? items.first
    let succeeded = controller.applyPastedText(candidate)
    if succeeded {
      pasteSuccessCount &+= 1
    } else {
      pasteErrorCount &+= 1
    }
    isKeyboardFocused = true
  }

  private func clearCopyBanner() {
    guard isCopied else { return }
    isCopied = false
  }

  private func confirmSelection() {
    guard let coordinate = controller.resolvedCoordinate else { return }
    onConfirm(coordinate, controller.format)
    dismiss()
  }

  private func pasteFromClipboard() {
    defer { isKeyboardFocused = true }
    guard UIPasteboard.general.hasStrings else {
      handlePastedStrings([])
      return
    }
    // `hasStrings` does not trigger the iOS paste prompt. If it is true yet `strings` is nil or empty,
    // the user declined the system paste alert: stay silent rather than showing a false invalid-clipboard error.
    guard let strings = UIPasteboard.general.strings, !strings.isEmpty else {
      return
    }
    handlePastedStrings(strings)
  }

  private func handleKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
    guard let action = Self.keyAction(
      key: keyPress.key,
      characters: keyPress.characters,
      modifiers: keyPress.modifiers
    ) else {
      return .ignored
    }

    if keyPress.phase == .repeat && !action.allowsKeyRepeat {
      return .handled
    }

    switch action {
    case .enterDigit(let digit):
      clearCopyBanner()
      controller.enterDigit(digit)
    case .deleteBackward:
      clearCopyBanner()
      controller.deleteBackward()
    case .moveLeft:
      controller.moveCursorLeft()
    case .moveRight:
      controller.moveCursorRight()
    case .focusAxis(let axis):
      if controller.activeAxis != axis {
        controller.jumpToOtherAxis()
      }
    case .switchAxis:
      controller.jumpToOtherAxis()
    case .setHemisphere(let hemisphere):
      clearCopyBanner()
      controller.setHemisphere(hemisphere, for: hemisphere.axis)
    case .confirm:
      if controller.canConfirm {
        confirmSelection()
      }
    case .cancel:
      dismiss()
    case .copy:
      copyCoordinateToClipboard()
    case .paste:
      pasteFromClipboard()
    }

    return .handled
  }

  // MARK: - Pure Helpers (Testable)

  static func cardID(for axis: CoordinateAxis) -> String {
    axis == .latitude ? "latCard" : "lonCard"
  }

  /// Maps a hardware keyboard event into a coordinate-mask editor action.
  /// Recognizes `⌘C` / `⌘V` clipboard shortcuts and `Esc` to cancel while ignoring other system shortcuts.
  static func keyAction(
    key: KeyEquivalent,
    characters: String,
    modifiers: EventModifiers
  ) -> CoordinateMaskKeyAction? {
    if modifiers.contains(.command) {
      guard modifiers.isDisjoint(with: [.control, .option, .shift]) else {
        return nil
      }
      let commandChar = characters.isEmpty ? String(key.character) : characters
      guard commandChar.count == 1 else {
        return nil
      }
      switch commandChar.lowercased() {
      case "c":
        return .copy
      case "v":
        return .paste
      default:
        return nil
      }
    }

    guard modifiers.isDisjoint(with: [.command, .control, .option]) else {
      return nil
    }

    switch key {
    case .delete:
      return .deleteBackward
    case .leftArrow:
      return .moveLeft
    case .rightArrow:
      return .moveRight
    case .upArrow:
      return .focusAxis(.latitude)
    case .downArrow:
      return .focusAxis(.longitude)
    case .tab:
      return .switchAxis
    case .return:
      return .confirm
    case .escape:
      return .cancel
    default:
      break
    }

    guard characters.count == 1, let char = characters.first else {
      return nil
    }

    if let ascii = char.asciiValue, ascii >= 48 && ascii <= 57 {
      return .enterDigit(Int(ascii - 48))
    }

    switch char.lowercased() {
    case "n":
      return .setHemisphere(.north)
    case "s":
      return .setHemisphere(.south)
    case "e":
      return .setHemisphere(.east)
    case "w", "o":
      // Accept both SHOM/IHO `W` and French `O` (Ouest) on hardware keyboards.
      return .setHemisphere(.west)
    default:
      return nil
    }
  }
}

// MARK: - Sheet Presentation Modifier

@MainActor
private struct MarineCoordinateEditorSheetModifier: ViewModifier {
  @Environment(\.marineTheme) private var marineTheme

  @Binding var isPresented: Bool
  let isEditing: Bool
  let editorState: MarineCoordinateEditorState

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $isPresented) {
        MarineCoordinateMaskEditorSheet(
          initialCoordinate: editorState.coordinate,
          initialFormat: editorState.format
        ) { coordinate, format in
          editorState.setCoordinate(coordinate, format: format, notify: true)
        }
        .environment(\.marineTheme, marineTheme)
        // Standard page sheet on iPhone (no grab indicator since there is only one detent)
        // and compact native form sheet on iPad instead of an oversized empty modal.
        .presentationSizing(.form)
        .presentationBackground(marineTheme.colors.panelBackground)
      }
      .onChange(of: isEditing) { _, editing in
        if !editing && isPresented {
          isPresented = false
        }
      }
  }
}

extension View {
  /// Presents `MarineCoordinateMaskEditorSheet` and commits confirmed edits back into `editorState`.
  ///
  /// Attach outside `List` / `Section` rows (e.g. on the `List` itself) so `UICollectionView` cell recycling
  /// never tears down the active sheet presentation. Automatically dismisses when `isEditing` becomes `false`.
  @MainActor
  func marineCoordinateEditorSheet(
    isPresented: Binding<Bool>,
    isEditing: Bool,
    editorState: MarineCoordinateEditorState
  ) -> some View {
    modifier(
      MarineCoordinateEditorSheetModifier(
        isPresented: isPresented,
        isEditing: isEditing,
        editorState: editorState
      )
    )
  }
}

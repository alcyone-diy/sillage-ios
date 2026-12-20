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
              utilityBar
              feedbackBanner
                .animation(.easeInOut(duration: 0.2), value: isCopied)
                .animation(.easeInOut(duration: 0.2), value: controller.pasteFeedback)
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
            controller.deleteBackward()
            isKeyboardFocused = true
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
        .background(marineTheme.colors.panelBackground)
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

  // MARK: - Utility Bar (Single Line, 375 pt Glove Mode Safe)

  private var utilityBar: some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      formatMenu
      copyButton
      pasteButton
    }
    // Why `.xxxLarge`: keeps Format menu, Copy button, and system PasteButton on one clean row at 375 pt in Glove Mode.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  private var formatMenu: some View {
    Menu {
      Picker(
        "Coordinate format",
        selection: Binding(
          get: { controller.format },
          set: { selectFormat($0) }
        )
      ) {
        ForEach(CoordinateFormat.allCases) { option in
          VStack(alignment: .leading) {
            Text(verbatim: Self.maskPattern(for: option))
            Text(verbatim: option.localizedName)
          }
          .tag(option)
        }
      }
    } label: {
      HStack(spacing: MarineTheme.Spacing.tiny) {
        Text(verbatim: Self.maskPattern(for: controller.format))
          .marineFont(.subheadline)
          .fontWeight(.semibold)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)

        Spacer(minLength: MarineTheme.Spacing.tiny)

        Image(systemName: "chevron.up.chevron.down")
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.textSecondary)
      }
      .foregroundStyle(marineTheme.colors.textPrimary)
      .padding(.horizontal, MarineTheme.Spacing.small)
      .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
      .background(
        marineTheme.colors.surfaceBackground,
        in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
          .strokeBorder(marineTheme.colors.border, lineWidth: MarineTheme.Metrics.borderWidth)
      }
      .contentShape(Rectangle())
    }
    .accessibilityLabel("Coordinate format")
  }

  private var copyButton: some View {
    let isEnabled = controller.canConfirm

    return Button {
      copyCoordinateToClipboard()
    } label: {
      Image(marineIcon: isCopied ? .save : .copy)
        .marineFont(.headline)
        .bold(isCopied)
        .foregroundStyle(
          isEnabled
            ? (isCopied ? marineTheme.colors.primary : marineTheme.colors.textPrimary)
            : marineTheme.colors.inactive
        )
        .contentTransition(.symbolEffect(.replace))
        .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
        .background(
          isEnabled ? marineTheme.colors.surfaceBackground : marineTheme.colors.disabledBackground,
          in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
            .strokeBorder(
              isCopied ? marineTheme.colors.primary : marineTheme.colors.border,
              lineWidth: isCopied ? MarineTheme.Metrics.activeBorderWidth : MarineTheme.Metrics.borderWidth
            )
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .animation(.easeInOut(duration: 0.2), value: isCopied)
    .accessibilityLabel(isCopied ? Text("Coordinates copied") : Text("Copy coordinates"))
  }

  private var pasteButton: some View {
    // Why system `PasteButton` with `.controlSize(.large)` and `.labelStyle(.iconOnly)`:
    // `UIPasteControl` reads the clipboard out-of-process, avoiding the iOS paste permission alert whose small
    // native buttons are much harder to tap with wet fingers/gloves than `UIPasteControl`'s ~50 pt `.large` cap
    // (same OS-ceiling exception as system navigation bar buttons). Using `.large` everywhere exceeds 44 pt in
    // standard mode, and `.iconOnly` pairs cleanly with `copyButton` while preventing `"DD° MM' SS.s\""` from
    // truncating on a 375 pt iPhone SE at `.xxxLarge`.
    PasteButton(payloadType: String.self) { items in
      handlePastedStrings(items)
    }
    .labelStyle(.iconOnly)
    .buttonBorderShape(.roundedRectangle(radius: MarineTheme.Metrics.cornerRadius))
    .controlSize(.large)
    .tint(marineTheme.colors.primary)
  }

  @ViewBuilder
  private var feedbackBanner: some View {
    if isCopied {
      statusRow(
        icon: .select,
        message: "Coordinates copied",
        tint: marineTheme.colors.primary
      )
    } else if let feedback = controller.pasteFeedback {
      switch feedback {
      case .pasted:
        statusRow(
          icon: .select,
          message: "Coordinates pasted",
          tint: marineTheme.colors.primary
        )
      case .invalidClipboard:
        statusRow(
          icon: .warningFill,
          message: "No valid coordinates in clipboard",
          tint: marineTheme.colors.error
        )
      }
    }
  }

  private func statusRow(icon: MarineIcon, message: LocalizedStringKey, tint: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.tiny) {
      Image(marineIcon: icon)
        .marineFont(.caption)
        .accessibilityHidden(true)
      Text(message)
        .marineFont(.caption)
      Spacer(minLength: 0)
    }
    .foregroundStyle(tint)
    .padding(.horizontal, MarineTheme.Spacing.tiny)
    .transition(.opacity)
  }

  // MARK: - Axis Card

  private func axisCard(for axis: CoordinateAxis) -> some View {
    let isActive = controller.activeAxis == axis
    let error = controller.axisError(for: axis)
    let hasGhostZeros = controller.hasGhostZeros(for: axis)
    let hemisphere = controller.hemisphere(for: axis)
    let shape = RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)

    return VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        HStack(spacing: MarineTheme.Spacing.small) {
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
              .padding(.horizontal, MarineTheme.Spacing.small)
              .padding(.vertical, MarineTheme.Spacing.tiny)
              .background(marineTheme.colors.panelBackground, in: Capsule())
              .overlay {
                Capsule()
                  .strokeBorder(marineTheme.colors.border, lineWidth: MarineTheme.Metrics.borderWidth)
              }
          }

          Spacer(minLength: MarineTheme.Spacing.tiny)
        }
        .frame(minHeight: marineTheme.minTouchTarget)
        .contentShape(Rectangle())
        .onTapGesture {
          if !isActive {
            selectionFeedbackCount &+= 1
            controller.selectSlot(axis, index: 0)
          }
          isKeyboardFocused = true
        }

        hemisphereButton(for: axis, hemisphere: hemisphere, isActive: isActive)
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
      shape.strokeBorder(
        axisBorderColor(isActive: isActive, hasError: error != nil),
        lineWidth: isActive ? MarineTheme.Metrics.activeBorderWidth : MarineTheme.Metrics.borderWidth
      )
    }
    // Why `.xxxLarge`: on a 375 pt iPhone SE in French, `"Longitude"` + `"Zéros finaux"` + `"W"` crowd and
    // truncate above `.xxxLarge`; matching `utilityBar`, strip, and keypad keeps the modal scale consistent.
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

  private func hemisphereButton(
    for axis: CoordinateAxis,
    hemisphere: CoordinateHemisphere,
    isActive: Bool
  ) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: MarineTheme.Metrics.maskDigitTileCornerRadius,
      style: .continuous
    )

    return Button {
      clearCopyBanner()
      selectionFeedbackCount &+= 1
      controller.toggleHemisphere(for: axis)
      isKeyboardFocused = true
    } label: {
      Text(verbatim: hemisphere.localizedSymbol)
        .marineFont(.headline)
        .fontWeight(.bold)
        .foregroundStyle(isActive ? marineTheme.colors.primary : marineTheme.colors.textPrimary)
        .padding(.horizontal, MarineTheme.Spacing.tiny)
        .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
        .background(
          isActive ? marineTheme.colors.secondaryActionBackground : marineTheme.colors.panelBackground,
          in: shape
        )
        .overlay {
          shape.strokeBorder(
            isActive ? marineTheme.colors.primaryFaded : marineTheme.colors.border,
            lineWidth: MarineTheme.Metrics.borderWidth
          )
        }
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(axis == .latitude ? Text("Latitude hemisphere") : Text("Longitude hemisphere"))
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

  private func axisBorderColor(isActive: Bool, hasError: Bool) -> Color {
    if hasError {
      return marineTheme.colors.error
    }
    return isActive ? marineTheme.colors.primary : marineTheme.colors.border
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

  private func handleKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
    guard let action = Self.keyAction(
      key: keyPress.key,
      characters: keyPress.characters,
      modifiers: keyPress.modifiers
    ) else {
      return .ignored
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
    }

    return .handled
  }

  // MARK: - Pure Helpers (Testable)

  static func cardID(for axis: CoordinateAxis) -> String {
    axis == .latitude ? "latCard" : "lonCard"
  }

  /// Fixed-width mask notation label displayed in the coordinate editor format menu.
  static func maskPattern(for format: CoordinateFormat) -> String {
    switch format {
    case .ddm:
      return "DD° MM.mmm'"
    case .dms:
      return "DD° MM' SS.s\""
    case .dd:
      return "DD.ddddd°"
    }
  }

  /// Maps a hardware keyboard event into a coordinate-mask editor action, ignoring Command/Control shortcuts.
  static func keyAction(
    key: KeyEquivalent,
    characters: String,
    modifiers: EventModifiers
  ) -> CoordinateMaskKeyAction? {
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
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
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

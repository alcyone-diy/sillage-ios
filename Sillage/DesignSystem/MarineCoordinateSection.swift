//
//  MarineCoordinateSection.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import SwiftUI
import UIKit

/// Reusable coordinate display and inline multi-format (DDM / DMS / DD) editor section for `List` / `Form` screens.
///
/// - Read-only (`isEditing == false`): displays Latitude and Longitude in a single `displayFormat` (DDM by default)
///   with a quick copy action and context menu.
/// - Editing (`isEditing == true`): renders a Glove Mode–compatible format selector, 2-line-per-axis coordinate inputs
///   sized for narrow `320 pt` trailing drawers, Smart Paste, optional chart-adjustment action, and keyboard navigation.
struct MarineCoordinateSection: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let isEditing: Bool
  let displayCoordinate: CLLocationCoordinate2D?
  var displayFormat: CoordinateFormat = .ddm
  @Bindable var editorState: MarineCoordinateEditorState
  var onAdjustOnChartRequested: (() -> Void)? = nil

  @FocusState private var focusedField: Field?
  @State private var isCopied: Bool = false
  @State private var copyActionCount: Int = 0

  private enum Field: Hashable {
    case latDegrees
    case latMinutes
    case latSeconds
    case lonDegrees
    case lonMinutes
    case lonSeconds

    var axis: CoordinateAxis {
      switch self {
      case .latDegrees, .latMinutes, .latSeconds:
        return .latitude
      case .lonDegrees, .lonMinutes, .lonSeconds:
        return .longitude
      }
    }
  }

  var body: some View {
    Section {
      if isEditing {
        formatSelectorRow
        axisEditorRow(for: .latitude)
        axisEditorRow(for: .longitude)
        pasteActionRow

        if let onAdjustOnChartRequested {
          Button {
            focusedField = nil
            onAdjustOnChartRequested()
          } label: {
            HStack {
              Image(marineIcon: .crosshair)
              Text("Modify Position")
            }
          }
          .buttonStyle(MarineButtonStyle(.secondary))
          .marineListCell()
        }
      } else {
        readOnlyRow
      }
    } header: {
      Text("Location").marineSectionHeader()
    } footer: {
      if isEditing {
        let pasteHint = String(
          localized: "Supports pasting DDM, DMS, or DD.",
          comment: "Short footer hint explaining that Smart Paste accepts DDM, DMS, or DD coordinates"
        )
        Text(verbatim: "\(editorState.format.exampleFooter) \(pasteHint)")
          .marineFont(.footnote)
          .foregroundStyle(marineTheme.colors.textSecondary)
      }
    }
    .toolbar {
      if isEditing, focusedField != nil {
        ToolbarItemGroup(placement: .keyboard) {
          Button {
            moveFocus(by: -1)
          } label: {
            Image(systemName: "chevron.up")
          }
          .disabled(!canMoveFocus(by: -1))
          .accessibilityLabel("Previous field")

          Button {
            moveFocus(by: 1)
          } label: {
            Image(systemName: "chevron.down")
          }
          .disabled(!canMoveFocus(by: 1))
          .accessibilityLabel("Next field")

          Spacer()

          Button("Done") {
            focusedField = nil
          }
          .fontWeight(.semibold)
        }
      }
    }
    .onChange(of: isEditing) { _, editing in
      if !editing {
        focusedField = nil
        editorState.clearPasteFeedback()
      }
    }
    .onChange(of: editorState.format) { _, newFormat in
      reconcileFocus(for: newFormat)
    }
    .task(id: copyActionCount) {
      guard copyActionCount > 0 else { return }
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.2)) {
        isCopied = false
      }
      copyActionCount = 0
    }
    .task(id: editorState.pasteAttemptCount) {
      guard editorState.pasteAttemptCount > 0, editorState.pasteFeedback != nil else { return }
      try? await Task.sleep(for: .seconds(2.5))
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.2)) {
        editorState.clearPasteFeedback()
      }
    }
  }

  // MARK: - Read-Only Mode

  private var readOnlyRow: some View {
    let style = CoordinateFormatStyle(format: displayFormat)
    let validCoordinate = displayCoordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }
    let formattedPair = validCoordinate.map { style.format($0) }
    let formattedLat = validCoordinate.map { style.formatLatitude($0.latitude) } ?? style.formatLatitude(.nan)
    let formattedLon = validCoordinate.map { style.formatLongitude($0.longitude) } ?? style.formatLongitude(.nan)

    return HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
        Text(verbatim: formattedLat)
          .monospacedDigit()
          .marineFont(.body)
          .foregroundStyle(validCoordinate != nil ? marineTheme.colors.textPrimary : marineTheme.colors.textSecondary)
          .lineLimit(2)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
          .transaction { $0.animation = nil }

        Text(verbatim: formattedLon)
          .monospacedDigit()
          .marineFont(.body)
          .foregroundStyle(validCoordinate != nil ? marineTheme.colors.textPrimary : marineTheme.colors.textSecondary)
          .lineLimit(2)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
          .transaction { $0.animation = nil }
      }

      Spacer(minLength: MarineTheme.Spacing.small)

      if let formattedPair {
        Button {
          copyCoordinateToClipboard(formattedPair)
        } label: {
          Image(marineIcon: isCopied ? .save : .copy)
            .marineFont(.body)
            .bold(isCopied)
            .foregroundStyle(isCopied ? marineTheme.colors.primary : marineTheme.colors.textSecondary)
            .contentTransition(.symbolEffect(.replace))
            .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
            .background(
              marineTheme.colors.panelBackground,
              in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCopied ? Text("Coordinates copied") : Text("Copy coordinates"))
      }
    }
    .marineListCell()
    .contextMenu {
      if let formattedPair {
        Button {
          copyCoordinateToClipboard(formattedPair)
        } label: {
          Label("Copy Coordinates", marineIcon: .copy)
        }
      }
    }
  }

  // MARK: - Edit Mode: Format Selector

  private var formatSelectorRow: some View {
    // Custom segmented buttons rather than system Picker(.segmented) so Glove Mode honors the 66 pt minimum target height.
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: MarineTheme.Spacing.tiny) {
          formatSelectorButtons
        }
      } else {
        HStack(spacing: MarineTheme.Spacing.tiny) {
          formatSelectorButtons
        }
      }
    }
    .padding(MarineTheme.Spacing.tiny)
    .background(
      marineTheme.colors.panelBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Coordinate format")
    .marineListCell()
  }

  @ViewBuilder
  private var formatSelectorButtons: some View {
    let segmentCornerRadius = MarineTheme.Metrics.cornerRadius - MarineTheme.Spacing.tiny

    ForEach(CoordinateFormat.allCases) { formatOption in
      let isSelected = editorState.format == formatOption
      Button {
        selectFormat(formatOption)
      } label: {
        Text(verbatim: formatOption.shortPattern)
          .marineFont(.subheadline)
          .fontWeight(isSelected ? .semibold : .regular)
          .foregroundStyle(isSelected ? marineTheme.colors.onPrimary : marineTheme.colors.textPrimary)
          .lineLimit(1)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
          .padding(.horizontal, MarineTheme.Spacing.tiny)
          .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
          .background(
            isSelected ? marineTheme.colors.primary : Color.clear,
            in: RoundedRectangle(cornerRadius: segmentCornerRadius, style: .continuous)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(formatOption.localizedName)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }

  // MARK: - Edit Mode: Axis Editor (2-Line Layout)

  private func axisEditorRow(for axis: CoordinateAxis) -> some View {
    let error = axis == .latitude ? editorState.latitudeError : editorState.longitudeError

    return VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      axisHeader(for: axis)
      axisNumericFields(for: axis, hasError: error != nil)

      if let error, let message = error.errorDescription {
        HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.tiny) {
          Image(marineIcon: .warningFill)
            .marineFont(.caption)
            .accessibilityHidden(true)
          Text(verbatim: message)
            .marineFont(.caption)
        }
        .foregroundStyle(marineTheme.colors.error)
        .accessibilityElement(children: .combine)
      }
    }
    .marineListCell()
  }

  @ViewBuilder
  private func axisHeader(for axis: CoordinateAxis) -> some View {
    let title: LocalizedStringKey = axis == .latitude ? "Latitude" : "Longitude"

    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
        Text(title)
          .marineFont(.subheadline)
          .fontWeight(.semibold)
          .foregroundStyle(marineTheme.colors.textSecondary)

        hemisphereSelector(for: axis)
      }
    } else {
      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        Text(title)
          .marineFont(.subheadline)
          .fontWeight(.semibold)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .lineLimit(1)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)

        Spacer(minLength: MarineTheme.Spacing.small)

        hemisphereSelector(for: axis)
      }
    }
  }

  private func hemisphereSelector(for axis: CoordinateAxis) -> some View {
    let segmentCornerRadius = MarineTheme.Metrics.cornerRadius - MarineTheme.Spacing.tiny
    let selectedHemisphere = axis == .latitude ? editorState.latHemisphere : editorState.lonHemisphere

    return HStack(spacing: MarineTheme.Spacing.tiny) {
      ForEach(axis.validHemispheres) { hemisphere in
        let isSelected = selectedHemisphere == hemisphere
        Button {
          selectHemisphere(hemisphere, for: axis)
        } label: {
          Text(verbatim: hemisphere.localizedSymbol)
            .marineFont(.headline)
            .foregroundStyle(isSelected ? marineTheme.colors.onPrimary : marineTheme.colors.textPrimary)
            .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
            .background(
              isSelected ? marineTheme.colors.primary : Color.clear,
              in: RoundedRectangle(cornerRadius: segmentCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hemisphere.localizedName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(MarineTheme.Spacing.tiny)
    .background(
      marineTheme.colors.panelBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
  }

  @ViewBuilder
  private func axisNumericFields(for axis: CoordinateAxis, hasError: Bool) -> some View {
    let degreesBinding = axis == .latitude ? $editorState.latDegreesText : $editorState.lonDegreesText
    let minutesBinding = axis == .latitude ? $editorState.latMinutesText : $editorState.lonMinutesText
    let secondsBinding = axis == .latitude ? $editorState.latSecondsText : $editorState.lonSecondsText

    let degreesField: Field = axis == .latitude ? .latDegrees : .lonDegrees
    let minutesField: Field = axis == .latitude ? .latMinutes : .lonMinutes
    let secondsField: Field = axis == .latitude ? .latSeconds : .lonSeconds

    let degreesLabel: LocalizedStringKey = axis == .latitude ? "Latitude degrees" : "Longitude degrees"
    let minutesLabel: LocalizedStringKey = axis == .latitude ? "Latitude minutes" : "Longitude minutes"
    let secondsLabel: LocalizedStringKey = axis == .latitude ? "Latitude seconds" : "Longitude seconds"

    switch editorState.format {
    case .ddm:
      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: MarineTheme.Spacing.small) {
          ddmFields(
            axis: axis,
            degreesBinding: degreesBinding,
            minutesBinding: minutesBinding,
            degreesField: degreesField,
            minutesField: minutesField,
            degreesLabel: degreesLabel,
            minutesLabel: minutesLabel,
            hasError: hasError
          )
        }
      } else {
        HStack(spacing: MarineTheme.Spacing.small) {
          ddmFields(
            axis: axis,
            degreesBinding: degreesBinding,
            minutesBinding: minutesBinding,
            degreesField: degreesField,
            minutesField: minutesField,
            degreesLabel: degreesLabel,
            minutesLabel: minutesLabel,
            hasError: hasError
          )
        }
      }

    case .dms:
      // Stack 3 DMS fields earlier (`.xxLarge`+) so narrow 320 pt trailing drawers never crowd or scroll values.
      if dynamicTypeSize >= .xxLarge {
        VStack(spacing: MarineTheme.Spacing.small) {
          dmsFields(
            axis: axis,
            degreesBinding: degreesBinding,
            minutesBinding: minutesBinding,
            secondsBinding: secondsBinding,
            degreesField: degreesField,
            minutesField: minutesField,
            secondsField: secondsField,
            degreesLabel: degreesLabel,
            minutesLabel: minutesLabel,
            secondsLabel: secondsLabel,
            hasError: hasError
          )
        }
      } else {
        HStack(spacing: MarineTheme.Spacing.small) {
          dmsFields(
            axis: axis,
            degreesBinding: degreesBinding,
            minutesBinding: minutesBinding,
            secondsBinding: secondsBinding,
            degreesField: degreesField,
            minutesField: minutesField,
            secondsField: secondsField,
            degreesLabel: degreesLabel,
            minutesLabel: minutesLabel,
            secondsLabel: secondsLabel,
            hasError: hasError
          )
        }
      }

    case .dd:
      numericFieldBox(
        text: degreesBinding,
        placeholder: axis == .latitude ? "46.13780" : "1.17920",
        unit: "°",
        keyboardType: .decimalPad,
        field: degreesField,
        hasError: hasError,
        accessibilityLabel: degreesLabel
      )
    }
  }

  @ViewBuilder
  private func ddmFields(
    axis: CoordinateAxis,
    degreesBinding: Binding<String>,
    minutesBinding: Binding<String>,
    degreesField: Field,
    minutesField: Field,
    degreesLabel: LocalizedStringKey,
    minutesLabel: LocalizedStringKey,
    hasError: Bool
  ) -> some View {
    numericFieldBox(
      text: degreesBinding,
      placeholder: axis == .latitude ? "46" : "1",
      unit: "°",
      keyboardType: .numberPad,
      field: degreesField,
      hasError: hasError,
      accessibilityLabel: degreesLabel
    )
    numericFieldBox(
      text: minutesBinding,
      placeholder: axis == .latitude ? "08.268" : "10.752",
      unit: "'",
      keyboardType: .decimalPad,
      field: minutesField,
      hasError: hasError,
      accessibilityLabel: minutesLabel
    )
  }

  @ViewBuilder
  private func dmsFields(
    axis: CoordinateAxis,
    degreesBinding: Binding<String>,
    minutesBinding: Binding<String>,
    secondsBinding: Binding<String>,
    degreesField: Field,
    minutesField: Field,
    secondsField: Field,
    degreesLabel: LocalizedStringKey,
    minutesLabel: LocalizedStringKey,
    secondsLabel: LocalizedStringKey,
    hasError: Bool
  ) -> some View {
    numericFieldBox(
      text: degreesBinding,
      placeholder: axis == .latitude ? "46" : "1",
      unit: "°",
      keyboardType: .numberPad,
      field: degreesField,
      hasError: hasError,
      accessibilityLabel: degreesLabel
    )
    numericFieldBox(
      text: minutesBinding,
      placeholder: axis == .latitude ? "08" : "10",
      unit: "'",
      keyboardType: .numberPad,
      field: minutesField,
      hasError: hasError,
      accessibilityLabel: minutesLabel
    )
    numericFieldBox(
      text: secondsBinding,
      placeholder: axis == .latitude ? "16.1" : "45.1",
      unit: "\"",
      keyboardType: .decimalPad,
      field: secondsField,
      hasError: hasError,
      accessibilityLabel: secondsLabel
    )
  }

  private func numericFieldBox(
    text: Binding<String>,
    placeholder: String,
    unit: String,
    keyboardType: UIKeyboardType,
    field: Field,
    hasError: Bool,
    accessibilityLabel: LocalizedStringKey
  ) -> some View {
    let isFocused = focusedField == field
    let borderColor: Color = hasError
      ? marineTheme.colors.error
      : (isFocused ? marineTheme.colors.primary : marineTheme.colors.border)
    let borderWidth = (hasError || isFocused)
      ? MarineTheme.Metrics.borderWidth * 2
      : MarineTheme.Metrics.borderWidth

    // Apply minTouchTarget directly on TextField rather than wrapping the HStack in .onTapGesture
    // so native caret placement, double-tap selection, and text menus remain unobstructed when focused.
    return HStack(spacing: MarineTheme.Spacing.tiny) {
      TextField(text: text, prompt: Text(verbatim: placeholder)) {
        Text(accessibilityLabel)
      }
      .keyboardType(keyboardType)
      .multilineTextAlignment(.trailing)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .monospacedDigit()
      .marineFont(.body)
      .foregroundStyle(marineTheme.colors.textPrimary)
      .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
      .focused($focusedField, equals: field)

      Text(verbatim: unit)
        .marineFont(.body)
        .foregroundStyle(marineTheme.colors.textSecondary)
        .frame(minHeight: marineTheme.minTouchTarget)
        .contentShape(Rectangle())
        .onTapGesture {
          focusedField = field
        }
        .accessibilityHidden(true)
    }
    .padding(.horizontal, MarineTheme.Spacing.small)
    .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
    .background(
      marineTheme.colors.panelBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
        .strokeBorder(borderColor, lineWidth: borderWidth)
    )
  }

  // MARK: - Edit Mode: Smart Paste

  private var pasteActionRow: some View {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      Button {
        pasteFromClipboard()
      } label: {
        HStack {
          Image(marineIcon: .paste)
          Text("Paste Coordinates")
        }
      }
      .buttonStyle(MarineButtonStyle(.secondary))

      if let feedback = editorState.pasteFeedback {
        switch feedback {
        case .pasted:
          HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.tiny) {
            Image(marineIcon: .select)
              .marineFont(.caption)
              .accessibilityHidden(true)
            Text("Coordinates pasted")
              .marineFont(.caption)
          }
          .foregroundStyle(marineTheme.colors.primary)
          .accessibilityElement(children: .combine)
          .transition(.opacity)

        case .invalidClipboard:
          HStack(alignment: .firstTextBaseline, spacing: MarineTheme.Spacing.tiny) {
            Image(marineIcon: .warningFill)
              .marineFont(.caption)
              .accessibilityHidden(true)
            Text("No valid coordinates in clipboard")
              .marineFont(.caption)
          }
          .foregroundStyle(marineTheme.colors.error)
          .accessibilityElement(children: .combine)
          .transition(.opacity)
        }
      }
    }
    .marineListCell()
  }

  // MARK: - Actions & Keyboard Focus Helpers

  private func copyCoordinateToClipboard(_ text: String) {
    UIPasteboard.general.string = text
    let feedback = UIImpactFeedbackGenerator(style: .medium)
    feedback.impactOccurred()
    withAnimation(.easeInOut(duration: 0.2)) {
      isCopied = true
    }
    copyActionCount &+= 1
  }

  private func selectFormat(_ newFormat: CoordinateFormat) {
    guard editorState.format != newFormat else { return }
    let feedback = UISelectionFeedbackGenerator()
    feedback.selectionChanged()
    // Reconcile focus synchronously before switching formats so the keyboard does not dismiss
    // when the currently focused field (e.g. seconds) is removed by the new format layout.
    reconcileFocus(for: newFormat)
    editorState.format = newFormat
  }

  private func selectHemisphere(_ hemisphere: CoordinateHemisphere, for axis: CoordinateAxis) {
    let feedback = UISelectionFeedbackGenerator()
    switch axis {
    case .latitude:
      guard editorState.latHemisphere != hemisphere else { return }
      feedback.selectionChanged()
      editorState.latHemisphere = hemisphere
    case .longitude:
      guard editorState.lonHemisphere != hemisphere else { return }
      feedback.selectionChanged()
      editorState.lonHemisphere = hemisphere
    }
  }

  private func pasteFromClipboard() {
    // Deliberately uses a MarineButtonStyle(.secondary) Button + UIPasteboard rather than SwiftUI's
    // PasteButton so the control keeps the 66 pt Glove Mode touch target and consistent inline feedback.
    let clipboardText = UIPasteboard.general.string
    let succeeded = withAnimation(.easeInOut(duration: 0.2)) {
      editorState.applyPastedText(clipboardText)
    }
    let feedback = UINotificationFeedbackGenerator()
    feedback.notificationOccurred(succeeded ? .success : .warning)
    if succeeded {
      focusedField = nil
    }
  }

  private func activeFields(for format: CoordinateFormat) -> [Field] {
    switch format {
    case .ddm:
      return [.latDegrees, .latMinutes, .lonDegrees, .lonMinutes]
    case .dms:
      return [.latDegrees, .latMinutes, .latSeconds, .lonDegrees, .lonMinutes, .lonSeconds]
    case .dd:
      return [.latDegrees, .lonDegrees]
    }
  }

  private func canMoveFocus(by delta: Int) -> Bool {
    let fields = activeFields(for: editorState.format)
    guard let current = focusedField,
          let index = fields.firstIndex(of: current) else {
      return false
    }
    let targetIndex = index + delta
    return fields.indices.contains(targetIndex)
  }

  private func moveFocus(by delta: Int) {
    let fields = activeFields(for: editorState.format)
    guard let current = focusedField,
          let index = fields.firstIndex(of: current) else {
      return
    }
    let targetIndex = index + delta
    guard fields.indices.contains(targetIndex) else { return }
    focusedField = fields[targetIndex]
  }

  private func reconcileFocus(for newFormat: CoordinateFormat) {
    guard let current = focusedField else { return }
    guard !activeFields(for: newFormat).contains(current) else { return }

    // Keep the keyboard anchored on the same axis when switching to a format with fewer fields.
    switch (current.axis, newFormat) {
    case (.latitude, .dd):
      focusedField = .latDegrees
    case (.longitude, .dd):
      focusedField = .lonDegrees
    case (.latitude, .ddm):
      focusedField = .latMinutes
    case (.longitude, .ddm):
      focusedField = .lonMinutes
    case (_, .dms):
      break
    }
  }
}

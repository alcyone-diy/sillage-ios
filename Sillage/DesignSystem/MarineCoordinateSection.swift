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

/// Reusable coordinate display and modal-editor trigger section for `List` / `Form` screens.
///
/// - Read-only (`isEditing == false`): displays Latitude and Longitude in `displayFormat` (DDM by default)
///   with a borderless 1-tap copy button (`Menu` with `primaryAction` for instant `displayFormat` copy and
///   long-press multi-format picker) plus a matching multi-format `.contextMenu`.
/// - Editing (`isEditing == true`): renders a compact editable row displaying Latitude and Longitude in the
///   active `editorState.format` (opening `MarineCoordinateMaskEditorSheet` via `onEditCoordinatesRequested`)
///   alongside an optional native chart-adjustment action row and multi-format `.contextMenu`.
struct MarineCoordinateSection: View {
  @Environment(\.marineTheme) private var marineTheme

  let isEditing: Bool
  let displayCoordinate: CLLocationCoordinate2D?
  var displayFormat: CoordinateFormat = .ddm
  let editorState: MarineCoordinateEditorState
  var lockedFooter: LocalizedStringKey? = nil
  var onEditCoordinatesRequested: (() -> Void)? = nil
  var onAdjustOnChartRequested: (() -> Void)? = nil

  @State private var isCopied: Bool = false
  @State private var copyActionCount: Int = 0

  var body: some View {
    Section {
      if isEditing {
        editableSummaryRow

        if let onAdjustOnChartRequested {
          Button(action: onAdjustOnChartRequested) {
            Label("Modify Position", marineIcon: .crosshair)
              .marineFont(.body)
          }
          .tint(marineTheme.colors.primary)
          .marineListCell()
        }
      } else {
        readOnlyRow
      }
    } header: {
      Text("Location").marineSectionHeader()
    } footer: {
      if let lockedFooter {
        Text(lockedFooter)
          .marineFont(.caption)
      }
    }
    .sensoryFeedback(.impact(weight: .medium), trigger: copyActionCount)
    .task(id: copyActionCount) {
      guard copyActionCount > 0 else { return }
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.2)) {
        isCopied = false
      }
    }
  }

  // MARK: - Edit Mode

  private var editableSummaryRow: some View {
    let style = CoordinateFormatStyle(format: editorState.format)
    let validCoordinate = editorState.coordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }
    let formattedLat = validCoordinate.map { style.formatLatitude($0.latitude) } ?? style.formatLatitude(.nan)
    let formattedLon = validCoordinate.map { style.formatLongitude($0.longitude) } ?? style.formatLongitude(.nan)

    return Button {
      onEditCoordinatesRequested?()
    } label: {
      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        coordinateLines(
          latitude: formattedLat,
          longitude: formattedLon,
          hasValidCoordinate: validCoordinate != nil
        )

        Spacer(minLength: MarineTheme.Spacing.small)

        if onEditCoordinatesRequested != nil {
          // Use an edit icon rather than `chevron.right` because tapping opens a modal sheet, not a NavigationStack push.
          Image(marineIcon: .edit)
            .marineFont(.body)
            .foregroundStyle(marineTheme.colors.primary)
        }
      }
      // Match readOnlyRow's minimum height so toggling Edit <-> Read-only never jumps vertically in Glove Mode.
      .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .tint(marineTheme.colors.textPrimary)
    .disabled(onEditCoordinatesRequested == nil)
    .marineListCell()
    .contextMenu {
      if let validCoordinate {
        MarineCoordinateCopyMenuItems(coordinate: validCoordinate, onCopy: copyCoordinateToClipboard)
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
      coordinateLines(
        latitude: formattedLat,
        longitude: formattedLon,
        hasValidCoordinate: validCoordinate != nil
      )

      Spacer(minLength: MarineTheme.Spacing.small)

      if let validCoordinate, let formattedPair {
        Menu {
          MarineCoordinateCopyMenuItems(coordinate: validCoordinate, onCopy: copyCoordinateToClipboard)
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
        } primaryAction: {
          copyCoordinateToClipboard(formattedPair)
        }
        // Borderless keeps the tap target scoped to the copy control inside a List row without swallowing .contextMenu.
        .buttonStyle(.borderless)
        .accessibilityLabel(isCopied ? Text("Coordinates copied") : Text("Copy coordinates"))
      }
    }
    .frame(minHeight: marineTheme.minTouchTarget)
    .marineListCell()
    .contextMenu {
      if let validCoordinate {
        MarineCoordinateCopyMenuItems(coordinate: validCoordinate, onCopy: copyCoordinateToClipboard)
      }
    }
  }

  // MARK: - Shared Formatting & Actions

  private func coordinateLines(
    latitude: String,
    longitude: String,
    hasValidCoordinate: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text(verbatim: latitude)
        .monospacedDigit()
        .marineFont(.body)
        .foregroundStyle(hasValidCoordinate ? marineTheme.colors.textPrimary : marineTheme.colors.textSecondary)
        .lineLimit(2)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .transaction { $0.animation = nil }

      Text(verbatim: longitude)
        .monospacedDigit()
        .marineFont(.body)
        .foregroundStyle(hasValidCoordinate ? marineTheme.colors.textPrimary : marineTheme.colors.textSecondary)
        .lineLimit(2)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .transaction { $0.animation = nil }
    }
  }

  private func copyCoordinateToClipboard(_ text: String) {
    UIPasteboard.general.string = text
    withAnimation(.easeInOut(duration: 0.2)) {
      isCopied = true
    }
    copyActionCount &+= 1
  }
}

/// Reusable multi-format (`DDM`, `DMS`, `DD`) copy menu items with formatted coordinate previews.
///
/// Uses a single `"Copy Coordinates"` section header and omits repeated trailing icons so long DMS strings
/// have maximum horizontal width inside `UIMenu` / `.contextMenu`.
struct MarineCoordinateCopyMenuItems: View {
  let coordinate: CLLocationCoordinate2D
  let onCopy: (String) -> Void

  var body: some View {
    if CLLocationCoordinate2DIsValid(coordinate) {
      Section("Copy Coordinates") {
        ForEach(CoordinateFormat.allCases) { format in
          let formatted = CoordinateFormatStyle(format: format).format(coordinate)
          Button {
            onCopy(formatted)
          } label: {
            Text(verbatim: format.shortPattern)
            Text(verbatim: formatted)
          }
        }
      }
    }
  }
}

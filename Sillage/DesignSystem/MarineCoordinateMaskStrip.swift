//
//  MarineCoordinateMaskStrip.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Fixed-width horizontal digit-tile strip for a single geographic coordinate axis (`Latitude` or `Longitude`).
///
/// Renders grouped digit tiles (`001°` · `10.753'`) inside a single flat `HStack` so every tile receives
/// identical horizontal width across groups even on a `375 pt` iPhone SE. Supports immediate tap selection
/// and axis-locked horizontal scrubbing inside a `>= minTouchTarget` vertical hit zone so vertical scrolling
/// inside a compact `ScrollView` is never blocked or hijacked by accidental cursor jumps.
struct MarineCoordinateMaskStrip: View {
  /// Axis lock frozen once a drag exceeds the gesture threshold so horizontal scrubbing stays resilient
  /// to vertical hand drift in rough seas while vertical drags yield cleanly to the enclosing `ScrollView`.
  enum ScrubAxisLock: Equatable, Sendable {
    case undecided
    case horizontalScrub
    case verticalScroll
  }

  private struct ScrubGestureState: Equatable {
    var axisLock: ScrubAxisLock = .undecided
    var slot: Int?
  }

  @Environment(\.marineTheme) private var marineTheme

  let template: CoordinateMaskTemplate
  let slots: [Int?]
  let ghostZeroIndices: Set<Int>
  let activeSlotIndex: Int?
  let hasError: Bool
  let onSelectSlot: (Int) -> Void

  @State private var tileFrames: [Int: CGRect] = [:]
  @State private var stripWidth: CGFloat = 0
  @State private var selectionFeedbackCount: Int = 0
  // `@GestureState` resets automatically to default on both gesture end and system cancellation,
  // preventing a stuck axis lock or drag slot from interfering with subsequent interactions.
  @GestureState private var scrubState = ScrubGestureState()

  private enum CoordinateSpaceID: Hashable {
    case strip
  }

  private enum TileState: Equatable {
    case digit(Int)
    case ghostZero
    case empty
  }

  var body: some View {
    // Single flat HStack ensures all flexible digit tiles share available width equally across uneven groups
    // (e.g. 3 degree tiles vs 5 minute tiles in Longitude DDM), instead of nested stacks splitting 50/50.
    // Invisible leading placeholders pad Latitude (2 degree digits) to Longitude's 3 degree columns so both
    // strips share identical tile widths and vertical column alignment across all formats.
    HStack(alignment: .center, spacing: 0) {
      ForEach(0..<template.leadingPlaceholderCount, id: \.self) { _ in
        leadingPlaceholderTile
        fixedGap(MarineTheme.Spacing.maskTileSpacing)
      }

      ForEach(Array(template.groups.enumerated()), id: \.element.id) { groupOffset, group in
        if groupOffset > 0 {
          fixedGap(MarineTheme.Spacing.small)
        }

        ForEach(Array(group.slotIndices.enumerated()), id: \.element) { slotOffset, slotIndex in
          if group.decimalBeforeSlot == slotIndex {
            fixedGap(MarineTheme.Spacing.maskPunctuationSpacing)
            punctuationText(".")
            fixedGap(MarineTheme.Spacing.maskPunctuationSpacing)
          } else if slotOffset > 0 {
            fixedGap(MarineTheme.Spacing.maskTileSpacing)
          }

          digitTile(at: slotIndex)
            .onGeometryChange(for: CGRect.self) { proxy in
              proxy.frame(in: .named(CoordinateSpaceID.strip))
            } action: { frame in
              tileFrames[slotIndex] = frame
            }
        }

        fixedGap(MarineTheme.Spacing.maskPunctuationSpacing)
        punctuationText(group.unitSymbol)
      }
    }
    .frame(maxWidth: .infinity)
    .frame(minHeight: marineTheme.minTouchTarget)
    .contentShape(Rectangle())
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      stripWidth = width
    }
    .onTapGesture(coordinateSpace: .named(CoordinateSpaceID.strip)) { location in
      guard let tappedSlot = Self.slotIndex(
        atX: location.x,
        tileFrames: tileFrames,
        stripWidth: stripWidth,
        slotCount: template.slotCount,
        leadingPlaceholderCount: template.leadingPlaceholderCount
      ) else {
        return
      }
      selectSlotWithFeedback(tappedSlot)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 8, coordinateSpace: .named(CoordinateSpaceID.strip))
        .updating($scrubState) { value, state, _ in
          let lockedAxis = Self.resolveScrubAxis(
            current: state.axisLock,
            translation: value.translation
          )
          state.axisLock = lockedAxis
          guard lockedAxis == .horizontalScrub else {
            state.slot = nil
            return
          }
          state.slot = Self.slotIndex(
            atX: value.location.x,
            tileFrames: tileFrames,
            stripWidth: stripWidth,
            slotCount: template.slotCount,
            leadingPlaceholderCount: template.leadingPlaceholderCount
          )
        }
    )
    // Declare the named coordinate space *after* both gestures so `digitTile`, `.onTapGesture`, and
    // `.simultaneousGesture` are all descendants of the same strip-local coordinate space.
    .coordinateSpace(.named(CoordinateSpaceID.strip))
    .onChange(of: scrubState.slot) { _, newSlot in
      guard let newSlot else { return }
      selectSlotWithFeedback(newSlot)
    }
    .sensoryFeedback(.selection, trigger: selectionFeedbackCount)
    // Why `.xxxLarge` rather than `.accessibility2`: 8 longitude tiles plus unit punctuation must remain
    // single-line and readable inside a 375 pt iPhone SE strip while matching the keypad's cap.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  // MARK: - Subviews

  /// Shared text + frame metrics so `leadingPlaceholderTile` and `digitTile` always allocate identical width
  /// and layout flexibility in SwiftUI's `HStack` at every Dynamic Type size.
  private func tileMetricText(_ label: String, weight: Font.Weight) -> some View {
    Text(verbatim: label)
      .marineFont(.title3)
      .fontWeight(weight)
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
      .frame(maxWidth: .infinity)
      .frame(height: marineTheme.metrics.maskDigitTileVisualHeight)
  }

  private var leadingPlaceholderTile: some View {
    tileMetricText("0", weight: .semibold)
      .hidden()
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private func digitTile(at index: Int) -> some View {
    let state = tileState(at: index)
    let isActive = activeSlotIndex == index
    let shape = RoundedRectangle(
      cornerRadius: MarineTheme.Metrics.maskDigitTileCornerRadius,
      style: .continuous
    )

    tileMetricText(tileLabel(for: state), weight: tileFontWeight(for: state, isActive: isActive))
      .foregroundStyle(tileForegroundColor(for: state, isActive: isActive))
      .background(tileBackgroundColor(for: state, isActive: isActive), in: shape)
      .overlay {
        tileBorder(for: state, isActive: isActive, shape: shape)
      }
  }

  private func punctuationText(_ symbol: String) -> some View {
    Text(verbatim: symbol)
      .marineFont(.title3)
      .fontWeight(.semibold)
      .foregroundStyle(marineTheme.colors.textSecondary)
      .fixedSize()
  }

  private func fixedGap(_ width: CGFloat) -> some View {
    Color.clear
      .frame(width: width, height: 1)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private func tileBorder(
    for state: TileState,
    isActive: Bool,
    shape: RoundedRectangle
  ) -> some View {
    if isActive {
      shape.strokeBorder(
        hasError ? marineTheme.colors.error : marineTheme.colors.primary,
        lineWidth: MarineTheme.Metrics.activeBorderWidth
      )
    } else if hasError {
      shape.strokeBorder(
        marineTheme.colors.error.opacity(0.45),
        lineWidth: MarineTheme.Metrics.borderWidth
      )
    } else if state == .ghostZero {
      // Dashed border distinguishes trailing implicit ghost zeros from explicitly typed `0` digits
      // while inactive regular/empty wells remain borderless for cleaner iOS visual hierarchy.
      shape.strokeBorder(
        marineTheme.colors.border.opacity(0.75),
        style: StrokeStyle(lineWidth: MarineTheme.Metrics.borderWidth, dash: [3, 2])
      )
    }
  }

  // MARK: - Visual State Helpers

  private func tileState(at index: Int) -> TileState {
    if slots.indices.contains(index), let digit = slots[index] {
      return .digit(digit)
    }
    if ghostZeroIndices.contains(index) {
      return .ghostZero
    }
    return .empty
  }

  private func tileLabel(for state: TileState) -> String {
    switch state {
    case .digit(let digit):
      return "\(digit)"
    case .ghostZero:
      return "0"
    case .empty:
      return "–"
    }
  }

  private func tileFontWeight(for state: TileState, isActive: Bool) -> Font.Weight {
    switch state {
    case .digit:
      return isActive ? .bold : .semibold
    case .ghostZero, .empty:
      return .regular
    }
  }

  private func tileForegroundColor(for state: TileState, isActive: Bool) -> Color {
    if isActive {
      let activeTint = hasError ? marineTheme.colors.error : marineTheme.colors.primary
      switch state {
      case .digit:
        return activeTint
      case .ghostZero, .empty:
        return activeTint.opacity(0.6)
      }
    }

    switch state {
    case .digit:
      return marineTheme.colors.textPrimary
    case .ghostZero:
      return marineTheme.colors.textSecondary.opacity(0.65)
    case .empty:
      return marineTheme.colors.inactive
    }
  }

  private func tileBackgroundColor(for state: TileState, isActive: Bool) -> Color {
    if isActive {
      return hasError
        ? marineTheme.colors.destructiveBackground
        : marineTheme.colors.secondaryActionBackground
    }

    switch state {
    case .digit, .ghostZero, .empty:
      return marineTheme.colors.maskTileBackground
    }
  }

  // MARK: - Touch & Scrubbing Resolution

  private func selectSlotWithFeedback(_ slot: Int) {
    if slot != activeSlotIndex {
      selectionFeedbackCount &+= 1
    }
    // Always notify even when already active so the controller exits sequential typing mode.
    onSelectSlot(slot)
  }

  /// Locks a drag gesture to either horizontal tile scrubbing or vertical scrolling the first time
  /// it crosses `threshold`, preserving that decision until gesture end.
  static func resolveScrubAxis(
    current: ScrubAxisLock,
    translation: CGSize,
    threshold: CGFloat = 8
  ) -> ScrubAxisLock {
    guard current == .undecided else { return current }
    guard translation.width.isFinite,
          translation.height.isFinite,
          threshold.isFinite,
          threshold >= 0 else {
      return .undecided
    }

    let dx = abs(translation.width)
    let dy = abs(translation.height)
    guard max(dx, dy) >= threshold else { return .undecided }
    return dx >= dy ? .horizontalScrub : .verticalScroll
  }

  /// Resolves the closest digit tile index for a horizontal touch coordinate in the strip's coordinate space.
  static func slotIndex(
    atX x: CGFloat,
    tileFrames: [Int: CGRect],
    stripWidth: CGFloat,
    slotCount: Int,
    leadingPlaceholderCount: Int = 0
  ) -> Int? {
    guard slotCount > 0, x.isFinite else { return nil }

    for index in 0..<slotCount {
      if let frame = tileFrames[index], frame.width > 0, x >= frame.minX, x <= frame.maxX {
        return index
      }
    }

    var bestIndex: Int?
    var bestDistance = CGFloat.greatestFiniteMagnitude
    for index in 0..<slotCount {
      guard let frame = tileFrames[index], frame.width > 0 else { continue }
      let distance = abs(x - frame.midX)
      if distance < bestDistance {
        bestDistance = distance
        bestIndex = index
      }
    }

    if let bestIndex {
      return bestIndex
    }

    guard stripWidth.isFinite, stripWidth > 0 else { return nil }
    let placeholderColumns = max(leadingPlaceholderCount, 0)
    let totalColumns = slotCount + placeholderColumns
    // Clamp the normalized ratio into [0, 1] before converting to Int so tiny widths or far off-strip touches never trap.
    let normalized = min(max(x / stripWidth, 0), 1)
    let column = min(Int(normalized * CGFloat(totalColumns)), totalColumns - 1)
    return max(column - placeholderColumns, 0)
  }
}

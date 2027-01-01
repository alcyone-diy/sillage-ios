//
//  MarineTelemetryHUDCard.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import UniformTypeIdentifiers

/// An immutable item representing a single telemetry cell (e.g. SOG, COG, BTW, DISTANCE, BEARING).
public struct MarineTelemetryItem: Identifiable, Sendable, Equatable {
  public let id: String
  public let label: LocalizedStringResource
  public let value: String
  public let isPlaceholder: Bool
  /// Figures and unit split apart (HUD option B). `nil` falls back to `value` drawn as figures only.
  public let displayValue: TelemetryDisplayValue?
  /// Steering arrows `◀ LABEL ▶` flank the label when `true` (cross-track error), so the label never shifts.
  public let showsSteerDirection: Bool
  /// Arrow lit in the header; `nil` when on the line.
  public let steerDirection: SteerDirection?

  public init(
    id: String? = nil,
    label: LocalizedStringResource,
    value: String,
    isPlaceholder: Bool = false,
    displayValue: TelemetryDisplayValue? = nil,
    showsSteerDirection: Bool = false,
    steerDirection: SteerDirection? = nil
  ) {
    self.label = label
    self.id = id ?? "\(label.key)"
    self.value = value
    self.isPlaceholder = isPlaceholder
    self.displayValue = displayValue
    self.showsSteerDirection = showsSteerDirection
    self.steerDirection = steerDirection
  }
}

/// Technical Design Choice: Deterministic HUD Layout Config
/// Speculative layout containers such as `ViewThatFits` are strictly prohibited in high-frequency marine HUD cards.
/// Speculative measurement loops trigger CPU/battery thrashing when rendered over a 60-120Hz MapLibre viewport.
/// `TelemetryHUDLayout` provides explicit, zero-measurement-overhead layout switching between horizontal strips and column grids.
public enum TelemetryHUDLayout: Sendable, Equatable, Hashable {
  case horizontal
  case grid(columns: Int)
}

/// Defines interactive editing states for telemetry HUD cards.
public enum TelemetryEditMode: Sendable, Equatable, Hashable {
  case none
  case remove
  case add
}

/// A unified, highly performant marine telemetry HUD card.
/// Renders telemetry cells either in a continuous horizontal strip with vertical dividers
/// or in an explicit column-based grid without vertical dividers.
/// Supports interactive Edit Modes (`.remove` or `.add`) displaying action badges on telemetry cells.
/// Shared HUD container surface styling (`.regularMaterial` background, `MarineTheme` border, and elevation shadow).
/// Supports any `InsettableShape` (e.g. `RoundedRectangle` for HUD cards, `Capsule` for compact recovery pills).
public struct MarineHUDSurfaceModifier<S: InsettableShape>: ViewModifier {
  let shape: S
  let isHighlighted: Bool
  @Environment(\.marineTheme) private var marineTheme

  public init(shape: S, isHighlighted: Bool = false) {
    self.shape = shape
    self.isHighlighted = isHighlighted
  }

  public func body(content: Content) -> some View {
    content
      .background(.regularMaterial, in: shape)
      .overlay(
        shape.stroke(
          isHighlighted ? marineTheme.colors.accent.opacity(0.8) : marineTheme.colors.border.opacity(0.4),
          lineWidth: isHighlighted ? MarineTheme.Metrics.borderWidth : MarineTheme.Metrics.borderWidth / 2
        )
      )
      .shadow(
        color: Color.black.opacity(0.15),
        radius: MarineTheme.Metrics.shadowRadius * 3,
        x: 0,
        y: MarineTheme.Metrics.shadowOffset * 3
      )
  }
}

public extension View {
  /// Applies the standard marine HUD card surface styling with the specified `InsettableShape`.
  func marineHUDSurface<S: InsettableShape>(
    in shape: S,
    isHighlighted: Bool = false
  ) -> some View {
    modifier(MarineHUDSurfaceModifier(shape: shape, isHighlighted: isHighlighted))
  }

  /// Applies the standard marine HUD card surface styling with the default rounded rectangle shape.
  func marineHUDSurface(isHighlighted: Bool = false) -> some View {
    modifier(
      MarineHUDSurfaceModifier(
        shape: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous),
        isHighlighted: isHighlighted
      )
    )
  }
}

public struct MarineTelemetryHUDCard: View {
  let items: [MarineTelemetryItem]
  let layout: TelemetryHUDLayout
  let editMode: TelemetryEditMode
  let onItemTapped: ((String) -> Void)?
  let horizontalPadding: CGFloat?
  /// Gap after each column (`columns - 1` values); `nil` means `MarineTheme.Spacing.small` everywhere.
  let columnGaps: [CGFloat]?
  /// Fixed cell width in the horizontal layout; `nil` lets each cell take the width of its text.
  let cellWidth: CGFloat?
  let dragDrop: TelemetryHUDDragDrop?
  let onCellFrameChanged: ((String, CGRect) -> Void)?

  public init(
    items: [MarineTelemetryItem],
    layout: TelemetryHUDLayout = .horizontal,
    editMode: TelemetryEditMode = .none,
    horizontalPadding: CGFloat? = nil,
    columnGaps: [CGFloat]? = nil,
    cellWidth: CGFloat? = nil,
    dragDrop: TelemetryHUDDragDrop? = nil,
    onCellFrameChanged: ((String, CGRect) -> Void)? = nil,
    onItemTapped: ((String) -> Void)? = nil
  ) {
    self.items = items
    self.layout = layout
    self.editMode = editMode
    self.horizontalPadding = horizontalPadding
    self.columnGaps = columnGaps
    self.cellWidth = cellWidth
    self.dragDrop = dragDrop
    self.onCellFrameChanged = onCellFrameChanged
    self.onItemTapped = onItemTapped
  }

  public var body: some View {
    MarineTelemetryHUDCardContainer(
      items: items,
      layout: layout,
      editMode: editMode,
      horizontalPadding: horizontalPadding,
      columnGaps: columnGaps,
      cellWidth: cellWidth,
      dragDrop: dragDrop,
      onCellFrameChanged: onCellFrameChanged,
      onItemTapped: onItemTapped
    ) { item in
      MarineTelemetryCellContentView(item: item, editMode: editMode)
    }
  }
}

/// Shared HUD card layout container parameterized by item identity so `VitalTelemetryHUD` can isolate
/// each cell's `@Observable` tracking (via `VitalTelemetryCell`) while keeping identical layout, drag-and-drop,
/// jiggle, and accessibility chrome as `MarineTelemetryHUDCard`.
struct MarineTelemetryHUDCardContainer<Item: Identifiable, CellContent: View>: View where Item.ID == String {
  let items: [Item]
  let layout: TelemetryHUDLayout
  let editMode: TelemetryEditMode
  let horizontalPadding: CGFloat?
  let columnGaps: [CGFloat]?
  let cellWidth: CGFloat?
  let dragDrop: TelemetryHUDDragDrop?
  let onCellFrameChanged: ((String, CGRect) -> Void)?
  let onItemTapped: ((String) -> Void)?
  @ViewBuilder let cellContent: (Item) -> CellContent
  @Environment(\.marineTheme) private var marineTheme

  init(
    items: [Item],
    layout: TelemetryHUDLayout = .horizontal,
    editMode: TelemetryEditMode = .none,
    horizontalPadding: CGFloat? = nil,
    columnGaps: [CGFloat]? = nil,
    cellWidth: CGFloat? = nil,
    dragDrop: TelemetryHUDDragDrop? = nil,
    onCellFrameChanged: ((String, CGRect) -> Void)? = nil,
    onItemTapped: ((String) -> Void)? = nil,
    @ViewBuilder cellContent: @escaping (Item) -> CellContent
  ) {
    self.items = items
    self.layout = layout
    self.editMode = editMode
    self.horizontalPadding = horizontalPadding
    self.columnGaps = columnGaps
    self.cellWidth = cellWidth
    self.dragDrop = dragDrop
    self.onCellFrameChanged = onCellFrameChanged
    self.onItemTapped = onItemTapped
    self.cellContent = cellContent
  }

  var body: some View {
    contentView
      .padding(.horizontal, horizontalPadding ?? MarineTheme.Spacing.medium)
      .padding(.vertical, MarineTheme.Spacing.small + 2)
      .marineHUDSurface(isHighlighted: editMode != .none)
  }

  @ViewBuilder
  private var contentView: some View {
    switch layout {
    case .horizontal:
      HStack(spacing: MarineTheme.Spacing.medium) {
        ForEach(items) { item in
          if item.id != items.first?.id {
            Divider()
              .frame(height: MarineTheme.Metrics.hudDividerHeight)
          }

          cellChrome(for: item)
            .frame(width: cellWidth)
        }
      }
    case .grid(let columns):
      // Technical Design Choice: Safe Column Allocation & Spacing
      // Uses max(1, columns) to guarantee non-zero column counts and prevent runtime grid crashes.
      // Cells are separated by MarineTheme.Spacing.small (8 pt) horizontally and vertically. A short vertical rule
      // sits in the middle of each gap between two cells of the same row, to tell the columns apart at a glance.
      let columnCount = max(1, columns)
      // `GridItem.spacing` is the gap after its column, so each gap can differ (see `hudColumnGaps`).
      let gaps = (0..<columnCount).map { index in
        columnGaps.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? MarineTheme.Spacing.small
      }
      let gridColumns = gaps.map { GridItem(.flexible(), spacing: $0) }

      LazyVGrid(columns: gridColumns, spacing: MarineTheme.Spacing.small) {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          cellChrome(for: item)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
              if index % columnCount != columnCount - 1, index < items.count - 1 {
                // Explicit rectangle: a `Divider` in an overlay stretches horizontally.
                Rectangle()
                  .fill(marineTheme.colors.border.opacity(0.4))
                  .frame(width: MarineTheme.Metrics.borderWidth, height: MarineTheme.Metrics.hudDividerHeight)
                  .offset(x: gaps[index % columnCount] / 2)
              }
            }
        }
      }
    }
  }

  @ViewBuilder
  private func cellChrome(for item: Item) -> some View {
    let isEditing = editMode != .none
    // `MarineTelemetryCellContentView` owns the 44 pt minimum touch target and rectangular hit shape
    // so `CellLargeContentModifier` covers the entire cell without duplicating `.frame`/`.contentShape` here.
    cellContent(item)
      // Same layout in reading and editing: nothing may move when edit mode starts, only a tint appears.
      .background(
        isEditing ? Color.primary.opacity(0.08) : Color.clear,
        in: RoundedRectangle(cornerRadius: MarineTheme.Spacing.tiny, style: .continuous)
      )
      // Home-screen idiom: edited cells wiggle to say "drag me".
      .modifier(CellJiggleModifier(isActive: isEditing, itemID: item.id))
      .modifier(CellFrameReporterModifier(itemID: item.id, onFrameChanged: onCellFrameChanged ?? dragDrop?.frameChanged))
      .modifier(CellDragDropModifier(itemID: item.id, editMode: editMode, dragDrop: dragDrop))
      .modifier(CellAccessibilityTapModifier(itemID: item.id, onItemTapped: onItemTapped))
  }
}

/// Pure leaf view rendering a single `MarineTelemetryItem` (`Equatable`), so SwiftUI skips re-evaluating
/// cell typography whenever the formatted item value and edit mode are unchanged.
struct MarineTelemetryCellContentView: View {
  let item: MarineTelemetryItem
  let editMode: TelemetryEditMode
  @Environment(\.marineTheme) private var marineTheme

  var body: some View {
    VStack(spacing: 2) {
      headerView

      valueView
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        // Placeholders fade only outside edit mode: while editing, the user must see every cell
        // (a "---" in secondary color on the edit tint is almost invisible).
        .foregroundColor(item.isPlaceholder && editMode == .none ? marineTheme.colors.textSecondary : marineTheme.colors.textPrimary)
    }
    .frame(maxWidth: .infinity, minHeight: MarineTheme.Metrics.hudTouchTarget)
    .contentShape(Rectangle())
    .modifier(CellLargeContentModifier(item: item, isEnabled: editMode == .none))
  }

  /// `◀ LABEL ▶` when the item steers: both arrows are always laid out (the inactive one transparent)
  /// so the label stays centered whichever way the error flips.
  @ViewBuilder
  private var headerView: some View {
    HStack(spacing: 2) {
      if item.showsSteerDirection {
        Text(verbatim: "◀")
          .opacity(item.steerDirection == .port ? 1 : 0)
          .accessibilityHidden(true)
      }
      Text(item.label)
      if item.showsSteerDirection {
        Text(verbatim: "▶")
          .opacity(item.steerDirection == .starboard ? 1 : 0)
          .accessibilityHidden(true)
      }
    }
    .marineFont(.instrumentLabel)
    .lineLimit(1)
    .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
    // Primary, not secondary: `.secondary` over the translucent HUD on top of a map was too faint to read at a glance.
    // The hierarchy with the value stays through size and weight.
    .foregroundColor(marineTheme.colors.textPrimary)
  }

  /// Figures at full size with the unit smaller on the same baseline (option B).
  @ViewBuilder
  private var valueView: some View {
    if let display = item.displayValue {
      let lastUnitIndex = display.segments.lastIndex(where: \.isUnit)
      HStack(alignment: .firstTextBaseline, spacing: 2) {
        ForEach(Array(display.segments.enumerated()), id: \.offset) { index, segment in
          if segment.isUnit {
            // Hidden reserved unit keeps the figures still when the unit switches (m to NM).
            ZStack(alignment: .leading) {
              if index == lastUnitIndex, let reserved = display.reservedUnit {
                Text(verbatim: reserved).hidden()
              }
              Text(verbatim: segment.text)
            }
            .marineFont(.hudUnit)
            // The unit is laid out first at its full width; the figures shrink in what is left.
            // With the priority on the figures instead, they took their full width and the unit vanished.
            .fixedSize()
            .layoutPriority(2)
          } else {
            // Figures shrink before anything is cut: a long value ("0.01 NM", "1.2k NM") must stay whole
            // and keep its unit visible, never "12…NM".
            Text(verbatim: segment.text)
              .marineFont(.hudValue)
              .lineLimit(1)
              .minimumScaleFactor(MarineTheme.Metrics.hudFigureMinScaleFactor)
              .layoutPriority(1)
          }
        }
      }
    } else {
      Text(verbatim: item.value)
        .marineFont(.hudValue)
    }
  }
}

#Preview("Marine Telemetry HUD Card") {
  let sampleItems = [
    MarineTelemetryItem(label: "SOG", value: "6.4 kn"),
    MarineTelemetryItem(label: "COG", value: "215°"),
    MarineTelemetryItem(label: "BTW", value: "210°"),
    MarineTelemetryItem(label: "DTW", value: "1.2 NM")
  ]

  VStack(spacing: MarineTheme.Spacing.large) {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("Horizontal Layout")
        .font(.caption)
        .foregroundStyle(.secondary)
      MarineTelemetryHUDCard(items: sampleItems, layout: .horizontal)
    }

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("Grid Layout (2 columns)")
        .font(.caption)
        .foregroundStyle(.secondary)
      MarineTelemetryHUDCard(items: sampleItems, layout: .grid(columns: 2))
    }

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("Edit Mode - Remove (.remove)")
        .font(.caption)
        .foregroundStyle(.secondary)
      MarineTelemetryHUDCard(items: sampleItems, layout: .grid(columns: 2), editMode: .remove)
    }

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("Edit Mode - Add (.add)")
        .font(.caption)
        .foregroundStyle(.secondary)
      MarineTelemetryHUDCard(items: sampleItems, layout: .horizontal, editMode: .add)
    }
  }
  .padding(MarineTheme.Spacing.medium)
  .background(Color.gray.opacity(0.2))
}

/// Wiggles a cell while editing (Home Screen idiom). Skipped with Reduce Motion.
/// Driven by `TimelineView(.animation(paused: !isJiggling))` instead of `.repeatForever`:
/// strictly scoped to `rotationEffect` (never leaks repeating animations onto live cell text or colors)
/// and pauses deterministically at `0°` whether edit mode exits with `withAnimation(.spring())`,
/// `transaction.disablesAnimations = true` (critical anchor alarm preemption), or Reduce Motion.
private struct CellJiggleModifier: ViewModifier {
  let isActive: Bool
  let duration: Double
  let phase: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(isActive: Bool, itemID: String) {
    self.isActive = isActive
    let seed = itemID.utf8.reduce(UInt64(0)) { ($0 &* 31) &+ UInt64($1) }
    self.duration = 0.13 + Double(seed % 3) * 0.02
    self.phase = Double(seed % 16) * (.pi / 8.0)
  }

  func body(content: Content) -> some View {
    let isJiggling = isActive && !reduceMotion
    TimelineView(.animation(paused: !isJiggling)) { timeline in
      let angle: Double = if isJiggling {
        // Cosine wave with half-period `duration` and per-cell `phase` gives smooth ease-in-out
        // oscillation between -1.2° and +1.2° without adjacent cells moving in lockstep.
        -1.2 * cos(timeline.date.timeIntervalSinceReferenceDate * (.pi / duration) + phase)
      } else {
        0.0
      }
      content.rotationEffect(.degrees(angle))
    }
  }
}

/// Makes a cell draggable in edit mode. The HUD draws the copy that follows the finger; in the HUD the dragged cell
/// becomes an empty slot, and in the tray the source cell fades.
/// Keeps a single structural view branch (disabling the recognizer outside edit mode) so toggling edit mode never
/// tears down and cross-fades cells via `_ConditionalContent`.
private struct CellDragDropModifier: ViewModifier {
  let itemID: String
  let editMode: TelemetryEditMode
  let dragDrop: TelemetryHUDDragDrop?
  @Environment(\.marineTheme) private var marineTheme

  func body(content: Content) -> some View {
    let isActive = editMode != .none && dragDrop != nil
    let isDragged = isActive && dragDrop?.draggedID == itemID
    content
      // Hidden, not removed: the slot keeps the exact size of a cell.
      .opacity(isDragged ? (editMode == .remove ? 0 : 0.3) : 1)
      .overlay {
        if isDragged, editMode == .remove {
          let slot = RoundedRectangle(cornerRadius: MarineTheme.Spacing.tiny, style: .continuous)
          slot
            .fill(marineTheme.colors.accent.opacity(0.12))
            .overlay(
              slot.strokeBorder(
                marineTheme.colors.accent,
                style: StrokeStyle(lineWidth: MarineTheme.Metrics.borderWidth * 2, dash: [6, 4])
              )
            )
        }
      }
      .gesture(
        TelemetryCellDragGesture(
          isEnabled: isActive,
          requiresVerticalStart: editMode == .add,
          onChanged: { start, location in dragDrop?.changed(itemID, start, location) },
          onEnded: { location, isCancelled in dragDrop?.ended(itemID, location, isCancelled) }
        )
      )
  }
}

/// Reports a cell's frame in `TelemetryHUDDragDrop.coordinateSpace` for both drag-and-drop and tap hit-testing.
/// Keeps a single structural branch and short-circuits geometry reads when `onFrameChanged == nil`
/// (e.g., `dragPreviewView` moving at 60–120 Hz inside the same coordinate space).
private struct CellFrameReporterModifier: ViewModifier {
  let itemID: String
  let onFrameChanged: ((String, CGRect) -> Void)?

  func body(content: Content) -> some View {
    let isReporting = onFrameChanged != nil
    content.onGeometryChange(for: CGRect?.self) { proxy in
      isReporting ? proxy.frame(in: TelemetryHUDDragDrop.coordinateSpace) : nil
    } action: { frame in
      if let frame {
        onFrameChanged?(itemID, frame)
      }
    }
  }
}

/// Exposes cell activation to VoiceOver without attaching an inner `.onTapGesture` that `.contextMenu` would swallow.
/// Returns the same `ModifiedContent<Content, AccessibilityAttachmentModifier>` type in both branches (no `@ViewBuilder`)
/// so toggling edit mode updates accessibility traits in place without tearing down the cell subtree.
private struct CellAccessibilityTapModifier: ViewModifier {
  let itemID: String
  let onItemTapped: ((String) -> Void)?

  func body(content: Content) -> some View {
    if let onItemTapped {
      return content
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
          onItemTapped(itemID)
        }
    } else {
      return content
        .accessibilityAddTraits([])
    }
  }
}

/// Low-vision users get the cell enlarged on long press; the HUD itself keeps a fixed text size.
/// Off while editing: its long press would compete with the drag of the cell.
/// Keeps the condition inside the viewer builder (not wrapping `content`) so toggling edit mode preserves cell identity.
private struct CellLargeContentModifier: ViewModifier {
  let item: MarineTelemetryItem
  let isEnabled: Bool

  func body(content: Content) -> some View {
    content.accessibilityShowsLargeContentViewer {
      if isEnabled {
        Text(item.label)
        Text(verbatim: item.value)
      }
    }
  }
}

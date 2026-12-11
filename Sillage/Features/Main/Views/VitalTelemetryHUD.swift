//
//  VitalTelemetryHUD.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// An adaptive, user-customizable overlay displaying vital navigation and hardware telemetry metrics.
/// Dynamically renders user-selected metrics from `PreferencesService` (e.g. SOG, COG, BTW, RNG, XTE, Battery)
/// and automatically switches between a 2-column grid layout in Compact size classes (iPhone Portrait)
/// and a continuous horizontal strip in Regular size classes (iPhone Landscape, iPad).
/// Editing: native context menu entry, drag and drop to reorder, add (from the tray) and remove (onto the tray),
/// plus an ephemeral hint after a tap, capped at 2 edit sessions.
@MainActor
public struct VitalTelemetryHUD: View {
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService: InstrumentDampingService<ContinuousClock>?
  @Environment(ActiveNavigationService.self) private var activeNavigationService: ActiveNavigationService?
  @Environment(ActiveRouteService.self) private var activeRouteService: ActiveRouteService?
  @Environment(PreferencesService.self) private var preferencesService
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.locale) private var locale
  @Environment(\.marineTheme) private var marineTheme

  @Environment(SecondaryTelemetryViewModel.self) private var secondaryViewModel: SecondaryTelemetryViewModel?
  @State private var isEditingHUD: Bool = false
  @State private var showEditHint: Bool = false
  @State private var showResetConfirmation: Bool = false
  /// The instrument being dragged (from the HUD or the tray) and where its floating copy is drawn.
  @State private var dragPreview: DragPreview?
  /// HUD cell last hovered: live reorder runs once per entered cell, not on every finger move.
  @State private var hoveredCellID: String?
  @State private var dragGeometry = TelemetryHUDDragGeometry()
  /// HUD order shown while a tray instrument hovers the HUD: the values move aside to show where it will land.
  /// Nothing is saved before the drop; `nil` when the instrument is outside the HUD.
  @State private var pendingOrder: [TelemetryMetric]?
  @State private var isTrayTargeted: Bool = false
  @State private var hintTask: Task<Void, Never>? = nil
  @State private var containerWidth: CGFloat = 0

  public init() {}

  /// Technical Design Choice: Speculative-Free Layout Adaptation
  /// Replaces multi-pass `ViewThatFits` measuring wrappers with explicit environment size class checks.
  /// Compact horizontal size classes (e.g. iPhone portrait) use a 2-column grid layout,
  /// while regular size classes (e.g. iPhone landscape, iPad) use a single horizontal strip.
  private var currentLayout: TelemetryHUDLayout {
    if horizontalSizeClass == .compact {
      return .grid(columns: 4)
    } else {
      return .horizontal
    }
  }

  private var margins: (outer: CGFloat, inner: CGFloat) {
    MarineTheme.Spacing.hudHorizontalMargins(containerWidth: containerWidth)
  }

  /// Width of one HUD cell in the grid layout, computed like the grid does it (card width minus its margins,
  /// shared between the columns and their gaps). `nil` in the horizontal layout, where cells follow their text.
  private var hudGridCellWidth: CGFloat? {
    guard case .grid(let columns) = currentLayout, columns > 0, containerWidth > 0 else { return nil }
    let count = CGFloat(columns)
    let spacing = MarineTheme.Spacing.hudColumnSpacing(containerWidth: containerWidth)
    let content = containerWidth - 2 * margins.outer - 2 * margins.inner
    let width = (content - (count - 1) * spacing) / count
    return width > 0 ? width : nil
  }

  private var activeMetrics: [TelemetryMetric] {
    preferencesService.activeTelemetryMetrics
  }

  /// What the HUD shows: the saved order, or the pending one while a tray instrument hovers it.
  /// The tray keeps following the saved order, so the source cell (which carries the gesture) never leaves it.
  private var displayedMetrics: [TelemetryMetric] {
    pendingOrder ?? activeMetrics
  }

  private var draggedMetric: TelemetryMetric? {
    dragPreview.flatMap { TelemetryMetric(rawValue: $0.id) }
  }

  public var body: some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      if displayedMetrics.isEmpty {
        if isEditingHUD {
          emptyDropZone
        } else {
          emptyHUDRecoveryPill
        }
      } else {
        hudCard
      }

      if showEditHint && !isEditingHUD {
        editHint
          .transition(.opacity.combined(with: .scale(scale: 0.9)))
      }

      if isEditingHUD {
        reservoirOverlay
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    // Adaptive margins: edge to edge on the narrowest iPhone, margins grow with the screen (see `hudHorizontalMargins`).
    .padding(.horizontal, margins.outer)
    .frame(maxWidth: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
    .animation(.spring(), value: isEditingHUD)
    .animation(.default, value: activeMetrics)
    .sensoryFeedback(.selection, trigger: displayedMetrics)
    // The dragged copy is drawn here, above the card and the tray: the tray's scroll view would clip it.
    // Outside the implicit animations above, so it sticks to the finger during a live reorder.
    .overlay { dragPreviewView }
    .coordinateSpace(TelemetryHUDDragDrop.coordinateSpace)
    .sensoryFeedback(.impact(weight: .light), trigger: dragPreview?.id) { _, newID in newID != nil }
    .confirmationDialog("Reset instruments to default?", isPresented: $showResetConfirmation, titleVisibility: .visible) {
      Button("Reset to Default", role: .destructive) {
        preferencesService.activeTelemetryMetrics = PreferencesService.defaultTelemetryMetrics
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var hudCard: some View {
    MarineTelemetryHUDCard(
      items: telemetryItems,
      layout: currentLayout,
      editMode: isEditingHUD ? .remove : .none,
      horizontalPadding: margins.inner,
      columnSpacing: MarineTheme.Spacing.hudColumnSpacing(containerWidth: containerWidth),
      dragDrop: isEditingHUD ? dragDrop(isTray: false) : nil
    )
    // Dropping on the card background (not on a cell) appends an instrument coming from the tray.
    .onGeometryChange(for: CGRect.self) { $0.frame(in: TelemetryHUDDragDrop.coordinateSpace) } action: { frame in
      dragGeometry.hudFrame = frame
    }
    // Native entry point to editing; also the only way to reset (with confirmation).
    .contextMenu {
      if !isEditingHUD {
        Button("Customize Instruments", systemImage: "slider.horizontal.3") {
          openEditMode()
        }
        Button("Reset to Default", systemImage: "arrow.counterclockwise", role: .destructive) {
          showResetConfirmation = true
        }
      }
    }
    .simultaneousGesture(
      TapGesture().onEnded {
        showHintAfterTap()
      }
    )
  }

  /// Ephemeral hint, shown after a tap on the HUD for the first two edit sessions only.
  private func showHintAfterTap() {
    guard !isEditingHUD, preferencesService.hudEditOpenCount < 2 else { return }

    hintTask?.cancel()
    withAnimation(.easeInOut(duration: 0.25)) {
      showEditHint = true
    }
    hintTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.25)) {
        showEditHint = false
      }
    }
  }

  private var editHint: some View {
    HStack(spacing: MarineTheme.Spacing.tiny) {
      Image(systemName: "hand.tap.fill")
        .marineFont(.caption)
        .foregroundColor(marineTheme.colors.accent)

      Text("Long press to customize")
        .marineFont(.caption)
        .foregroundColor(marineTheme.colors.textSecondary)
    }
    .padding(.horizontal, MarineTheme.Spacing.medium)
    .padding(.vertical, MarineTheme.Spacing.small)
    .background(.ultraThinMaterial, in: Capsule())
    .overlay(
      Capsule()
        .stroke(marineTheme.colors.border.opacity(0.3), lineWidth: MarineTheme.Metrics.borderWidth / 2)
    )
  }

  // MARK: - Drag and drop

  private struct DragPreview {
    let id: String
    /// Center of the source cell when the drag started; the copy keeps the finger's grab point on it.
    let sourceCenter: CGPoint
    /// Width of an HUD cell, fixed for the whole drag: the copy matches the slot it lands in, whatever its text.
    let width: CGFloat?
    var center: CGPoint
  }

  /// One per card: frames go to the HUD or tray dictionary depending on which card reports them.
  private func dragDrop(isTray: Bool) -> TelemetryHUDDragDrop {
    TelemetryHUDDragDrop(
      draggedID: dragPreview?.id,
      frameChanged: { id, frame in
        if isTray {
          dragGeometry.trayCellFrames[id] = frame
        } else {
          dragGeometry.hudCellFrames[id] = frame
        }
      },
      changed: { id, start, location in
        dragChanged(id, start: start, location: location)
      },
      ended: { id, location, isCancelled in
        dragEnded(id, location: location, isCancelled: isCancelled)
      }
    )
  }

  private func dragChanged(_ id: String, start: CGPoint, location: CGPoint) {
    guard let dragged = TelemetryMetric(rawValue: id) else { return }
    let isFromTray = !activeMetrics.contains(dragged)

    let sourceCenter: CGPoint
    let width: CGFloat?
    if let dragPreview, dragPreview.id == id {
      sourceCenter = dragPreview.sourceCenter
      width = dragPreview.width
    } else {
      if isFromTray {
        // Any HUD frame for this id is left over from when it was in the HUD: it would match the finger by mistake.
        dragGeometry.hudCellFrames[id] = nil
      }
      let frames = isFromTray ? dragGeometry.trayCellFrames : dragGeometry.hudCellFrames
      sourceCenter = frames[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? start
      // Tray cells are as wide as their text; the copy takes the width of an HUD cell instead.
      width = isFromTray
        ? activeMetrics.lazy.compactMap { dragGeometry.hudCellFrames[$0.id]?.width }.first ?? frames[id]?.width
        : frames[id]?.width
    }
    dragPreview = DragPreview(
      id: id,
      sourceCenter: sourceCenter,
      width: width,
      center: CGPoint(x: sourceCenter.x + location.x - start.x, y: sourceCenter.y + location.y - start.y)
    )

    let target = dragGeometry.target(at: location, hudCellIDs: displayedMetrics.map(\.id))
    isTrayTargeted = target == .tray
    let hoveredID: String? = if case .cell(let targetID) = target { targetID } else { nil }

    if isFromTray {
      updatePendingOrder(for: dragged, target: target, hoveredID: hoveredID)
      return
    }

    guard hoveredID != hoveredCellID else { return }
    hoveredCellID = hoveredID
    // Live reorder of an HUD instrument: its slot moves, the others shift.
    guard let hoveredID, let target = TelemetryMetric(rawValue: hoveredID) else { return }
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
      preferencesService.activeTelemetryMetrics = activeMetrics.telemetryMoving(dragged, onto: target)
    }
  }

  /// A tray instrument over the HUD opens a slot where it would land, and the slot follows the finger;
  /// it closes as soon as the instrument leaves the HUD (back over the tray or the chart).
  private func updatePendingOrder(for dragged: TelemetryMetric, target: TelemetryHUDDropTarget?, hoveredID: String?) {
    let newOrder: [TelemetryMetric]?
    switch target {
    case .cell:
      guard hoveredID != hoveredCellID else { return }
      hoveredCellID = hoveredID
      guard let hoveredID, let hovered = TelemetryMetric(rawValue: hoveredID), hovered != dragged else { return }
      if let pendingOrder {
        newOrder = pendingOrder.telemetryMoving(dragged, onto: hovered)
      } else {
        newOrder = activeMetrics.telemetryInserting(dragged, before: hovered)
      }
    case .hud:
      hoveredCellID = nil
      // Between cells or below them: keep the slot where it is, or open it at the end on entry.
      guard pendingOrder == nil else { return }
      newOrder = activeMetrics.telemetryInserting(dragged, before: nil)
    case .tray, nil:
      hoveredCellID = nil
      guard pendingOrder != nil else { return }
      newOrder = nil
      // The slot's frame would outlive it and catch the finger when the slot reopens.
      dragGeometry.hudCellFrames[dragged.id] = nil
    }
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
      pendingOrder = newOrder
    }
  }

  private func dragEnded(_ id: String, location: CGPoint, isCancelled: Bool) {
    let landingOrder = pendingOrder
    defer {
      withAnimation(.easeOut(duration: 0.15)) {
        dragPreview = nil
      }
      pendingOrder = nil
      hoveredCellID = nil
      isTrayTargeted = false
    }
    guard !isCancelled, let dragged = TelemetryMetric(rawValue: id) else { return }
    let isInHUD = activeMetrics.contains(dragged)

    switch dragGeometry.target(at: location, hudCellIDs: displayedMetrics.map(\.id)) {
    case .tray:
      // Dropping an HUD instrument on the tray removes it at once (no confirmation: the user sees what leaves).
      guard isInHUD else { return }
      withAnimation(.spring()) {
        preferencesService.activeTelemetryMetrics = activeMetrics.telemetryRemoving(dragged)
      }
    case .cell(let targetID):
      // HUD instruments were already reordered while hovering; a tray instrument lands in the slot it opened
      // (or before the cell, when released before the slot had time to open).
      guard !isInHUD else { return }
      withAnimation(.spring()) {
        preferencesService.activeTelemetryMetrics = landingOrder
          ?? activeMetrics.telemetryInserting(dragged, before: TelemetryMetric(rawValue: targetID))
      }
    case .hud:
      guard !isInHUD else { return }
      withAnimation(.spring()) {
        preferencesService.activeTelemetryMetrics = landingOrder ?? activeMetrics.telemetryInserting(dragged, before: nil)
      }
    case nil:
      // Released elsewhere (over the chart): nothing changes, the instrument stays where it was.
      break
    }
  }

  /// Floating copy of the dragged instrument, lifted above the HUD and the tray.
  @ViewBuilder
  private var dragPreviewView: some View {
    if let dragPreview, let metric = TelemetryMetric(rawValue: dragPreview.id) {
      // No side padding and the cell's width: the copy has the size of a cell, not of its text
      // (`fixedSize` made it grow and shrink with the value shown).
      MarineTelemetryHUDCard(items: [createTelemetryItem(for: metric)], layout: .horizontal, horizontalPadding: 0)
        .frame(width: dragPreview.width)
        .fixedSize(horizontal: dragPreview.width == nil, vertical: true)
        .scaleEffect(1.08)
        .shadow(color: Color.black.opacity(0.25), radius: MarineTheme.Metrics.shadowRadius * 2)
        .position(dragPreview.center)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
  }

  /// Compact recovery affordance displayed when all telemetry instruments are hidden.
  /// Opens the instrument reservoir on tap. The HUD is exempt from Glove Mode: standard 44 pt target.
  private var emptyHUDRecoveryPill: some View {
    Button {
      openEditMode()
    } label: {
      HStack(spacing: MarineTheme.Spacing.small) {
        Image(systemName: "gauge.with.dots.needle.bottom.50percent")
          .marineFont(.subheadline)
        Text("Instruments")
          .marineFont(.subheadline)
      }
      .foregroundStyle(marineTheme.colors.textPrimary)
      .padding(.horizontal, MarineTheme.Spacing.medium)
      .frame(minHeight: MarineTheme.Metrics.hudTouchTarget)
      .marineHUDSurface(in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text("Customize telemetry instruments"))
  }

  /// Shown while editing an empty HUD: without it nothing would accept a dragged instrument.
  private var emptyDropZone: some View {
    Text("Drag an instrument here")
      .marineFont(.subheadline)
      .foregroundColor(marineTheme.colors.textSecondary)
      .frame(maxWidth: .infinity, minHeight: MarineTheme.Metrics.hudTouchTarget)
      .marineHUDSurface(isHighlighted: true)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: TelemetryHUDDragDrop.coordinateSpace) } action: { frame in
        dragGeometry.hudFrame = frame
      }
  }

  private func openEditMode() {
    guard !isEditingHUD else { return }
    withAnimation(.spring()) {
      isEditingHUD = true
      showEditHint = false
      preferencesService.hudEditOpenCount += 1
    }
  }

  private func closeEditMode() {
    dragPreview = nil
    pendingOrder = nil
    hoveredCellID = nil
    isTrayTargeted = false
    withAnimation(.spring()) {
      isEditingHUD = false
    }
  }

  /// Tray of the instruments not shown in the HUD. Drag one up to add it; drop an HUD instrument here to remove it.
  @ViewBuilder
  private var reservoirOverlay: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      HStack {
        Text("Available Instruments")
          .marineFont(.subheadline)
          .foregroundColor(marineTheme.colors.textSecondary)

        Spacer()

        Button {
          closeEditMode()
        } label: {
          Text("Done")
            .marineFont(.subheadline)
            .padding(.horizontal, MarineTheme.Spacing.medium)
            .frame(minHeight: MarineTheme.Metrics.hudTouchTarget)
            .background(marineTheme.colors.accent, in: Capsule())
            .foregroundColor(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
      }

      if inactiveTelemetryItems.isEmpty {
        Text("All instruments are active in HUD")
          .marineFont(.subheadline)
          .foregroundColor(marineTheme.colors.textSecondary)
          .frame(minHeight: MarineTheme.Metrics.hudTouchTarget)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          MarineTelemetryHUDCard(
            items: inactiveTelemetryItems,
            layout: .horizontal,
            editMode: .add,
            // Same width as an HUD cell: in a scroll view each cell would otherwise take the width of its text,
            // so instruments changed size with their label and whether they were alone in the tray.
            cellWidth: hudGridCellWidth,
            dragDrop: dragDrop(isTray: true)
          )
        }
      }
    }
    .padding(MarineTheme.Spacing.medium)
    .background(
      .ultraThinMaterial,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
        .stroke(marineTheme.colors.border.opacity(0.3), lineWidth: MarineTheme.Metrics.borderWidth / 2)
    )
    .overlay {
      // The tray lights up as a removal zone only while an HUD instrument hovers it.
      if isTrayTargeted, let dragged = draggedMetric, activeMetrics.contains(dragged) {
        RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
          .fill(marineTheme.colors.error.opacity(0.3))
          .overlay(
            Label("Release to remove", systemImage: "trash.fill")
              .marineFont(.headline)
              .foregroundColor(marineTheme.colors.error)
          )
          .allowsHitTesting(false)
      }
    }
    .shadow(color: Color.black.opacity(0.2), radius: MarineTheme.Metrics.shadowRadius * 2, x: 0, y: MarineTheme.Metrics.shadowOffset)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: TelemetryHUDDragDrop.coordinateSpace) } action: { frame in
      dragGeometry.trayFrame = frame
    }
  }

  /// The route being sailed drives BTW / RNG / XTE; otherwise the Go To leg does (only one of them is ever active).
  private var isRouteActive: Bool {
    activeRouteService?.activeRoute != nil
  }

  private var bearingToWaypoint: Measurement<UnitAngle>? {
    isRouteActive ? activeRouteService?.bearingToWaypoint : activeNavigationService?.bearingToWaypoint
  }

  private var rangeToWaypoint: Measurement<UnitLength>? {
    isRouteActive ? activeRouteService?.rangeToWaypoint : activeNavigationService?.rangeToWaypoint
  }

  private var crossTrackError: Measurement<UnitLength>? {
    isRouteActive ? activeRouteService?.crossTrackError : activeNavigationService?.crossTrackError
  }

  private var timeToGo: Measurement<UnitDuration>? {
    isRouteActive ? activeRouteService?.timeToGo : activeNavigationService?.timeToGo
  }

  /// Waypoint progress for `WPT`: `n/N` along an active route, `1/1` during a single-waypoint Go To, `nil` when idle.
  private var waypointProgress: TelemetryDisplayValue? {
    if let resolved = activeRouteService?.resolved {
      return TelemetryDisplayValue.waypointProgress(target: resolved.targetPosition, total: resolved.pointCount)
    }
    if activeNavigationService?.activeLeg != nil {
      return TelemetryDisplayValue.waypointProgress(target: 1, total: 1)
    }
    return nil
  }

  private var telemetryItems: [MarineTelemetryItem] {
    displayedMetrics.map { createTelemetryItem(for: $0) }
  }

  private var inactiveTelemetryItems: [MarineTelemetryItem] {
    let inactiveMetrics = TelemetryMetric.allCases.filter { !preferencesService.activeTelemetryMetrics.contains($0) }
    return inactiveMetrics.map { createTelemetryItem(for: $0) }
  }

  /// Utility function (DRY) encapsulating individual metric extraction and formatting logic.
  /// Strictly enforces "No Data" formatting ("---" for speed/distance/battery metrics, "---°" for bearings) when values are missing.
  private func createTelemetryItem(for metric: TelemetryMetric) -> MarineTelemetryItem {
    switch metric {
    case .sog:
      let value = instrumentDampingService?.state?.smoothedSOG
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineDisplayValue(locale: locale)
      )

    case .cog:
      let value = instrumentDampingService?.state?.smoothedCOG
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineBearingFormatted ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineBearingDisplayValue
      )

    case .btw:
      let value = bearingToWaypoint
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineBearingFormatted ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineBearingDisplayValue
      )

    case .rng:
      let value = rangeToWaypoint
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineContextualDistanceFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineContextualDistanceDisplayValue(locale: locale)
      )

    case .xte:
      let value = crossTrackError
      let cross = value?.marineCrossTrackDisplay(locale: locale)
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineCrossTrackFormatted(locale: locale) ?? "---",
        isPlaceholder: value == nil, displayValue: cross?.value,
        showsSteerDirection: true, steerDirection: cross?.direction
      )

    case .ttg:
      let value = timeToGo
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: value?.marineTimeToGoFormatted ?? "---",
        isPlaceholder: value == nil, displayValue: value?.marineTimeToGoDisplayValue
      )

    case .wpt:
      let display = waypointProgress
      return MarineTelemetryItem(
        id: metric.id, label: metric.label, value: display?.plainText ?? "---",
        isPlaceholder: display == nil, displayValue: display
      )

    case .battery:
      let batteryItem = secondaryViewModel?.items.first(where: { $0.id == "BATTERY" })
      let string = batteryItem?.value ?? "---"
      let isPlaceholder = batteryItem?.isPlaceholder ?? true
      return MarineTelemetryItem(id: metric.id, label: metric.label, value: string, isPlaceholder: isPlaceholder)
    }
  }
}

#if DEBUG
#Preview("Novice User - With Tap Hint") {
  VStack(spacing: MarineTheme.Spacing.large) {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      Text("Compact Mode - Default Active Metrics")
        .font(.caption)
        .foregroundStyle(.secondary)
      VitalTelemetryHUD()
        .environment(\.horizontalSizeClass, .compact)
        .environment(PreferencesService.previewNovice)
    }

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      Text("Compact Mode - Partial Active Metrics (SOG & COG)")
        .font(.caption)
        .foregroundStyle(.secondary)
      VitalTelemetryHUD()
        .environment(\.horizontalSizeClass, .compact)
        .environment(PreferencesService.previewPartial)
    }

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      Text("Compact Mode - Empty HUD Recovery Pill")
        .font(.caption)
        .foregroundStyle(.secondary)
      VitalTelemetryHUD()
        .environment(\.horizontalSizeClass, .compact)
        .environment(PreferencesService.previewEmpty)
    }
  }
  .padding()
  .background(Color.gray.opacity(0.3))
}

#Preview("Experienced User - Hint Suppressed") {
  VStack(spacing: MarineTheme.Spacing.large) {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      Text("Experienced User (hudEditOpenCount >= 2)")
        .font(.caption)
        .foregroundStyle(.secondary)
      VitalTelemetryHUD()
        .environment(\.horizontalSizeClass, .compact)
    }
  }
  .padding()
  .background(Color.gray.opacity(0.3))
  .environment(PreferencesService.previewExperienced)
}

extension PreferencesService {
  @MainActor
  static var previewNovice: PreferencesService {
    let suiteName = "preview.preferences.novice"
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    defaults.removePersistentDomain(forName: suiteName)
    let service = PreferencesService(defaults: defaults)
    service.hudEditOpenCount = 0
    return service
  }

  @MainActor
  static var previewPartial: PreferencesService {
    let suiteName = "preview.preferences.partial"
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    defaults.removePersistentDomain(forName: suiteName)
    let service = PreferencesService(defaults: defaults)
    service.activeTelemetryMetrics = [.sog, .cog]
    return service
  }

  @MainActor
  static var previewEmpty: PreferencesService {
    let suiteName = "preview.preferences.empty"
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    defaults.removePersistentDomain(forName: suiteName)
    let service = PreferencesService(defaults: defaults)
    service.activeTelemetryMetrics = []
    return service
  }

  @MainActor
  static var previewExperienced: PreferencesService {
    let suiteName = "preview.preferences.experienced"
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    defaults.removePersistentDomain(forName: suiteName)
    let service = PreferencesService(defaults: defaults)
    service.hudEditOpenCount = 2
    return service
  }
}
#endif

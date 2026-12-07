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
import UniformTypeIdentifiers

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
  /// Id of the instrument being dragged (from the HUD or the tray).
  @State private var draggedID: String?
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

  private var activeMetrics: [TelemetryMetric] {
    preferencesService.activeTelemetryMetrics
  }

  private var draggedMetric: TelemetryMetric? {
    draggedID.flatMap { TelemetryMetric(rawValue: $0) }
  }

  public var body: some View {
    VStack(spacing: MarineTheme.Spacing.medium) {
      if activeMetrics.isEmpty {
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
    .sensoryFeedback(.selection, trigger: activeMetrics)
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
      dragDrop: isEditingHUD ? dragDrop : nil
    )
    // Dropping on the card background (not on a cell) appends an instrument coming from the tray.
    .onDrop(of: [.text], delegate: TelemetryZoneDropDelegate(onTargetChange: { _ in }, onDrop: appendDragged))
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

  private var dragDrop: TelemetryHUDDragDrop {
    TelemetryHUDDragDrop(
      began: { id in
        draggedID = id
      },
      hovered: { targetID in
        // Live reorder only for instruments already in the HUD; tray instruments are inserted on drop.
        guard let dragged = draggedMetric, activeMetrics.contains(dragged),
              let target = TelemetryMetric(rawValue: targetID) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
          preferencesService.activeTelemetryMetrics = activeMetrics.telemetryMoving(dragged, onto: target)
        }
      },
      dropped: { targetID in
        defer { draggedID = nil }
        guard let dragged = draggedMetric, !activeMetrics.contains(dragged) else { return }
        withAnimation(.spring()) {
          preferencesService.activeTelemetryMetrics = activeMetrics.telemetryInserting(
            dragged, before: TelemetryMetric(rawValue: targetID)
          )
        }
      }
    )
  }

  private func appendDragged() {
    defer { draggedID = nil }
    guard let dragged = draggedMetric else { return }
    withAnimation(.spring()) {
      preferencesService.activeTelemetryMetrics = activeMetrics.telemetryInserting(dragged, before: nil)
    }
  }

  /// Dropping an HUD instrument on the tray removes it at once (no confirmation: the user sees what leaves).
  private func removeDragged() {
    defer { draggedID = nil }
    guard let dragged = draggedMetric, activeMetrics.contains(dragged) else { return }
    withAnimation(.spring()) {
      preferencesService.activeTelemetryMetrics = activeMetrics.telemetryRemoving(dragged)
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
      .onDrop(of: [.text], delegate: TelemetryZoneDropDelegate(onTargetChange: { _ in }, onDrop: appendDragged))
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
    draggedID = nil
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
            dragDrop: dragDrop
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
    .onDrop(of: [.text], delegate: TelemetryZoneDropDelegate(onTargetChange: { isTrayTargeted = $0 }, onDrop: removeDragged))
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

  private var telemetryItems: [MarineTelemetryItem] {
    preferencesService.activeTelemetryMetrics.map { createTelemetryItem(for: $0) }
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

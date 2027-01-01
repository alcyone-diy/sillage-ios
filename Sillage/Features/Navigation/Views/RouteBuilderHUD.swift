//
//  RouteBuilderHUD.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import CoreLocation

/// Overlay driving on-chart route creation: aiming crosshair, leg telemetry from the last point,
/// and a bottom card with large `Undo` / `Add Point` controls (Glove Mode friendly).
public struct RouteBuilderHUD: View {
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(\.marineTheme) private var marineTheme
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel: PanelManagerViewModel?
  @Environment(\.physicalSafeArea) private var physicalSafeArea
  @Environment(\.windowControlsTopInset) private var windowControlsTopInset

  /// When `true`, immediately dismisses the "Discard Route?" and save-error alerts while keeping
  /// any route points already placed. When `false`, those alerts present normally.
  private let isSuppressed: Bool

  @State private var showDiscardConfirmation = false
  /// Bumped on every rejected "Add Point" so the haptic and the transient warning fire even on repeated rejections.
  @State private var duplicateRejectionCount = 0
  @State private var isDuplicateWarningVisible = false

  /// - Parameter isSuppressed: When `true`, immediately dismisses the "Discard Route?" and
  ///   save-error alerts while keeping any route points already placed; when `false`, those alerts
  ///   present normally.
  public init(isSuppressed: Bool = false) {
    self.isSuppressed = isSuppressed
  }

  /// Yields immediately on the same render pass when a critical full-screen alert is active so
  /// root-hosted route-builder alerts never block UIKit from presenting `AnchorAlertView`.
  nonisolated static func isDiscardConfirmationPresented(
    showDiscardConfirmation: Bool,
    isSuppressed: Bool
  ) -> Bool {
    !isSuppressed && showDiscardConfirmation
  }

  nonisolated static func isSaveErrorAlertPresented(
    hasSaveError: Bool,
    isSuppressed: Bool
  ) -> Bool {
    !isSuppressed && hasSaveError
  }

  private var discardConfirmationBinding: Binding<Bool> {
    let isShown = Self.isDiscardConfirmationPresented(
      showDiscardConfirmation: showDiscardConfirmation,
      isSuppressed: isSuppressed
    )
    return Binding(
      get: { isShown },
      set: { newValue in
        if !newValue && showDiscardConfirmation {
          showDiscardConfirmation = false
        } else if newValue && !isSuppressed {
          showDiscardConfirmation = true
        }
      }
    )
  }

  private func saveErrorAlertBinding(for builder: RouteBuilderViewModel) -> Binding<Bool> {
    let isShown = Self.isSaveErrorAlertPresented(
      hasSaveError: builder.saveError != nil,
      isSuppressed: isSuppressed
    )
    return Binding(
      get: { isShown },
      set: { newValue in
        if !newValue && builder.saveError != nil {
          builder.saveError = nil
        }
      }
    )
  }

  public var body: some View {
    let builder = chartViewModel.routeBuilderViewModel

    ZStack {
      MarineCrosshairView.targetAiming(theme: marineTheme)

      VStack {
        RouteBuilderSightlineView(chartViewModel: chartViewModel, builder: builder)
          .padding(
            .top,
            physicalSafeArea.top + MarineTheme.Spacing.hudCardTopPadding(windowControlsInset: windowControlsTopInset)
          )

        Spacer()

        MarineActionConfirmationCard(
          cancelTitle: "Cancel",
          onCancel: { requestCancel(builder) },
          confirmTitle: "Finish",
          isConfirmDisabled: !builder.canFinish,
          onConfirm: { builder.finish() },
          onHeightChange: { height in
            panelManagerViewModel?.actionConfirmationCardHeight = height
            panelManagerViewModel?.actionConfirmationCardBottomPadding = MarineTheme.Spacing.overlayCardBottom
          },
          headerContent: {
            RouteBuilderCardHeader(
              builder: builder,
              chartViewModel: chartViewModel,
              showsDuplicateWarning: isDuplicateWarningVisible,
              onAddPoint: { addPoint(to: builder) }
            )
          }
        )
        .padding(.horizontal, MarineTheme.Spacing.medium)
        .padding(.bottom, MarineTheme.Spacing.overlayCardBottom)
      }
    }
    // Must ignore all safe areas so the crosshair center matches the MapLibreView center beneath it.
    .ignoresSafeArea()
    // A silent refusal is dangerous with gloves or in a seaway: the user must feel that the tap was rejected.
    .sensoryFeedback(.warning, trigger: duplicateRejectionCount)
    .task(id: duplicateRejectionCount) {
      guard duplicateRejectionCount > 0 else { return }
      isDuplicateWarningVisible = true
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      isDuplicateWarningVisible = false
    }
    .alert("Discard Route?", isPresented: discardConfirmationBinding) {
      Button("Discard", role: .destructive) {
        builder.cancel()
      }
      Button("Keep Editing", role: .cancel) { }
    } message: {
      Text("The points you placed will be lost.")
    }
    .alert(
      "Unable to Save Route",
      isPresented: saveErrorAlertBinding(for: builder)
    ) {
      Button("OK", role: .cancel) { }
    } message: {
      Text(builder.saveError?.localizedDescription ?? "")
    }
    .onChange(of: isSuppressed, initial: true) { _, suppressed in
      guard suppressed else { return }
      if showDiscardConfirmation {
        showDiscardConfirmation = false
      }
      if builder.saveError != nil {
        builder.saveError = nil
      }
    }
  }

  // MARK: - Actions

  /// Asks for confirmation only when there is something to lose.
  private func requestCancel(_ builder: RouteBuilderViewModel) {
    guard !isSuppressed else { return }
    if builder.points.isEmpty {
      builder.cancel()
    } else {
      showDiscardConfirmation = true
    }
  }

  /// Reads the crosshair position here (an action, not `body`) so the HUD never observes it.
  private func addPoint(to builder: RouteBuilderViewModel) {
    let outcome = builder.addPoint(at: chartViewModel.centerCoordinate, linkedTo: chartViewModel.magneticAimWaypoint)
    switch outcome {
    case .added:
      isDuplicateWarningVisible = false
    case .duplicateOfLastPoint:
      duplicateRejectionCount += 1
    case .invalidCoordinate, .sessionNotReady:
      break
    }
  }
}

// MARK: - Card Header

private struct RouteBuilderCardHeader: View {
  let builder: RouteBuilderViewModel
  let chartViewModel: ChartViewModel
  let showsDuplicateWarning: Bool
  let onAddPoint: () -> Void

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      RouteBuilderStatusLine(
        builder: builder,
        chartViewModel: chartViewModel,
        showsDuplicateWarning: showsDuplicateWarning
      )

      HStack(spacing: MarineTheme.Spacing.medium) {
        Button {
          builder.undoLastPoint()
        } label: {
          Label("Undo", systemImage: MarineIcon.undo.rawValue)
        }
        .buttonStyle(MarineButtonStyle(.secondary))
        .disabled(!builder.canUndo)

        Button(action: onAddPoint) {
          Label("Add Point", systemImage: MarineIcon.add.rawValue)
        }
        .buttonStyle(MarineButtonStyle(.primary))
        .disabled(builder.isSaving)
      }
    }
  }
}

// MARK: - Status Line

/// Isolated sub-view: it alone observes the magnetic attachment, so the card, its buttons and the alerts are not
/// re-evaluated while the map moves.
private struct RouteBuilderStatusLine: View {
  let builder: RouteBuilderViewModel
  let chartViewModel: ChartViewModel
  let showsDuplicateWarning: Bool

  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale

  var body: some View {
    VStack(spacing: MarineTheme.Spacing.tiny) {
      if showsDuplicateWarning {
        Text("Same position as the previous point")
          .foregroundStyle(marineTheme.colors.warning)
      } else if let snapTarget = chartViewModel.magneticAimWaypoint {
        Text("Next point snaps to \(snapTarget.name)")
          .foregroundStyle(marineTheme.colors.accent)
      } else if builder.points.isEmpty {
        Text("Aim the crosshair, then tap Add Point")
          .foregroundStyle(marineTheme.colors.textSecondary)
      } else if let total = builder.draftDistance {
        Text("\(builder.points.count) points · \(total.marineNauticalMilesFormatted(locale: locale))")
          .foregroundStyle(marineTheme.colors.textSecondary)
      } else {
        Text("\(builder.points.count) point · add at least one more")
          .foregroundStyle(marineTheme.colors.textSecondary)
      }
    }
    .marineFont(.subheadline)
    .multilineTextAlignment(.center)
  }
}

// MARK: - Sightline

/// Isolated sub-view so the high-frequency crosshair updates never invalidate the card.
private struct RouteBuilderSightlineView: View {
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService
  let chartViewModel: ChartViewModel
  let builder: RouteBuilderViewModel

  var body: some View {
    // Distance/bearing from the last placed point is the next leg; before any point exists, from the vessel.
    // While attached, the target is the waypoint itself: that is where the point will be placed.
    MarineLineOfSightHUDView(
      vesselCoordinate: builder.points.last?.coordinate ?? instrumentDampingService.state?.coordinate,
      targetCoordinate: chartViewModel.magneticAimWaypoint?.coordinate ?? chartViewModel.centerCoordinate
    )
  }
}

//
//  WaypointDetailView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-06-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

@MainActor
struct WaypointDetailView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.marineTheme) private var marineTheme
  @Environment(ChartViewModel.self) private var chartViewModel: ChartViewModel?
  @Environment(AppViewModel.self) private var appViewModel: AppViewModel?
  @Environment(PanelManagerViewModel.self) private var panelManager: PanelManagerViewModel?
  @Environment(RouteService.self) private var routeService

  @Bindable var viewModel: WaypointDetailViewModel
  var onGoToRequested: ((String) -> Void)?
  var onCancelNavigationRequested: (() -> Void)?
  var onModifyPositionRequested: (() -> Void)?
  
  @State private var showDeleteConfirmation = false
  @State private var showMoveConfirmation = false
  @State private var showActiveRouteBlock = false
  
  var body: some View {
    List {
      MarineIdentitySection(
        isEditing: viewModel.isEditable,
        name: $viewModel.name,
        description: $viewModel.description,
        readOnlyDescription: viewModel.trimmedDescription
      )

      Section {
        VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
          CoordinateInputView(
            title: "Latitude",
            type: .latitude,
            hemisphere: $viewModel.latHemisphere,
            degrees: $viewModel.latDegrees,
            minutes: $viewModel.latMinutes
          )
          
          if viewModel.latDegrees != nil && viewModel.parsedLatitude == nil {
            Text("Invalid Latitude")
              .foregroundStyle(.red)
              .marineFont(.caption)
          }
        }
        .marineListCell()
        
        VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
          CoordinateInputView(
            title: "Longitude",
            type: .longitude,
            hemisphere: $viewModel.lonHemisphere,
            degrees: $viewModel.lonDegrees,
            minutes: $viewModel.lonMinutes
          )
          
          if viewModel.lonDegrees != nil && viewModel.parsedLongitude == nil {
            Text("Invalid Longitude")
              .foregroundStyle(.red)
              .marineFont(.caption)
          }
        }
        .marineListCell()
        
        if viewModel.isEditable {
          Button(action: {
            onModifyPositionRequested?()
          }) {
            HStack {
              Image(marineIcon: .crosshair)
              Text("Modify Position")
            }
          }
          .buttonStyle(MarineButtonStyle(.secondary))
          .marineListCell()
        }
      } header: {
        Text("Location").marineSectionHeader()
      } footer: {
        Text("Format: N/S Degrees Minutes.")
      }
      .disabled(!viewModel.isEditable)

      Section {
        ColorPicker("Color", selection: $viewModel.color, supportsOpacity: false)
          .marineFont(.body)
          .marineListCell()
          .disabled(!viewModel.isEditable)
      } header: {
        Text("Display").marineSectionHeader()
      }

      MarineChartSection(
        isVisible: Binding(
          get: { viewModel.isVisible },
          set: { viewModel.setVisible($0) }
        ),
        // Centering closes the panel, which would throw away an edit in progress: only offered while reading.
        onCenter: canCenterOnChart ? { centerOnChart() } : nil
      )

      if !viewModel.isEditable {
        Section {
          HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
            Text("Variation")
              .marineFont(.body)
              .foregroundColor(marineTheme.colors.textSecondary)

            Spacer(minLength: MarineTheme.Spacing.small)

            if let declination = viewModel.magneticDeclination {
              Text(verbatim: declination.marineDeclinationFormatted)
                .monospacedDigit()
                .marineFont(.body)
                .foregroundColor(marineTheme.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
                .transaction { $0.animation = nil }
            } else if viewModel.isPointInfoLoading {
              Text(verbatim: "1.5° W")
                .monospacedDigit()
                .marineFont(.body)
                .redacted(reason: .placeholder)
            } else {
              Text(verbatim: "---")
                .monospacedDigit()
                .marineFont(.body)
                .foregroundColor(marineTheme.colors.textSecondary)
            }
          }
          .marineListCell()
        } header: {
          Text("MAGNETIC DECLINATION").marineSectionHeader()
        } footer: {
          if let footerText = viewModel.magneticDeclinationFooterText {
            Text(verbatim: footerText)
              .marineFont(.footnote)
              .foregroundStyle(.secondary)
          }
        }

        // Always render all 4 ephemeris rows (using "---" when unavailable) to keep layout and scanning predictable.
        Section {
          ForEach(SunEphemerisDisplayRow.rows(for: viewModel.sunEphemeris)) { row in
            ephemerisRow(row)
          }
        } header: {
          let referenceDate = viewModel.sunEphemeris?.referenceDate ?? viewModel.pointInfoDate ?? Date()
          let displayTimeZone = viewModel.sunEphemeris?.timeZone ?? .current
          let headerFormat = Date.FormatStyle(timeZone: displayTimeZone).weekday(.abbreviated).day().month(.abbreviated)
          let dateString = referenceDate.formatted(headerFormat).uppercased()
          Text("SOLAR EPHEMERIS - \(dateString)")
            .marineSectionHeader()
        } footer: {
          if let footerText = SunEphemerisDisplayRow.footerText(for: viewModel.sunEphemeris) {
            Text(verbatim: footerText)
              .marineFont(.footnote)
              .foregroundStyle(marineTheme.colors.textSecondary)
          }
        }
      }

      if viewModel.editingWaypointID != nil, viewModel.isEditable {
        MarineDestructiveSection(title: "Delete Waypoint") {
          showDeleteConfirmation = true
        }
      }
    }
    .marineDetailList()
    .marineBottomActionBar(isPresented: viewModel.editingWaypointID != nil && !viewModel.isEditable) {
      if let waypointID = viewModel.editingWaypointID {
        if viewModel.isGoTo {
          Button(action: {
            onCancelNavigationRequested?()
          }) {
            HStack {
              Image(marineIcon: .stop)
              Text("Stop Go To")
            }
          }
          .buttonStyle(MarineButtonStyle(.cancel))
        } else {
          Button(action: {
            onGoToRequested?(waypointID)
          }) {
            HStack {
              Image(marineIcon: .waypoint)
              Text("Go To")
            }
          }
          .buttonStyle(MarineButtonStyle(.primary))
        }
      }
    }
    .alert(
      "Delete Waypoint?",
      isPresented: $showDeleteConfirmation
    ) {
      Button("Delete", role: .destructive) {
        Task {
          if await viewModel.delete() {
            dismiss()
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(deleteMessage)
    }
    .alert("Waypoint in Use", isPresented: $showActiveRouteBlock) {
      Button("OK", role: .cancel) { }
    } message: {
      Text("This waypoint belongs to the route being sailed and cannot be moved. Stop the navigation first.")
    }
    .confirmationDialog("Move Waypoint?", isPresented: $showMoveConfirmation, titleVisibility: .visible) {
      Button("Move in Routes Too") {
        save(detachingRoutePoints: false)
      }
      Button("Keep Routes Unchanged") {
        save(detachingRoutePoints: true)
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text(moveMessage)
    }
    .navigationTitle(
      viewModel.editingWaypointID == nil
        ? String(localized: "New Waypoint")
        : (viewModel.isEditable
            ? String(localized: "Edit Waypoint")
            : (viewModel.name.isEmpty ? String(localized: "Unnamed Waypoint") : viewModel.name))
    )
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(viewModel.isEditable)
      .toolbar {
        if viewModel.isEditable {
          ToolbarItem(placement: .cancellationAction) {
            Button {
              if viewModel.editingWaypointID == nil {
                viewModel.cancelDraft()
                dismiss()
              } else {
                withAnimation {
                  viewModel.revert()
                }
              }
            } label: {
              Image(marineIcon: .close)
                .padding(MarineTheme.Spacing.small)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "Cancel"))
          }
          ToolbarItem(placement: .confirmationAction) {
            Button {
              requestSave()
            } label: {
              Image(marineIcon: .save)
                .padding(MarineTheme.Spacing.small)
                .contentShape(Rectangle())
            }
            .disabled(!viewModel.isValid || viewModel.isSaving)
            .accessibilityLabel(String(localized: "Save"))
          }
        } else {
          ToolbarItem(placement: .primaryAction) {
            Button("Edit") {
              withAnimation {
                viewModel.isEditable = true
              }
            }
          }
        }
      }
      .alert(
        "Error",
        isPresented: Binding(
          get: { viewModel.activeError != nil },
          set: { if !$0 { viewModel.activeError = nil } }
        ),
        presenting: viewModel.activeError
      ) { _ in
        Button("OK", role: .cancel) { }
      } message: { error in
        Text(error.localizedDescription)
      }
      .task(id: pointInfoTaskTrigger) {
        if !viewModel.isEditable {
          await viewModel.loadPointInformation()
        }
      }
      .onDisappear {
        guard chartViewModel?.waypointAdjustmentSession == nil else { return }
        viewModel.cancelDraft()
        // Idempotent; must stay after the guard so the live preview survives map position adjustment.
        viewModel.endEditPreview()
        if appViewModel?.activeWaypointDetailViewModel === viewModel {
          appViewModel?.activeWaypointDetailViewModel = nil
        }
      }
  }

  // MARK: - Chart

  private var canCenterOnChart: Bool {
    viewModel.editingWaypointID != nil && !viewModel.isEditable
      && viewModel.currentCoordinate != nil && chartViewModel != nil
  }

  /// Frames the waypoint on the chart and gets the panel out of the way.
  private func centerOnChart() {
    guard let coordinate = viewModel.currentCoordinate else { return }
    // A hidden waypoint would be framed but invisible: make it visible first.
    if !viewModel.isVisible {
      viewModel.setVisible(true)
    }
    chartViewModel?.centerCamera(on: coordinate)
    panelManager?.closePanel()
  }

  // MARK: - Save & Route Usage

  /// Moving a waypoint used by routes is never silent: the user chooses whether those routes follow it.
  private func requestSave() {
    // A mark of the route being sailed stays put: the boat is steering to it.
    if let id = viewModel.editingWaypointID,
       viewModel.hasMovedFromSavedPosition,
       routeService.isWaypointInLockedRoute(id) {
      showActiveRouteBlock = true
    } else if let id = viewModel.editingWaypointID,
       viewModel.hasMovedFromSavedPosition,
       !routeService.routes(using: id).isEmpty {
      showMoveConfirmation = true
    } else {
      save(detachingRoutePoints: false)
    }
  }

  private func save(detachingRoutePoints: Bool) {
    Task {
      if await viewModel.save(detachingRoutePoints: detachingRoutePoints) {
        if viewModel.editingWaypointID == nil {
          dismiss()
        } else {
          withAnimation {
            viewModel.isEditable = false
          }
        }
      }
    }
  }

  private var moveMessage: String {
    let usage = viewModel.editingWaypointID.flatMap { routeService.usageDescription(forWaypointID: $0) }
    let question = String(localized: "Should these routes follow the new position?")
    return [usage, question].compactMap { $0 }.joined(separator: " ")
  }

  private var deleteMessage: String {
    routeService.waypointDeletionMessage(forWaypointID: viewModel.editingWaypointID)
  }

  private struct PointInfoTaskTrigger: Equatable {
    let isEditable: Bool
    let latitude: Double?
    let longitude: Double?
  }

  private var pointInfoTaskTrigger: PointInfoTaskTrigger {
    let coordinate = viewModel.isEditable ? nil : viewModel.currentCoordinate
    return PointInfoTaskTrigger(
      isEditable: viewModel.isEditable,
      latitude: coordinate?.latitude,
      longitude: coordinate?.longitude
    )
  }

  @ViewBuilder
  private func ephemerisRow(_ row: SunEphemerisDisplayRow) -> some View {
    HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
      Image(systemName: row.icon)
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textSecondary)
        .frame(width: MarineTheme.Spacing.large)

      Text(row.title)
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)

      Spacer(minLength: MarineTheme.Spacing.small)

      ephemerisValueView(row.value)
    }
    .marineListCell()
  }

  @ViewBuilder
  private func ephemerisValueView(_ value: SunEphemerisRowValue) -> some View {
    switch value {
    case let .time(date, referenceDate, timeZone):
      Text(verbatim: date.marineEphemerisTimeFormatted(relativeTo: referenceDate, timeZone: timeZone))
        .monospacedDigit()
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .transaction { $0.animation = nil }
    case .unavailable:
      Text(verbatim: "---")
        .marineFont(.body)
        .foregroundStyle(marineTheme.colors.textSecondary)
        .transaction { $0.animation = nil }
    case .missing:
      if viewModel.isPointInfoLoading {
        let tzAbbr = TimeZone.current.abbreviation() ?? "UTC"
        Text(verbatim: "06:00 \(tzAbbr)")
          .monospacedDigit()
          .marineFont(.body)
          .redacted(reason: .placeholder)
      } else {
        Text(verbatim: "---")
          .monospacedDigit()
          .marineFont(.body)
          .foregroundColor(marineTheme.colors.textSecondary)
      }
    }
  }
}

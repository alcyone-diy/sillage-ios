//
//  TrackDetailView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import OSLog
import SwiftUI

@MainActor
struct TrackDetailView: View {
  @State private var viewModel: TrackDetailViewModel
  @Environment(\.marineTheme) private var marineTheme
  @Environment(SavedTrackDisplayViewModel.self) private var savedTrackDisplayViewModel
  
  var onViewRequested: ((String) async throws -> Void)?
  
  @Environment(\.dismiss) private var dismiss
  @State private var showDeleteConfirmation = false
  @State private var errorMessage: String?
  /// True while the track points are loading for the chart; guards against double taps on the chart controls.
  @State private var isChartBusy = false

  init(
    sessionID: String,
    session: TrackSession? = nil,
    trackService: TrackService,
    trackRecordingService: TrackRecordingService,
    onViewRequested: ((String) async throws -> Void)? = nil
  ) {
    _viewModel = State(
      wrappedValue: TrackDetailViewModel(
        sessionID: sessionID,
        initialSession: session,
        trackService: trackService,
        trackRecordingService: trackRecordingService
      )
    )
    self.onViewRequested = onViewRequested
  }

  init(
    viewModel: TrackDetailViewModel,
    onViewRequested: ((String) async throws -> Void)? = nil
  ) {
    _viewModel = State(wrappedValue: viewModel)
    self.onViewRequested = onViewRequested
  }
  
  private var screenActions: [MarineScreenAction] {
    guard viewModel.isEditing else {
      return [
        MarineScreenAction(
          role: .primary,
          title: "Edit",
          icon: .edit,
          showsTitleInToolbar: true,
          isDisabled: viewModel.isExporting
        ) {
          viewModel.isEditing = true
        }
      ]
    }
    return [
      MarineScreenAction(role: .cancel, title: "Cancel", icon: .close) {
        viewModel.cancelEditing()
      },
      MarineScreenAction(role: .confirm, title: "Save", icon: .save, isDisabled: viewModel.isSaving) {
        save()
      }
    ]
  }

  var body: some View {
    List {
      MarineIdentitySection(
        isEditing: viewModel.isEditing,
        name: $viewModel.name,
        description: $viewModel.description,
        readOnlyDescription: viewModel.trimmedDescription
      )

      // Metrics Section (Static)
      Section {
        MarineDetailRow(
          label: "Start Time",
          value: viewModel.session?.startTime.formatted(date: .abbreviated, time: .shortened) ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "End Time",
          value: viewModel.session?.endTime?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Active")
        )
        .marineListCell()

        MarineDetailRow(
          label: "Duration",
          value: viewModel.totalDuration?.marineFormatted ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "Length",
          value: viewModel.totalDistanceOverGround?.marineNauticalMilesFormatted ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "Segments",
          value: viewModel.segmentCount.map { String($0) } ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "Points",
          value: viewModel.totalPointCount.map { String($0) } ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "Max Speed",
          value: viewModel.maxSpeedOverGround?.marineFormatted ?? "---"
        )
        .marineListCell()

        MarineDetailRow(
          label: "Average Speed",
          value: viewModel.totalAverageSpeedOverGround?.marineFormatted ?? "---"
        )
        .marineListCell()
      } header: {
        Text("Details").marineSectionHeader()
      }

      MarineChartSection(
        isVisible: Binding(
          get: { isDisplayedOnChart },
          set: { setDisplayedOnChart($0) }
        ),
        isBusy: isChartBusy,
        // Unlike routes and waypoints, a track's visibility is not persisted: the chart shows a single saved track.
        footer: "Only one saved track is shown on the chart at a time.",
        // Centering closes the panel, which would throw away an edit in progress: only offered while reading.
        onCenter: (viewModel.isEditing || onViewRequested == nil) ? nil : { centerOnChart() }
      )

      if viewModel.isEditing {
        MarineDestructiveSection(title: "Delete Track", isDisabled: !viewModel.canDelete) {
          showDeleteConfirmation = true
        }
      }
    }
    .marineDetailList()
    .marineScreenActions(screenActions, isBarPresented: !viewModel.isEditing) {
      Button(action: {
        viewModel.startExport()
      }) {
        exportButtonLabel
      }
      .buttonStyle(MarineButtonStyle(.primary))
    }
    .overlay {
      if viewModel.isExporting {
        TrackExportProgressDialog(
          progress: viewModel.exportProgress,
          onCancel: {
            viewModel.cancelExport()
          }
        )
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
      }
    }
    .animation(.easeInOut(duration: 0.2), value: viewModel.isExporting)
    .sheet(item: $viewModel.shareItem) { item in
      ShareSheet(activityItems: [item.fileURL])
    }
    .alert(
      "Delete Track?",
      isPresented: $showDeleteConfirmation
    ) {
      Button("Delete", role: .destructive) {
        Task {
          do {
            try await viewModel.deleteSession()
            dismiss()
          } catch {
            errorMessage = String(localized: "Failed to delete track. Please try again.")
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Are you sure you want to delete this track? This action cannot be undone.")
    }
    .navigationTitle(
      viewModel.isEditing
        ? String(localized: "Edit Track")
        : displayTitle
    )
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(viewModel.isEditing || viewModel.isExporting)
    .task {
      await viewModel.load()
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { errorMessage != nil || viewModel.exportError != nil },
        set: {
          if !$0 {
            errorMessage = nil
            viewModel.exportError = nil
          }
        }
      ),
      presenting: errorMessage ?? viewModel.exportError
    ) { _ in
      Button("OK", role: .cancel) {}
    } message: { message in
      Text(verbatim: message)
    }
  }
  
  private func save() {
    let viewModel = self.viewModel
    Task {
      do {
        try await viewModel.saveChanges()
      } catch {
        errorMessage = String(localized: "Failed to save changes. Please try again.")
      }
    }
  }

  // MARK: - Chart

  private var isDisplayedOnChart: Bool {
    savedTrackDisplayViewModel.displayedTrackSessionID == viewModel.sessionID
  }

  /// Shows or hides the track without moving the camera (the user may just want to see it under the panel).
  private func setDisplayedOnChart(_ shouldDisplay: Bool) {
    guard !isChartBusy else { return }
    let savedTrackDisplayViewModel = self.savedTrackDisplayViewModel
    let sessionID = viewModel.sessionID
    isChartBusy = true
    Task {
      defer { isChartBusy = false }
      do {
        if shouldDisplay {
          try await savedTrackDisplayViewModel.loadAndDisplaySavedTrack(sessionID: sessionID)
        } else {
          savedTrackDisplayViewModel.clearSavedTrack()
        }
      } catch {
        Logger.chart.error("Failed to load and display track \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        errorMessage = String(localized: "Failed to load track points.")
      }
    }
  }

  /// Displays the track (if needed), frames it and gets the panel out of the way (the host's `onViewRequested`).
  private func centerOnChart() {
    guard !isChartBusy, let onViewRequested else { return }
    let sessionID = viewModel.sessionID
    isChartBusy = true
    Task {
      defer { isChartBusy = false }
      do {
        try await onViewRequested(sessionID)
      } catch {
        Logger.chart.error("Failed to load and display track \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        errorMessage = String(localized: "Failed to load track points.")
      }
    }
  }

  private var displayTitle: String {
    if !viewModel.name.isEmpty {
      return viewModel.name
    } else if let startTime = viewModel.session?.startTime {
      return startTime.formatted(date: .complete, time: .shortened)
    } else {
      return String(localized: "Unnamed Track")
    }
  }

  private var exportButtonLabel: some View {
    HStack {
      Image(marineIcon: .share)
      Text(String(localized: "Export GPX"))
    }
  }
}

//
//  TrackDetailViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class TrackDetailViewModel {
  var session: TrackSession?
  var name: String = ""
  var description: String = ""

  var trimmedDescription: String? {
    let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  var isEditing: Bool = false
  var isSaving: Bool = false

  // MARK: - Export State
  var isExporting: Bool = false
  var exportProgress: Double = 0.0
  var shareItem: TrackShareItem? = nil
  var exportError: String? = nil

  /// Internal read access lets tests await a superseded export deterministically.
  @ObservationIgnored
  private(set) var exportTask: Task<Void, Error>? = nil
  /// Identifies the current export so a superseded task waking up late never overwrites the new export's state.
  @ObservationIgnored
  private var exportGeneration = 0

  let sessionID: String
  private let trackService: TrackService
  private let trackRecordingService: TrackRecordingService

  init(
    sessionID: String,
    initialSession: TrackSession? = nil,
    trackService: TrackService,
    trackRecordingService: TrackRecordingService
  ) {
    self.sessionID = sessionID
    self.session = initialSession
    if let initialSession {
      self.name = initialSession.name ?? ""
      self.description = initialSession.description ?? ""
    }
    self.trackService = trackService
    self.trackRecordingService = trackRecordingService
  }

  isolated deinit {
    exportTask?.cancel()
  }

  /// Indicates whether deletion is allowed (hides/disables the button in the UI)
  var canDelete: Bool {
    return !trackRecordingService.isSessionActive(sessionID)
  }

  // MARK: - Export Lifecycle

  /// Starts exporting the track session to a GPX file in background, streaming progress to UI.
  func startExport() {
    guard !isExporting else { return }

    exportTask?.cancel()
    isExporting = true
    exportProgress = 0.0
    exportError = nil

    let rawName = name.isEmpty ? "Track_\(sessionID)" : name
    let invalidCharacters = CharacterSet.alphanumerics.inverted
    var safeName = rawName.components(separatedBy: invalidCharacters)
                          .filter { !$0.isEmpty }
                          .joined(separator: "-")
    if safeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      safeName = "Track_\(sessionID)"
    }
    let fileName = "\(safeName).gpx"
    let tempDir = FileManager.default.temporaryDirectory
    let uniqueURL = tempDir.appendingPathComponent("\(UUID().uuidString)_\(fileName)")

    // Local bindings so the long export stream never retains the ViewModel: a multi-week passage can take
    // a while, and a dismissed screen must release it (its `deinit` then cancels this task).
    let trackService = self.trackService
    let sessionID = self.sessionID
    exportGeneration &+= 1
    let generation = exportGeneration
    exportTask = Task { [weak self] in
      do {
        for try await progress in trackService.exportSession(id: sessionID, to: uniqueURL) {
          try Task.checkCancellation()
          guard let self, self.exportGeneration == generation else { throw CancellationError() }
          self.exportProgress = progress
        }

        try Task.checkCancellation()
        guard let self, self.exportGeneration == generation else { throw CancellationError() }
        self.isExporting = false
        self.shareItem = TrackShareItem(fileURL: uniqueURL)
        self.exportTask = nil
      } catch is CancellationError {
        Logger.tracking.info("GPX export cancelled for session \(sessionID, privacy: .public)")
        try? FileManager.default.removeItem(at: uniqueURL)
        self?.endExport(generation: generation, error: nil)
      } catch {
        Logger.tracking.error("GPX export failed for session \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        try? FileManager.default.removeItem(at: uniqueURL)
        self?.endExport(generation: generation, error: error)
        throw error
      }
    }
  }

  /// Resets the export state on cancellation or failure, only if `generation` is still the current export.
  private func endExport(generation: Int, error: Error?) {
    guard exportGeneration == generation else { return }
    isExporting = false
    exportProgress = 0.0
    exportTask = nil
    if let error {
      exportError = String(localized: "Failed to export track: \(error.localizedDescription)")
    }
  }

  /// Cancels any in-progress GPX export task and resets the export state.
  func cancelExport() {
    // Invalidate first: the cancelled task may wake up after a new `startExport()` and must not touch its state.
    exportGeneration &+= 1
    exportTask?.cancel()
    exportTask = nil
    isExporting = false
    exportProgress = 0.0
  }

  // MARK: - Live Metrics
  
  private var liveTelemetry: TrackSessionTelemetry? {
    guard trackRecordingService.isSessionActive(sessionID) else { return nil }
    return trackRecordingService.telemetry
  }
  
  var totalDuration: Duration? {
    if let liveTelemetry {
      return liveTelemetry.activeTotalDuration()
    }
    return session?.totalDuration
  }
  
  var totalDistanceOverGround: Measurement<UnitLength>? {
    if let liveTelemetry {
      return liveTelemetry.totalDistanceOverGround
    }
    return session?.totalDistanceOverGround
  }
  
  var totalPointCount: Int? {
    if let liveTelemetry {
      return liveTelemetry.totalPointCount
    }
    return session?.totalPointCount
  }
  
  var maxSpeedOverGround: Measurement<UnitSpeed>? {
    if let liveTelemetry {
      return liveTelemetry.maxSpeedOverGround
    }
    return session?.maxSpeedOverGround
  }
  
  var totalAverageSpeedOverGround: Measurement<UnitSpeed>? {
    if let liveTelemetry {
      return liveTelemetry.totalAverageSpeedOverGround()
    }
    return session?.totalAverageSpeedOverGround
  }
  
  var segmentCount: Int? {
    if let liveTelemetry {
      return liveTelemetry.segmentIndex.map { $0 + 1 }
    }
    return session?.segmentCount
  }

  func load() async {
    // Observe session updates reactively
    for await updatedSession in trackService.observeTrackSession(id: sessionID) {
      if Task.isCancelled { break }
      self.session = updatedSession
      if let updatedSession, !isEditing {
        self.name = updatedSession.name ?? ""
        self.description = updatedSession.description ?? ""
      }
    }
  }

  func saveChanges() async throws {
    guard let session else { return }
    isSaving = true
    defer { isSaving = false }

    do {
      let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)

      let finalName = trimmedName.isEmpty ? nil : trimmedName
      let finalDesc = trimmedDesc.isEmpty ? nil : trimmedDesc

      try await trackService.updateSession(
        id: session.id,
        name: finalName,
        description: finalDesc
      )
      isEditing = false
    } catch {
      Logger.database.error("Failed to update track session \(self.sessionID, privacy: .public): \(error, privacy: .public)")
      throw error
    }
  }

  func cancelEditing() {
    isEditing = false
    if let session {
      name = session.name ?? ""
      description = session.description ?? ""
    }
  }

  /// Deletes the track session from the database.
  /// - Throws: `TrackDeletionError` or other database errors.
  func deleteSession() async throws {
    guard canDelete else {
      let error = TrackDeletionError.activeSession
      Logger.database.warning("Attempted to delete active session: \(self.sessionID, privacy: .public)")
      throw error
    }

    do {
      try await trackService.deleteSession(id: sessionID)
    } catch {
      Logger.database.error("Failed to delete track session \(self.sessionID, privacy: .public): \(error, privacy: .public)")
      throw error
    }
  }
}

public enum TrackDeletionError: LocalizedError {
  case activeSession

  public var errorDescription: String? {
    switch self {
    case .activeSession:
      return String(localized: "Cannot delete a track while it is actively recording.")
    }
  }
}

public struct TrackShareItem: Identifiable, Sendable {
  public let id = UUID()
  public let fileURL: URL

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }
}

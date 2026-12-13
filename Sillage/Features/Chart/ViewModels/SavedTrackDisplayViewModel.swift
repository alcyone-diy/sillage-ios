//
//  SavedTrackDisplayViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog

/// Owns loading, geometry decimation, deletion tracking, and auto-display of saved tracks on the chart.
/// Strictly decoupled from the chart camera: `loadAndDisplaySavedTrack(sessionID:)` returns a
/// `ChartFramingTarget?` so callers issue explicit camera framing commands when desired.
@Observable
@MainActor
final class SavedTrackDisplayViewModel {

  // MARK: - Visual & Selection State

  private(set) var savedTrackVisualState: SavedTrackVisualState?

  private(set) var displayedTrackSessionID: String? {
    didSet {
      preferencesService.displayedTrackSessionID = displayedTrackSessionID
    }
  }

  // MARK: - Dependencies

  private let trackService: TrackService
  private let trackRecordingService: TrackRecordingService
  private let preferencesService: PreferencesServiceProtocol

  // MARK: - Lifecycle & Tasks

  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var finalizedTrackSessionsTask: TaskCancellable?
  @ObservationIgnored private var displayedTrackObservationTask: TaskCancellable?
  /// Bumped on every saved-track load, clear, or stop so a slower, older load can never overwrite newer state.
  @ObservationIgnored private var savedTrackLoadGeneration: UInt64 = 0

  // MARK: - Initialization

  /// Pure initializer: no `Task`, no stream subscription, no I/O.
  /// Call `start()` once from the app bootstrap to begin observing finalized recordings.
  init(
    trackService: TrackService,
    trackRecordingService: TrackRecordingService,
    preferencesService: PreferencesServiceProtocol
  ) {
    self.trackService = trackService
    self.trackRecordingService = trackRecordingService
    self.preferencesService = preferencesService
  }

  // MARK: - Lifecycle

  /// Starts observing finalized track recordings and (if a track is already displayed) its deletion stream.
  /// Idempotent; call once from the app bootstrap.
  func start() {
    guard !isStarted else { return }
    isStarted = true
    setupFinalizedSessionsObservation()
    if let displayedTrackSessionID {
      setupDisplayedTrackObservation(sessionID: displayedTrackSessionID)
    }
  }

  /// Cancels every task and invalidates any in-flight track load.
  func stop() {
    isStarted = false
    savedTrackLoadGeneration &+= 1
    finalizedTrackSessionsTask?.cancel()
    finalizedTrackSessionsTask = nil
    displayedTrackObservationTask?.cancel()
    displayedTrackObservationTask = nil
  }

  // MARK: - Saved Track Loading & Clearing

  /// Fetches points for `sessionID`, builds decimated segments off the main thread, publishes `savedTrackVisualState`,
  /// and (when started) begins observing the session for deletion.
  ///
  /// - Returns: A `ChartFramingTarget` (`.bounds` for normal tracks, `.center` for ±180° anti-meridian tracks),
  ///   or `nil` when nothing was displayed (fewer than 2 usable points, or load superseded by a newer load / `clearSavedTrack()` / `stop()`).
  @discardableResult
  func loadAndDisplaySavedTrack(sessionID: String) async throws -> ChartFramingTarget? {
    // Only the most recently requested load may publish its result (two awaits below can interleave calls).
    savedTrackLoadGeneration &+= 1
    let generation = savedTrackLoadGeneration

    let points = try await trackService.fetchTrackPoints(for: sessionID)
    guard generation == savedTrackLoadGeneration else { return nil }
    guard !points.isEmpty else {
      clearSavedTrack()
      return nil
    }

    let geometry = await Task.detached(priority: .userInitiated) {
      TrackGeometryBuilder.build(from: points)
    }.value

    guard generation == savedTrackLoadGeneration else { return nil }
    guard let geometry else {
      clearSavedTrack()
      return nil
    }

    self.savedTrackVisualState = SavedTrackVisualState(segments: geometry.segments)
    self.displayedTrackSessionID = sessionID
    if isStarted {
      setupDisplayedTrackObservation(sessionID: sessionID)
    }

    if let bounds = geometry.bounds {
      return .bounds(bounds)
    }
    if let firstCoordinate = geometry.segments.first?.first {
      return .center(firstCoordinate)
    }
    return nil
  }

  func clearSavedTrack() {
    // Invalidate any in-flight load so it cannot re-display a track the user just cleared.
    savedTrackLoadGeneration &+= 1
    displayedTrackObservationTask?.cancel()
    displayedTrackObservationTask = nil
    self.savedTrackVisualState = nil
    self.displayedTrackSessionID = nil
  }

  // MARK: - Observations

  /// Observes finalized track sessions via the typed multicast stream of `TrackRecordingService`.
  /// Automatically loads and renders newly saved tracks onto the chart without moving the camera.
  private func setupFinalizedSessionsObservation() {
    finalizedTrackSessionsTask?.cancel()
    // Subscribe synchronously so a session finalized right after `start()` is never missed.
    let stream = trackRecordingService.finalizedSessionsStream
    finalizedTrackSessionsTask = TaskCancellable(Task { @MainActor [weak self] in
      for await sessionID in stream {
        guard !Task.isCancelled, let self else { break }
        do {
          try await self.loadAndDisplaySavedTrack(sessionID: sessionID)
        } catch {
          Logger.chart.error("Failed to auto-display saved track \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
    })
  }

  private func setupDisplayedTrackObservation(sessionID: String) {
    displayedTrackObservationTask?.cancel()
    // The stream is captured up front and `self` is only bound per element: a long-lived strong `self`
    // across the `for await` would keep the ViewModel alive for as long as the database stream stays open.
    let sessionStream = trackService.observeTrackSession(id: sessionID)
    displayedTrackObservationTask = TaskCancellable(Task { @MainActor [weak self] in
      for await session in sessionStream {
        guard !Task.isCancelled, let self else { break }
        if session == nil {
          guard self.displayedTrackSessionID == sessionID else { break }
          Logger.chart.info("Displayed track \(sessionID, privacy: .public) was deleted, clearing from chart")
          // Clear only the deleted track's state without bumping `savedTrackLoadGeneration`,
          // so deleting a previous track never cancels an in-flight load for a different track.
          self.displayedTrackObservationTask = nil
          self.savedTrackVisualState = nil
          self.displayedTrackSessionID = nil
          break
        }
      }
    })
  }
}

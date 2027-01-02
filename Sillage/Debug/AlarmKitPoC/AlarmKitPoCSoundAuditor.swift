//
//  AlarmKitPoCSoundAuditor.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation

/// Typed errors raised while copying or removing `Library/Sounds` PoC assets.
nonisolated enum AlarmKitPoCSoundAuditError: Error, LocalizedError, Equatable, Sendable {
  case sourceMissingInBundle
  case librarySoundsDirectoryUnavailable

  var errorDescription: String? {
    switch self {
    case .sourceMissingInBundle:
      return "AnchorAlarm_CleanEscalation_27s.wav not found in main bundle."
    case .librarySoundsDirectoryUnavailable:
      return "Unable to resolve Library/Sounds directory."
    }
  }
}

/// Outcome returned after copying the bundled escalation WAV into `Library/Sounds`.
nonisolated struct AlarmKitPoCSoundCopyResult: Equatable, Sendable {
  let fileName: String
  let entries: [AlarmKitPoCSoundAuditEntry]
}

/// Outcome returned after removing the escalation WAV from `Library/Sounds`.
nonisolated struct AlarmKitPoCSoundRemoveResult: Equatable, Sendable {
  let removedFileName: String?
  let entries: [AlarmKitPoCSoundAuditEntry]
}

/// Seam isolating bundle and `Library/Sounds` filesystem I/O from `AlarmKitPoCViewModel`.
protocol AlarmKitPoCSoundAuditing: Sendable {
  func audit() async -> [AlarmKitPoCSoundAuditEntry]
  func copyEscalationWavToLibrarySounds() async throws -> AlarmKitPoCSoundCopyResult
  func removeEscalationWavFromLibrarySounds() async throws -> AlarmKitPoCSoundRemoveResult
}

/// Audits and manages bundled vs `Library/Sounds` audio resources for Section 2.1 Item 4.
///
/// Modeled as an `actor` (`AGENTS.md` §3) with purely synchronous `FileManager` operations inside each
/// method (zero mid-operation suspension points, hence no re-entrancy) so rapid Copy/Remove/Audit actions
/// are strictly serialized off `@MainActor` without overlapping filesystem mutations.
actor AlarmKitPoCSoundAuditor: AlarmKitPoCSoundAuditing {
  nonisolated static let escalationFileName = "AnchorAlarm_CleanEscalation_27s"
  nonisolated static let sirenFileName = "SirenAlarm"
  nonisolated static let wavExtension = "wav"

  private let bundle: Bundle
  private let librarySoundsDirectoryProvider: @Sendable () -> URL?

  init(
    bundle: Bundle = .main,
    librarySoundsDirectoryProvider: @escaping @Sendable () -> URL? = AlarmKitPoCSoundAuditor.defaultLibrarySoundsDirectoryURL
  ) {
    self.bundle = bundle
    self.librarySoundsDirectoryProvider = librarySoundsDirectoryProvider
  }

  func audit() async -> [AlarmKitPoCSoundAuditEntry] {
    guard !Task.isCancelled else { return [] }
    return Self.auditSoundFiles(
      bundle: bundle,
      librarySoundsDirectory: librarySoundsDirectoryProvider()
    )
  }

  func copyEscalationWavToLibrarySounds() async throws -> AlarmKitPoCSoundCopyResult {
    try Task.checkCancellation()
    guard let sourceURL = Self.locateEscalationWav(in: bundle) else {
      throw AlarmKitPoCSoundAuditError.sourceMissingInBundle
    }
    guard let destinationDir = librarySoundsDirectoryProvider() else {
      throw AlarmKitPoCSoundAuditError.librarySoundsDirectoryUnavailable
    }
    let destinationURL = destinationDir.appendingPathComponent("\(Self.escalationFileName).\(Self.wavExtension)")
    try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: destinationURL.path) {
      try FileManager.default.removeItem(at: destinationURL)
    }
    try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    let entries = Self.auditSoundFiles(bundle: bundle, librarySoundsDirectory: destinationDir)
    return AlarmKitPoCSoundCopyResult(
      fileName: destinationURL.lastPathComponent,
      entries: entries
    )
  }

  func removeEscalationWavFromLibrarySounds() async throws -> AlarmKitPoCSoundRemoveResult {
    try Task.checkCancellation()
    guard let destinationDir = librarySoundsDirectoryProvider() else {
      throw AlarmKitPoCSoundAuditError.librarySoundsDirectoryUnavailable
    }
    let destinationURL = destinationDir.appendingPathComponent("\(Self.escalationFileName).\(Self.wavExtension)")
    guard FileManager.default.fileExists(atPath: destinationURL.path) else {
      let entries = Self.auditSoundFiles(bundle: bundle, librarySoundsDirectory: destinationDir)
      return AlarmKitPoCSoundRemoveResult(removedFileName: nil, entries: entries)
    }
    try FileManager.default.removeItem(at: destinationURL)
    let entries = Self.auditSoundFiles(bundle: bundle, librarySoundsDirectory: destinationDir)
    return AlarmKitPoCSoundRemoveResult(
      removedFileName: destinationURL.lastPathComponent,
      entries: entries
    )
  }

  // MARK: - Pure Testable Helpers

  nonisolated static func auditSoundFiles(
    bundle: Bundle,
    librarySoundsDirectory: URL?
  ) -> [AlarmKitPoCSoundAuditEntry] {
    let bundleRootURL = bundle.bundleURL
    let rootEscalation = bundle.url(forResource: escalationFileName, withExtension: wavExtension)
    let subdirEscalation = bundle.url(
      forResource: escalationFileName,
      withExtension: wavExtension,
      subdirectory: "Sounds"
    )
    let rootSiren = bundle.url(forResource: sirenFileName, withExtension: wavExtension)
    let libraryEscalation = librarySoundsDirectory?.appendingPathComponent("\(escalationFileName).\(wavExtension)")

    return [
      makeSoundAuditEntry(
        id: "bundle_root_escalation",
        label: "Bundle root (Escalation 27s)",
        url: rootEscalation,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "bundle_sounds_escalation",
        label: "Bundle/Sounds (Escalation 27s)",
        url: subdirEscalation,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "bundle_root_siren",
        label: "Bundle root (Siren 2s)",
        url: rootSiren,
        relativeTo: bundleRootURL
      ),
      makeSoundAuditEntry(
        id: "library_sounds_escalation",
        label: "Library/Sounds (Escalation 27s)",
        url: libraryEscalation.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
        relativeTo: librarySoundsDirectory
      )
    ]
  }

  private nonisolated static func makeSoundAuditEntry(
    id: String,
    label: String,
    url: URL?,
    relativeTo baseURL: URL?
  ) -> AlarmKitPoCSoundAuditEntry {
    guard let url else {
      return AlarmKitPoCSoundAuditEntry(
        id: id,
        label: label,
        exists: false,
        resolvedPath: "Not found",
        fileSizeBytes: nil
      )
    }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    let displayPath: String
    if let basePath = baseURL?.standardizedFileURL.path,
       url.standardizedFileURL.path.hasPrefix(basePath) {
      let trimmed = String(url.standardizedFileURL.path.dropFirst(basePath.count))
      displayPath = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
    } else {
      displayPath = url.lastPathComponent
    }
    return AlarmKitPoCSoundAuditEntry(
      id: id,
      label: label,
      exists: true,
      resolvedPath: displayPath,
      fileSizeBytes: size
    )
  }

  private nonisolated static func locateEscalationWav(in bundle: Bundle) -> URL? {
    bundle.url(forResource: escalationFileName, withExtension: wavExtension)
      ?? bundle.url(forResource: escalationFileName, withExtension: wavExtension, subdirectory: "Sounds")
  }

  nonisolated static func defaultLibrarySoundsDirectoryURL() -> URL? {
    FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Sounds", isDirectory: true)
  }
}
#endif

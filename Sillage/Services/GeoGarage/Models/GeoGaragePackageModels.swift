//
//  GeoGaragePackageModels.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

// MARK: - Request

/// Supported package format. MBTiles is the recommended format for GeoGarage.
nonisolated enum PackageFormat: String, Codable, Sendable {
  case mbtiles = "MBTiles"
}

/// SQLCipher encryption version token accepted by the GeoGarage CAAS API backend.
nonisolated enum CipherVersion: String, Sendable {
  case v3 = "127deda9fa683ec879f231e7a403570e"
  case v4 = "a123d80f80f30a78e40e01220ccdc0ca"
}

/// Request payload parameters for offline package generation (POST /packages/request/).
nonisolated struct PackageRequest: Sendable {
  let layerID: String
  /// Geographic boundary as a rectangular WKT POLYGON (BBOX).
  /// Example: "POLYGON((minLon minLat, maxLon minLat, maxLon maxLat, minLon maxLat, minLon minLat))"
  ///
  /// TODO: Replace this String with a `BoundingBox` model based on `CLLocationCoordinate2D`
  /// that generates its own WKT representation. Raw strings should not circulate in the marine domain.
  let zoneWKT: String
  let zoomMax: Int
  let format: PackageFormat
  let cipher: CipherVersion
}

// MARK: - Polling Response

/// Progress state returned by GET /packages/{id}.
nonisolated enum PackageState: String, Codable, Sendable {
  case started    = "STARTED"
  case progress   = "PROGRESS"
  case encryption = "ENCRYPTION"
  case success    = "SUCCESS"
  case failure    = "FAILURE"
}

/// Response payload from GET /packages/{pkg_id}.
///
/// Expected decoding strategies:
/// - `JSONDecoder.dateDecodingStrategy = .secondsSince1970` (for `eta`)
nonisolated struct PackageStatusResponse: Codable, Sendable {
  let uuid: UUID
  let state: PackageState
  let tileNumbers: Int?
  let tilesPerSec: Int?
  /// Progress representation in "completed/total" format (e.g. "1025/1250"). Available during `.progress` state.
  let monitor: String?
  /// Estimated completion timestamp. Available only when `state == .progress`.
  let eta: Date?
  /// Download URL for the generated archive. Available only when `state == .success`.
  let url: String?
  /// MD5 hash of the archive to download. Available only when `state == .success`.
  let md5: String?
  /// Size of the archive in bytes. Explicit Int64 to represent large marine cartography MBTiles packages.
  let size: Int64?
  let error: String?

  enum CodingKeys: String, CodingKey {
    case uuid
    case state
    case tileNumbers = "tile_numbers"
    case tilesPerSec = "tiles_per_sec"
    case monitor
    case eta
    case url
    case md5
    case size
    case error
  }

  // MARK: Computed

  /// Normalized progress between 0.0 and 1.0, calculated from the `monitor` string.
  var normalizedProgress: Double? {
    guard let monitor else { return nil }
    let parts = monitor.split(separator: "/")
    guard parts.count == 2,
          let completed = Double(parts[0].trimmingCharacters(in: .whitespaces)),
          let total = Double(parts[1].trimmingCharacters(in: .whitespaces)),
          total > 0 else { return nil }
    return completed / total
  }
}

// MARK: - Local Persistence

/// Local record of a downloaded CAAS MBTiles package.
///
/// Persisted as JSON in `Documents/geogarage_downloads.json`.
nonisolated struct OfflineChartDownload: Identifiable, Equatable, Sendable {
  let id: UUID
  let layerID: String
  let layerName: String
  let downloadDate: Date
  /// Relative file path from the `Documents/` directory.
  /// Example: "Charts/shom_2026-08-16.mbtiles"
  /// Using a relative path ensures persistence survives iOS sandbox container path changes across app updates.
  let relativePath: String
  let md5: String
  let zoomMax: Int
  /// Covered geographic boundary as a WKT POLYGON.
  ///
  /// TODO: Replace with a `BoundingBox` model based on `CLLocationCoordinate2D`.
  let boundsWKT: String

  /// Optional user-assigned custom name for this offline chart region (e.g. "Bretagne Sud").
  /// If nil, presentation layers fall back to layerName or download date.
  let customName: String?

  /// Physical package size on disk, populated asynchronously at load or download time.
  let fileSize: Measurement<UnitInformationStorage>?

  /// Whether the package requires legacy SQLCipher 3 compatibility mode (false for native modern SQLCipher 4, true for legacy v3 packages).
  let requiresV3Compatibility: Bool

  init(
    id: UUID,
    layerID: String,
    layerName: String,
    downloadDate: Date,
    relativePath: String,
    md5: String,
    zoomMax: Int,
    boundsWKT: String,
    fileSize: Measurement<UnitInformationStorage>? = nil,
    customName: String? = nil,
    requiresV3Compatibility: Bool = false
  ) {
    self.id = id
    self.layerID = layerID
    self.layerName = layerName
    self.downloadDate = downloadDate
    self.relativePath = relativePath
    self.md5 = md5
    self.zoomMax = zoomMax
    self.boundsWKT = boundsWKT
    self.fileSize = fileSize
    self.customName = customName
    self.requiresV3Compatibility = requiresV3Compatibility
  }

  static func == (lhs: OfflineChartDownload, rhs: OfflineChartDownload) -> Bool {
    lhs.id == rhs.id &&
    lhs.layerID == rhs.layerID &&
    lhs.layerName == rhs.layerName &&
    lhs.downloadDate == rhs.downloadDate &&
    lhs.relativePath == rhs.relativePath &&
    lhs.md5 == rhs.md5 &&
    lhs.zoomMax == rhs.zoomMax &&
    lhs.boundsWKT == rhs.boundsWKT &&
    lhs.customName == rhs.customName &&
    lhs.fileSize == rhs.fileSize &&
    lhs.requiresV3Compatibility == rhs.requiresV3Compatibility
  }

  /// Creates a copy of this download record with an updated custom name.
  func updatingCustomName(_ newCustomName: String?) -> OfflineChartDownload {
    OfflineChartDownload(
      id: id,
      layerID: layerID,
      layerName: layerName,
      downloadDate: downloadDate,
      relativePath: relativePath,
      md5: md5,
      zoomMax: zoomMax,
      boundsWKT: boundsWKT,
      fileSize: fileSize,
      customName: newCustomName,
      requiresV3Compatibility: requiresV3Compatibility
    )
  }

  /// Creates a copy of this download record with an updated physical file size.
  func updatingFileSize(_ newFileSize: Measurement<UnitInformationStorage>?) -> OfflineChartDownload {
    OfflineChartDownload(
      id: id,
      layerID: layerID,
      layerName: layerName,
      downloadDate: downloadDate,
      relativePath: relativePath,
      md5: md5,
      zoomMax: zoomMax,
      boundsWKT: boundsWKT,
      fileSize: newFileSize,
      customName: customName,
      requiresV3Compatibility: requiresV3Compatibility
    )
  }

  /// Creates a copy of this download record with an updated requiresV3Compatibility flag.
  func updatingRequiresV3Compatibility(_ newRequiresV3: Bool) -> OfflineChartDownload {
    OfflineChartDownload(
      id: id,
      layerID: layerID,
      layerName: layerName,
      downloadDate: downloadDate,
      relativePath: relativePath,
      md5: md5,
      zoomMax: zoomMax,
      boundsWKT: boundsWKT,
      fileSize: fileSize,
      customName: customName,
      requiresV3Compatibility: newRequiresV3
    )
  }

  // MARK: Helpers

  /// Resolves the relative path into an absolute file URL within `Library/Application Support/`,
  /// falling back to `Documents/` for legacy downloads that have not yet been migrated.
  /// Dynamically reconstructs the absolute URL based on the current sandbox container
  /// to ensure persistence survives iOS sandbox container UUID rotations across app updates.
  func resolvedFileURL() -> URL? {
    ChartStorageLocations.resolveGeoGarageFileURL(relativePath: relativePath)
  }

  /// Geographic bounding box parsed from WKT polygon for map camera framing.
  var geographicBounds: GeographicBoundingBox? {
    boundsWKT.isEmpty ? nil : GeographicBoundingBox(wkt: boundsWKT)
  }
}

// MARK: - Download State Machine

/// Represents the high-level observable state of a GeoGarage CAAS offline download workflow.
nonisolated enum GeoGarageDownloadPhaseState: Equatable, Sendable {
  case idle
  case queued
  case waitingForNetwork(message: String)
  case requesting
  case generating(progress: Double?, message: String)
  case downloading(receivedBytes: Int64, totalBytes: Int64)
  case completed(OfflineChartDownload)
  case failed(errorMessage: String)
  case cancelled

  /// Normalized progress of this specific phase from 0.0 to 1.0.
  ///
  /// ### Technical Design:
  /// - Server generation accounts for the first half (0.0 to 0.5) if and only if valid progress is provided by the server.
  /// - If server progress is unavailable (`nil`), progress stays strictly 0.0 to avoid dummy values.
  /// - Client archive download accounts for the second half (0.5 to 1.0) based on received bytes.
  var normalizedProgress: Double {
    switch self {
    case .idle, .queued, .waitingForNetwork, .requesting, .failed, .cancelled:
      return 0.0
    case .generating(let progress, _):
      if let progress {
        return min(max(progress, 0.0), 1.0) * 0.5
      } else {
        return 0.0
      }
    case .downloading(let receivedBytes, let totalBytes):
      if totalBytes > 0 {
        let downloadRatio = min(max(Double(receivedBytes) / Double(totalBytes), 0.0), 1.0)
        return 0.5 + (downloadRatio * 0.5)
      } else {
        return 0.5
      }
    case .completed:
      return 1.0
    }
  }
}

/// Represents an active or queued CAAS download with its observed lifecycle state.
nonisolated struct ActiveCAASDownload: Identifiable, Equatable, Sendable {
  let item: PendingCAASDownload
  let phase: GeoGarageDownloadPhaseState

  var id: UUID {
    item.id
  }

  var progress: Double {
    phase.normalizedProgress
  }
}

// MARK: - Errors

/// Strongly-typed errors for the CAAS pipeline (request, download, verification).
nonisolated enum CaasError: Error, LocalizedError, Sendable, Equatable {
  case requestFailed(statusCode: Int)
  case packageGenerationFailed(message: String)
  case downloadFailed(underlying: String)
  case md5Mismatch(expected: String, actual: String)
  case pollingTimeout
  case connectivityUnavailable(underlying: String)
  case networkError(underlying: String)
  case invalidDownloadURL(raw: String)
  case fileSystemError(underlying: String)
  case decryptionFailed(reason: String)
  case authenticationRequired
  case insufficientDiskSpace(
    required: Measurement<UnitInformationStorage>,
    available: Measurement<UnitInformationStorage>
  )
  case diskSpaceUnavailable

  var errorDescription: String? {
    switch self {
    case .requestFailed(let code):
      return String(localized: "Package request failed with HTTP status \(code).")
    case .packageGenerationFailed(let message):
      return String(localized: "Package generation failed: \(message).")
    case .downloadFailed(let msg):
      return String(localized: "Download failed: \(msg).")
    case .md5Mismatch(let expected, let actual):
      return String(localized: "File integrity check failed. Expected \(expected), got \(actual).")
    case .pollingTimeout:
      return String(localized: "Package generation timed out. Please try again later.")
    case .connectivityUnavailable(let msg):
      return String(localized: "Network connection unavailable: \(msg).")
    case .networkError(let msg):
      return String(localized: "Network error: \(msg).")
    case .invalidDownloadURL(let raw):
      return String(localized: "Invalid download URL returned by server: \(raw).")
    case .fileSystemError(let msg):
      return String(localized: "File system error: \(msg).")
    case .decryptionFailed(let reason):
      return String(localized: "Decryption failed: \(reason).")
    case .authenticationRequired:
      return String(localized: "Authentication required. Please check your credentials or log in again.")
    case .insufficientDiskSpace(let required, let available):
      let availableText = ByteCountFormatter.string(from: available, countStyle: .file)
      let requiredText = ByteCountFormatter.string(from: required, countStyle: .file)
      return String(localized: "Not enough storage space to download this chart (\(availableText) available, \(requiredText) required). Free up space or delete an unused chart, then try again.")
    case .diskSpaceUnavailable:
      return String(localized: "Unable to verify available storage space. Download cancelled to protect existing offline charts.")
    }
  }

  /// Classifies local connectivity outages strictly by typed error code rather than parsing
  /// `localizedDescription`, which is localized by iOS and breaks on non-English devices at sea.
  static func isLocalConnectivityError(_ error: Error) -> Bool {
    if let caasError = error as? CaasError {
      if case .connectivityUnavailable = caasError {
        return true
      }
      return false
    }

    if let urlError = error as? URLError {
      switch urlError.code {
      case .notConnectedToInternet,
           .networkConnectionLost,
           .dataNotAllowed,
           .internationalRoamingOff:
        return true
      default:
        return false
      }
    }

    return false
  }

  /// Maps a raw transport error to `.connectivityUnavailable` when it represents a local outage,
  /// preserving typed connectivity classification before flattening the description for logging/UI.
  static func fromTransportError(
    _ error: Error,
    fallback: (String) -> CaasError = { .networkError(underlying: $0) }
  ) -> CaasError {
    if let caasError = error as? CaasError {
      return caasError
    }
    if isLocalConnectivityError(error) {
      return .connectivityUnavailable(underlying: error.localizedDescription)
    }
    return fallback(error.localizedDescription)
  }
}

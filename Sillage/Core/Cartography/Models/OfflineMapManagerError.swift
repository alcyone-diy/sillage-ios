//
//  OfflineMapManagerError.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Operational errors emitted by offline map management ports and adapters.
public enum OfflineMapManagerError: LocalizedError {
  case encodingFailed
  case downloadInterrupted
  case packNotFound(id: String)
  case unknown
  case sdkError(Error)

  public var errorDescription: String? {
    switch self {
    case .encodingFailed: return String(localized: "Internal error encoding context.")
    case .downloadInterrupted: return String(localized: "Download interrupted.")
    case .packNotFound(let id): return String(localized: "Offline chart not found (id: \(id)).")
    case .unknown: return String(localized: "An unknown error occurred.")
    case .sdkError(let error): return error.localizedDescription
    }
  }
}

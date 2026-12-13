//
//  AnchorStateStoreProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// State container representing the persistent anchor watch session state.
nonisolated public struct AnchorSessionData: Codable, Sendable, Equatable {
  public var activeWatch: AnchorWatch?
  public var status: AnchorStatus
  public var triggerReason: AnchorTriggerReason?

  public init(
    activeWatch: AnchorWatch? = nil,
    status: AnchorStatus = .inactive,
    triggerReason: AnchorTriggerReason? = nil
  ) {
    self.activeWatch = activeWatch
    self.status = status
    self.triggerReason = triggerReason
  }
}

/// Cross-cutting persistence port for saving and restoring anchor watch session snapshots.
nonisolated public protocol AnchorStateStoreProtocol: Sendable {
  func loadSession() -> AnchorSessionData
  func saveSession(_ session: AnchorSessionData)
}

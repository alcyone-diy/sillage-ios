//
//  NetworkMonitorServiceProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

extension Notification.Name {
  nonisolated static let networkDidReconnect = Notification.Name("NetworkDidReconnect")
}

/// Cross-cutting port reporting network reachability state and connectivity transitions.
@MainActor
protocol NetworkMonitorServiceProtocol: AnyObject {
  var isConnected: Bool { get }
  func connectionStream() -> AsyncStream<Bool>
}

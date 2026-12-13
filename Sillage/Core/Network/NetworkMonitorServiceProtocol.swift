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

/// Cross-cutting port reporting network reachability state and connectivity transitions.
@MainActor
protocol NetworkMonitorServiceProtocol: AnyObject {
  var isConnected: Bool { get }
  func connectionStream() -> AsyncStream<Bool>
}

//
//  AlarmAuthorizationProvider.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AlarmKit
import Foundation

/// Abstraction over `AlarmKit` authorization APIs so `PermissionService` stays testable
/// without touching `AlarmManager.shared` in unit tests or on iOS < 26.
protocol AlarmAuthorizationProviding: Sendable {
  var currentAuthorizationStatus: AlarmAuthorizationStatus { get }
  func authorizationUpdates() -> AsyncStream<AlarmAuthorizationStatus>
  func requestAuthorization() async throws -> AlarmAuthorizationStatus
}

/// Production `AlarmKit` authorization provider gated behind `#available(iOS 26.0, *)`.
struct SystemAlarmAuthorizationProvider: AlarmAuthorizationProviding {
  init() {}

  var currentAuthorizationStatus: AlarmAuthorizationStatus {
    guard #available(iOS 26.0, *) else {
      return .unsupported
    }
    return Self.mapState(AlarmManager.shared.authorizationState)
  }

  func authorizationUpdates() -> AsyncStream<AlarmAuthorizationStatus> {
    guard #available(iOS 26.0, *) else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let forwardingTask = Task {
        for await state in AlarmManager.shared.authorizationUpdates {
          guard !Task.isCancelled else { break }
          continuation.yield(Self.mapState(state))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in
        forwardingTask.cancel()
      }
    }
  }

  func requestAuthorization() async throws -> AlarmAuthorizationStatus {
    guard #available(iOS 26.0, *) else {
      return .unsupported
    }
    let state = try await AlarmManager.shared.requestAuthorization()
    return Self.mapState(state)
  }

  @available(iOS 26.0, *)
  private static func mapState(_ state: AlarmManager.AuthorizationState) -> AlarmAuthorizationStatus {
    switch state {
    case .notDetermined:
      return .notDetermined
    case .authorized:
      return .authorized
    case .denied:
      return .denied
    @unknown default:
      return .denied
    }
  }
}

/// Inert authorization provider for hermetic unit tests and screenshot runs.
struct NoOpAlarmAuthorizationProvider: AlarmAuthorizationProviding {
  let status: AlarmAuthorizationStatus

  init(status: AlarmAuthorizationStatus = .unsupported) {
    self.status = status
  }

  var currentAuthorizationStatus: AlarmAuthorizationStatus {
    status
  }

  func authorizationUpdates() -> AsyncStream<AlarmAuthorizationStatus> {
    AsyncStream { $0.finish() }
  }

  func requestAuthorization() async throws -> AlarmAuthorizationStatus {
    status
  }
}

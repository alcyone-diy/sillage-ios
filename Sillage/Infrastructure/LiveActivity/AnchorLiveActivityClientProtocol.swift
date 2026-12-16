//
//  AnchorLiveActivityClientProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import SillageLiveActivityShared

/// Domain-local mirror of `ActivityKit.ActivityState` so `AnchorLiveActivityController`
/// can be exhaustively tested without constructing live `ActivityKit.Activity` handles.
enum AnchorLiveActivityLifecycleState: Sendable, Equatable {
  case active
  case stale
  case ended
  case dismissed
  case pending

  var isLive: Bool {
    switch self {
    case .active, .stale:
      return true
    case .ended, .dismissed, .pending:
      return false
    }
  }
}

/// Dismissal policy mirror for `ActivityKit.ActivityUIDismissalPolicy`.
enum AnchorLiveActivityDismissalPolicy: Sendable, Equatable {
  case immediate
  case `default`
}

/// Snapshot describing an existing anchor Live Activity managed by `ActivityKit`.
struct AnchorLiveActivityDescriptor: Sendable, Equatable {
  let id: String
  let attributes: AnchorLiveActivityAttributes
  let state: AnchorLiveActivityLifecycleState

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id
      && lhs.attributes.sessionId == rhs.attributes.sessionId
      && lhs.attributes.startedAt == rhs.attributes.startedAt
      && lhs.state == rhs.state
  }
}

/// Testable seam isolating `ActivityKit` calls from `AnchorLiveActivityController`.
/// Lives in `Infrastructure/LiveActivity/` so `Core/` and `AnchorService` stay 100%
/// agnostic of `ActivityKit` and `WidgetKit`.
@MainActor
protocol AnchorLiveActivityClientProtocol: Sendable {
  var areActivitiesEnabled: Bool { get }

  func existingActivities() -> [AnchorLiveActivityDescriptor]

  func requestActivity(
    attributes: AnchorLiveActivityAttributes,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) throws -> String

  func updateActivity(
    id: String,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) async -> Bool

  func endActivity(
    id: String,
    finalContentState: AnchorLiveActivityAttributes.ContentState?,
    staleDate: Date?,
    dismissalPolicy: AnchorLiveActivityDismissalPolicy
  ) async
}

/// Inert client used in unit tests (`AppEnvironmentTests`) and screenshot automation
/// (`ScreenshotBootstrapper`) so neither touches real system Live Activities.
@MainActor
final class NoOpAnchorLiveActivityClient: AnchorLiveActivityClientProtocol {
  let areActivitiesEnabled: Bool = false

  func existingActivities() -> [AnchorLiveActivityDescriptor] {
    []
  }

  func requestActivity(
    attributes: AnchorLiveActivityAttributes,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) throws -> String {
    attributes.sessionId.uuidString
  }

  func updateActivity(
    id: String,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) async -> Bool {
    false
  }

  func endActivity(
    id: String,
    finalContentState: AnchorLiveActivityAttributes.ContentState?,
    staleDate: Date?,
    dismissalPolicy: AnchorLiveActivityDismissalPolicy
  ) async {}
}

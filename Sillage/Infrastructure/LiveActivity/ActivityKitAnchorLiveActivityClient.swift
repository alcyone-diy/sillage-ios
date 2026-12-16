//
//  ActivityKitAnchorLiveActivityClient.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import ActivityKit
import Foundation
import OSLog
import SillageLiveActivityShared

/// Production `ActivityKit` adapter backing `AnchorLiveActivityController`.
@MainActor
final class ActivityKitAnchorLiveActivityClient: AnchorLiveActivityClientProtocol {
  var areActivitiesEnabled: Bool {
    ActivityAuthorizationInfo().areActivitiesEnabled
  }

  func existingActivities() -> [AnchorLiveActivityDescriptor] {
    Activity<AnchorLiveActivityAttributes>.activities.map { activity in
      AnchorLiveActivityDescriptor(
        id: activity.id,
        attributes: activity.attributes,
        state: Self.mapState(activity.activityState)
      )
    }
  }

  func requestActivity(
    attributes: AnchorLiveActivityAttributes,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) throws -> String {
    let content = ActivityContent(state: contentState, staleDate: staleDate)
    let activity = try Activity<AnchorLiveActivityAttributes>.request(
      attributes: attributes,
      content: content,
      pushType: nil
    )
    return activity.id
  }

  func updateActivity(
    id: String,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) async -> Bool {
    await Self.performUpdate(id: id, contentState: contentState, staleDate: staleDate)
  }

  func endActivity(
    id: String,
    finalContentState: AnchorLiveActivityAttributes.ContentState?,
    staleDate: Date?,
    dismissalPolicy: AnchorLiveActivityDismissalPolicy
  ) async {
    await Self.performEnd(
      id: id,
      finalContentState: finalContentState,
      staleDate: staleDate,
      dismissalPolicy: dismissalPolicy
    )
  }

  // Why `nonisolated`: `Activity` is non-Sendable while `update`/`end` are `@concurrent`.
  // Looking up the handle directly inside a nonisolated async helper avoids sending a
  // MainActor-isolated `Activity` reference across concurrency domains under Swift 6.
  // Also checks `isLive` because ActivityKit retains `.ended` activities for up to 4 hours.
  private nonisolated static func performUpdate(
    id: String,
    contentState: AnchorLiveActivityAttributes.ContentState,
    staleDate: Date?
  ) async -> Bool {
    guard let activity = Activity<AnchorLiveActivityAttributes>.activities.first(where: { $0.id == id }),
          Self.mapState(activity.activityState).isLive else {
      Logger.anchor.debug("Live Activity update skipped: activity \(id, privacy: .public) is missing or no longer live.")
      return false
    }
    let content = ActivityContent(state: contentState, staleDate: staleDate)
    await activity.update(content)
    return true
  }

  private nonisolated static func performEnd(
    id: String,
    finalContentState: AnchorLiveActivityAttributes.ContentState?,
    staleDate: Date?,
    dismissalPolicy: AnchorLiveActivityDismissalPolicy
  ) async {
    guard let activity = Activity<AnchorLiveActivityAttributes>.activities.first(where: { $0.id == id }) else {
      return
    }
    let finalContent = finalContentState.map {
      ActivityContent(state: $0, staleDate: staleDate)
    }
    let policy: ActivityUIDismissalPolicy = {
      switch dismissalPolicy {
      case .immediate:
        return .immediate
      case .default:
        return .default
      }
    }()
    await activity.end(finalContent, dismissalPolicy: policy)
  }

  private nonisolated static func mapState(_ state: ActivityState) -> AnchorLiveActivityLifecycleState {
    switch state {
    case .active:
      return .active
    case .stale:
      return .stale
    case .ended:
      return .ended
    case .dismissed:
      return .dismissed
    case .pending:
      return .pending
    @unknown default:
      return .ended
    }
  }
}

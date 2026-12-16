//
//  RouteNavigationSection.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Primary action of the route screen, pinned in the bottom bar like "Go To" on a waypoint: "Start Route" for an idle
/// route, "Stop Route" when this route is the one being sailed.
@MainActor
struct RouteNavigationPrimaryAction: View {
  let route: Route
  let onError: @MainActor (any Error) -> Void

  @Environment(ActiveNavigationService.self) private var activeNavigationService

  var body: some View {
    if let resolved = activeNavigationService.resolvedRoute, resolved.route.id == route.id {
      Button {
        stopActiveRoute()
      } label: {
        HStack {
          Image(marineIcon: .stop)
          Text("Stop Route")
        }
      }
      .buttonStyle(MarineButtonStyle(.cancel))
    } else {
      NavigationLink(value: PanelManagerViewModel.CommandDestination.routeStart(route.id)) {
        HStack {
          Image(marineIcon: .start)
          // The ellipsis tells the sailor this opens the start screen (direction, first point, confirmation)
          // rather than starting the navigation right away.
          Text("Start Route…")
        }
      }
      .buttonStyle(MarineButtonStyle(.primary))
    }
  }

  private func stopActiveRoute() {
    let activeNavigationService = self.activeNavigationService
    let onError = self.onError
    Task { @MainActor [weak activeNavigationService] in
      do {
        try await activeNavigationService?.stopRoute()
      } catch {
        onError(error)
      }
    }
  }
}

/// Live controls (next / previous / direct to / reverse) shown only while this route is the one being sailed; the
/// start/stop action itself lives in `RouteNavigationPrimaryAction`.
/// Reads the navigation state straight from `ActiveNavigationService` (no middleman ViewModel).
@MainActor
struct RouteNavigationSection: View {
  let route: Route

  @Environment(ActiveNavigationService.self) private var activeNavigationService

  var body: some View {
    if let resolved = activeNavigationService.resolvedRoute, resolved.route.id == route.id {
      Section {
        activeControls(for: resolved)
      } header: {
        Text("Navigation").marineSectionHeader()
      }
    }
  }

  @ViewBuilder
  private func activeControls(for resolved: ResolvedActiveRoute) -> some View {
    let targetName = resolved.target.displayName(ordinal: resolved.targetPosition)

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("Heading to \(targetName)")
        .marineFont(.body)
      Text("Waypoint \(resolved.targetPosition) of \(resolved.pointCount)")
        .foregroundStyle(.secondary)
        .marineFont(.caption)
    }
    .marineListCell()

    Button {
      activeNavigationService.nextWaypoint()
    } label: {
      Label("Next Waypoint", systemImage: MarineIcon.nextWaypoint.rawValue)
        .marineFont(.body)
    }
    .disabled(resolved.isLastLeg)
    .marineListCell()

    Button {
      activeNavigationService.previousWaypoint()
    } label: {
      Label("Previous Waypoint", systemImage: MarineIcon.previousWaypoint.rawValue)
        .marineFont(.body)
    }
    .disabled(resolved.progress.targetIndex == 0)
    .marineListCell()

    Menu {
      ForEach(Array(resolved.travelPoints.enumerated()), id: \.element.id) { index, point in
        Button("\(index + 1). \(point.displayName(ordinal: index + 1))") {
          activeNavigationService.directTo(index: index)
        }
      }
    } label: {
      Label("Direct To", systemImage: MarineIcon.directTo.rawValue)
        .marineFont(.body)
    }
    .marineListCell()

    Button {
      activeNavigationService.reverse()
    } label: {
      Label("Reverse Direction", systemImage: MarineIcon.reverse.rawValue)
        .marineFont(.body)
    }
    .marineListCell()
  }
}

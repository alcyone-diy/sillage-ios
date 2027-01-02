//
//  MainMapControlsViews.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Bottom-corner floating chart controls (scale, compass spacer, locate button, and trailing action FABs).
/// When a side-column or foldable layout (`layout.controlsLayout`) places the buttons in `MainSideControlsView`,
/// only the map scale remains in the bottom-leading corner.
@MainActor
struct MainBottomControlsView: View {
  let layout: MainScreenLayout
  let fabSide: CGFloat
  let isActionConfirmationCardActive: Bool
  let checklistOverlayViewModel: ChecklistOverlayViewModel
  let onRequestLocationPermission: (PermissionGateType) -> Void
  let onOpenActiveChecklists: () -> Void

  var body: some View {
    if layout.controlsLayout == nil {
      HStack(alignment: .bottom) {
        VStack(alignment: .leading, spacing: 16) {
          MapScaleControl()

          // Reserves the second button row, taken by the native MapLibre compass floating above the locate button.
          Color.clear
            .frame(width: MarineTheme.Spacing.compassSize, height: fabSide)
            .accessibilityHidden(true)

          // Location / Recenter Button (ALWAYS DISPLAYED)
          LocationTrackingFAB(onRequestPermission: onRequestLocationPermission)
            .padding()
            .padding(.bottom, layout.locationButtonBottomPadding)
            // Animated on the padding itself: it also changes with an open card (rotation, window resize).
            .animation(.easeInOut(duration: 0.25), value: layout.locationButtonBottomPadding)
        }

        Spacer()

        if !isActionConfirmationCardActive {
          let showChecklist = layout.visibleControls.contains(.checklist)
          let showRoute = layout.visibleControls.contains(.route)
          VStack(spacing: MarineTheme.Spacing.extraLarge) {
            if showChecklist {
              ActiveChecklistControlFAB(
                viewModel: checklistOverlayViewModel,
                onTap: onOpenActiveChecklists
              )
              .transition(.scale.combined(with: .opacity))
            }

            if showRoute {
              ActiveRouteControlFAB()
                .transition(.scale.combined(with: .opacity))
            }

            // Command Panel Button (NEVER DISPLAYED when an action confirmation card is active)
            // Hidden while the floating card is open: the card closes with a swipe anywhere on it, and the
            // button would sit far from it. The iPhone Duo keeps it: its controls live in `MainSideControlsView`.
            if !layout.isFloatingCardOpen {
              CommandButtonView()
                .transition(.scale.combined(with: .opacity))
            }
          }
          .animation(.easeInOut(duration: 0.25), value: showChecklist)
          .animation(.easeInOut(duration: 0.25), value: showRoute)
          .padding()
          .padding(.bottom, MarineTheme.Spacing.fabBottomDefault)
          // The floating card rests in the bottom-trailing corner: the buttons move beside it, never under it.
          .padding(.trailing, layout.floatingCardInset)
          .animation(.easeInOut(duration: 0.25), value: layout.floatingCardInset)
        }
      }
    } else {
      // The buttons live in `MainSideControlsView`; only the scale stays in its corner.
      HStack {
        MapScaleControl()
          .padding(.vertical)
          .padding(.bottom, layout.locationButtonBottomPadding)
        Spacer()
      }
    }
  }
}

/// Floating chart controls placed in full-screen coordinates for screens with a system side column or fold
/// (iPhone Duo outer/inner screens). The compass slot is filled by the native MapLibre compass view.
@MainActor
struct MainSideControlsView: View {
  let layout: MapControlsLayout
  let checklistOverlayViewModel: ChecklistOverlayViewModel
  let onRequestLocationPermission: (PermissionGateType) -> Void
  let onOpenActiveChecklists: () -> Void

  var body: some View {
    ZStack {
      if let center = layout.centers[.command] {
        CommandButtonView()
          .position(center)
      }
      if let center = layout.centers[.location] {
        LocationTrackingFAB(onRequestPermission: onRequestLocationPermission)
          .position(center)
      }
      if let center = layout.centers[.route] {
        ActiveRouteControlFAB()
          .position(center)
      }
      if let center = layout.centers[.checklist] {
        ActiveChecklistControlFAB(
          viewModel: checklistOverlayViewModel,
          onTap: onOpenActiveChecklists
        )
        .position(center)
      }
    }
    .ignoresSafeArea()
    .animation(.easeInOut(duration: 0.25), value: layout)
  }
}

// MARK: - Leaf Control Views

private struct MapScaleControl: View {
  var body: some View {
    MapScaleView()
      .padding(.leading, MapScaleView.leadingOffset)
  }
}

/// Isolated leaf button so `chartViewModel.trackingMode` transitions never invalidate `ContentView`.
@MainActor
private struct LocationTrackingFAB: View {
  let onRequestPermission: (PermissionGateType) -> Void

  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel
  @Environment(PermissionService.self) private var permissionService
  @Environment(\.marineTheme) private var marineTheme

  var body: some View {
    Button(action: {
      if let gate = panelManagerViewModel.executeOrRequestPermission(
        type: .location(trigger: .mapTracking),
        in: permissionService,
        action: { [weak chartViewModel = chartViewModel] in
          chartViewModel?.toggleTrackingMode()
        }
      ) {
        onRequestPermission(gate)
      }
    }) {
      Image(marineIcon: trackingIconName(for: chartViewModel.trackingMode))
        .marineFont(.title3)
        .foregroundColor(.white)
    }
    .buttonStyle(MarineFABStyle(backgroundColor: trackingBackgroundColor(for: chartViewModel.trackingMode)))
  }

  private func trackingIconName(for mode: ChartTrackingMode) -> MarineIcon {
    switch mode {
    case .free: return .trackingFree
    case .northUp: return .trackingNorthUp
    case .courseUp: return .trackingCourseUp
    }
  }

  private func trackingBackgroundColor(for mode: ChartTrackingMode) -> Color {
    switch mode {
    case .free: return marineTheme.colors.inactive
    case .northUp, .courseUp: return marineTheme.colors.primary
    }
  }
}

/// Isolated leaf button so `checklistOverlayViewModel.progressRatio` updates never invalidate `ContentView`.
@MainActor
private struct ActiveChecklistControlFAB: View {
  let viewModel: ChecklistOverlayViewModel
  let onTap: () -> Void

  var body: some View {
    ActiveChecklistButtonView(progress: viewModel.progressRatio, action: onTap)
  }
}

/// Leaf button reading active route progress and target metadata for the route shortcut FAB
/// (presence is governed by `MainScreenLayout.visibleControls`).
@MainActor
private struct ActiveRouteControlFAB: View {
  @Environment(ActiveNavigationService.self) private var activeNavigationService
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel

  var body: some View {
    if let resolvedRoute = activeNavigationService.resolvedRoute {
      ActiveRouteButtonView(
        progress: resolvedRoute.progressRatio,
        targetPosition: resolvedRoute.targetPosition,
        pointCount: resolvedRoute.pointCount
      ) {
        panelManagerViewModel.openRouteDetailPanel(routeID: resolvedRoute.route.id)
      }
    }
  }
}

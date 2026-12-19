//
//  PermissionGateView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

enum PermissionIcon {
  case system(String)
  case marine(MarineIcon)
  case badgedMarine(MarineIcon, badgeSystemName: String)
}

enum LocationPermissionTrigger: Hashable {
  case mapTracking
  case trackRecording
  case anchorAlarm
}

enum NotificationPermissionTrigger: Hashable {
  case anchorAlarm
  case baroAlarm
}

enum PermissionGateType: Identifiable, Hashable {
  case location(trigger: LocationPermissionTrigger)
  case motion
  case notification(trigger: NotificationPermissionTrigger)

  var id: String {
    switch self {
    case .location(let trigger): return "location-\(trigger)"
    case .motion: return "motion"
    case .notification(let trigger): return "notification-\(trigger)"
    }
  }

  var icon: PermissionIcon {
    switch self {
    case .location(let trigger):
      switch trigger {
      case .mapTracking: return .system("location.fill")
      case .trackRecording: return .marine(.track)
      case .anchorAlarm: return .marine(.anchorAlarm)
      }
    case .motion:
      return .marine(.instruments)
    case .notification(.anchorAlarm), .notification(.baroAlarm):
      return .system("bell.fill")
    }
  }

  var deniedIcon: PermissionIcon {
    switch self {
    case .location:
      return .system("location.slash.fill")
    case .motion:
      // SF Symbols has no `barometer.slash`; add an explicit shape badge so denied state never relies on color alone.
      return .badgedMarine(.instruments, badgeSystemName: "xmark.circle.fill")
    case .notification:
      return .system("bell.slash.fill")
    }
  }

  var title: LocalizedStringResource {
    switch self {
    case .location(let trigger):
      switch trigger {
      case .mapTracking: return "Show your Vessel"
      case .trackRecording: return "Record Track"
      case .anchorAlarm: return "Anchor Watch GPS"
      }
    case .motion:
      return "Barometer Access"
    case .notification(.anchorAlarm):
      return "Anchor Alerts"
    case .notification(.baroAlarm):
      return "Weather Alerts"
    }
  }

  var description: LocalizedStringResource {
    switch self {
    case .location(let trigger):
      switch trigger {
      case .mapTracking:
        return "\(AppConstants.appName) requires access to your GPS to display your vessel's position on the chart."
      case .trackRecording:
        return "\(AppConstants.appName) needs location access to accurately log your voyage and compute statistics."
      case .anchorAlarm:
        return "To alert you if your vessel drags anchor, \(AppConstants.appName) needs continuous background GPS access."
      }
    case .motion:
      return "\(AppConstants.appName) needs 'Motion & Fitness' access to read your device's internal altimeter, enabling the weather alarm feature."
    case .notification(.anchorAlarm):
      return "\(AppConstants.appName) requires permission to send notifications to alert you if your vessel drags its anchor."
    case .notification(.baroAlarm):
      return "\(AppConstants.appName) requires permission to send notifications to warn you of severe weather changes."
    }
  }

  var buttonTitle: LocalizedStringResource {
    switch self {
    case .location: return "Allow Location"
    case .motion: return "Allow Access"
    case .notification: return "Allow Notifications"
    }
  }

  var deniedMessage: LocalizedStringResource {
    switch self {
    case .location(let trigger):
      switch trigger {
      case .mapTracking: return "\(AppConstants.appName) requires location access to show you on the map."
      case .trackRecording: return "\(AppConstants.appName) requires location access to record your track."
      case .anchorAlarm: return "\(AppConstants.appName) requires location access to monitor your anchor."
      }
    case .motion: return "\(AppConstants.appName) requires motion and fitness access to read the barometer."
    case .notification(.anchorAlarm): return "\(AppConstants.appName) requires notification access to warn you of a dragging anchor."
    case .notification(.baroAlarm): return "\(AppConstants.appName) requires notification access to warn you of severe weather changes."
    }
  }

  @MainActor
  func currentStatus(in service: PermissionService) -> PermissionStatus {
    switch self {
    case .location: return service.locationStatus
    case .motion: return service.motionStatus
    case .notification: return service.notificationStatus
    }
  }

  @MainActor
  func requestAuthorization(in service: PermissionService) async {
    switch self {
    case .location: await service.requestLocationAuthorization()
    case .motion: await service.requestMotionAuthorization()
    case .notification: _ = await service.requestCriticalNotificationAuthorization()
    }
  }
}

struct PermissionGateView: View {
  @Environment(PermissionService.self) private var permissionService
  @Environment(\.dismiss) private var dismiss

  let type: PermissionGateType

  init(type: PermissionGateType) {
    self.type = type
  }

  var body: some View {
    let status = type.currentStatus(in: permissionService)

    Group {
      if status == .unknown {
        Color.clear
          .ignoresSafeArea()
      } else if status == .notDetermined {
        PrePermissionView(type: type, onAllow: requestAuthorization)
      } else if status == .denied {
        PermissionDeniedView(type: type)
      } else {
        Color.clear
          .onAppear {
            dismiss()
          }
      }
    }
    .animation(.easeInOut(duration: 0.3), value: status)
  }

  private func requestAuthorization() {
    let service = permissionService
    let gateType = type
    Task {
      await gateType.requestAuthorization(in: service)
    }
  }
}

/// Shared full-sheet layout for both pre-permission and denied states so the visual hierarchy
/// stays consistent across the `.notDetermined` → `.denied` transition.
struct PermissionPromptLayout: View {
  @Environment(\.marineTheme) private var marineTheme

  let icon: PermissionIcon
  let iconColor: Color
  let title: LocalizedStringResource
  let message: LocalizedStringResource
  let actionTitle: LocalizedStringResource
  let footnote: LocalizedStringResource
  let action: () -> Void

  var body: some View {
    // Top-anchor the hero block instead of vertically centering it so the icon, title, and first
    // line of body stay locked to the exact same Y position regardless of description length.
    ScrollView {
      VStack(spacing: MarineTheme.Spacing.medium) {
        iconView
          .padding(.bottom, MarineTheme.Spacing.small)
          .accessibilityHidden(true)

        Text(title)
          .marineFont(.title)
          .foregroundStyle(marineTheme.colors.textPrimary)
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, MarineTheme.Spacing.large)

        Text(message)
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, MarineTheme.Spacing.extraLarge)
      }
      .padding(.top, MarineTheme.Spacing.extraLarge + MarineTheme.Spacing.small)
      .padding(.bottom, MarineTheme.Spacing.medium)
      .frame(maxWidth: MarineTheme.Metrics.modalContentMaxWidth)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: MarineTheme.Spacing.medium) {
        Button(action: action) {
          Text(actionTitle)
            .multilineTextAlignment(.center)
        }
        .buttonStyle(MarineButtonStyle(.primary))
        .padding(.horizontal, MarineTheme.Spacing.extraLarge)

        // Reserve at least 2 lines so the primary button stays at the exact same Y position
        // whether the footnote wraps to 1 or 2 lines, while still expanding for large Dynamic Type.
        Text(footnote)
          .marineFont(.footnote)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .multilineTextAlignment(.center)
          .lineLimit(2...)
          .padding(.horizontal, MarineTheme.Spacing.large)
      }
      .frame(maxWidth: MarineTheme.Metrics.modalContentMaxWidth)
      .frame(maxWidth: .infinity)
      .padding(.top, MarineTheme.Spacing.medium)
      .padding(.bottom, MarineTheme.Spacing.large)
      .background(marineTheme.colors.sheetBackground)
    }
    .background(marineTheme.colors.sheetBackground.ignoresSafeArea())
  }

  @ViewBuilder
  private var iconView: some View {
    let iconSize = MarineTheme.Metrics.largeHeroIconSize
    switch icon {
    case .system(let name):
      Image(systemName: name)
        .resizable()
        .scaledToFit()
        .frame(width: iconSize, height: iconSize)
        .foregroundStyle(iconColor)
    case .marine(let marineIcon):
      Image(marineIcon: marineIcon)
        .resizable()
        .scaledToFit()
        .frame(width: iconSize, height: iconSize)
        .foregroundStyle(iconColor)
    case .badgedMarine(let marineIcon, let badgeSystemName):
      let badgeSize = iconSize * 0.35
      Image(marineIcon: marineIcon)
        .resizable()
        .scaledToFit()
        .frame(width: iconSize, height: iconSize)
        .foregroundStyle(iconColor)
        .overlay(alignment: .bottomTrailing) {
          Image(systemName: badgeSystemName)
            .resizable()
            .scaledToFit()
            .frame(width: badgeSize, height: badgeSize)
            .foregroundStyle(iconColor)
            .padding(MarineTheme.Spacing.tiny)
            .background(marineTheme.colors.sheetBackground, in: Circle())
        }
    }
  }
}

struct PrePermissionView: View {
  @Environment(\.marineTheme) private var marineTheme

  let type: PermissionGateType
  let onAllow: () -> Void

  var body: some View {
    PermissionPromptLayout(
      icon: type.icon,
      iconColor: marineTheme.colors.primary,
      title: type.title,
      message: type.description,
      actionTitle: type.buttonTitle,
      footnote: "You can change this at any time in the Settings app.",
      action: onAllow
    )
  }
}

extension PermissionGateView {
  /// Applies the standard modal environment and sheet detents when presenting `PermissionGateView`
  /// inside an existing `.sheet(item:)` closure.
  @MainActor
  func modalSheetPresentation(
    permissionService: PermissionService,
    marineTheme: MarineTheme
  ) -> some View {
    self
      .environment(permissionService)
      .environment(\.marineTheme, marineTheme)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
  }
}

@MainActor
private struct PermissionGateSheetModifier: ViewModifier {
  @Environment(PermissionService.self) private var permissionService
  @Environment(\.marineTheme) private var marineTheme

  @Binding var item: PermissionGateType?
  let onDismiss: (() -> Void)?

  func body(content: Content) -> some View {
    content.sheet(item: $item, onDismiss: onDismiss) { gateType in
      PermissionGateView(type: gateType)
        .modalSheetPresentation(permissionService: permissionService, marineTheme: marineTheme)
    }
  }
}

extension View {
  /// Presents `PermissionGateView` in a sheet while explicitly re-injecting `PermissionService`
  /// and `marineTheme` across the modal presentation boundary.
  @MainActor
  func permissionGateSheet(
    item: Binding<PermissionGateType?>,
    onDismiss: (() -> Void)? = nil
  ) -> some View {
    modifier(PermissionGateSheetModifier(item: item, onDismiss: onDismiss))
  }
}

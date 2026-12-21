//
//  AnchorAlarmView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import OSLog

public struct AnchorAlarmView: View {
  @Environment(AnchorViewModel.self) private var viewModel
  @Environment(ChartViewModel.self) private var chartViewModel: ChartViewModel?
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService
  @Environment(PanelManagerViewModel.self) private var panelManagerViewModel: PanelManagerViewModel?
  @Environment(\.marineTheme) private var marineTheme
  @Environment(PermissionService.self) private var permissionService
  @Environment(\.locale) private var locale

  public init() {}
  
  private var isArmed: Bool {
    if case .armed = viewModel.state { return true }
    return false
  }
  
  private var isDragging: Bool {
    if case .armed(let dragging) = viewModel.state { return dragging }
    return false
  }
  
  private var navigationTitleText: LocalizedStringKey {
    switch viewModel.state {
    case .setup: return "Anchor Setup"
    case .droppedPendingPosition: return "Waiting for GPS..."
    case .dropped: return "Anchor Dropped"
    case .armed(let dragging): return dragging ? "DRAGGING ALERT" : "Alarm Armed"
    }
  }
  
  public var body: some View {
    @Bindable var viewModel = viewModel
    
    Form {
      Section {
        VStack(spacing: MarineTheme.Spacing.large) {
          if hasHeaderAlerts {
            headerSection
          }
          
          bodySection
          
          Divider()
            .background(marineTheme.colors.surfaceBackground)
          
          footerSection
        }
        .padding(.vertical, MarineTheme.Spacing.small)
      }
      .listRowBackground(marineTheme.colors.surfaceBackground)
    }
    .marineListBackground()
    .listSectionSpacing(.compact)
    .navigationTitle(navigationTitleText)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      viewModel.isSetupModeActive = true
    }
    .onDisappear {
      viewModel.isSetupModeActive = false
    }
    .permissionGateSheet(item: $viewModel.permissionGateType) {
      viewModel.handlePermissionSheetDismissed(in: permissionService)
    }
    .onChange(of: permissionService.notificationStatus) { _, status in
      if status == .authorized {
        viewModel.finalizePendingAction()
        viewModel.permissionGateType = nil
      }
    }
  }
  
  // MARK: - 1. HEADER (Alerts)
  enum NotificationCapabilityWarning: Equatable {
    enum SettingsDestination: Equatable {
      case appSettings
      case notificationSettings
    }

    case notificationsDenied
    case timeSensitiveDisabled
    case criticalAlertsDisabled
    case systemAlarmsDisabled

    var message: LocalizedStringKey {
      switch self {
      case .notificationsDenied:
        return "Notifications are disabled. Anchor alarms will not appear."
      case .timeSensitiveDisabled:
        return "Time Sensitive alerts are disabled. Focus modes may silence anchor alarms."
      case .criticalAlertsDisabled:
        return "Critical alerts are disabled. Anchor alarms will not bypass silent mode."
      case .systemAlarmsDisabled:
        return "System alarms are disabled. Anchor alarms will not bypass silent mode."
      }
    }

    var isDestructive: Bool {
      self == .notificationsDenied
    }

    var settingsDestination: SettingsDestination {
      switch self {
      case .notificationsDenied, .timeSensitiveDisabled, .criticalAlertsDisabled:
        return .notificationSettings
      case .systemAlarmsDisabled:
        // On iOS 26+, the AlarmKit "Alarms" toggle lives on the app's main Settings page, not inside Notifications.
        return .appSettings
      }
    }
  }

  private var notificationCapabilityWarning: NotificationCapabilityWarning? {
    Self.resolveNotificationCapabilityWarning(
      state: viewModel.state,
      notificationStatus: permissionService.notificationStatus,
      criticalAlertStatus: permissionService.criticalAlertStatus,
      timeSensitiveStatus: permissionService.timeSensitiveStatus,
      alarmStatus: permissionService.alarmStatus
    )
  }

  static func resolveNotificationCapabilityWarning(
    state: AnchorPresentationState,
    notificationStatus: PermissionStatus,
    criticalAlertStatus: NotificationAlertCapabilityStatus,
    timeSensitiveStatus: NotificationAlertCapabilityStatus,
    alarmStatus: AlarmAuthorizationStatus
  ) -> NotificationCapabilityWarning? {
    guard state != .setup else { return nil }
    if notificationStatus == .denied {
      return .notificationsDenied
    }
    // AlarmKit (iOS 26+) bypasses Silent Mode and Focus modes with a full-screen system alarm,
    // so suppress Critical Alert / Time Sensitive warnings when AlarmKit is authorized.
    guard notificationStatus == .authorized,
          criticalAlertStatus != .enabled,
          alarmStatus != .authorized else {
      return nil
    }
    // Only warn for user-actionable Settings states; `.notSupported` (e.g. unapproved Critical Alerts entitlement)
    // cannot be fixed in Settings and would otherwise create permanent alarm fatigue for all users.
    // On iOS 26+, enabling System Alarms (`AlarmKit`) bypasses both Silent Mode and Focus modes in one step,
    // so prioritize `.systemAlarmsDisabled` ahead of `.timeSensitiveDisabled`.
    if alarmStatus == .denied {
      return .systemAlarmsDisabled
    }
    if timeSensitiveStatus == .disabled {
      return .timeSensitiveDisabled
    }
    if criticalAlertStatus == .disabled {
      return .criticalAlertsDisabled
    }
    return nil
  }

  private var hasPrimaryHeaderAlert: Bool {
    if case .droppedPendingPosition = viewModel.state { return true }
    if isDragging && viewModel.triggerReasonDescription != nil { return true }
    if viewModel.isSignalUncertain { return true }
    if let initialAcc = viewModel.initialAccuracy?.converted(to: .meters).value, initialAcc > 15.0 { return true }
    if viewModel.isGPSAccuracyDegraded && viewModel.gpsAccuracy != nil { return true }
    if viewModel.anchorDropError != nil { return true }
    return false
  }

  private var hasHeaderAlerts: Bool {
    hasPrimaryHeaderAlert || notificationCapabilityWarning != nil
  }

  @ViewBuilder
  private var headerSection: some View {
    if hasHeaderAlerts {
      VStack(spacing: MarineTheme.Spacing.small) {
        if hasPrimaryHeaderAlert {
          primaryHeaderAlert
        }
        if let capabilityWarning = notificationCapabilityWarning {
          notificationCapabilityBanner(for: capabilityWarning)
        }
      }
    }
  }

  @ViewBuilder
  private var primaryHeaderAlert: some View {
    if case .droppedPendingPosition = viewModel.state {
      warningBanner {
        ProgressView()
          .tint(marineTheme.colors.warning)
        Text("Anchor dropped. Position will lock automatically on first GPS fix.")
          .multilineTextAlignment(.center)
      }
    } else if isDragging, let reasonDesc = viewModel.triggerReasonDescription {
      destructiveBanner {
        Image(systemName: "exclamationmark.triangle.fill")
        Text(reasonDesc)
          .multilineTextAlignment(.center)
      }
    } else if viewModel.isSignalUncertain {
      // Discreet pre-alarm hint: the silence alarm is still pending, so no siren and no destructive colors.
      warningBanner {
        ProgressView()
          .tint(marineTheme.colors.warning)
        Text("Waiting for GPS fix. Alarm will sound if the signal is not restored.")
          .multilineTextAlignment(.center)
      }
    } else if let initialAcc = viewModel.initialAccuracy, initialAcc.converted(to: .meters).value > 15.0 {
      warningBanner {
        Image(systemName: "info.circle.fill")
          .foregroundStyle(marineTheme.colors.warning)
        Text("Anchor dropped with degraded accuracy (±\(initialAcc.marineAnchorDistanceFormatted(locale: locale)))")
          .multilineTextAlignment(.center)
      }
    } else if viewModel.isGPSAccuracyDegraded, let accuracy = viewModel.gpsAccuracy {
      warningBanner {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(marineTheme.colors.warning)
        Text("GPS: \(accuracy.marineAnchorDistanceFormatted(locale: locale))")
      }
    } else if let error = viewModel.anchorDropError {
      destructiveBanner {
        Image(systemName: "exclamationmark.triangle.fill")
        Text(error)
          .multilineTextAlignment(.center)
      }
    }
  }

  /// High-contrast warning container: primary label text stays legible in direct sunlight and dark mode
  /// while the amber icon, soft amber wash, and subtle border communicate caution.
  @ViewBuilder
  private func warningBanner<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      content()
    }
    .marineFont(.caption)
    .bold()
    .foregroundStyle(marineTheme.colors.textPrimary)
    .padding(MarineTheme.Spacing.small)
    .frame(maxWidth: .infinity)
    .background(
      marineTheme.colors.warningBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
        .strokeBorder(marineTheme.colors.warningBorder, lineWidth: MarineTheme.Metrics.borderWidth)
    )
  }

  @ViewBuilder
  private func destructiveBanner<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    HStack(spacing: MarineTheme.Spacing.small) {
      content()
    }
    .marineFont(.subheadline)
    .bold()
    .foregroundStyle(marineTheme.colors.destructive)
    .padding(MarineTheme.Spacing.small)
    .frame(maxWidth: .infinity)
    .background(
      marineTheme.colors.destructiveBackground,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
  }

  @ViewBuilder
  private func notificationCapabilityBanner(for warning: NotificationCapabilityWarning) -> some View {
    let iconColor = warning.isDestructive ? marineTheme.colors.destructive : marineTheme.colors.warning
    let textColor = warning.isDestructive ? marineTheme.colors.destructive : marineTheme.colors.textPrimary
    let bgColor = warning.isDestructive ? marineTheme.colors.destructiveBackground : marineTheme.colors.warningBackground
    let borderColor = warning.isDestructive ? Color.clear : marineTheme.colors.warningBorder
    let buttonBackground = warning.isDestructive ? marineTheme.colors.destructive : marineTheme.colors.warning
    let buttonForeground = warning.isDestructive ? marineTheme.colors.onPrimary : marineTheme.colors.onWarning

    VStack(spacing: MarineTheme.Spacing.small) {
      HStack(spacing: MarineTheme.Spacing.small) {
        Image(systemName: "bell.slash.fill")
          .foregroundStyle(iconColor)
        Text(warning.message)
          .foregroundStyle(textColor)
          .multilineTextAlignment(.leading)
      }
      .marineFont(.caption)
      .bold()

      Button(action: {
        switch warning.settingsDestination {
        case .appSettings:
          permissionService.openSystemSettings()
        case .notificationSettings:
          permissionService.openNotificationSettings()
        }
      }) {
        Text("Open Settings")
          .marineFont(.caption)
          .bold()
          .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
          .background(buttonBackground)
          .foregroundStyle(buttonForeground)
          .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
      }
      .buttonStyle(MarineButtonStyle(.custom))
    }
    .padding(MarineTheme.Spacing.small)
    .frame(maxWidth: .infinity)
    .background(
      bgColor,
      in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
        .strokeBorder(borderColor, lineWidth: MarineTheme.Metrics.borderWidth)
    )
  }
  
  // MARK: - 2. BODY (Telemetry)
  @ViewBuilder
  private var bodySection: some View {
    VStack(spacing: MarineTheme.Spacing.large) {
      // Coordinates line
      HStack {
        Text("Anchor:")
          .font(.subheadline)
          .foregroundColor(marineTheme.colors.textSecondary)
        Spacer()
        if let coord = viewModel.anchorCoordinate {
          Text(coord.formatted(.marineCoordinate))
            .font(.system(.subheadline, design: .monospaced).bold())
            .foregroundColor(marineTheme.colors.textSecondary)
        } else {
          Text(verbatim: "---")
            .font(.system(.subheadline, design: .monospaced).bold())
            .foregroundColor(marineTheme.colors.textSecondary)
        }
      }
      
      // Distance vs Radius
      HStack(alignment: .top) {
        // Left: Distance
        VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
          Text("Distance")
            .font(.subheadline)
            .foregroundColor(marineTheme.colors.textSecondary)
          
          if let dist = viewModel.currentDistance {
            Text(dist.marineAnchorDistanceFormatted(locale: locale))
              .font(.system(.title, design: .default).monospacedDigit().bold())
              .foregroundColor(isDragging ? marineTheme.colors.destructive : marineTheme.colors.primary)
              .frame(height: marineTheme.minTouchTarget)
          } else {
            Text(verbatim: "---")
              .font(.system(.title, design: .default).monospacedDigit().bold())
              .foregroundColor(marineTheme.colors.primary)
              .frame(height: marineTheme.minTouchTarget)
          }
        }
        
        Spacer()
        
        // Right: Radius (Stepper inline)
        VStack(alignment: .trailing, spacing: MarineTheme.Spacing.small) {
          Text("Radius")
            .font(.subheadline)
            .foregroundColor(marineTheme.colors.textSecondary)
          
          HStack(spacing: MarineTheme.Spacing.small) {
            Button(action: { viewModel.decrementRadius(locale: locale) }) {
              Image(systemName: "minus")
                .font(.title3.bold())
                .frame(width: marineTheme.minTouchTarget, height: marineTheme.minTouchTarget)
                .background(marineTheme.colors.disabledBackground)
                .foregroundColor(marineTheme.colors.textSecondary)
                .cornerRadius(MarineTheme.Metrics.cornerRadius)
            }
            .buttonStyle(MarineButtonStyle(.custom))
            .opacity(isArmed ? 0.3 : 1.0)
            .disabled(isArmed)
            
            Text(viewModel.configuredRadius.marineAnchorDistanceFormatted(locale: locale))
              .font(.system(.title, design: .default).monospacedDigit().bold())
              .foregroundColor(marineTheme.colors.textSecondary)
              .frame(width: 90, alignment: .center)
              
            Button(action: { viewModel.incrementRadius(locale: locale) }) {
              Image(systemName: "plus")
                .font(.title3.bold())
                .frame(width: marineTheme.minTouchTarget, height: marineTheme.minTouchTarget)
                .background(marineTheme.colors.disabledBackground)
                .foregroundColor(marineTheme.colors.textSecondary)
                .cornerRadius(MarineTheme.Metrics.cornerRadius)
            }
            .buttonStyle(MarineButtonStyle(.custom))
            .opacity(isArmed ? 0.3 : 1.0)
            .disabled(isArmed)
          }
        }
      }
    }
  }
  
  // MARK: - 3. FOOTER (Actions)
  @ViewBuilder
  private var footerSection: some View {
    VStack(spacing: MarineTheme.Spacing.large) {
      switch viewModel.state {
      case .setup:
        Button(action: {
          Logger.anchor.info("User requested to drop anchor")
          // Center the map camera on the vessel while preserving current zoom level
          chartViewModel?.centerOnUserLocation()
          viewModel.startPreparingDropAnchor()
          panelManagerViewModel?.closePanel()
        }) {
          Label("Select Drop Point", systemImage: "water.waves.and.arrow.down")
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
            .background(marineTheme.colors.primary)
            .foregroundColor(marineTheme.colors.onPrimary)
            .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
        }
        .buttonStyle(MarineButtonStyle(.custom))
        
      case .droppedPendingPosition:
        Button(action: {
          Logger.anchor.info("User requested to arm alarm while position is pending")
          viewModel.requestArmAlarm(in: permissionService)
        }) {
          Label("Arm Alarm", systemImage: "bell.fill")
            .font(.title3.bold())
            .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
            .background(marineTheme.colors.primary)
            .foregroundColor(marineTheme.colors.onPrimary)
            .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
        }
        .buttonStyle(MarineButtonStyle(.custom))
        .disabled(viewModel.anchorCoordinate == nil)
        .opacity(viewModel.anchorCoordinate == nil ? 0.5 : 1.0)
        
        SlideActionButton(
          customTrackColor: marineTheme.colors.disabledBackground,
          customThumbColor: marineTheme.colors.textSecondary,
          customTextColor: marineTheme.colors.textSecondary,
          title: "SLIDE TO CANCEL",
          action: {
            Logger.anchor.info("User requested to cancel pending drop")
            viewModel.cancelDrop()
          }
        )

      case .dropped:
        Button(action: {
          Logger.anchor.info("User requested to arm alarm")
          viewModel.requestArmAlarm(in: permissionService)
        }) {
          Label("Arm Alarm", systemImage: "bell.fill")
            .font(.title3.bold())
            .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
            .background(marineTheme.colors.primary)
            .foregroundColor(marineTheme.colors.onPrimary)
            .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
        }
        .buttonStyle(MarineButtonStyle(.custom))
        
        adjustPositionButton
        
        // Neutrally styled `"SLIDE TO WEIGH ANCHOR"` distinguishes clearing a set anchor from `.droppedPendingPosition`
        // (`"SLIDE TO CANCEL"`) and from `.armed`'s destructive `"SLIDE TO DISARM"`.
        SlideActionButton(
          customTrackColor: marineTheme.colors.disabledBackground,
          customThumbColor: marineTheme.colors.textSecondary,
          customTextColor: marineTheme.colors.textSecondary,
          title: "SLIDE TO WEIGH ANCHOR",
          action: {
            Logger.anchor.info("User requested to weigh anchor")
            viewModel.weighAnchor()
          }
        )
        
      case .armed:
        adjustPositionButton
        
        SlideActionButton(isDragging: isDragging, title: "SLIDE TO DISARM", action: {
          Logger.anchor.info("User requested to disarm alarm")
          viewModel.disarmAlarm()
        })
      }
    }
  }
  
  @ViewBuilder
  private var adjustPositionButton: some View {
    Button(action: {
      Logger.anchor.info("User requested to adjust anchor position")
      chartViewModel?.trackingMode = .free
      if let coord = viewModel.anchorCoordinate {
        chartViewModel?.centerCamera(on: coord)
      } else if let vesselCoord = instrumentDampingService.state?.coordinate {
        chartViewModel?.centerCamera(on: vesselCoord)
      }
      viewModel.startAdjustingAnchor()
      panelManagerViewModel?.closePanel()
    }) {
      Label("Adjust Position", systemImage: "scope")
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: marineTheme.minTouchTarget)
        .background(marineTheme.colors.surfaceBackground)
        .foregroundColor(marineTheme.colors.primary)
        .overlay(
          RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius)
            .stroke(marineTheme.colors.primary, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous))
    }
    .buttonStyle(MarineButtonStyle(.custom))
  }
}

// MARK: - Slide Action Component
/// Intentional gesture-only slider without persistent triggered `@State`:
/// using `@GestureState` ensures cancelled drags inside the parent `Form` snap cleanly back to `0`
/// and prevents stale lockouts if an action ever keeps the view mounted or if state is reused structurally.
fileprivate struct SlideActionButton: View {
  @Environment(\.marineTheme) private var marineTheme

  var isDragging: Bool = false
  var customTrackColor: Color?
  var customThumbColor: Color?
  var customTextColor: Color?
  let title: LocalizedStringKey
  let action: () -> Void
  
  private let triggerThresholdRatio: CGFloat = 0.9

  @GestureState(
    resetTransaction: Transaction(animation: .spring(response: 0.3, dampingFraction: 0.7))
  )
  private var dragTranslation: CGFloat = 0.0

  private var trackColor: Color { customTrackColor ?? marineTheme.colors.destructiveBackground }
  private var thumbColor: Color { customThumbColor ?? marineTheme.colors.destructive }
  private var textColor: Color { customTextColor ?? marineTheme.colors.destructive }
  
  var body: some View {
    GeometryReader { geo in
      let thumbSize: CGFloat = marineTheme.minTouchTarget
      let maxOffset = max(0, geo.size.width - thumbSize)
      let currentOffset = min(max(dragTranslation, 0), maxOffset)
      let isReadyToTrigger = maxOffset > 0 && currentOffset >= maxOffset * triggerThresholdRatio
      
      ZStack(alignment: .leading) {
        // Track background
        Rectangle()
          .fill(trackColor)
          .cornerRadius(MarineTheme.Metrics.cornerRadius)
        
        // Instructional Text
        Text(title)
          .font(.title3.bold())
          .foregroundColor(textColor)
          .lineLimit(1)
          .minimumScaleFactor(0.7)
          .padding(.horizontal, thumbSize + MarineTheme.Spacing.small)
          .frame(maxWidth: .infinity)
          .opacity(maxOffset > 0 ? 1.0 - Double(currentOffset / maxOffset) : 1.0)
        
        // Draggable Thumb
        ZStack {
          Rectangle()
            .fill(thumbColor)
            .cornerRadius(MarineTheme.Metrics.cornerRadius)
            .frame(width: thumbSize, height: thumbSize)
          
          Image(systemName: "chevron.right.2")
            .font(.title2.bold())
            .foregroundColor(marineTheme.colors.onPrimary)
        }
        .contentShape(Rectangle())
        .offset(x: currentOffset)
        .gesture(
          // A small `minimumDistance` preserves smooth initial thumb tracking, while the fixed
          // `NamedCoordinateSpace` prevents translation jitter as `.offset(x:)` moves the thumb.
          DragGesture(minimumDistance: 10, coordinateSpace: NamedCoordinateSpace.named("SlideActionTrack"))
            .updating($dragTranslation) { value, state, _ in
              state = value.translation.width
            }
            .onEnded { value in
              let finalOffset = min(max(value.translation.width, 0), maxOffset)
              // Guard `maxOffset > 0` so zero-width layout passes can never trigger `action()`.
              if maxOffset > 0, finalOffset >= maxOffset * triggerThresholdRatio {
                action()
              }
            }
        )
      }
      .coordinateSpace(NamedCoordinateSpace.named("SlideActionTrack"))
      .sensoryFeedback(.impact(weight: .heavy), trigger: isReadyToTrigger) { _, isReady in
        isReady
      }
    }
    .frame(height: marineTheme.minTouchTarget)
    .phaseAnimator(isDragging ? [false, true] : [false]) { content, phase in
      content
        .scaleEffect(phase ? 1.02 : 1.0)
        .opacity(phase ? 0.8 : 1.0)
    } animation: { _ in
      .easeInOut(duration: 0.6)
    }
  }
}

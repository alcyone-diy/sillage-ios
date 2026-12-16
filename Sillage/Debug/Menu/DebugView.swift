//
//  DebugView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import SwiftUI
import OSLog
import UIKit

private struct AlertError: Identifiable {
  let id = UUID()
  let error: Error
}

struct DebugView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(InstrumentDampingService<ContinuousClock>.self) private var instrumentDampingService
  @Environment(AppEnvironment.self) private var appEnvironment
  @Environment(PermissionService.self) private var permissionService
  @Environment(GeoGarageSessionService.self) private var geoGarageSessionService
  @Environment(ChartCatalogService.self) private var chartCatalogService
  
  @State private var viewModel: DebugViewModel
  
  @State private var activeError: AlertError? = nil
  @State private var showClearCacheConfirmation: Bool = false
  @State private var showCorruptTokenConfirmation: Bool = false
  @State private var copiedLayerFeedback: String? = nil

  init(keychainManager: any KeychainManaging) {
    _viewModel = State(wrappedValue: DebugViewModel(keychainManager: keychainManager))
  }
  
  var body: some View {
    Form {
      Section {
        HStack {
          Text("Startup Time")
            .marineFont(.body)
          Spacer()
          Text(appEnvironment.bootDate.formatted(date: .abbreviated, time: .standard))
            .marineFont(.body)
            .foregroundColor(.secondary)
        }
        .marineListCell()
      } header: {
        Text("System Information").marineSectionHeader()
      }
      
      Section {
        HStack {
          Text("Position")
            .marineFont(.body)
          Spacer()
          Text(positionText)
            .marineFont(.body)
            .foregroundColor(positionColor)
        }
        .marineListCell()
        
        HStack {
          Text("Accuracy")
            .marineFont(.body)
          Spacer()
          Text("± \(horizontalAccuracyText)")
            .marineFont(.body)
            .foregroundColor(positionColor)
        }
        .marineListCell()
        
        HStack {
          Text("GPS State")
            .marineFont(.body)
          Spacer()
          Text(gpsStateText)
            .marineFont(.body)
            .foregroundColor(gpsStateColor)
        }
        .marineListCell()

        if case .ready(let container) = appEnvironment.state {
          Picker(
            selection: Binding(
              get: { container.preferencesService.gpsAccuracyMode },
              set: { viewModel.setGPSAccuracyMode($0, appEnvironment: appEnvironment) }
            ),
            label: Text("Desired Accuracy")
              .marineFont(.body)
          ) {
            ForEach(GPSAccuracyMode.allCases, id: \.self) { mode in
              Text(mode.displayName).tag(mode)
            }
          }
          .pickerStyle(.menu)
          .marineListCell()

          Toggle(
            isOn: Binding(
              get: { viewModel.getPausesLocationUpdatesAutomatically(in: appEnvironment) },
              set: { viewModel.setPausesLocationUpdatesAutomatically($0, appEnvironment: appEnvironment) }
            )
          ) {
            Text("Pause Updates Automatically")
              .marineFont(.body)
          }
          .marineListCell()
        }
      } header: {
        Text("GPS Information").marineSectionHeader()
      }
      
      Section {
        HStack {
          Text("COG")
            .marineFont(.body)
          Spacer()
          Text(cogText)
            .marineFont(.body)
        }
        .marineListCell()
        
        HStack {
          Text("COG State")
            .marineFont(.body)
          Spacer()
          Text(cogStateText)
            .marineFont(.body)
            .foregroundColor(cogStateColor)
        }
        .marineListCell()

        HStack {
          Text("SOG")
            .marineFont(.body)
          Spacer()
          Text(sogText)
            .marineFont(.body)
        }
        .marineListCell()

        if case .ready(let container) = appEnvironment.state {
          Picker(
            selection: Binding(
              get: { container.developerSettingsService.cogSogCalculationSource },
              set: { viewModel.setCOGSOGSource($0, appEnvironment: appEnvironment) }
            ),
            label: Text("COG / SOG Source")
              .marineFont(.body)
          ) {
            ForEach(COGSOGCalculationSource.allCases, id: \.self) { source in
              Text(source.displayName).tag(source)
            }
          }
          .pickerStyle(.menu)
          .marineListCell()

          if container.developerSettingsService.cogSogCalculationSource == .sillage {
            HStack {
              Text("Noise Multiplier")
                .marineFont(.body)
              Spacer()
              Text(String(format: "%.1f×", container.developerSettingsService.noiseMultiplier))
                .marineFont(.body)
                .foregroundColor(.secondary)
              Stepper(
                "",
                value: Binding(
                  get: { container.developerSettingsService.noiseMultiplier },
                  set: { viewModel.setNoiseMultiplier($0, appEnvironment: appEnvironment) }
                ),
                in: 0.1...5.0,
                step: 0.1
              )
              .labelsHidden()
            }
            .marineListCell()

            HStack {
              Text("Window Duration")
                .marineFont(.body)
              Spacer()
              Text(String(format: "%.1f s", container.developerSettingsService.velocityWindowDuration))
                .marineFont(.body)
                .foregroundColor(.secondary)
              Stepper(
                "",
                value: Binding(
                  get: { container.developerSettingsService.velocityWindowDuration },
                  set: { viewModel.setVelocityWindowDuration($0, appEnvironment: appEnvironment) }
                ),
                in: 1.0...10.0,
                step: 0.5
              )
              .labelsHidden()
            }
            .marineListCell()
          }

          HStack {
            Text("COG Damping")
              .marineFont(.body)
            Spacer()
            Text(
              container.developerSettingsService.cogDampingDuration <= 0
                ? "Off (Raw)"
                : String(format: "%.1f s", container.developerSettingsService.cogDampingDuration)
            )
            .marineFont(.body)
            .foregroundColor(.secondary)
            Stepper(
              "",
              value: Binding(
                get: { container.developerSettingsService.cogDampingDuration },
                set: { viewModel.setCOGDampingDuration($0, appEnvironment: appEnvironment) }
              ),
              in: 0.0...10.0,
              step: 0.5
            )
            .labelsHidden()
          }
          .marineListCell()
        }
      } header: {
        Text("Kinematics & Telemetry (COG / SOG)").marineSectionHeader()
      }
      
      Section {
        Button(role: .destructive) {
          showClearCacheConfirmation = true
        } label: {
          HStack {
            Text("Clear Map Cache")
              .marineFont(.body)
            Spacer()
            if appEnvironment.offlineMapManager.isClearingCache {
              ProgressView()
                .tint(.primary)
            } else {
              Image(systemName: "trash")
            }
          }
        }
        .disabled(appEnvironment.offlineMapManager.isClearingCache)
        .marineListCell()
        .confirmationDialog("Clear Map Cache", isPresented: $showClearCacheConfirmation, titleVisibility: .visible) {
          Button("Clear Cache", role: .destructive) {
            Task {
              do {
                try await appEnvironment.offlineMapManager.clearAmbientCache()
              } catch {
                activeError = AlertError(error: error)
              }
            }
          }
          Button("Cancel", role: .cancel) { }
        } message: {
          Text("This will delete all temporary data and force the network to reload.")
        }
      } header: {
        Text("Map Cache").marineSectionHeader()
      }
      
      Section {
        HStack {
          Text("Active Layer ID")
            .marineFont(.body)
          Spacer()
          Text(chartCatalogService.currentGeoGarageLayerID ?? "None")
            .marineFont(.caption)
            .monospaced()
            .foregroundColor(.secondary)
        }
        .marineListCell()

        if geoGarageSessionService.availableLayers.isEmpty {
          Text("No GeoGarage layers cached (sign in first)")
            .marineFont(.subheadline)
            .foregroundColor(.secondary)
            .marineListCell()
        } else {
          ForEach(geoGarageSessionService.availableLayers) { layer in
            Button {
              UIPasteboard.general.string = layer.layer
              copiedLayerFeedback = layer.layer
            } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text(layer.brandName)
                    .marineFont(.body)
                    .foregroundColor(.primary)
                  Text(layer.layer)
                    .marineFont(.caption)
                    .monospaced()
                    .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: copiedLayerFeedback == layer.layer ? "checkmark" : "doc.on.doc")
                  .foregroundColor(copiedLayerFeedback == layer.layer ? .green : .secondary)
              }
            }
            .buttonStyle(.plain)
            .marineListCell()
          }

          Button {
            let listing = geoGarageSessionService.availableLayers
              .map { "\($0.brandName): \($0.layer)" }
              .joined(separator: "\n")
            UIPasteboard.general.string = listing
            Logger.chart.info("GeoGarage layers copied:\n\(listing, privacy: .public)")
            copiedLayerFeedback = "__all__"
          } label: {
            HStack {
              Text(copiedLayerFeedback == "__all__" ? "Copied All Layer IDs" : "Copy All Layer IDs")
                .marineFont(.body)
              Spacer()
              Image(systemName: copiedLayerFeedback == "__all__" ? "checkmark" : "doc.on.doc")
            }
          }
          .marineListCell()
        }

        Button(role: .destructive) {
          showCorruptTokenConfirmation = true
        } label: {
          HStack {
            Text("Corrupt GeoGarage Token")
              .marineFont(.body)
            Spacer()
          }
        }
        .marineListCell()
        .confirmationDialog("Corrupt GeoGarage Token", isPresented: $showCorruptTokenConfirmation, titleVisibility: .visible) {
          Button("Corrupt Token", role: .destructive) {
            Task {
              await viewModel.invalidateGeoGarageToken()
            }
          }
          Button("Cancel", role: .cancel) { }
        } message: {
          Text("This will replace the active GeoGarage token with an invalid test token.")
        }
      } header: {
        Text("GeoGarage Testing").marineSectionHeader()
      }
      
      Section {
        Button {
          Task {
            if case .ready(let container) = appEnvironment.state {
              do {
                try await viewModel.scheduleDebugBarometerNotification(
                  permissionService: permissionService,
                  notificationService: container.notificationService
                )
              } catch {
                activeError = AlertError(error: error)
              }
            }
          }
        } label: {
          Text("Trigger Barometer Alarm (5s)")
            .marineFont(.body)
        }
        .marineListCell()
        
        Button {
          Task {
            if case .ready(let container) = appEnvironment.state {
              do {
                try await viewModel.scheduleDebugAnchorNotification(
                  permissionService: permissionService,
                  notificationService: container.notificationService,
                  anchorService: container.anchorService
                )

              } catch {
                activeError = AlertError(error: error)
              }
            }
          }
        } label: {
          Text("Trigger Anchor Dragging Alarm (5s)")
            .marineFont(.body)
        }
        .marineListCell()

        NavigationLink(value: PanelManagerViewModel.CommandDestination.alarmKitPoC) {
          HStack {
            Text("AlarmKit Hardware PoC (iOS 26+)")
              .marineFont(.body)
            Spacer()
            Image(systemName: "alarm.waves.left.and.right")
              .foregroundStyle(.secondary)
          }
        }
        .marineListCell()
      } header: {
        Text("Notification Testing").marineSectionHeader()
      }

      if case .ready = appEnvironment.state {
        Section {
          Button(role: .destructive) {
            viewModel.resetDeveloperSettings(appEnvironment: appEnvironment)
          } label: {
            HStack {
              Text("Reset Debug Settings to Defaults")
                .marineFont(.body)
              Spacer()
              Image(systemName: "arrow.counterclockwise")
            }
          }
          .marineListCell()
        } header: {
          Text("Developer Environment").marineSectionHeader()
        }
      }

    }
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .marineListBackground()
    .navigationTitle("Debug")
    .navigationBarTitleDisplayMode(.inline)
    .alert("Error",
           isPresented: Binding(
             get: { activeError != nil },
             set: { if !$0 { activeError = nil } }
           ),
           presenting: activeError) { alertError in
      if let notifError = alertError.error as? NotificationError, notifError == .permissionDenied {
        Button("Open Settings") {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          }
        }
        Button("Cancel", role: .cancel) { }
      } else {
        Button("OK", role: .cancel) { }
      }
    } message: { alertError in
      Text(alertError.error.localizedDescription)
    }
  }
}

// MARK: - Formatting Logic
extension DebugView {
  
  private var positionText: String {
    if let coordinate = instrumentDampingService.state?.coordinate {
      return coordinate.formatted(.marineCoordinate)
    }
    return "Unknown"
  }
  
  private var horizontalAccuracyText: String {
    guard let accuracy = instrumentDampingService.state?.horizontalAccuracy else {
      return "---"
    }
    return accuracy.converted(to: .meters).formatted(
      .measurement(
        width: .abbreviated,
        usage: .asProvided,
        numberFormatStyle: .number.precision(.fractionLength(0))
      )
    )
  }
  
  private var positionColor: Color {
    guard let gpsState = instrumentDampingService.state?.gpsState else { return .orange }
    switch gpsState {
    case .lost: return .red
    case .active: return .primary
    case .degraded: return .orange
    case .stale: return .orange
    }
  }
  
  private var gpsStateText: String {
    guard let gpsState = instrumentDampingService.state?.gpsState else { return "Waiting" }
    switch gpsState {
    case .active: return "Active"
    case .degraded: return "Degraded"
    case .lost: return "Lost"
    case .stale: return "Stale"
    }
  }
  
  private var gpsStateColor: Color {
    guard let gpsState = instrumentDampingService.state?.gpsState else { return .orange }
    switch gpsState {
    case .active: return .green
    case .degraded: return .orange
    case .lost: return .red
    case .stale: return .yellow
    }
  }
  
  private var cogText: String {
    if let cog = instrumentDampingService.state?.smoothedCOG {
      return cog.converted(to: .degrees).formatted(
        .measurement(
          width: .narrow,
          usage: .asProvided,
          numberFormatStyle: .number.precision(.fractionLength(1))
        )
      )
    }
    return "---"
  }
  
  private var cogStateText: String {
    guard let state = instrumentDampingService.state else { return "Waiting" }
    switch state.courseState {
    case .active: return state.smoothedCOG != nil ? "Valid" : "Invalid"
    case .stopped: return "Stopped"
    case .invalid: return "Invalid"
    }
  }
  
  private var cogStateColor: Color {
    guard let state = instrumentDampingService.state else { return .orange }
    switch state.courseState {
    case .active: return state.smoothedCOG != nil ? .green : .red
    case .stopped: return .orange
    case .invalid: return .red
    }
  }

  private var sogText: String {
    if let sog = instrumentDampingService.state?.smoothedSOG {
      return sog.converted(to: .knots).formatted(
        .measurement(
          width: .narrow,
          usage: .asProvided,
          numberFormatStyle: .number.precision(.fractionLength(1))
        )
      )
    }
    return "---"
  }
}

extension COGSOGCalculationSource {
  var displayName: String {
    switch self {
    case .sillage: return "Sillage (GPS Positions)"
    case .iOS: return "iOS (CoreLocation)"
    }
  }
}

extension GPSAccuracyMode {
  var displayName: String {
    switch self {
    case .bestForNavigation: return "Best for Navigation"
    case .best:              return "Best"
    case .tenMeters:         return "~10 m"
    case .hundredMeters:     return "~100 m"
    }
  }
}
#endif

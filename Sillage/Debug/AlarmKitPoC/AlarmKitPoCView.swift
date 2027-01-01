//
//  AlarmKitPoCView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import SwiftUI
import UIKit

/// `#if DEBUG` hardware test bench for Phase 2 Section 2.1 (`AlarmKit` PoC on iOS 26+).
struct AlarmKitPoCView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(AppEnvironment.self) private var appEnvironment

  @State private var viewModel: AlarmKitPoCViewModel
  @State private var copiedReportFeedback = false

  init() {
    _viewModel = State(wrappedValue: AlarmKitPoCViewModel())
  }

  var body: some View {
    Form {
      statusSection
      scenarioConfigurationSection
      executionSection
      anchorSyncSection
      soundBundleAuditSection
      diagnosticLogSection
    }
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .marineListBackground()
    .navigationTitle("AlarmKit PoC (2.1)")
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: viewModel.logs.last?.id) { _, _ in
      copiedReportFeedback = false
    }
    .onAppear {
      if case .ready(let container) = appEnvironment.state {
        viewModel.startObserving(container: container)
      }
    }
    .onDisappear {
      viewModel.stopObserving()
    }
  }

  // MARK: - 1. Status & Authorization

  @ViewBuilder
  private var statusSection: some View {
    Section {
      HStack {
        Text("AlarmKit SDK")
          .marineFont(.body)
        Spacer()
        Text(viewModel.isAlarmKitAvailable ? "Available (iOS 26+)" : "Unavailable (iOS < 26)")
          .marineFont(.body)
          .foregroundStyle(viewModel.isAlarmKitAvailable ? .green : .orange)
      }
      .marineListCell()

      HStack {
        Text("Authorization")
          .marineFont(.body)
        Spacer()
        Text(viewModel.authorizationStateLabel)
          .marineFont(.body)
          .foregroundStyle(authorizationColor)
      }
      .marineListCell()

      Button {
        viewModel.requestAuthorization()
      } label: {
        Text("Request AlarmKit Authorization")
          .marineFont(.body)
      }
      .disabled(!viewModel.isAlarmKitAvailable)
      .marineListCell()

      HStack {
        Text("Active Alarms")
          .marineFont(.body)
        Spacer()
        Text("\(viewModel.activeAlarms.count)")
          .marineFont(.body)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .marineListCell()

      ForEach(viewModel.activeAlarms) { alarm in
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(String(alarm.id.uuidString.prefix(8)))
              .marineFont(.caption)
              .monospaced()
            Text(alarm.scheduleLabel)
              .marineFont(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Text(alarm.stateLabel)
            .marineFont(.caption)
            .bold()
            .foregroundStyle(alarm.stateLabel == "alerting" ? .red : .orange)
        }
        .marineListCell()
      }

      Button(role: .destructive) {
        viewModel.cancelAllAlarms()
      } label: {
        Text("Stop / Cancel All Alarms")
          .marineFont(.body)
      }
      .disabled(!viewModel.isAlarmKitAvailable)
      .marineListCell()
    } header: {
      Text("AlarmKit Status").marineSectionHeader()
    }
  }

  // MARK: - 2. Scenario Configuration

  @ViewBuilder
  private var scenarioConfigurationSection: some View {
    @Bindable var viewModel = viewModel

    Section {
      Picker(selection: $viewModel.scheduleStrategy) {
        ForEach(AlarmKitPoCViewModel.ScheduleStrategy.allCases) { strategy in
          Text(strategy.displayName).tag(strategy)
        }
      } label: {
        Text("1. Schedule Mode")
          .marineFont(.body)
      }
      .pickerStyle(.menu)
      .marineListCell()

      Picker(selection: $viewModel.launchContext) {
        ForEach(AlarmKitPoCViewModel.LaunchContext.allCases) { context in
          Text(context.displayName).tag(context)
        }
      } label: {
        Text("1. Trigger Context")
          .marineFont(.body)
      }
      .pickerStyle(.menu)
      .marineListCell()

      if viewModel.launchContext != .immediateForeground {
        HStack {
          Text("Trigger Delay")
            .marineFont(.body)
          Spacer()
          Text("\(viewModel.delaySeconds) s")
            .marineFont(.body)
            .monospacedDigit()
            .foregroundStyle(.secondary)
          Stepper("", value: $viewModel.delaySeconds, in: 3...viewModel.maxDelaySeconds, step: 1)
            .labelsHidden()
        }
        .marineListCell()
      }

      Picker(selection: $viewModel.audioCoExecutionMode) {
        ForEach(AlarmKitPoCViewModel.AudioCoExecutionMode.allCases) { mode in
          Text(mode.displayName).tag(mode)
        }
      } label: {
        Text("2. Audio Co-Execution")
          .marineFont(.body)
      }
      .pickerStyle(.menu)
      .marineListCell()

      Picker(selection: $viewModel.stopSyncMode) {
        ForEach(AlarmKitPoCViewModel.StopSyncMode.allCases) { mode in
          Text(mode.displayName).tag(mode)
        }
      } label: {
        Text("3. Stop Intent")
          .marineFont(.body)
      }
      .pickerStyle(.menu)
      .marineListCell()

      Toggle(isOn: $viewModel.syncAlarmUpdatesToSilence) {
        Text("3. Sync alarmUpdates -> silenceAlarm()")
          .marineFont(.body)
      }
      .marineListCell()

      Picker(selection: $viewModel.soundOption) {
        ForEach(AlarmKitPoCViewModel.SoundOption.allCases) { option in
          Text(option.displayName).tag(option)
        }
      } label: {
        Text("4. Alert Sound")
          .marineFont(.body)
      }
      .pickerStyle(.menu)
      .marineListCell()
    } header: {
      Text("Hardware PoC Matrix (2.1)").marineSectionHeader()
    } footer: {
      Text("Test in Silent Mode + Sleep Focus and lock the iPhone directly from this screen (closing the Command Panel cancels armed triggers). Delayed BG Task is capped at 20 s (UIKit budget). Snooze and Repeat are always disabled.")
        .marineFont(.caption)
    }
  }

  // MARK: - 3. Execution

  @ViewBuilder
  private var executionSection: some View {
    Section {
      if case .ready(let container) = appEnvironment.state {
        Button {
          viewModel.runSelectedScenario(container: container)
        } label: {
          HStack {
            Text("Run PoC Scenario")
              .marineFont(.body)
              .bold()
            Spacer()
            Image(systemName: "alarm.waves.left.and.right.fill")
          }
        }
        .disabled(!viewModel.isAlarmKitAvailable)
        .marineListCell()
      }

      if let pending = viewModel.pendingTriggerDescription {
        HStack(spacing: MarineTheme.Spacing.small) {
          ProgressView()
          Text(pending)
            .marineFont(.caption)
            .foregroundStyle(.orange)
        }
        .marineListCell()

        Button(role: .destructive) {
          viewModel.cancelPendingTrigger()
        } label: {
          Text("Cancel Pending Trigger")
            .marineFont(.body)
        }
        .marineListCell()
      }

      if let error = viewModel.lastErrorMessage {
        Text(error)
          .marineFont(.caption)
          .foregroundStyle(.red)
          .marineListCell()
      }
    } header: {
      Text("Run Scenario").marineSectionHeader()
    }
  }

  // MARK: - 4. Anchor State & Quick Controls

  @ViewBuilder
  private var anchorSyncSection: some View {
    Section {
      HStack {
        Text("Anchor Status")
          .marineFont(.body)
        Spacer()
        Text("\(viewModel.anchorStatusLabel) (muted: \(viewModel.isAnchorMuted ? "yes" : "no"))")
          .marineFont(.caption)
          .monospaced()
          .foregroundStyle(viewModel.anchorStatusLabel.hasPrefix("alarm") ? .red : .secondary)
      }
      .marineListCell()

      HStack {
        Text("Trigger Reason")
          .marineFont(.body)
        Spacer()
        Text(viewModel.anchorTriggerReasonLabel)
          .marineFont(.caption)
          .monospaced()
          .foregroundStyle(.secondary)
      }
      .marineListCell()

      if case .ready(let container) = appEnvironment.state {
        Button {
          viewModel.simulateDragging(container: container)
        } label: {
          Text("Simulate Dragging + Start Siren")
            .marineFont(.body)
        }
        .marineListCell()

        Button {
          viewModel.silenceAnchor(container: container)
        } label: {
          Text("Call anchorService.silenceAlarm()")
            .marineFont(.body)
        }
        .marineListCell()

        Button(role: .destructive) {
          viewModel.disarmAnchor(container: container)
        } label: {
          Text("Disarm Anchor")
            .marineFont(.body)
        }
        .marineListCell()
      }
    } header: {
      Text("AnchorService Sync Check").marineSectionHeader()
    }
  }

  // MARK: - 5. Sound Bundle Audit

  @ViewBuilder
  private var soundBundleAuditSection: some View {
    Section {
      ForEach(viewModel.soundAuditEntries) { entry in
        VStack(alignment: .leading, spacing: 2) {
          HStack {
            Text(entry.label)
              .marineFont(.caption)
              .bold()
            Spacer()
            Text(entry.exists ? "FOUND" : "MISSING")
              .marineFont(.caption)
              .bold()
              .foregroundStyle(entry.exists ? .green : .orange)
          }
          Text(entry.resolvedPath)
            .marineFont(.caption)
            .monospaced()
            .foregroundStyle(.secondary)
        }
        .marineListCell()
      }

      Button {
        viewModel.copyEscalationWavToLibrarySounds()
      } label: {
        Text("Copy Escalation WAV to Library/Sounds")
          .marineFont(.body)
      }
      .marineListCell()

      Button(role: .destructive) {
        viewModel.removeEscalationWavFromLibrarySounds()
      } label: {
        Text("Remove Library/Sounds WAV")
          .marineFont(.body)
      }
      .marineListCell()

      Button {
        viewModel.refreshSoundAudit()
      } label: {
        Text("Re-run Bundle Sound Audit")
          .marineFont(.body)
      }
      .marineListCell()
    } header: {
      Text("Sound Placement Audit (Item 4)").marineSectionHeader()
    }
  }

  // MARK: - 6. Diagnostic Log

  @ViewBuilder
  private var diagnosticLogSection: some View {
    Section {
      Button {
        UIPasteboard.general.string = viewModel.formattedDiagnosticReport()
        copiedReportFeedback = true
      } label: {
        HStack {
          Text(copiedReportFeedback ? "Copied Diagnostic Report" : "Copy Diagnostic Report")
            .marineFont(.body)
          Spacer()
          Image(systemName: copiedReportFeedback ? "checkmark" : "doc.on.doc")
        }
      }
      .marineListCell()

      Button(role: .destructive) {
        viewModel.clearLogs()
        copiedReportFeedback = false
      } label: {
        Text("Clear Log")
          .marineFont(.body)
      }
      .marineListCell()

      if viewModel.logs.isEmpty {
        Text("No events recorded yet.")
          .marineFont(.caption)
          .foregroundStyle(.secondary)
          .marineListCell()
      } else {
        ForEach(viewModel.logs.reversed()) { entry in
          VStack(alignment: .leading, spacing: 2) {
            Text("[\(Self.timeFormatter.string(from: entry.timestamp))] [\(entry.category)]")
              .marineFont(.caption)
              .monospaced()
              .foregroundStyle(categoryColor(entry.category))
            Text(entry.message)
              .marineFont(.caption)
              .monospaced()
          }
          .marineListCell()
        }
      }
    } header: {
      Text("Live Diagnostics (\(viewModel.logs.count))").marineSectionHeader()
    }
  }

  // MARK: - Helpers

  private var authorizationColor: Color {
    switch viewModel.authorizationStateLabel {
    case "authorized": return .green
    case "denied": return .red
    default: return .orange
    }
  }

  private func categoryColor(_ category: String) -> Color {
    switch category {
    case "ERROR": return .red
    case "INTENT", "SYNC": return .green
    case "AUDIO", "GPS": return .orange
    default: return .secondary
    }
  }

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }()
}
#endif

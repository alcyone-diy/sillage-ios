//
//  ChecklistSessionView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Detail and interactive session view for a maritime checklist in execution (Glove Mode).
@MainActor
public struct ChecklistSessionView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.dismiss) private var dismiss
  @State private var viewModel: ChecklistSessionViewModel
  // The host pushes the editor: this view lives in two NavigationStacks with different path types, and a
  // NavigationLink whose value the current stack does not declare does nothing.
  private let onEditTemplate: @MainActor (UUID) -> Void

  /// Initializes the checklist session view with session parameters and dependencies.
  /// - Parameters:
  ///   - sessionId: Persistent identifier of the session.
  ///   - session: Optional in-memory session snapshot enabling zero-latency initial rendering.
  ///   - catalogService: The checklist catalog service providing parent template and category metadata.
  ///   - sessionService: The checklist session service handling data mutations and observation.
  ///   - locationProvider: Optional provider for auditing GPS coordinates upon step completion.
  ///   - onEditTemplate: Pushes the template editor onto the hosting navigation stack.
  public init(
    sessionId: UUID,
    session: ChecklistSession? = nil,
    catalogService: any ChecklistCatalogServiceProtocol,
    sessionService: any ChecklistSessionServiceProtocol,
    locationProvider: (@MainActor () -> NavigationFix?)? = nil,
    onEditTemplate: @escaping @MainActor (UUID) -> Void
  ) {
    self.onEditTemplate = onEditTemplate
    _viewModel = State(wrappedValue: ChecklistSessionViewModel(
      sessionId: sessionId,
      session: session,
      catalogService: catalogService,
      sessionService: sessionService,
      locationProvider: locationProvider
    ))
  }

  /// Initializes the checklist session view with a navigation payload.
  public init(
    payload: ChecklistSessionPayload,
    catalogService: any ChecklistCatalogServiceProtocol,
    sessionService: any ChecklistSessionServiceProtocol,
    locationProvider: (@MainActor () -> NavigationFix?)? = nil,
    onEditTemplate: @escaping @MainActor (UUID) -> Void
  ) {
    self.init(
      sessionId: payload.id,
      session: payload.snapshot,
      catalogService: catalogService,
      sessionService: sessionService,
      locationProvider: locationProvider,
      onEditTemplate: onEditTemplate
    )
  }

  /// Initializes the checklist session view with an existing ViewModel.
  /// - Parameter viewModel: The observable view model managing session execution.
  public init(viewModel: ChecklistSessionViewModel, onEditTemplate: @escaping @MainActor (UUID) -> Void) {
    self.onEditTemplate = onEditTemplate
    _viewModel = State(wrappedValue: viewModel)
  }

  private var screenActions: [MarineScreenAction] {
    guard !viewModel.isCompleted, let templateId = viewModel.session?.templateId ?? viewModel.template?.id else { return [] }
    return [
      MarineScreenAction(
        role: .primary,
        title: "Edit",
        icon: .edit,
        accessibilityTitle: "Edit Checklist",
        showsTitleInToolbar: true,
        tint: marineTheme.colors.accent
      ) {
        onEditTemplate(templateId)
      }
    ]
  }

  public var body: some View {
    List {
      if viewModel.isLoading && viewModel.session == nil {
        loadingSection
      } else {
        headerSection
        itemsSection
      }
    }
    .listStyle(.insetGrouped)
    .marineListBackground()
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .navigationTitle(viewModel.title.isEmpty ? String(localized: "Checklist") : viewModel.title)
    .navigationBarTitleDisplayMode(.inline)
    // Glove Mode: "Edit" goes to the end of the list (see `actionsFooter`), not to a pinned bottom bar, where a wet
    // thumb would open the editor in the middle of a checklist.
    .marineScreenActions(marineTheme.isGloveMode ? [] : screenActions)
    .task {
      await viewModel.load()
    }
    .task {
      await viewModel.observe()
    }
    .alert(
      viewModel.isCompleted ? Text("Delete Log Entry?") : Text("Reset Progress?"),
      isPresented: $viewModel.showResetConfirmation
    ) {
      Button(role: .destructive) {
        Task {
          await viewModel.delete()
        }
      } label: {
        Text(viewModel.isCompleted ? "Delete" : "Reset")
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text(viewModel.isCompleted ? "This will permanently delete this log entry." : "This will clear your current progress.")
    }
    .alert(
      "Error",
      isPresented: Binding(
        get: { viewModel.errorMessage != nil && !viewModel.isSessionDeleted },
        set: { if !$0 { viewModel.errorMessage = nil } }
      ),
      presenting: viewModel.errorMessage
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { message in
      Text(message)
    }
    .onChange(of: viewModel.isSessionDeleted) { _, isDeleted in
      if isDeleted {
        dismiss()
      }
    }
    .onAppear {
      if viewModel.isSessionDeleted {
        dismiss()
      }
    }
    .sensoryFeedback(.success, trigger: viewModel.isCompleted) { _, isCompleted in
      isCompleted
    }
  }

  // MARK: - Sections

  @ViewBuilder
  private var loadingSection: some View {
    Section {
      HStack {
        Spacer()
        ProgressView()
          .tint(marineTheme.colors.accent)
        Spacer()
      }
      .marineListCell()
    }
  }

  @ViewBuilder
  private var headerSection: some View {
    Section {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
        if let categoryItem = viewModel.categoryItem {
          HStack(spacing: MarineTheme.Spacing.small) {
            Image(systemName: categoryItem.displaySystemImage)
            Text(categoryItem.name)
          }
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.accent)
        } else if let categoryId = viewModel.categoryId {
          HStack(spacing: MarineTheme.Spacing.small) {
            Image(systemName: "checklist")
            Text(categoryId.capitalized)
          }
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.accent)
        }

        if let description = viewModel.description {
          Text(description)
            .marineFont(.body)
            .foregroundStyle(marineTheme.colors.textSecondary)
        }

        VStack(spacing: MarineTheme.Spacing.small) {
          HStack {
            Text("\(viewModel.completedCount) of \(viewModel.totalCount) checked")
              .marineFont(.subheadline)
              .fontWeight(.medium)
              .monospacedDigit()
              .foregroundStyle(marineTheme.colors.textPrimary)

            Spacer()

            if viewModel.isCompleted {
              Label("Completed", systemImage: "checkmark.circle.fill")
                .marineFont(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(marineTheme.colors.accent)
            } else {
              let roundedPercentage = Int((viewModel.progressRatio * 100.0).rounded())
              Text("\(roundedPercentage)%")
                .marineFont(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(marineTheme.colors.textSecondary)
            }
          }

          ProgressView(value: viewModel.progressRatio)
            .tint(viewModel.isCompleted ? .green : marineTheme.colors.accent)
        }
        .padding(.top, MarineTheme.Spacing.small)
      }
      .padding(.vertical, 4)
      .marineListCell()
    }
  }

  @ViewBuilder
  private var itemsSection: some View {
    Section {
      if viewModel.items.isEmpty {
        Text("No steps in this checklist.")
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .marineListCell()
      } else {
        ForEach(viewModel.items, id: \.stableId) { item in
          let isCurrent = (item.stableId == viewModel.currentItemId)
          ChecklistSessionItemRowView(
            item: item,
            isCurrentItem: isCurrent,
            isCompletedSession: viewModel.isCompleted,
            isPerformingAction: viewModel.isPerformingAction,
            onToggle: {
              Task {
                await viewModel.toggleItem(item)
              }
            }
          )
          .marineListCell()
        }
      }
    } header: {
      Text("Steps")
        .marineSectionHeader()
    } footer: {
      actionsFooter
    }
  }

  @ViewBuilder
  private var actionsFooter: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      if !viewModel.isCompleted {
        Button {
          Task {
            await viewModel.complete()
          }
        } label: {
          HStack(spacing: MarineTheme.Spacing.small) {
            Image(systemName: "checkmark.circle")
            Text("Complete Checklist")
          }
        }
        .buttonStyle(MarineButtonStyle(.primary))
        .disabled(!viewModel.canComplete || viewModel.isPerformingAction)

        if viewModel.canReset {
          Button(role: .destructive) {
            viewModel.showResetConfirmation = true
          } label: {
            HStack(spacing: MarineTheme.Spacing.small) {
              Image(systemName: "arrow.counterclockwise")
              Text("Reset Progress")
            }
          }
          .buttonStyle(MarineButtonStyle(.destructive))
          .disabled(viewModel.isPerformingAction)
        }
      } else {
        if viewModel.canReset {
          Button(role: .destructive) {
            viewModel.showResetConfirmation = true
          } label: {
            HStack(spacing: MarineTheme.Spacing.small) {
              Image(systemName: MarineIcon.delete.rawValue)
              Text("Delete Log Entry")
            }
          }
          .buttonStyle(MarineButtonStyle(.destructive))
          .disabled(viewModel.isPerformingAction)
        }
      }

      if marineTheme.isGloveMode, let edit = screenActions.first {
        Button(action: edit.perform) {
          HStack(spacing: MarineTheme.Spacing.small) {
            Image(marineIcon: edit.icon)
            Text(edit.title)
          }
        }
        .buttonStyle(MarineButtonStyle(.secondary))
        .accessibilityLabel(Text(edit.accessibilityTitle ?? edit.title))
      }
    }
    .textCase(nil)
    .padding(.top, MarineTheme.Spacing.medium)
  }
}

/// Interactive item row in a checklist session adhering strictly to Glove Mode.
@MainActor
private struct ChecklistSessionItemRowView: View {
  @Environment(\.marineTheme) private var marineTheme
  let item: ChecklistSessionItem
  let isCurrentItem: Bool
  let isCompletedSession: Bool
  let isPerformingAction: Bool
  let onToggle: @MainActor () -> Void

  var body: some View {
    Button {
      onToggle()
    } label: {
      HStack(spacing: MarineTheme.Spacing.medium) {
        Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
          .font(.title2)
          .contentTransition(.symbolEffect(.replace))
          .foregroundStyle(
            item.isChecked
              ? marineTheme.colors.accent
              : (isCurrentItem ? marineTheme.colors.accent : marineTheme.colors.textSecondary)
          )

        VStack(alignment: .leading, spacing: 4) {
          Text(item.title)
            .marineFont(isCurrentItem ? .headline : .body)
            .fontWeight(isCurrentItem ? .bold : .regular)
            .foregroundStyle(item.isChecked ? marineTheme.colors.textSecondary : marineTheme.colors.textPrimary)
            .strikethrough(item.isChecked, color: marineTheme.colors.textSecondary)

          if let detail = item.detail, !detail.isEmpty {
            Text(detail)
              .marineFont(.caption)
              .foregroundStyle(marineTheme.colors.textSecondary)
          }
        }

        Spacer()

        ZStack(alignment: .trailing) {
          Text(verbatim: "00:00")
            .marineFont(.caption)
            .hidden()
            .accessibilityHidden(true)

          if let checkedAt = item.checkedAt, item.isChecked {
            Text(checkedAt.formatted(date: .omitted, time: .shortened))
              .marineFont(.caption)
              .foregroundStyle(marineTheme.colors.textSecondary.opacity(0.7))
          }
        }
      }
      .frame(minHeight: marineTheme.minTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isPerformingAction || isCompletedSession)
    .sensoryFeedback(trigger: item.isChecked) { _, isChecked in
      guard !isCompletedSession else { return nil }
      return isChecked ? .impact(weight: .medium) : .impact(weight: .light)
    }
    .accessibilityLabel(Text(verbatim: item.title))
    .accessibilityValue(item.isChecked ? Text("Checked") : Text("Unchecked"))
  }
}

//
//  ChecklistTemplateDetailView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-10-01.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import OSLog

/// A unified view for inspecting, executing, composing, and modifying a maritime checklist template.
@MainActor
public struct ChecklistTemplateDetailView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.marineTheme) private var marineTheme

  private enum FieldFocus: Hashable {
    case title
    case item(UUID)
  }

  let templateId: UUID?
  private let startEditable: Bool
  @State private var viewModel: ChecklistTemplateDetailViewModel
  @State private var editMode: EditMode = .inactive
  @State private var showDeleteConfirmation: Bool = false
  @FocusState private var focusedField: FieldFocus?
  public var onTemplateSaved: (@MainActor (ChecklistTemplate) -> Void)?
  // The host opens the session: this view lives in two NavigationStacks (command panel and checklist
  // overlay), and pushing onto the command panel from the overlay showed nothing.
  private let onOpenSession: @MainActor (ChecklistSessionPayload) -> Void

  public init(
    templateId: UUID? = nil,
    template: ChecklistTemplate? = nil,
    catalogService: any ChecklistCatalogServiceProtocol,
    sessionService: any ChecklistSessionServiceProtocol,
    startEditable: Bool = false,
    initialCategoryId: String? = nil,
    onTemplateSaved: (@MainActor (ChecklistTemplate) -> Void)? = nil,
    onOpenSession: @escaping @MainActor (ChecklistSessionPayload) -> Void
  ) {
    self.templateId = templateId ?? template?.id
    self.startEditable = startEditable
    self.onTemplateSaved = onTemplateSaved
    self.onOpenSession = onOpenSession
    _viewModel = State(wrappedValue: ChecklistTemplateDetailViewModel(
      templateId: templateId,
      template: template,
      catalogService: catalogService,
      sessionService: sessionService,
      startEditable: startEditable,
      initialCategoryId: initialCategoryId
    ))
  }

  public init(
    payload: ChecklistTemplateDetailPayload,
    catalogService: any ChecklistCatalogServiceProtocol,
    sessionService: any ChecklistSessionServiceProtocol,
    initialCategoryId: String? = nil,
    onTemplateSaved: (@MainActor (ChecklistTemplate) -> Void)? = nil,
    onOpenSession: @escaping @MainActor (ChecklistSessionPayload) -> Void
  ) {
    self.init(
      templateId: payload.templateId,
      template: payload.template,
      catalogService: catalogService,
      sessionService: sessionService,
      startEditable: payload.startEditable,
      initialCategoryId: initialCategoryId,
      onTemplateSaved: onTemplateSaved,
      onOpenSession: onOpenSession
    )
  }

  public init(
    viewModel: ChecklistTemplateDetailViewModel,
    templateId: UUID? = nil,
    startEditable: Bool = false,
    onTemplateSaved: (@MainActor (ChecklistTemplate) -> Void)? = nil,
    onOpenSession: @escaping @MainActor (ChecklistSessionPayload) -> Void
  ) {
    self.templateId = templateId ?? viewModel.template?.id
    self.startEditable = startEditable
    self.onTemplateSaved = onTemplateSaved
    self.onOpenSession = onOpenSession
    _viewModel = State(wrappedValue: viewModel)
  }

  public var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        Form {
          if viewModel.isLoading && viewModel.template == nil {
            loadingSection
          } else if !viewModel.isNew && viewModel.template == nil {
            unavailableSection
          } else if viewModel.isEditable {
            generalEditSection
            stepsEditSection(proxy: proxy)
          } else {
            generalConsultationSection
            stepsConsultationSection
          }
        }
        .marineListBackground()
        .environment(\.editMode, $editMode)
        .onChange(of: viewModel.items.count) { _, newCount in
          if newCount <= 1 && editMode == .active {
            editMode = .inactive
          }
        }
      }

      if !viewModel.isEditable && viewModel.template != nil {
        bottomActionBar
      }
    }
    .interactiveDismissDisabled(viewModel.isSaving)
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .navigationTitle(
      viewModel.isEditable
        ? (viewModel.isNew ? String(localized: "New Checklist") : String(localized: "Edit Checklist"))
        : (viewModel.title.isEmpty ? String(localized: "Checklist") : viewModel.title)
    )
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(viewModel.isEditable)
    .toolbar {
      if viewModel.isEditable {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            if viewModel.isNew || startEditable {
              dismiss()
            } else {
              withAnimation {
                editMode = .inactive
                viewModel.revert()
              }
            }
          } label: {
            Image(marineIcon: .close)
              .foregroundStyle(marineTheme.colors.textSecondary)
              .padding(8)
              .contentShape(Rectangle())
          }
          .disabled(viewModel.isSaving)
          .accessibilityLabel(String(localized: "Cancel"))
        }

        ToolbarItem(placement: .confirmationAction) {
          Button {
            guard viewModel.isValid else {
              viewModel.alertTitle = String(localized: "Incomplete Checklist")
              viewModel.errorMessage = viewModel.validationErrorMessage
              return
            }

            Task {
              let wasNew = viewModel.isNew
              if let saved = await viewModel.save() {
                onTemplateSaved?(saved)
                editMode = .inactive
                if wasNew || startEditable {
                  dismiss()
                }
              }
            }
          } label: {
            Image(marineIcon: .save)
              .padding(8)
              .contentShape(Rectangle())
          }
          .disabled(
            viewModel.isSaving
              || (!viewModel.isNew && viewModel.template == nil)
              || viewModel.categoryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
          .accessibilityLabel(String(localized: "Save"))
        }
      } else {
        if viewModel.template != nil {
          ToolbarItem(placement: .primaryAction) {
            Button {
              withAnimation {
                viewModel.isEditable = true
              }
            } label: {
              Text("Edit")
                .marineFont(.body)
                .foregroundStyle(marineTheme.colors.accent)
            }
            .accessibilityLabel(String(localized: "Edit Checklist"))
          }
        }
      }
    }
    .task(id: templateId) {
      await viewModel.startObserving()
    }
    .alert(
      "Delete Checklist?",
      isPresented: $showDeleteConfirmation
    ) {
      Button("Delete", role: .destructive) {
        Task {
          if await viewModel.deleteTemplate() {
            dismiss()
          }
        }
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("Are you sure you want to permanently delete this custom checklist?")
    }
    .alert(
      viewModel.alertTitle,
      isPresented: Binding(
        get: { viewModel.errorMessage != nil },
        set: { if !$0 { viewModel.errorMessage = nil } }
      ),
      presenting: viewModel.errorMessage
    ) { _ in
      Button("OK", role: .cancel) { }
    } message: { message in
      Text(message)
    }
  }

  // MARK: - Sections (Consultation Mode)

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
  private var unavailableSection: some View {
    Section {
      VStack(spacing: MarineTheme.Spacing.medium) {
        Image(marineIcon: .warningFill)
          .font(.title2)
          .foregroundStyle(marineTheme.colors.warning)

        Text(viewModel.errorMessage ?? String(localized: "Checklist not found"))
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, MarineTheme.Spacing.medium)
      .marineListCell()
    }
  }

  @ViewBuilder
  private var generalConsultationSection: some View {
    Section {
      HStack {
        Text("Category")
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textPrimary)
        Spacer()
        HStack(spacing: MarineTheme.Spacing.small) {
          if let categoryItem = viewModel.selectedCategoryItem {
            Image(systemName: categoryItem.displaySystemImage)
              .foregroundStyle(marineTheme.colors.accent)
            Text(categoryItem.name)
              .marineFont(.body)
              .foregroundStyle(marineTheme.colors.textSecondary)
          } else {
            Image(systemName: "checklist")
              .foregroundStyle(marineTheme.colors.accent)
            Text(viewModel.categoryId.capitalized)
              .marineFont(.body)
              .foregroundStyle(marineTheme.colors.textSecondary)
          }
        }
      }
      .marineListCell()

      if let description = viewModel.description {
        VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
          Text("Description")
            .marineFont(.caption)
            .foregroundStyle(marineTheme.colors.textSecondary)
          Text(description)
            .marineFont(.body)
            .foregroundStyle(marineTheme.colors.textPrimary)
        }
        .marineListCell()
      }
    } header: {
      Text("Information")
        .marineSectionHeader()
    } footer: {
      Text(viewModel.usageStatusDescription)
        .marineFont(.body)
        .foregroundStyle(marineTheme.colors.textSecondary)
    }
  }

  @ViewBuilder
  private var stepsConsultationSection: some View {
    Section {
      if viewModel.items.isEmpty {
        Text("No steps added yet")
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .marineListCell()
      } else {
        ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
          ChecklistTemplateStepRow(
            index: index,
            title: item.title,
            detail: item.detail.isEmpty ? nil : item.detail
          )
        }
      }
    } header: {
      Text("Steps").marineSectionHeader()
    }
  }

  @ViewBuilder
  private var bottomActionBar: some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      Button {
        Task {
          if let sessionId = await viewModel.startOrResumeSession() {
            onOpenSession(ChecklistSessionPayload(id: sessionId, snapshot: viewModel.activeSession))
          }
        }
      } label: {
        HStack(spacing: MarineTheme.Spacing.small) {
          Image(systemName: viewModel.hasActiveSession ? "play.circle.fill" : "play.fill")
          Text(viewModel.hasActiveSession ? "Continue Checklist" : "Start Checklist")
        }
      }
      .buttonStyle(MarineButtonStyle(.primary))
    }
    .padding(MarineTheme.Spacing.medium)
    .background(marineTheme.colors.surfaceBackground)
  }

  // MARK: - Sections (Edit Mode)

  @ViewBuilder
  private var generalEditSection: some View {
    Section {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
        Text("Title")
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.textSecondary)
        TextField("Checklist Title", text: $viewModel.title)
          .marineFont(.body)
          .focused($focusedField, equals: .title)
          .task {
            if viewModel.isNew {
              do {
                try await Task.sleep(for: .milliseconds(150))
                if focusedField == nil {
                  focusedField = .title
                }
              } catch {
                // Task was cancelled (e.g. view dismissed before timeout)
              }
            }
          }
      }
      .marineListCell()

      if viewModel.availableCategories.isEmpty && viewModel.categoryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
          Text("Category")
            .marineFont(.caption)
            .foregroundStyle(marineTheme.colors.textSecondary)
          Text("No categories available. Please create a category first.")
            .marineFont(.body)
            .foregroundStyle(marineTheme.colors.warning)
        }
        .marineListCell()
      } else {
        Picker("Category", selection: $viewModel.categoryId) {
          if viewModel.availableCategories.isEmpty {
            Text(viewModel.categoryId.capitalized)
              .tag(viewModel.categoryId)
          } else {
            ForEach(viewModel.availableCategories) { cat in
              Label(cat.name, systemImage: cat.displaySystemImage)
                .tag(cat.id)
            }
          }
        }
        .pickerStyle(.menu)
        .marineFont(.body)
        .marineListCell()
      }

      VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
        Text("Description")
          .marineFont(.caption)
          .foregroundStyle(marineTheme.colors.textSecondary)
        MarineExpandingTextEditor(
          placeholder: "Checklist Description (Optional)",
          text: $viewModel.descriptionText
        )
      }
      .marineListCell()
    } header: {
      Text("Information").marineSectionHeader()
    }
  }

  @ViewBuilder
  private func stepsEditSection(proxy: ScrollViewProxy) -> some View {
    Section {
      if viewModel.items.isEmpty {
        Text("No steps added yet")
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .marineListCell()
      } else {
        ForEach($viewModel.items) { $item in
          let item = $item.wrappedValue
          let displayIndex = viewModel.items.firstIndex(where: { $0.id == item.id }) ?? 0

          VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
            HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
              Text("\(displayIndex + 1).")
                .marineFont(.subheadline)
                .foregroundStyle(marineTheme.colors.textSecondary)
                .frame(minWidth: 22, alignment: .leading)

              TextField("Step title", text: $item.title)
                .marineFont(.body)
                .focused($focusedField, equals: .item(item.id))
            }

            TextField("Detail / instructions (Optional)", text: $item.detail)
              .marineFont(.subheadline)
              .foregroundStyle(marineTheme.colors.textSecondary)
              .padding(.leading, 30)
          }
          .padding(.vertical, 6)
          .marineListCell()
          .id(item.id)
        }
        .onDelete(perform: viewModel.removeItems)
        .onMove(perform: viewModel.moveItems)
      }

      Button {
        let newItem = withAnimation {
          viewModel.addItem()
        }
        Task {
          withAnimation {
            proxy.scrollTo(newItem.id, anchor: .bottom)
          }
          try? await Task.sleep(for: .milliseconds(150))
          focusedField = .item(newItem.id)
        }
      } label: {
        HStack(spacing: MarineTheme.Spacing.small) {
          Image(marineIcon: .add)
          Text("Add Step")
        }
        .foregroundStyle(marineTheme.colors.accent)
        .marineFont(.body)
      }
      .marineListCell()
    } header: {
      HStack {
        Text("Steps")
          .marineSectionHeader()
        Spacer()
        if viewModel.items.count > 1 {
          Button {
            withAnimation {
              editMode = editMode == .active ? .inactive : .active
            }
          } label: {
            HStack(spacing: 4) {
              Image(systemName: editMode == .active ? "checkmark" : "arrow.up.arrow.down")
              Text(editMode == .active ? "Done" : "Reorder")
                .textCase(nil)
            }
            .foregroundStyle(marineTheme.colors.accent)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(
              Capsule()
                .fill(marineTheme.colors.secondaryActionBackground)
            )
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(editMode == .active ? "Done" : "Reorder"))
        }
      }
    } footer: {
      VStack(alignment: .leading, spacing: MarineTheme.Spacing.medium) {
        if editMode == .active {
          Text("Drag handles to change step order.")
            .marineFont(.caption)
            .foregroundStyle(marineTheme.colors.textSecondary)
        } else if viewModel.items.count > 1 {
          Text("Swipe to delete. Tap Reorder to change step order.")
            .marineFont(.caption)
            .foregroundStyle(marineTheme.colors.textSecondary)
        } else {
          Text("Swipe to delete.")
            .marineFont(.caption)
            .foregroundStyle(marineTheme.colors.textSecondary)
        }

        if !viewModel.isNew {
          Button(action: {
            showDeleteConfirmation = true
          }) {
            HStack {
              Image(marineIcon: .delete)
              Text("Delete Checklist")
            }
          }
          .buttonStyle(MarineButtonStyle(.destructive))
          .disabled(!viewModel.canDelete)
          .textCase(nil)
          .padding(.top, MarineTheme.Spacing.medium)
        }
      }
    }
  }
}

/// A step row in a checklist template.
@MainActor
struct ChecklistTemplateStepRow: View {
  @Environment(\.marineTheme) private var marineTheme

  let index: Int
  let title: String
  let detail: String?

  var body: some View {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.small) {
      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        Text("\(index + 1).")
          .marineFont(.subheadline)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .frame(minWidth: 22, alignment: .leading)

        Text(title)
          .marineFont(.body)
          .foregroundStyle(marineTheme.colors.textPrimary)

        Spacer()
      }

      if let detail, !detail.isEmpty {
        Text(detail)
          .marineFont(.subheadline)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .padding(.leading, 30)
      }
    }
    .padding(.vertical, 6)
    .marineListCell()
  }
}

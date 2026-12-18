//
//  ChecklistTemplateListViewModel.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Observation
import OSLog

/// A view model managing the presentation of available checklist templates.
@MainActor
@Observable
public final class ChecklistTemplateListViewModel {
  private let catalogService: any ChecklistCatalogServiceProtocol
  private let sessionService: any ChecklistSessionServiceProtocol

  public private(set) var templates: [ChecklistTemplate] = []
  public private(set) var categories: [ChecklistCategoryItem] = []
  public private(set) var activeSessions: [ChecklistSession] = []
  public private(set) var latestCompletionDates: [UUID: Date] = [:]
  public private(set) var isLoading: Bool = false
  public var errorMessage: String?

  /// Templates grouped dynamically by checklist category items in defined sort order.
  /// Cached and rebuilt only when `templates` or `categories` change.
  public private(set) var groupedByCategoryItem: [(category: ChecklistCategoryItem, templates: [ChecklistTemplate])] = []

  /// O(1) lookup table mapping template ID to its first in-progress session.
  private var activeSessionsByTemplateId: [UUID: ChecklistSession] = [:]

  public init(
    catalogService: any ChecklistCatalogServiceProtocol,
    sessionService: any ChecklistSessionServiceProtocol
  ) {
    self.catalogService = catalogService
    self.sessionService = sessionService
  }

  /// Loads available checklist templates and categories from the database.
  public func loadTemplates() async {
    isLoading = true
    defer { isLoading = false }
    errorMessage = nil

    do {
      async let fetchedTemplates = catalogService.fetchTemplates()
      async let fetchedCategories = catalogService.fetchCategories()
      let (templatesList, categoriesList) = try await (fetchedTemplates, fetchedCategories)
      templates = templatesList.sorted(by: ChecklistTemplate.standardComparator)
      categories = categoriesList
      rebuildGroupedByCategoryItem()
    } catch {
      Logger.checklist.error("Failed to load checklist templates: \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
    }
  }

  /// Loads available categories from the database.
  public func loadCategories() async {
    do {
      categories = try await catalogService.fetchCategories()
      rebuildGroupedByCategoryItem()
    } catch {
      Logger.checklist.error("Failed to load checklist categories: \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
    }
  }

  private func rebuildGroupedByCategoryItem() {
    let grouped = Dictionary(grouping: templates, by: \.categoryId)
    var result: [(category: ChecklistCategoryItem, templates: [ChecklistTemplate])] = []
    var processedCategoryIds = Set<String>()

    for cat in categories {
      processedCategoryIds.insert(cat.id)
      if let list = grouped[cat.id], !list.isEmpty {
        result.append((category: cat, templates: list))
      }
    }

    let remainingIds = Set(grouped.keys).subtracting(processedCategoryIds)
    for remainingId in remainingIds.sorted() {
      if let list = grouped[remainingId], !list.isEmpty {
        let fallback = ChecklistCategoryItem(
          id: remainingId,
          name: remainingId.capitalized,
          icon: "checklist"
        )
        result.append((category: fallback, templates: list))
      }
    }

    groupedByCategoryItem = result
  }

  /// Returns the category item for the given identifier, if loaded.
  public func category(for id: String) -> ChecklistCategoryItem? {
    categories.first { $0.id == id }
  }

  /// Creates a new checklist category.
  /// - Returns: The created `ChecklistCategoryItem`, or `nil` on failure.
  public func createCategory(
    name: String,
    icon: String? = nil,
    sortOrder: Int? = nil
  ) async -> ChecklistCategoryItem? {
    do {
      let created = try await catalogService.createCategory(
        id: nil,
        name: name,
        icon: icon,
        sortOrder: sortOrder
      )
      await loadCategories()
      return created
    } catch {
      Logger.checklist.error("Failed to create checklist category '\(name, privacy: .public)': \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
      return nil
    }
  }

  /// Deletes a checklist category if no templates reference it.
  /// - Returns: `true` if deletion succeeded, `false` otherwise.
  public func deleteCategory(id: String) async -> Bool {
    do {
      try await catalogService.deleteCategory(id: id)
      await loadCategories()
      return true
    } catch {
      Logger.checklist.error("Failed to delete checklist category '\(id, privacy: .public)': \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
      return false
    }
  }

  /// Observes active in-progress checklist sessions.
  public func observeActiveSessions() async {
    do {
      for try await sessions in sessionService.observeActiveSessions() {
        if Task.isCancelled { break }
        if self.activeSessions != sessions {
          self.activeSessions = sessions
          var lookup: [UUID: ChecklistSession] = [:]
          lookup.reserveCapacity(sessions.count)
          for session in sessions where session.status == .inProgress {
            if lookup[session.templateId] == nil {
              lookup[session.templateId] = session
            }
          }
          if self.activeSessionsByTemplateId != lookup {
            self.activeSessionsByTemplateId = lookup
          }
        }
      }
    } catch {
      if !Task.isCancelled {
        Logger.checklist.error("Error observing active sessions: \(String(reflecting: error), privacy: .public)")
      }
    }
  }

  /// Returns whether a template has an active in-progress session.
  public func hasActiveSession(for templateId: UUID) -> Bool {
    activeSessionsByTemplateId[templateId] != nil
  }

  /// Returns the active in-progress session for a template, including newly started (0/N) sessions
  /// so the catalog stays consistent with the chart's active checklist indicator.
  public func activeSession(for templateId: UUID) -> ChecklistSession? {
    activeSessionsByTemplateId[templateId]
  }

  /// Starts or resumes a session for the specified template.
  /// - Returns: The active `ChecklistSession`, or `nil` on failure.
  public func startOrResumeSession(for templateId: UUID) async -> ChecklistSession? {
    do {
      let session = try await sessionService.startSession(templateId: templateId)
      return session
    } catch {
      Logger.checklist.error("Failed to start or resume session for template \(templateId.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
      return nil
    }
  }

  /// Observes latest completion dates for checklist templates.
  public func observeCompletedSessions() async {
    do {
      for try await dates in sessionService.observeCompletedSessions() {
        if Task.isCancelled { break }
        if self.latestCompletionDates != dates {
          self.latestCompletionDates = dates
        }
      }
    } catch {
      if !Task.isCancelled {
        Logger.checklist.error("Error observing completed sessions: \(String(reflecting: error), privacy: .public)")
      }
    }
  }

  /// Returns the latest completion date for a template, if any exists.
  public func latestCompletionDate(for templateId: UUID) -> Date? {
    latestCompletionDates[templateId]
  }

  /// Deletes a checklist template.
  public func deleteTemplate(id: UUID) async -> Bool {
    do {
      try await catalogService.deleteTemplate(id: id)
      await loadTemplates()
      return true
    } catch {
      Logger.checklist.error("Failed to delete template \(id.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
      errorMessage = ChecklistError.userMessage(for: error)
      return false
    }
  }
}

extension ChecklistTemplate {
  /// Compares two templates primarily by manual sort order, falling back to alphabetical sorting by title.
  public static func standardComparator(_ lhs: ChecklistTemplate, _ rhs: ChecklistTemplate) -> Bool {
    if lhs.sortOrder != rhs.sortOrder {
      return lhs.sortOrder < rhs.sortOrder
    }
    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
  }
}

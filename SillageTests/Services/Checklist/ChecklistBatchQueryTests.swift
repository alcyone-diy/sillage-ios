//
//  ChecklistBatchQueryTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import GRDB
import os
import Testing
@testable import Sillage

@Suite("Checklist Batch Query & Short-Circuit Tests")
@MainActor
struct ChecklistBatchQueryTests {

  @Test("fetchTemplates batch-loads all template items in O(1) SQL queries with preserved ordering")
  func testFetchTemplates_batchesItemsInConstantQueries() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)

    var createdTemplates: [ChecklistTemplate] = []
    for index in 0..<8 {
      let itemList: [(title: String, detail: String?)] = index == 0
        ? []
        : [
          ("Template \(index) - Step A", "Detail A"),
          ("Template \(index) - Step B", nil),
          ("Template \(index) - Step C", "Detail C")
        ]
      let template = try await catalog.createTemplate(
        title: "Checklist \(index)",
        description: "Desc \(index)",
        categoryId: index.isMultiple(of: 2) ? "routine" : "safety_emergency",
        items: itemList
      )
      createdTemplates.append(template)
    }

    // Assign explicit distinct sort_order values to verify deterministic ordering
    let createdIds = createdTemplates.map(\.id.uuidString)
    try await db.write { database in
      for (idx, id) in createdIds.enumerated() {
        try database.execute(
          sql: "UPDATE checklist_template SET sort_order = ? WHERE id = ?",
          arguments: [createdIds.count - idx, id]
        )
      }
    }

    let executedSQL = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await db.writer.writeWithoutTransaction { database in
      database.trace { event in
        if case let .statement(statement) = event {
          let sql = statement.sql
          executedSQL.withLock { $0.append(sql) }
        }
      }
    }
    executedSQL.withLock { $0.removeAll() }

    let fetched = try await catalog.fetchTemplates()
    let selectQueries = executedSQL.withLock { $0 }.filter { $0.uppercased().hasPrefix("SELECT") }

    // 1 query for checklist_template + 1 batched query for checklist_template_item
    #expect(selectQueries.count == 2)
    #expect(fetched.count == 8)

    // Verify reversed sort_order ASC matches our update
    #expect(fetched.map(\.id) == createdTemplates.reversed().map(\.id))

    for template in fetched {
      let original = try #require(createdTemplates.first { $0.id == template.id })
      #expect(template.items.map(\.title) == original.items.map(\.title))
      #expect(template.items.map(\.sortOrder) == Array(0..<original.items.count))
    }
  }

  @Test("fetchRecentSessions batch-hydrates sessions, items, and targeted template categories in O(1) queries")
  func testFetchRecentSessions_batchesInConstantQueries() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)
    let sessions = ChecklistSessionService(
      databaseManager: db,
      throttler: ChecklistThrottler(window: .zero)
    )

    let categories = ["routine", "safety_emergency", "navigation_maneuver", "engine_technical"]
    var startedIds: [UUID] = []

    for index in 0..<8 {
      let items: [(title: String, detail: String?)] = index == 0
        ? []
        : [("S\(index) Step 1", "D1"), ("S\(index) Step 2", nil)]
      let template = try await catalog.createTemplate(
        title: "Template \(index)",
        categoryId: categories[index % categories.count],
        items: items
      )
      let session = try await sessions.startSession(templateId: template.id)
      startedIds.append(session.id)

      // Set distinct started_at timestamps so ordering is deterministic
      let sessionIdString = session.id.uuidString
      let timestamp = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))
      try await db.write { database in
        try database.execute(
          sql: "UPDATE checklist_session SET started_at = ? WHERE id = ?",
          arguments: [timestamp, sessionIdString]
        )
      }
    }

    let executedSQL = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await db.writer.writeWithoutTransaction { database in
      database.trace { event in
        if case let .statement(statement) = event {
          let sql = statement.sql
          executedSQL.withLock { $0.append(sql) }
        }
      }
    }
    executedSQL.withLock { $0.removeAll() }

    let recent = try await sessions.fetchRecentSessions(limit: 10)
    let selectQueries = executedSQL.withLock { $0 }.filter { $0.uppercased().hasPrefix("SELECT") }

    // Exactly 3 SELECTs: sessions + targeted template (id, category_id) + batched session items
    #expect(selectQueries.count == 3)

    // Verify checklist_template query only projects (id, category_id) rather than SELECT *
    let templateSelect = try #require(selectQueries.first { $0.contains("checklist_template") })
    #expect(!templateSelect.contains("*"))
    #expect(templateSelect.contains("category_id"))

    #expect(recent.count == 8)
    #expect(recent.map(\.id) == startedIds.reversed())

    for (position, session) in recent.enumerated() {
      let originalIndex = 7 - position
      #expect(session.categoryId == categories[originalIndex % categories.count])
      if originalIndex == 0 {
        #expect(session.items.isEmpty)
      } else {
        #expect(session.items.map(\.title) == ["S\(originalIndex) Step 1", "S\(originalIndex) Step 2"])
        #expect(session.items.map(\.sortOrder) == [0, 1])
      }
    }
  }

  @Test("observeSessions and observeActiveSessions batch-hydrate and react to item toggles and template category changes")
  func testObserveSessions_batchesAndReactsToCategoryAndItemUpdates() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)
    let sessions = ChecklistSessionService(
      databaseManager: db,
      throttler: ChecklistThrottler(window: .zero)
    )

    for index in 0..<5 {
      let template = try await catalog.createTemplate(
        title: "Active \(index)",
        categoryId: "routine",
        items: [("Item \(index).1", nil), ("Item \(index).2", nil)]
      )
      _ = try await sessions.startSession(templateId: template.id)
    }

    let executedSQL = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await db.writer.writeWithoutTransaction { database in
      database.trace { event in
        if case let .statement(statement) = event {
          let sql = statement.sql
          executedSQL.withLock { $0.append(sql) }
        }
      }
    }
    executedSQL.withLock { $0.removeAll() }

    let activeStream = sessions.observeActiveSessions()
    var activeIterator = activeStream.makeAsyncIterator()

    let initialActive = try #require(try await activeIterator.next())
    let initialSelects = executedSQL.withLock { $0 }.filter { $0.uppercased().hasPrefix("SELECT") }

    #expect(initialActive.count == 5)
    #expect(initialActive.allSatisfy { $0.items.count == 2 && $0.categoryId == "routine" })
    // 3 SELECTs for 5 sessions (proving no N+1)
    #expect(initialSelects.count == 3)

    // Toggle an item -> observation must emit updated session
    let firstSession = try #require(initialActive.first)
    let firstItem = try #require(firstSession.items.first)
    _ = try await sessions.setItemChecked(
      sessionId: firstSession.id,
      itemId: firstItem.id,
      isChecked: true
    )

    let afterToggle = try #require(try await activeIterator.next())
    let updatedFirst = try #require(afterToggle.first { $0.id == firstSession.id })
    #expect(updatedFirst.items.first(where: { $0.id == firstItem.id })?.isChecked == true)

    // Update checklist_template.category_id directly (without touching checklist_session or
    // checklist_session_item) to prove in isolation that ValueObservation tracks the narrowed
    // checklist_template(id, category_id) projection.
    let targetTemplateId = firstSession.templateId.uuidString
    try await db.write { database in
      try database.execute(
        sql: "UPDATE checklist_template SET category_id = ? WHERE id = ?",
        arguments: ["safety_emergency", targetTemplateId]
      )
    }

    let afterCategoryChange = try #require(try await activeIterator.next())
    let recategorized = try #require(afterCategoryChange.first { $0.id == firstSession.id })
    #expect(recategorized.categoryId == "safety_emergency")

    // Complete one session and verify observeSessions() also batch-hydrates in O(1) queries
    _ = try await sessions.completeSession(sessionId: firstSession.id)
    executedSQL.withLock { $0.removeAll() }

    let allStream = sessions.observeSessions()
    var allIterator = allStream.makeAsyncIterator()
    let allEmitted = try #require(try await allIterator.next())
    let allSelects = executedSQL.withLock { $0 }.filter { $0.uppercased().hasPrefix("SELECT") }

    #expect(allEmitted.count == 5)
    #expect(allEmitted.first(where: { $0.id == firstSession.id })?.status == .completed)
    #expect(allEmitted.allSatisfy { $0.items.count == 2 })
    #expect(allSelects.count == 3)
  }

  @Test("setItemChecked loads session items once (no COUNT/EXISTS or re-fetch) and updates startedAt only on first checked item")
  func testSetItemChecked_usesSingleItemFetchAndUpdatesStartedAtOnlyOnFirstCheck() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)
    let sessions = ChecklistSessionService(
      databaseManager: db,
      throttler: ChecklistThrottler(window: .zero)
    )

    let template = try await catalog.createTemplate(
      title: "Engine Check",
      categoryId: "engine_technical",
      items: [("Oil", nil), ("Coolant", nil)]
    )
    let session = try await sessions.startSession(templateId: template.id)
    let originalStart = Date(timeIntervalSince1970: 1_700_000_000)
    let sessionIdString = session.id.uuidString
    try await db.write { database in
      try database.execute(
        sql: "UPDATE checklist_session SET started_at = ? WHERE id = ?",
        arguments: [originalStart, sessionIdString]
      )
    }

    let executedSQL = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await db.writer.writeWithoutTransaction { database in
      database.trace { event in
        if case let .statement(statement) = event {
          let sql = statement.sql
          executedSQL.withLock { $0.append(sql) }
        }
      }
    }

    // 1. Checking first item fetches checklist_session_item only once (no COUNT(*), EXISTS, or re-fetch) and updates startedAt
    executedSQL.withLock { $0.removeAll() }
    let afterFirstCheck = try await sessions.setItemChecked(
      sessionId: session.id,
      itemId: session.items[0].id,
      isChecked: true
    )
    let firstCheckSQL = executedSQL.withLock { $0 }
    let firstCheckItemSelects = firstCheckSQL.filter {
      $0.uppercased().hasPrefix("SELECT") && $0.contains("checklist_session_item")
    }
    #expect(firstCheckItemSelects.count == 1)
    #expect(!firstCheckSQL.contains { $0.uppercased().contains("COUNT(*)") })
    #expect(!firstCheckSQL.contains { $0.uppercased().contains("SELECT EXISTS") })
    #expect(afterFirstCheck.startedAt > originalStart)
    #expect(afterFirstCheck.items[0].isChecked)
    #expect(!afterFirstCheck.items[1].isChecked)

    // 2. Checking second item does NOT overwrite startedAt
    let persistedStartAfterFirst = try #require(try await sessions.fetchSession(id: session.id)).startedAt
    try await Task.sleep(for: .milliseconds(20))
    let afterSecondCheck = try await sessions.setItemChecked(
      sessionId: session.id,
      itemId: session.items[1].id,
      isChecked: true
    )
    #expect(afterSecondCheck.startedAt == persistedStartAfterFirst)
    #expect(afterSecondCheck.items.allSatisfy { $0.isChecked })

    // 3. Unchecking fetches checklist_session_item only once and preserves startedAt
    executedSQL.withLock { $0.removeAll() }
    let afterUncheck = try await sessions.setItemChecked(
      sessionId: session.id,
      itemId: session.items[1].id,
      isChecked: false
    )
    let uncheckSQL = executedSQL.withLock { $0 }
    let uncheckItemSelects = uncheckSQL.filter {
      $0.uppercased().hasPrefix("SELECT") && $0.contains("checklist_session_item")
    }
    #expect(uncheckItemSelects.count == 1)
    #expect(!uncheckSQL.contains { $0.uppercased().contains("COUNT(*)") })
    #expect(!uncheckSQL.contains { $0.uppercased().contains("SELECT EXISTS") })
    #expect(afterUncheck.startedAt == persistedStartAfterFirst)
    #expect(afterUncheck.items[0].isChecked)
    #expect(!afterUncheck.items[1].isChecked)

    // 4. Unchecking the last remaining item, then re-checking updates startedAt again
    _ = try await sessions.setItemChecked(
      sessionId: session.id,
      itemId: session.items[0].id,
      isChecked: false
    )
    try await Task.sleep(for: .milliseconds(20))
    let afterRecheck = try await sessions.setItemChecked(
      sessionId: session.id,
      itemId: session.items[0].id,
      isChecked: true
    )
    #expect(afterRecheck.startedAt > persistedStartAfterFirst)
  }

  @Test("Empty tables short-circuit after a single SELECT in fetchTemplates and fetchRecentSessions")
  func testEmptyTables_shortCircuitToSingleSelect() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)
    let sessions = ChecklistSessionService(
      databaseManager: db,
      throttler: ChecklistThrottler(window: .zero)
    )

    let executedSQL = OSAllocatedUnfairLock<[String]>(initialState: [])
    try await db.writer.writeWithoutTransaction { database in
      database.trace { event in
        if case let .statement(statement) = event {
          let sql = statement.sql
          executedSQL.withLock { $0.append(sql) }
        }
      }
    }

    executedSQL.withLock { $0.removeAll() }
    let emptyTemplates = try await catalog.fetchTemplates()
    // Filter out GRDB's one-time `sqlite_master` schema introspection query on a fresh database.
    let templateSelects = executedSQL.withLock { $0 }.filter {
      $0.uppercased().hasPrefix("SELECT") && $0.contains("checklist_")
    }
    #expect(emptyTemplates.isEmpty)
    #expect(templateSelects.count == 1)
    #expect(!templateSelects.contains { $0.contains("checklist_template_item") })

    executedSQL.withLock { $0.removeAll() }
    let emptySessions = try await sessions.fetchRecentSessions(limit: 20)
    let sessionSelects = executedSQL.withLock { $0 }.filter {
      $0.uppercased().hasPrefix("SELECT") && $0.contains("checklist_")
    }
    #expect(emptySessions.isEmpty)
    #expect(sessionSelects.count == 1)
    #expect(!sessionSelects.contains { $0.contains("checklist_session_item") })
    #expect(!sessionSelects.contains { $0.contains("checklist_template") })
  }

  @Test("Multi-chunk batch hydration merges all template categories and session items cleanly across chunks")
  func testMultiChunkHydration_mergesAcrossChunks() async throws {
    let db = try DatabaseManager.inMemory()
    let catalog = ChecklistCatalogService(databaseManager: db)
    let sessions = ChecklistSessionService(
      databaseManager: db,
      throttler: ChecklistThrottler(window: .zero)
    )

    let categories = ["routine", "safety_emergency", "navigation_maneuver", "engine_technical", "wintering_maintenance"]
    var expectedBySessionId: [UUID: (categoryId: String, itemTitles: [String])] = [:]

    for index in 0..<5 {
      let titles = ["C\(index) Step 1", "C\(index) Step 2"]
      let template = try await catalog.createTemplate(
        title: "Chunk Template \(index)",
        categoryId: categories[index],
        items: titles.map { ($0, nil) }
      )
      let session = try await sessions.startSession(templateId: template.id)
      expectedBySessionId[session.id] = (categories[index], titles)
    }

    // Force 3 chunks (2 + 2 + 1) for both template projection and session item loading
    let hydrated = try await db.reader.read { database in
      let records = try ChecklistSessionRecord
        .order(ChecklistSessionRecord.Columns.started_at.desc)
        .fetchAll(database)
      return try ChecklistSessionService.hydrateSessions(records, chunkSize: 2, in: database)
    }

    #expect(hydrated.count == 5)
    for session in hydrated {
      let expected = try #require(expectedBySessionId[session.id])
      #expect(session.categoryId == expected.categoryId)
      #expect(session.items.map(\.title) == expected.itemTitles)
      #expect(session.items.map(\.sortOrder) == [0, 1])
    }
  }
}

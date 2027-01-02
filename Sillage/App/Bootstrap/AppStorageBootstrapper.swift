//
//  AppStorageBootstrapper.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Phase 1 bootstrap: strictly isolates ALL throwing storage, database, and template-seeding steps.
///
/// Requiring `BootstrappedStorage` as an input to Phase 2 (`AppContainerAssembler`) enforces at
/// compile time that neither MapLibre nor a background `URLSession` can ever start if Phase 1 fails.
@MainActor
enum AppStorageBootstrapper {

  struct BootstrappedStorage {
    let databaseManager: DatabaseManager
    let baroDatabaseManager: DatabaseManager
    let checklistCatalogService: ChecklistCatalogService
    #if DEBUG
    let screenshotScenario: ScreenshotScenario?
    #endif
  }

  static func prepare(overrides: AppEnvironment.Overrides) async throws -> BootstrappedStorage {
    #if DEBUG
    let activeScreenshotScenario = DebugBootstrapper.resolveScenario(override: overrides.screenshotScenario)
    #endif

    try await Task.detached {
      try AppBootstrapInfrastructure.setupFileSystem()
    }.value

    let databaseManager: DatabaseManager
    let databaseFactory = overrides.databaseManagerFactory

    if let databaseFactory {
      databaseManager = try await Task.detached {
        try databaseFactory()
      }.value
    } else {
      #if DEBUG
      if activeScreenshotScenario?.shotRequest != nil {
        databaseManager = try await ScreenshotBootstrapper.makeIsolatedMainDatabase()
      } else {
        databaseManager = try await Task.detached {
          try DatabaseManager()
        }.value
      }
      #else
      databaseManager = try await Task.detached {
        try DatabaseManager()
      }.value
      #endif
    }

    let baroDatabaseManager: DatabaseManager
    #if DEBUG
    baroDatabaseManager = try await DebugBootstrapper.prepareDatabases(
      scenario: activeScreenshotScenario,
      databaseManager: databaseManager,
      hasCustomDatabaseFactory: databaseFactory != nil
    )
    #else
    baroDatabaseManager = databaseManager
    #endif

    let checklistCatalogService = ChecklistCatalogService(databaseManager: databaseManager)
    try await checklistCatalogService.seedDefaultTemplatesIfNeeded()

    #if DEBUG
    return BootstrappedStorage(
      databaseManager: databaseManager,
      baroDatabaseManager: baroDatabaseManager,
      checklistCatalogService: checklistCatalogService,
      screenshotScenario: activeScreenshotScenario
    )
    #else
    return BootstrappedStorage(
      databaseManager: databaseManager,
      baroDatabaseManager: baroDatabaseManager,
      checklistCatalogService: checklistCatalogService
    )
    #endif
  }
}

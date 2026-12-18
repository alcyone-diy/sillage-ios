//
//  AppViewModel+TestInit.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

extension AppViewModel {
  /// Test-only convenience initializer supplying a default `MagneticDeclinationService` so
  /// production code must always inject the shared instance from `AppEnvironment`.
  @MainActor
  convenience init(
    preferencesService: PreferencesServiceProtocol,
    chartImportService: ChartImportService? = nil,
    anchorService: AnchorService? = nil
  ) {
    self.init(
      preferencesService: preferencesService,
      chartImportService: chartImportService,
      anchorService: anchorService,
      magneticDeclinationService: MagneticDeclinationService()
    )
  }
}

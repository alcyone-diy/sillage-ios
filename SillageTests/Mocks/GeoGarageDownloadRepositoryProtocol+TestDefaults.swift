//
//  GeoGarageDownloadRepositoryProtocol+TestDefaults.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

extension GeoGarageDownloadRepositoryProtocol {
  /// Test-only default for mocks that do not exercise reactive download observation,
  /// keeping `downloadsDidChangeStream` strictly required on production conformances.
  @MainActor
  var downloadsDidChangeStream: AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }
}

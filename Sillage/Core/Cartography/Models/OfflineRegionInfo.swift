//
//  OfflineRegionInfo.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Value type describing the download and storage state of an offline map region.
struct OfflineRegionInfo: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let sizeInBytes: UInt64
  let isComplete: Bool
  let progress: Double?
  let expectedResources: UInt64
  let completedResources: UInt64
  let estimatedTimeRemaining: TimeInterval?
}

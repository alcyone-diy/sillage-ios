//
//  AnchorSetupPreview.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Transient anchor setup and adjustment state published while setup visuals are displayed on the chart.
/// A `nil` preview means no setup visuals or position-adjustment overlays are active.
public struct AnchorSetupPreview: Sendable, Equatable {
  public let radius: Measurement<UnitLength>
  public let isAdjustingAnchor: Bool
  public let isPreparingDropAnchor: Bool

  public init(
    radius: Measurement<UnitLength>,
    isAdjustingAnchor: Bool,
    isPreparingDropAnchor: Bool
  ) {
    self.radius = radius
    self.isAdjustingAnchor = isAdjustingAnchor
    self.isPreparingDropAnchor = isPreparingDropAnchor
  }
}

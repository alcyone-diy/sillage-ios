//
//  COGVectorTimeHorizon.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Supported predictive COG vector time horizons exposed in preferences.
public enum COGVectorTimeHorizon: Int, CaseIterable, Identifiable, Sendable {
  case oneHour = 1
  case twoHours = 2
  case threeHours = 3
  case sixHours = 6
  case twelveHours = 12

  public static let `default`: Self = .threeHours

  // Pre-computed in `.seconds` so 1 Hz vector prediction reads `duration.value` without per-fix conversion.
  private static let oneHourDuration = Measurement<UnitDuration>(value: 1, unit: .hours).converted(to: .seconds)
  private static let twoHoursDuration = Measurement<UnitDuration>(value: 2, unit: .hours).converted(to: .seconds)
  private static let threeHoursDuration = Measurement<UnitDuration>(value: 3, unit: .hours).converted(to: .seconds)
  private static let sixHoursDuration = Measurement<UnitDuration>(value: 6, unit: .hours).converted(to: .seconds)
  private static let twelveHoursDuration = Measurement<UnitDuration>(value: 12, unit: .hours).converted(to: .seconds)

  public var id: Int { rawValue }

  /// Duration pre-computed in `.seconds` for hot-path consumers and persistence.
  public var duration: Measurement<UnitDuration> {
    switch self {
    case .oneHour: return Self.oneHourDuration
    case .twoHours: return Self.twoHoursDuration
    case .threeHours: return Self.threeHoursDuration
    case .sixHours: return Self.sixHoursDuration
    case .twelveHours: return Self.twelveHoursDuration
    }
  }

  /// Uses `Foundation.LocalizedStringResource` so `Core/Navigation/` remains free of SwiftUI imports.
  public var localizedTitle: LocalizedStringResource {
    switch self {
    case .oneHour: return LocalizedStringResource("1 hr")
    case .twoHours: return LocalizedStringResource("2 hr")
    case .threeHours: return LocalizedStringResource("3 hr")
    case .sixHours: return LocalizedStringResource("6 hr")
    case .twelveHours: return LocalizedStringResource("12 hr")
    }
  }

  // Why: Legacy builds allowed 10 min / 30 min horizons. Snapping persisted out-of-range durations
  // to the nearest supported option keeps preferences valid without writing during cold launch.
  public static func nearest(to duration: Measurement<UnitDuration>?) -> Self {
    guard let duration else { return .default }
    let seconds = duration.converted(to: .seconds).value
    guard seconds.isFinite, seconds > 0 else { return .default }
    if seconds <= Self.oneHourDuration.value { return .oneHour }
    if seconds >= Self.twelveHoursDuration.value { return .twelveHours }
    return allCases.min {
      abs($0.duration.value - seconds) < abs($1.duration.value - seconds)
    } ?? .default
  }
}

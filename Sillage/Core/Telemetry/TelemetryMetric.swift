//
//  TelemetryMetric.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Represents customizable telemetry metrics supported by the marine HUD overlay.
public enum TelemetryMetric: String, Codable, CaseIterable, Identifiable, Sendable {
  case sog
  case cog
  case btw
  case rng
  case xte
  case ttg
  case wpt
  case battery

  public var id: String { rawValue }

  /// Default localized label representation for each metric.
  public var label: LocalizedStringResource {
    switch self {
    case .sog: return LocalizedStringResource("SOG")
    case .cog: return LocalizedStringResource("COG")
    case .btw: return LocalizedStringResource("BTW")
    case .rng: return LocalizedStringResource("RNG")
    case .xte: return LocalizedStringResource("XTE")
    case .ttg: return LocalizedStringResource("TTG")
    case .wpt: return LocalizedStringResource("WPT")
    case .battery: return LocalizedStringResource("BATTERY")
    }
  }
}

// MARK: - HUD editing (pure array operations)

extension Array where Element == TelemetryMetric {
  /// Moves `metric` so it takes the position `target` currently has (the others shift to make room).
  /// Unchanged when either is missing or they are the same. Never creates a duplicate nor drops an instrument.
  public func telemetryMoving(_ metric: TelemetryMetric, onto target: TelemetryMetric) -> [TelemetryMetric] {
    guard metric != target,
          let from = firstIndex(of: metric),
          let to = firstIndex(of: target) else { return self }
    var result = self
    result.remove(at: from)
    result.insert(metric, at: to)
    return result
  }

  /// Inserts `metric` before `target`, or at the end when `target` is `nil` or absent.
  /// Unchanged when `metric` is already present: an instrument appears at most once in the HUD.
  public func telemetryInserting(_ metric: TelemetryMetric, before target: TelemetryMetric?) -> [TelemetryMetric] {
    guard !contains(metric) else { return self }
    var result = self
    if let target, let index = firstIndex(of: target) {
      result.insert(metric, at: index)
    } else {
      result.append(metric)
    }
    return result
  }

  /// Removes `metric`; the following instruments close up (compaction, no empty slot).
  public func telemetryRemoving(_ metric: TelemetryMetric) -> [TelemetryMetric] {
    filter { $0 != metric }
  }
}

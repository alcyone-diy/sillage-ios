//
//  DeveloperSettingsService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-09-19.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Foundation
import Observation

@Observable
@MainActor
final class DeveloperSettingsService {
  private let defaults: UserDefaults
  private let suiteName = "com.alcyonesillage.debug"

  private let cogSogCalculationSourceKey = "developer_cog_sog_calculation_source"
  private let noiseMultiplierKey = "developer_noise_multiplier"
  private let velocityWindowDurationKey = "developer_velocity_window_duration"
  private let cogDampingDurationKey = "developer_cog_damping_duration"
  private let pausesLocationUpdatesAutomaticallyKey = "developer_pauses_location_updates_automatically"

  private var rawCOGSOGCalculationSource: String {
    didSet { defaults.set(rawCOGSOGCalculationSource, forKey: cogSogCalculationSourceKey) }
  }

  private var rawNoiseMultiplier: Double {
    didSet { defaults.set(rawNoiseMultiplier, forKey: noiseMultiplierKey) }
  }

  private var rawVelocityWindowDuration: Double {
    didSet { defaults.set(rawVelocityWindowDuration, forKey: velocityWindowDurationKey) }
  }

  private var rawCOGDampingDuration: Double {
    didSet { defaults.set(rawCOGDampingDuration, forKey: cogDampingDurationKey) }
  }

  private var rawPausesLocationUpdatesAutomatically: Bool {
    didSet { defaults.set(rawPausesLocationUpdatesAutomatically, forKey: pausesLocationUpdatesAutomaticallyKey) }
  }

  var cogSogCalculationSource: COGSOGCalculationSource {
    get { COGSOGCalculationSource(rawValue: rawCOGSOGCalculationSource) ?? .iOS }
    set { rawCOGSOGCalculationSource = newValue.rawValue }
  }

  var noiseMultiplier: Double {
    get { rawNoiseMultiplier }
    set { rawNoiseMultiplier = newValue }
  }

  var velocityWindowDuration: TimeInterval {
    get { rawVelocityWindowDuration }
    set { rawVelocityWindowDuration = newValue }
  }

  var cogDampingDuration: TimeInterval {
    get { rawCOGDampingDuration }
    set { rawCOGDampingDuration = newValue }
  }

  var pausesLocationUpdatesAutomatically: Bool {
    get { rawPausesLocationUpdatesAutomatically }
    set { rawPausesLocationUpdatesAutomatically = newValue }
  }

  init(defaults: UserDefaults? = nil) {
    let resolvedDefaults = defaults ?? UserDefaults(suiteName: "com.alcyonesillage.debug") ?? .standard
    self.defaults = resolvedDefaults

    self.rawCOGSOGCalculationSource = resolvedDefaults.string(forKey: cogSogCalculationSourceKey) ?? COGSOGCalculationSource.iOS.rawValue
    self.rawNoiseMultiplier = resolvedDefaults.object(forKey: noiseMultiplierKey) as? Double ?? 0.35

    self.rawVelocityWindowDuration = resolvedDefaults.object(forKey: velocityWindowDurationKey) as? Double ?? 4.0
    self.rawCOGDampingDuration = resolvedDefaults.object(forKey: cogDampingDurationKey) as? Double ?? 2.0
    self.rawPausesLocationUpdatesAutomatically = resolvedDefaults.bool(forKey: pausesLocationUpdatesAutomaticallyKey)
  }

  func resetAllToDefaults() {
    defaults.removePersistentDomain(forName: suiteName)
    self.rawCOGSOGCalculationSource = COGSOGCalculationSource.iOS.rawValue
    self.rawNoiseMultiplier = 0.35
    self.rawVelocityWindowDuration = 4.0
    self.rawCOGDampingDuration = 2.0
    self.rawPausesLocationUpdatesAutomatically = false
  }
}
#endif

//
//  InstrumentStateProviding.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Read side of `InstrumentDampingService` consumed by the chart ViewModels.
/// Why a protocol: it hides the service's clock type parameter, so tests can drive the 1 s UI throttle and the
/// stationary/stale watchdog with a mock clock while the app and its views keep the `ContinuousClock` instance.
@MainActor
protocol InstrumentStateProviding: AnyObject {
  var state: InstrumentState? { get }
  func observeState(replayCurrent: Bool) -> AsyncStream<InstrumentState>
}

extension InstrumentDampingService: InstrumentStateProviding {}

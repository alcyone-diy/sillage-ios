//
//  SillageWidgetsBundle.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AppIntents
import SillageLiveActivityShared
import SwiftUI
import WidgetKit

/// Exposes `SilenceAnchorAlarmIntent` from `SillageLiveActivityShared` to WidgetKit's
/// `appintentsmetadataprocessor` so interactive Live Activity buttons resolve reliably.
struct SillageWidgetsIntentsPackage: AppIntentsPackage {
  static var includedPackages: [any AppIntentsPackage.Type] {
    [SillageLiveActivitySharedIntentsPackage.self]
  }
}

@main
struct SillageWidgetsBundle: WidgetBundle {
  var body: some Widget {
    AnchorLiveActivityWidget()
  }
}

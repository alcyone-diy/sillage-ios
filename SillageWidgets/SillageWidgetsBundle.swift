//
//  SillageWidgetsBundle.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import WidgetKit

// `SillageLiveActivityShared` is statically linked into `SillageWidgets`, so Xcode's
// `appintentsmetadataprocessor` includes `SilenceAnchorAlarmIntent` metadata automatically
// without an `AppIntentsPackage` re-export.
@main
struct SillageWidgetsBundle: WidgetBundle {
  var body: some Widget {
    AnchorLiveActivityWidget()
  }
}

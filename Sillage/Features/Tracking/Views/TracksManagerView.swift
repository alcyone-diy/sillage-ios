//
//  TracksManagerView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

@MainActor
struct TracksManagerView: View {
  let trackService: TrackService

  @Environment(\.marineTheme) private var marineTheme
  @Environment(TrackRecordingService.self) private var trackRecordingService
  
  var body: some View {
    List {
      TrackControlView()
      TrackListView(trackService: trackService)
    }
    .listStyle(.insetGrouped)
    .marineListBackground()
    .handleTrackRecordingErrors()
    .marineInlineTitle("Tracks", icon: .track)
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
  }
}

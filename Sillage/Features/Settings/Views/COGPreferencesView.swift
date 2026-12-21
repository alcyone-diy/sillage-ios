//
//  COGPreferencesView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct COGPreferencesView: View {
  @Environment(\.marineTheme) private var marineTheme
  @Environment(PreferencesService.self) private var preferencesService

  var body: some View {
    @Bindable var preferences = preferencesService
    Form {
      Section {
        Toggle(isOn: $preferences.isCOGVectorEnabled) {
          Label("Enable COG Vector", systemImage: "location.north.line.fill")
            .marineFont(.body)
        }
        .marineListCell()

        if preferences.isCOGVectorEnabled {
          Picker("Time Horizon", selection: $preferences.cogVectorTimeHorizon) {
            ForEach(COGVectorTimeHorizon.allCases) { horizon in
              Text(horizon.localizedTitle).tag(horizon)
            }
          }
          .pickerStyle(.segmented)
          .controlSize(marineTheme.isGloveMode ? .large : .regular)
          .marineListCell()

          Toggle(isOn: $preferences.isCOGVectorTicksEnabled) {
            Label("Show Time Ticks", systemImage: "ruler.fill")
              .marineFont(.body)
          }
          .marineListCell()
        }
      }
    }
    .navigationTitle("Predictor Vector")
    .navigationBarTitleDisplayMode(.inline)
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .marineListBackground()
  }
}

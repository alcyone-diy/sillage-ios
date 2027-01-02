//
//  ChartPreferencesView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import UniformTypeIdentifiers

/// A view that allows the user to manage chart settings, including selecting
/// the active map source (local or remote) and importing new offline charts.
struct ChartPreferencesView: View {
  @Environment(ChartCatalogService.self) private var chartCatalogService
  @Environment(GeoGarageSessionService.self) private var geoGarageSessionService
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale
  @Environment(\.timeZone) private var timeZone
  @Environment(AppEnvironment.self) private var appEnvironment

  /// Controls the presentation of the system file picker for importing charts.
  @State private var showingFileImporter = false
  @State private var importErrorMessage: String?

  /// An internal helper enum to simplify determining which broad category of map source is currently active,
  /// facilitating UI updates (like showing checkmarks on the correct row).
  private enum ChartSourceSelection {
    case local
    case remote
    case openSeaMap
  }

  /// Computed property that maps the active `currentChartSource` from `ChartCatalogService`
  /// to a generic `ChartSourceSelection` category for UI rendering.
  private var currentSelection: ChartSourceSelection {
    switch chartCatalogService.currentChartSource {
    case .localMBTiles:
      return .local
    case .remoteGeoGarage:
      return .remote
    case .openSeaMap:
      return .openSeaMap
    case .none:
      return .local
    }
  }

  var body: some View {
    Form {
      // MARK: - Map Sources Section
      Section {

        // Free OpenSeaMap source (Default Fallback)
        Button(action: {
          chartCatalogService.selectChartSource(.openSeaMap)
        }) {
          ChartSourceRowView(
            title: String(localized: "OpenSeaMap (Free)"),
            subtitle: String(localized: "Global map"),
            isSelected: currentSelection == .openSeaMap
          )
          .marineListCell()
        }
        .buttonStyle(.plain)

        // Dynamically list all imported local MBTiles files
        ForEach(chartCatalogService.localOfflineCharts, id: \.filename) { mapFile in
          let url = mapFile.fileURL

          let isSelected = currentSelection == .local && {
            if case .localMBTiles(let currentURL) = chartCatalogService.currentChartSource {
              return currentURL == url
            }
            return false
          }()

          let subtitle = mapFile.fileSize.map {
            String(localized: "Imported map - \($0.marineFormatted(locale: locale))")
          } ?? String(localized: "Imported map")

          Button(action: {
            chartCatalogService.selectChartSource(.localMBTiles(url: url))
          }) {
            ChartSourceRowView(
              title: mapFile.filename,
              subtitle: subtitle,
              isSelected: isSelected
            )
            .marineListCell()
          }
          .buttonStyle(.plain)
        }

        // List all authorized GeoGarage layers fetched from the API or cache (only when configured)
        if let clientID = appEnvironment.configuration.geoGarageClientID,
           !geoGarageSessionService.availableLayers.isEmpty {
          ForEach(geoGarageSessionService.availableLayers) { layer in
            let isSelected = currentSelection == .remote && {
              if case .remoteGeoGarage(_, let currentLayerID) = chartCatalogService.currentChartSource {
                return currentLayerID == layer.layer
              }
              return false
            }()

            let subtitle = layer.formattedVersionDate(locale: locale, timeZone: timeZone).map {
              String(localized: "Last updated \($0)")
            }

            Button(action: {
              chartCatalogService.selectChartSource(.remoteGeoGarage(clientID: clientID, layerID: layer.layer))
            }) {
              ChartSourceRowView(
                title: layer.brandName,
                subtitle: subtitle,
                isSelected: isSelected
              )
              .marineListCell()
            }
            .buttonStyle(.plain)
          }
        }
      } header: {
        Text("Map Sources").marineSectionHeader()
      }

      // MARK: - Accounts & Services
      // Note: Value-based navigation in the Command Panel stack must use `CommandDestination` cases
      // resolved at the root level in `CommandPanelView.swift` (do not define local navigation enums or child .navigationDestination).
      Section {
        if appEnvironment.configuration.isGeoGarageConfigured {
          NavigationLink(value: PanelManagerViewModel.CommandDestination.geoGarageLogin(
            context: geoGarageSessionService.isAuthenticated ? .reauthentication : .initialSetup
          )) {
            Text(geoGarageSessionService.isAuthenticated ? "Manage GeoGarage Account" : "Login to GeoGarage")
              .marineFont(.body)
          }
          .marineListCell()
        }

        // Button triggering the iOS native file picker
        Button("Import Offline Map (.mbtiles)…") {
          showingFileImporter = true
        }
        .marineFont(.body)
        .foregroundColor(.primary)
        .marineListCell()
      } header: {
        Text("Accounts & Services").marineSectionHeader()
      }
    }
    .environment(\.defaultMinListRowHeight, marineTheme.minTouchTarget)
    .marineListBackground()
    .navigationTitle("Chart Preferences")
    .navigationBarTitleDisplayMode(.inline)

    // MARK: - File Importer Config
    .fileImporter(
      isPresented: $showingFileImporter,
      allowedContentTypes: [.mbtiles],
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .success(let urls):
        if let url = urls.first {
          importChart(from: url)
        }
      case .failure(let error):
        importErrorMessage = error.localizedDescription
      }
    }

    // MARK: - Error Handling Alert
    .alert(
      "Import Failed",
      isPresented: Binding(
        get: { importErrorMessage != nil },
        set: { if !$0 { importErrorMessage = nil } }
      )
    ) {
      Button("OK", role: .cancel) {
        importErrorMessage = nil
      }
    } message: {
      Text(importErrorMessage ?? String(localized: "An unknown error occurred."))
    }
  }

  private func importChart(from url: URL) {
    let catalogService = self.chartCatalogService
    Task { @MainActor [weak catalogService] in
      guard let catalogService else { return }
      do {
        try await catalogService.importOfflineChart(from: url)
      } catch {
        importErrorMessage = error.localizedDescription
      }
    }
  }
}

/// A reusable UI component representing a single selectable row in the map sources list.
private struct ChartSourceRowView: View {
  let title: String
  let subtitle: String?
  let isSelected: Bool

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .marineFont(.body)
          .foregroundColor(.primary)
        if let subtitle {
          Text(subtitle)
            .marineFont(.subheadline)
            .foregroundColor(.secondary)
        }
      }
      Spacer()
      // Display a checkmark if this source is currently active
      if isSelected {
        Image(marineIcon: .save)
          .foregroundColor(.blue)
          .font(.title2.weight(.bold))
      }
    }
  }
}

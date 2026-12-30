//
//  ScreenshotModeTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import Testing
import Foundation
import CoreLocation
import GRDB
@testable import Sillage

@MainActor
@Suite("Sensor Simulation (-simulate-gps & -simulate-baro) Tests", .serialized)
struct ScreenshotModeTests {

  @Test("Sensor simulation populates GPS, COG, SOG, XTE, Barometer graph, and Battery without altering user preferences")
  func testScreenshotModeFullTelemetryHydration() async throws {
    TileProxyURLProtocol.resetForTesting()
    MockURLProtocol.reset()
    MockURLProtocol.setHandler { request in
      let url = request.url ?? URL(fileURLWithPath: "/")
      let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
      return (response, Data())
    }

    let authSession = MockURLProtocol.makeMockSession()
    let partnerSecretService = MockGeoGaragePartnerSecretService()
    let mockKeychain = MockKeychainManager()
    let isolatedDefaults = IsolatedUserDefaults(prefix: "ScreenshotModeTests")
    defer {
      isolatedDefaults.tearDown()
      MockURLProtocol.reset()
      TileProxyURLProtocol.resetForTesting()
    }

    let dbManager = try DatabaseManager.inMemory()

    // Seed a user waypoint and user preferences before launching with simulated sensors
    let userWaypoint = Waypoint(
      id: "user-wpt-chauveau",
      name: "Chauveau Lighthouse",
      description: "South Île de Ré approach",
      colorHex: "#FF9500",
      isVisible: true,
      coordinate: CLLocationCoordinate2D(latitude: 46.1336, longitude: -1.2739),
      timestamp: Date.now.addingTimeInterval(-3600)
    )
    try await WaypointService(databaseManager: dbManager).saveWaypoint(userWaypoint)
    try await dbManager.write { db in
      try ActiveNavigationRecord(
        waypoint_id: "user-wpt-chauveau",
        originCoordinate: nil,
        activatedAt: Date.now.addingTimeInterval(-3600)
      ).insert(db)
    }
    isolatedDefaults.defaults.set(false, forKey: "isCOGVectorEnabled")
    isolatedDefaults.defaults.set(21600.0, forKey: "cogVectorTimeHorizonSeconds")

    var scenario = ScreenshotScenario.default
    scenario.legOriginSettleDelay = .milliseconds(50)

    var overrides = try makeTestOverrides(userDefaults: isolatedDefaults.defaults)
    overrides.partnerSecretService = partnerSecretService
    overrides.authSession = authSession
    overrides.keychainManager = mockKeychain
    overrides.useDatabaseManager(dbManager)
    // Leave `positioningService` unset so `bootstrap()` selects `SimulatedPositioningService(scenario:)`.
    overrides.positioningService = nil
    overrides.screenshotScenario = scenario

    let env = AppEnvironment(overrides: overrides)

    await env.bootstrap()

    guard case .ready(let container) = env.state else {
      Issue.record("AppEnvironment failed to reach .ready in sensor simulation mode")
      return
    }

    // 0. User preferences (predictor vector, HUD metrics, disclaimer) and persisted active Go To must remain untouched.
    #expect(container.activeNavigationService.goToWaypointID == "user-wpt-chauveau")
    #expect(container.preferencesService.isCOGVectorEnabled == false)
    #expect(container.preferencesService.cogVectorTimeHorizon == .sixHours)
    #expect(isolatedDefaults.defaults.object(forKey: "hasAcceptedDisclaimer") == nil)
    #expect(isolatedDefaults.defaults.object(forKey: "sillage.telemetry.activeMetrics") == nil)

    // 1. Permissions should all be forced to .authorized
    #expect(container.permissionService.locationStatus == .authorized)
    #expect(container.permissionService.motionStatus == .authorized)
    #expect(container.permissionService.notificationStatus == .authorized)

    // 2. Wait for the initial leg origin fix + vessel fix to settle. XTE stays 0 until the leg origin settles,
    //    so wait for a non-zero XTE rather than a merely non-nil one.
    try await waitUntil {
      guard let coord = container.instrumentDampingService.state?.coordinate,
            let xte = container.activeNavigationService.crossTrackError?.converted(to: .marineNauticalMiles).value
      else { return false }
      return abs(coord.latitude - scenario.vesselCoordinate.latitude) < 0.0001
        && abs(xte) > 0.001
        && container.barometerViewModel.formattedTrend != nil
    }

    // 3. Verify GPS, SOG, COG on InstrumentDampingService and BTW, RNG, XTE on ActiveNavigationService
    let currentCoord = try #require(container.instrumentDampingService.state?.coordinate)
    #expect(abs(currentCoord.latitude - scenario.vesselCoordinate.latitude) < 0.0001)
    #expect(abs(currentCoord.longitude - scenario.vesselCoordinate.longitude) < 0.0001)

    let sogKnots = try #require(container.instrumentDampingService.state?.smoothedSOG?.converted(to: .knots).value)
    #expect(abs(sogKnots - 6.4) < 0.05)

    let cogDegrees = try #require(container.instrumentDampingService.state?.smoothedCOG?.normalizedDegrees)
    #expect(abs(cogDegrees - 258.0) < 0.5)

    #expect(container.activeNavigationService.bearingToWaypoint != nil)
    #expect(container.activeNavigationService.rangeToWaypoint != nil)
    let xteNM = try #require(container.activeNavigationService.crossTrackError?.converted(to: .marineNauticalMiles).value)
    #expect(abs(xteNM) > 0.001)

    // 4. Verify user's Waypoint + 4 seeded demo Waypoints and 2 seeded demo Tracks, with user's Active GoTo preserved
    #expect(container.waypointService.currentWaypoints.count == 5)
    #expect(container.activeNavigationService.goToWaypointID == "user-wpt-chauveau")
    var observedTracks: [TrackSession] = []
    for await sessions in container.trackService.observeTrackSessions() {
      observedTracks = sessions
      break
    }
    #expect(observedTracks.count == 2)

    // 5. Verify Barometer pressure, 3h trend, and continuous 7-day chart history (single connected segment)
    #expect(container.barometerViewModel.formattedPressure != nil)
    #expect(container.barometerViewModel.formattedTrend != nil)
    #expect(container.barometerViewModel.chartData.count > 2500)
    #expect(Set(container.barometerViewModel.chartData.map(\.segmentId)).count == 1)

    // 6. Verify Device Battery in SecondaryTelemetryViewModel
    let batteryItem = container.secondaryTelemetryViewModel.items.first(where: { $0.id == "BATTERY" })
    #expect(batteryItem?.value == "88%")
    #expect(batteryItem?.isPlaceholder == false)

    // 7. Verify cleanup removes only seeded demo tracks/waypoints while keeping user-created waypoints intact
    try await ScreenshotBootstrapper.removeSeededTracksAndWaypoints(from: dbManager)
    let remainingWaypoints = try await container.waypointService.fetchWaypoints()
    #expect(remainingWaypoints.map(\.id) == ["user-wpt-chauveau"])
    var remainingTracks: [TrackSession] = []
    for await sessions in container.trackService.observeTrackSessions() {
      remainingTracks = sessions
      break
    }
    #expect(remainingTracks.isEmpty)
  }

  @Test("CLI parser supports independent -simulate-gps and -simulate-baro flags")
  func testPresetParsingAndAnchorageScenario() {
    #expect(ScreenshotScenario.parse(from: ["Sillage"]) == nil)

    // Independent -simulate-gps
    let gpsSailingOnly = ScreenshotScenario.parse(from: ["Sillage", "-simulate-gps", "sailing"])
    #expect(gpsSailingOnly?.gpsPreset == .sailing)
    #expect(gpsSailingOnly?.baroPreset == nil)

    let gpsAnchorageOnly = ScreenshotScenario.parse(from: ["Sillage", "-simulate-gps", "anchorage"])
    #expect(gpsAnchorageOnly?.gpsPreset == .anchorage)
    #expect(gpsAnchorageOnly?.baroPreset == nil)
    #expect(gpsAnchorageOnly?.swingCoordinates.count == 13)

    let gpsMouillageAlias = ScreenshotScenario.parse(from: ["Sillage", "-simulate-gps=mouillage"])
    #expect(gpsMouillageAlias?.gpsPreset == .anchorage)
    #expect(gpsMouillageAlias?.baroPreset == nil)

    // Independent -simulate-baro
    let baroCalmOnly = ScreenshotScenario.parse(from: ["Sillage", "-simulate-baro", "calm"])
    #expect(baroCalmOnly?.gpsPreset == nil)
    #expect(baroCalmOnly?.baroPreset == .calm)

    let baroStormOnly = ScreenshotScenario.parse(from: ["Sillage", "-simulate-baro", "storm"])
    #expect(baroStormOnly?.gpsPreset == nil)
    #expect(baroStormOnly?.baroPreset == .storm)

    // Combined --simulate-gps, --simulate-baro, and --simulate-tracks (both -- and - supported)
    let combined = ScreenshotScenario.parse(from: [
      "Sillage",
      "--simulate-gps", "anchorage",
      "--simulate-baro", "storm",
      "--simulate-tracks"
    ])
    #expect(combined?.gpsPreset == .anchorage)
    #expect(combined?.baroPreset == .storm)
    #expect(combined?.simulateTracksAndWaypoints == true)

    let tracksOnly = ScreenshotScenario.parse(from: ["Sillage", "--simulate-tracks"])
    #expect(tracksOnly?.gpsPreset == nil)
    #expect(tracksOnly?.baroPreset == nil)
    #expect(tracksOnly?.simulateTracksAndWaypoints == true)
  }

  @Test("CLI parser decodes --screenshot-config JSON and resolves per-shot presets")
  func testConfigDrivenScreenshotParsing() throws {
    let json = """
    {
      "locale": "en-US",
      "appleLanguage": "en",
      "appleLocale": "en_US",
      "regionName": "San Francisco Bay",
      "chart": { "type": "geoGarage", "layerId": "noaa" },
      "vessel": {
        "legOrigin": { "lat": 37.8240, "lon": -122.4350 },
        "coordinate": { "lat": 37.8310, "lon": -122.4480 },
        "sogKnots": 6.8,
        "cogDeg": 286.0,
        "horizontalAccuracyMeters": 3.0
      },
      "waypoints": [
        {
          "id": "golden-gate",
          "name": "Golden Gate Channel",
          "description": "Main span approach",
          "colorHex": "#FF9500",
          "lat": 37.8200,
          "lon": -122.4785
        }
      ],
      "track": {
        "id": "us-sfbay",
        "name": "Marina Green -> Central Bay",
        "description": "Test track",
        "startLocation": "Marina",
        "endLocation": "Central Bay",
        "colorHex": "#00E5FF",
        "start": { "lat": 37.8120, "lon": -122.4320 },
        "end": { "lat": 37.8310, "lon": -122.4480 },
        "durationMinutes": 35
      },
      "shots": {
        "01-navigation": {
          "type": "navigation",
          "targetWaypointId": "golden-gate",
          "camera": { "lat": 37.8290, "lon": -122.4520, "zoom": 12.4 }
        },
        "02-anchor": {
          "type": "anchor",
          "anchor": { "lat": 37.8680, "lon": -122.4364 },
          "radiusMeters": 35,
          "swingRadiusMeters": 22,
          "camera": { "lat": 37.8673, "lon": -122.4364, "zoom": 16.5 }
        },
        "04-barometer": {
          "type": "barometer",
          "preset": "storm",
          "camera": { "lat": 37.8290, "lon": -122.4520, "zoom": 12.4 }
        }
      }
    }
    """

    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("test-screenshot-config-\(UUID().uuidString).json")
    try Data(json.utf8).write(to: tempURL)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let navScenario = try #require(
      ScreenshotScenario.parse(from: [
        "Sillage",
        "--screenshot-config", tempURL.path,
        "--screenshot-shot", "01-navigation",
        "--screenshot-ready-file", "/tmp/ready.txt"
      ])
    )
    #expect(navScenario.gpsPreset == .sailing)
    #expect(navScenario.baroPreset == .calm)
    #expect(navScenario.waypoints.count == 1)
    #expect(navScenario.shotRequest?.shotID == "01-navigation")
    #expect(navScenario.shotRequest?.config.chart.type == .geoGarage)
    #expect(navScenario.shotRequest?.config.chart.layerId == "noaa")
    #expect(navScenario.shotRequest?.readyFilePath == "/tmp/ready.txt")

    let anchorScenario = try #require(
      ScreenshotScenario.parse(from: [
        "Sillage",
        "--screenshot-config=\(tempURL.path)",
        "--screenshot-shot=02-anchor"
      ])
    )
    #expect(anchorScenario.gpsPreset == .anchorage)
    #expect(anchorScenario.swingCoordinates.count == 13)
    let anchorStore = ScreenshotBootstrapper.makeIsolatedAnchorStateStore(for: anchorScenario)
    let anchorSession = anchorStore.loadSession()
    #expect(anchorSession.status == .armed)
    #expect(anchorSession.activeWatch?.swingHistory.count == 13)

    let baroScenario = try #require(
      ScreenshotScenario.parse(from: [
        "Sillage",
        "--screenshot-config", tempURL.path,
        "--screenshot-shot", "04-barometer"
      ])
    )
    #expect(baroScenario.baroPreset == .storm)
  }

  @Test("Config-driven preferences apply GeoGarage layer when configured and fall back to OpenSeaMap otherwise")
  func testApplyPreferencesGeoGarageAndFallback() throws {
    let config = ScreenshotConfig(
      locale: "en-US",
      appleLanguage: "en",
      appleLocale: "en_US",
      regionName: "San Francisco Bay",
      chart: ScreenshotChartConfig(type: .geoGarage, layerId: "noaa", fileName: nil),
      vessel: ScreenshotVesselConfig(
        legOrigin: ScreenshotCoordinate(lat: 37.8240, lon: -122.4350),
        coordinate: ScreenshotCoordinate(lat: 37.8310, lon: -122.4480),
        sogKnots: 6.8,
        cogDeg: 286.0,
        horizontalAccuracyMeters: 3.0
      ),
      waypoints: [],
      track: ScreenshotTrackConfig(
        id: "us-sfbay",
        name: "SF Bay",
        description: "Test",
        startLocation: "Marina",
        endLocation: "Bay",
        colorHex: "#00E5FF",
        start: ScreenshotCoordinate(lat: 37.8120, lon: -122.4320),
        end: ScreenshotCoordinate(lat: 37.8310, lon: -122.4480),
        durationMinutes: 35
      ),
      shots: [
        "01-navigation": ScreenshotShotConfig(
          type: .navigation,
          targetWaypointId: "golden-gate",
          target: nil,
          anchor: nil,
          radiusMeters: nil,
          swingRadiusMeters: nil,
          points: nil,
          aimAt: nil,
          preset: nil,
          pinA: nil,
          pinB: nil,
          bounds: nil,
          camera: ScreenshotCamera(lat: 37.8290, lon: -122.4520, zoom: 12.4)
        )
      ]
    )
    let shot = try #require(config.shots["01-navigation"])
    let request = ScreenshotShotRequest(config: config, shotID: "01-navigation", shot: shot, readyFilePath: nil)

    let configuredDefaults = IsolatedUserDefaults(prefix: "ScreenshotPrefsConfigured")
    defer { configuredDefaults.tearDown() }
    let configuredPrefs = PreferencesService(defaults: configuredDefaults.defaults)
    ScreenshotBootstrapper.applyPreferences(
      for: request,
      to: configuredPrefs,
      configuration: AppConfiguration(geoGarageClientID: "test-client")
    )
    #expect(configuredPrefs.savedChartSource == "remoteGeoGarage")
    #expect(configuredPrefs.savedGeoGarageLayerID == "noaa")
    #expect(configuredPrefs.isOpenSeaMapOverlayEnabled == false)
    #expect(configuredPrefs.gloveModeEnabled == false)
    #expect(configuredPrefs.displayedTrackSessionID == "us-sfbay")

    let unconfiguredDefaults = IsolatedUserDefaults(prefix: "ScreenshotPrefsFallback")
    defer { unconfiguredDefaults.tearDown() }
    let fallbackPrefs = PreferencesService(defaults: unconfiguredDefaults.defaults)
    ScreenshotBootstrapper.applyPreferences(
      for: request,
      to: fallbackPrefs,
      configuration: AppConfiguration(geoGarageClientID: nil)
    )
    #expect(fallbackPrefs.savedChartSource == "openSeaMap")
    #expect(fallbackPrefs.savedGeoGarageLayerID == nil)
    #expect(fallbackPrefs.isOpenSeaMapOverlayEnabled == true)
  }

  @Test("Config-driven navigation and anchor shots start immediately on target fix with pre-seeded DB state")
  func testConfigDrivenImmediateFixAndPreSeededNavigation() async throws {
    let config = ScreenshotConfig(
      locale: "fr-FR",
      appleLanguage: "fr",
      appleLocale: "fr_FR",
      regionName: "La Rochelle",
      chart: ScreenshotChartConfig(type: .openSeaMap, layerId: nil, fileName: nil),
      vessel: ScreenshotVesselConfig(
        legOrigin: ScreenshotCoordinate(lat: 46.1400, lon: -1.2000),
        coordinate: ScreenshotCoordinate(lat: 46.1365, lon: -1.2150),
        sogKnots: 6.4,
        cogDeg: 258.0,
        horizontalAccuracyMeters: 3.2
      ),
      waypoints: [
        ScreenshotWaypointConfig(
          id: "chauveau",
          name: "Phare de Chauveau",
          description: "Cardinale sud",
          colorHex: "#FF9500",
          lat: 46.1336,
          lon: -1.2739
        )
      ],
      track: ScreenshotTrackConfig(
        id: "fr-pertuis",
        name: "La Rochelle -> Pertuis",
        description: "Test",
        startLocation: "La Rochelle",
        endLocation: "Pertuis",
        colorHex: "#00E5FF",
        start: ScreenshotCoordinate(lat: 46.1475, lon: -1.1685),
        end: ScreenshotCoordinate(lat: 46.1365, lon: -1.2150),
        durationMinutes: 42
      ),
      shots: [
        "01-navigation": ScreenshotShotConfig(
          type: .navigation,
          targetWaypointId: "chauveau",
          target: nil,
          anchor: nil,
          radiusMeters: nil,
          swingRadiusMeters: nil,
          points: nil,
          aimAt: nil,
          preset: nil,
          pinA: nil,
          pinB: nil,
          bounds: nil,
          camera: ScreenshotCamera(lat: 46.1370, lon: -1.2300, zoom: 12.2)
        ),
        "02-anchor": ScreenshotShotConfig(
          type: .anchor,
          targetWaypointId: nil,
          target: nil,
          anchor: ScreenshotCoordinate(lat: 46.1627, lon: -1.2678),
          radiusMeters: 35,
          swingRadiusMeters: 24,
          points: nil,
          aimAt: nil,
          preset: nil,
          pinA: nil,
          pinB: nil,
          bounds: nil,
          camera: ScreenshotCamera(lat: 46.1620, lon: -1.2678, zoom: 16.5)
        )
      ]
    )

    // 1. Navigation shot: pre-seeds ActiveNavigationRecord with originCoordinate and emits live SOG/COG immediately.
    let navShot = try #require(config.shots["01-navigation"])
    let navRequest = ScreenshotShotRequest(config: config, shotID: "01-navigation", shot: navShot, readyFilePath: nil)
    let navScenario = ScreenshotScenario.from(request: navRequest)

    let dbManager = try DatabaseManager.inMemory()
    try await ScreenshotBootstrapper.seedTracksAndWaypoints(navScenario, into: dbManager)
    let persistedNav = try await dbManager.reader.read { db in
      try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)
    }
    let navRecord = try #require(persistedNav)
    #expect(navRecord.waypoint_id == "chauveau")
    let originCoord = try #require(navRecord.originCoordinate)
    #expect(abs(originCoord.latitude - 46.1400) < 0.0001)
    #expect(abs(originCoord.longitude - (-1.2000)) < 0.0001)

    let navPos = SimulatedPositioningService(scenario: navScenario)
    let initialNavFix = try #require(navPos.lastKnownLocation)
    #expect(abs(initialNavFix.coordinate.latitude - 46.1365) < 0.0001)
    #expect(initialNavFix.speedOverGround != nil)
    #expect(initialNavFix.courseOverGround != nil)

    // 2. Anchor shot: starts directly at the end of the pre-seeded swing arc (never jumping to center or arc[0]).
    let anchorShot = try #require(config.shots["02-anchor"])
    let anchorRequest = ScreenshotShotRequest(config: config, shotID: "02-anchor", shot: anchorShot, readyFilePath: nil)
    let anchorScenario = ScreenshotScenario.from(request: anchorRequest)
    let lastSwingCoord = try #require(anchorScenario.swingCoordinates.last)

    let anchorPos = SimulatedPositioningService(scenario: anchorScenario)
    let initialAnchorFix = try #require(anchorPos.lastKnownLocation)
    #expect(abs(initialAnchorFix.coordinate.latitude - lastSwingCoord.latitude) < 0.00001)
    #expect(abs(initialAnchorFix.coordinate.longitude - lastSwingCoord.longitude) < 0.00001)
  }

  @Test("removeSeededTracksAndWaypoints clears demo active_navigation under ON DELETE RESTRICT while keeping user Go To intact")
  func removeSeededTracksAndWaypointsRespectsRestrictFK() async throws {
    let db = try DatabaseManager.inMemory()

    let demoWpt = WaypointRecord(
      id: "screenshot-wpt-boyardville",
      name: "Boyardville",
      latitude_deg: 45.9667,
      longitude_deg: -1.2333,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let userWpt = WaypointRecord(
      id: "user-wpt-1",
      name: "My Harbor",
      latitude_deg: 46.15,
      longitude_deg: -1.16,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )

    // 1. Active Go To on a demo waypoint must be cleared cleanly so demo waypoint deletion succeeds.
    try await db.write { db in
      try demoWpt.insert(db)
      try userWpt.insert(db)
      try ActiveNavigationRecord(
        waypoint_id: demoWpt.id,
        originCoordinate: nil,
        activatedAt: Date(timeIntervalSince1970: 1_700_000_100)
      ).insert(db)
    }

    try await ScreenshotBootstrapper.removeSeededTracksAndWaypoints(from: db)

    try await db.reader.read { db in
      let remainingDemo = try WaypointRecord.fetchOne(db, key: demoWpt.id)
      let remainingUser = try WaypointRecord.fetchOne(db, key: userWpt.id)
      let remainingNav = try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)
      #expect(remainingDemo == nil)
      #expect(remainingUser != nil)
      #expect(remainingNav == nil)
    }

    // 2. Active Go To on a user waypoint must remain untouched when demo cleanup runs.
    try await db.write { db in
      try demoWpt.insert(db)
      try ActiveNavigationRecord(
        waypoint_id: userWpt.id,
        originCoordinate: nil,
        activatedAt: Date(timeIntervalSince1970: 1_700_000_200)
      ).insert(db)
    }

    try await ScreenshotBootstrapper.removeSeededTracksAndWaypoints(from: db)

    try await db.reader.read { db in
      let remainingDemo = try WaypointRecord.fetchOne(db, key: demoWpt.id)
      #expect(remainingDemo == nil)
      let activeNav = try #require(try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID))
      #expect(activeNav.waypoint_id == userWpt.id)
    }
  }
}
#endif

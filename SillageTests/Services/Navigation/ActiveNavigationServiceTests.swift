//
//  ActiveNavigationServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-11-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
import Foundation
import CoreLocation
import GRDB
@testable import Sillage

@Suite("Active Navigation Service Tests")
@MainActor
struct ActiveNavigationServiceTests {

  // Four points on one parallel, 0.1° of longitude (~7.7 km) apart: far beyond the 0.1 nm arrival radius.
  private static let routeLongitudes = [-1.40, -1.30, -1.20, -1.10]

  // MARK: - Helpers & Harness

  @MainActor
  private final class Harness {
    final class StateBox { var state: InstrumentState? }
    final class HeartbeatRecorder { var requests: [Bool] = [] }

    let box = StateBox()
    let db: DatabaseManager
    let routeService: RouteService
    let service: ActiveNavigationService
    let continuation: AsyncStream<InstrumentState>.Continuation
    var routeEvents: [ActiveRouteEvent] = []
    var activations: [ActiveNavigationActivation] = []
    var eventsTask: Task<Void, Never>?
    var activationsTask: Task<Void, Never>?
    let heartbeat = HeartbeatRecorder()
    var heartbeatRequests: [Bool] { heartbeat.requests }

    init(db: DatabaseManager) async {
      self.db = db
      let (stream, continuation) = AsyncStream<InstrumentState>.makeStream()
      self.continuation = continuation
      let box = self.box
      let heartbeat = self.heartbeat
      routeService = RouteService(databaseManager: db)
      await routeService.start()
      service = ActiveNavigationService(
        databaseManager: db,
        routeService: routeService,
        currentInstrumentState: { box.state },
        observeInstrumentState: { stream },
        setPositioningHeartbeat: { heartbeat.requests.append($0) }
      )
      let eventStream = service.routeEvents
      eventsTask = Task { @MainActor [weak self] in
        for await event in eventStream { self?.routeEvents.append(event) }
      }
      let activationStream = service.navigationActivationStream
      activationsTask = Task { @MainActor [weak self] in
        for await activation in activationStream { self?.activations.append(activation) }
      }
      await service.start()
    }

    func send(_ state: InstrumentState) {
      box.state = state
      continuation.yield(state)
    }

    func tearDown() async {
      await service.flushPersistence()
      eventsTask?.cancel()
      activationsTask?.cancel()
      service.stop()
      routeService.stop()
    }
  }

  private static func makeState(
    coordinate: CLLocationCoordinate2D?,
    gpsState: GPSState,
    cog: Double = 90.0,
    timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)
  ) -> InstrumentState {
    InstrumentState(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      smoothedSOG: Measurement(value: 5.0, unit: .knots),
      smoothedCOG: Measurement(value: cog, unit: .degrees),
      courseState: .active,
      gpsState: gpsState,
      sensorTimestamp: timestamp,
      systemDate: timestamp
    )
  }

  private static func routeState(
    longitude: Double,
    latitude: Double = 46.0,
    gps: GPSState = .active,
    cog: Double = 90.0
  ) -> InstrumentState {
    makeState(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      gpsState: gps,
      cog: cog
    )
  }

  private static func makeWaypoint(
    id: String = "wpt-dest",
    name: String = "Phare de Chauveau",
    coordinate: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.0)
  ) -> Waypoint {
    Waypoint(
      id: id,
      name: name,
      colorHex: "#FF9500",
      coordinate: coordinate,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
  }

  private func makeRoute(in harness: Harness) async throws -> Route {
    let points = Self.routeLongitudes.map {
      RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: $0))
    }
    return try await harness.routeService.createRoute(name: "Coastal", points: points)
  }

  private func persistedRouteProgress(_ db: DatabaseManager) async throws -> ActiveRoute? {
    try await db.reader.read { db in
      try ActiveRouteRecord.fetchOne(db, key: ActiveRouteRecord.singletonID)?.toDomain()
    }
  }

  // MARK: - Go To Lifecycle, Origin Locking & Persistence

  @Test("Stationary boat at pontoon with .active GPS locks origin immediately without waiting for new fix")
  func testStationaryPontoonImmediateOriginLock() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let target = Self.makeWaypoint()
    try await waypointService.saveWaypoint(target)

    let pontoonCoord = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1522)
    // Sensor timestamp is 60s BEFORE GoTo activation (stationary within distanceFilter)
    let stationaryFix = Self.makeState(
      coordinate: pontoonCoord,
      gpsState: .active,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )

    let (stream, _) = AsyncStream<InstrumentState>.makeStream()
    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { stationaryFix },
      observeInstrumentState: { stream },
      dateProvider: { Date(timeIntervalSince1970: 1_700_000_060) }
    )
    await service.start()
    defer { service.stop() }

    try await service.setDestination(waypointID: target.id)

    let leg = try #require(service.activeLeg)
    #expect(leg.originCoordinate == pontoonCoord)
    #expect(service.bearingToWaypoint != nil)
    #expect(service.rangeToWaypoint != nil)
    let initialXTE = try #require(service.crossTrackError?.converted(to: .meters).value)
    #expect(abs(initialXTE) < 0.01)

    // Verify atomic persistence in SQLite
    let record = try await db.reader.read { dbConn in
      try ActiveNavigationRecord.fetchOne(dbConn, key: ActiveNavigationRecord.singletonID)
    }
    #expect(record?.originCoordinate == pontoonCoord)
  }

  @Test("A Go To leg requests the unfiltered positioning heartbeat while active and releases it when cleared")
  func testGoToRequestsPositioningHeartbeat() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let target = Self.makeWaypoint()
    try await waypointService.saveWaypoint(target)

    final class Recorder { var requests: [Bool] = [] }
    let recorder = Recorder()
    let (stream, _) = AsyncStream<InstrumentState>.makeStream()
    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { nil },
      observeInstrumentState: { stream },
      setPositioningHeartbeat: { recorder.requests.append($0) }
    )
    await service.start()
    defer { service.stop() }

    try await service.setDestination(waypointID: target.id)
    #expect(recorder.requests == [true])

    try await service.stopGoTo()
    #expect(recorder.requests == [true, false])
  }

  @Test("Deferred origin lock ignores .lost/.degraded/.stale and locks on first .active fix, surviving app restart")
  func testDeferredOriginLockAndAppRestartStatePreservation() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let target = Self.makeWaypoint(
      id: "wpt-offshore",
      coordinate: CLLocationCoordinate2D(latitude: 46.00, longitude: -1.00)
    )
    try await waypointService.saveWaypoint(target)

    var currentState: InstrumentState? = Self.makeState(
      coordinate: CLLocationCoordinate2D(latitude: 48.85, longitude: 2.35), // Cached old coordinate while GPS is .lost!
      gpsState: .lost
    )
    let (stream, continuation) = AsyncStream<InstrumentState>.makeStream()

    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { currentState },
      observeInstrumentState: { stream }
    )
    await service.start()

    // 1. Activate indoors while GPS is .lost -> must NOT lock onto cached Paris coordinate
    try await service.setDestination(waypointID: target.id)
    #expect(service.activeLeg?.waypoint.id == target.id)
    #expect(service.activeLeg?.originCoordinate == nil)
    #expect(service.bearingToWaypoint == nil)
    #expect(service.rangeToWaypoint == nil)
    #expect(service.crossTrackError == nil)

    // 2. Receive a .degraded fix -> computes BTW & RNG, but still refuses to lock origin (XTE == nil)
    let degradedCoord = CLLocationCoordinate2D(latitude: 46.00, longitude: -1.25)
    let degradedState = Self.makeState(coordinate: degradedCoord, gpsState: .degraded)
    currentState = degradedState
    continuation.yield(degradedState)
    try await waitUntil { service.bearingToWaypoint != nil }
    #expect(service.activeLeg?.originCoordinate == nil)
    #expect(service.crossTrackError == nil)

    // 3. Receive first .active fix at leg origin -> locks origin immediately and persists to SQLite
    let trueOrigin = CLLocationCoordinate2D(latitude: 46.00, longitude: -1.20)
    let firstActiveState = Self.makeState(coordinate: trueOrigin, gpsState: .active)
    currentState = firstActiveState
    continuation.yield(firstActiveState)
    try await waitUntil { service.activeLeg?.originCoordinate == trueOrigin }
    await service.flushPersistence()

    let persisted = try await db.reader.read { dbConn in
      try ActiveNavigationRecord.fetchOne(dbConn, key: ActiveNavigationRecord.singletonID)
    }
    #expect(persisted?.originCoordinate == trueOrigin)

    // 4. Vessel drifts 0.03° (~3.3 km) north of the leg
    let driftedCoord = CLLocationCoordinate2D(latitude: 46.03, longitude: -1.10)
    let driftedState = Self.makeState(coordinate: driftedCoord, gpsState: .active)
    currentState = driftedState
    continuation.yield(driftedState)
    try await waitUntil {
      guard let xte = service.crossTrackError?.converted(to: .meters).value else { return false }
      return abs(xte) > 2500.0
    }
    let preKillXTE = try #require(service.crossTrackError)
    #expect(service.activeLeg?.originCoordinate == trueOrigin)

    // 5. GPS temporarily drops to .lost mid-passage -> metrics return nil, origin stays locked in DB
    let midPassageLost = Self.makeState(coordinate: driftedCoord, gpsState: .lost)
    currentState = midPassageLost
    continuation.yield(midPassageLost)
    try await waitUntil { service.crossTrackError == nil }
    #expect(service.bearingToWaypoint == nil)
    #expect(service.rangeToWaypoint == nil)
    #expect(service.activeLeg?.originCoordinate == trueOrigin)

    service.stop()

    // 6. Simulate iOS killing and relaunching Sillage at `driftedCoord` -> XTE must NOT reset to 0!
    let (restartedStream, _) = AsyncStream<InstrumentState>.makeStream()
    let restartedService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { driftedState },
      observeInstrumentState: { restartedStream }
    )

    var emittedOnColdStart = false
    let activationCheckTask = Task { @MainActor in
      for await _ in restartedService.navigationActivationStream {
        emittedOnColdStart = true
      }
    }

    await restartedService.start()
    defer {
      activationCheckTask.cancel()
      restartedService.stop()
    }

    #expect(restartedService.activeLeg?.originCoordinate == trueOrigin)
    #expect(restartedService.crossTrackError == preKillXTE)
    #expect(emittedOnColdStart == false)
  }

  @Test("Cold-start Go To with unlocked origin locks immediately when GPS is already .active and persists to SQLite")
  func testColdStartUnlockedGoToOriginLocksOnActiveGPS() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let target = Self.makeWaypoint(id: "wpt-cold-unlock")
    try await waypointService.saveWaypoint(target)

    // Seed an active Go To leg persisted without a locked origin (e.g., activated indoors before relaunch).
    try await db.write { dbConn in
      let record = ActiveNavigationRecord(
        waypoint_id: target.id,
        originCoordinate: nil,
        activatedAt: Date(timeIntervalSince1970: 1_700_000_000)
      )
      try record.save(dbConn)
    }

    let boatCoord = CLLocationCoordinate2D(latitude: 46.02, longitude: -1.18)
    let activeState = Self.makeState(coordinate: boatCoord, gpsState: .active)
    let (stream, _) = AsyncStream<InstrumentState>.makeStream()

    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { activeState },
      observeInstrumentState: { stream }
    )

    await service.start()
    defer { service.stop() }

    // Locked immediately in memory upon hydration without waiting for a new GPS emission.
    #expect(service.activeLeg?.waypoint.id == target.id)
    #expect(service.activeLeg?.originCoordinate == boatCoord)
    let initialXTE = try #require(service.crossTrackError?.converted(to: .meters).value)
    #expect(abs(initialXTE) < 0.01)

    // Persisted through `persistenceTask`.
    await service.flushPersistence()
    let persisted = try await db.reader.read { dbConn in
      try ActiveNavigationRecord.fetchOne(dbConn, key: ActiveNavigationRecord.singletonID)
    }
    #expect(persisted?.originCoordinate == boatCoord)
    #expect(service.activeLeg?.originCoordinate == boatCoord)
  }

  @Test("Active Go To target cannot be deleted, moved (even sub-meter), or hidden until Go To stops; metadata edits remain allowed")
  func testActiveGoToTargetLocksDeletionMoveAndVisibility() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let originalCoord = CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    let target = Waypoint(
      id: "wpt-locked-goto",
      name: "Phare des Baleines",
      description: "Initial description",
      colorHex: "#007AFF",
      isVisible: false,
      coordinate: originalCoord
    )
    try await waypointService.saveWaypoint(target)

    let activeState = Self.makeState(
      coordinate: CLLocationCoordinate2D(latitude: 46.05, longitude: -1.15),
      gpsState: .active
    )
    let (stream, _) = AsyncStream<InstrumentState>.makeStream()
    let navService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      currentInstrumentState: { activeState },
      observeInstrumentState: { stream }
    )
    await navService.start()
    defer { navService.stop() }

    try await navService.setDestination(waypointID: target.id)
    #expect(navService.goToWaypointID == target.id)
    let initialRange = try #require(navService.rangeToWaypoint)

    // 1. Deletion is rejected atomically in the write transaction and active Go To stays intact.
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.deleteWaypoint(id: target.id)
    }
    #expect(navService.goToWaypointID == target.id)
    #expect(navService.rangeToWaypoint == initialRange)

    // 2. Coordinate moves (both >= 1 m and sub-meter < 1 m) are rejected atomically.
    let largeMove = Waypoint(
      id: target.id,
      name: target.name,
      isVisible: target.isVisible,
      coordinate: CLLocationCoordinate2D(latitude: 46.20, longitude: -1.20)
    )
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.saveWaypoint(largeMove)
    }
    let subMeterMove = Waypoint(
      id: target.id,
      name: target.name,
      isVisible: target.isVisible,
      coordinate: CLLocationCoordinate2D(latitude: originalCoord.latitude + 0.000002, longitude: originalCoord.longitude)
    )
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.saveWaypoint(subMeterMove)
    }

    // 3. Mutating persisted visibility while active is rejected both via setWaypointVisibility and saveWaypoint.
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.setWaypointVisibility(id: target.id, isVisible: true)
    }
    let visibilityFlip = Waypoint(
      id: target.id,
      name: target.name,
      isVisible: true,
      coordinate: originalCoord
    )
    await #expect(throws: WaypointError.activeGoToTarget) {
      try await waypointService.saveWaypoint(visibilityFlip)
    }

    // 4. Metadata-only save preserving coordinates and `isVisible == false` unchanged succeeds.
    let renamed = Waypoint(
      id: target.id,
      name: "Baleines Renamed",
      description: "Updated note",
      colorHex: "#FF9500",
      isVisible: false,
      coordinate: originalCoord
    )
    try await waypointService.saveWaypoint(renamed)
    try await waitUntil { navService.activeLeg?.waypoint.name == "Baleines Renamed" }
    let persistedAfterRename = try #require(try await waypointService.fetchWaypoint(id: target.id))
    #expect(persistedAfterRename.coordinate == originalCoord)
    #expect(!persistedAfterRename.isVisible)

    // 5. Stopping Go To releases the lock so deletion succeeds cleanly.
    try await navService.stopGoTo()
    try await waypointService.deleteWaypoint(id: target.id)
    #expect(try await waypointService.fetchWaypoint(id: target.id) == nil)
  }

  // MARK: - Chart Camera Framing

  @Test("ChartViewModel frames camera on explicit GoTo and route activation while preserving saved camera on cold start")
  func testChartViewModelColdStartVsExplicitActivationCameraFraming() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    defer { routeService.stop() }

    let target = Self.makeWaypoint(id: "wpt-camera")
    try await waypointService.saveWaypoint(target)
    let route = try await routeService.createRoute(
      name: "Framing Route",
      points: Self.routeLongitudes.map { RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: $0)) }
    )
    try await waitUntil { routeService.route(id: route.id) != nil }

    let positioningService = MockPositioningService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: instrumentDampingService
    )
    // Pre-persist an active leg BEFORE ChartViewModel / ChartOverlayViewModel are constructed (simulating cold start)
    try await activeNavigationService.setDestination(waypointID: target.id)

    let preferencesService = MockPreferencesService()
    preferencesService.lastMapTrackingMode = .courseUp
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: DefaultBackgroundMonitoringService(positioningService: positioningService),
      stateStore: MockAnchorStateStore()
    )

    let chartVM = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )
    let overlayVM = ChartOverlayViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )
    overlayVM.start()
    defer { overlayVM.stop() }

    // 1. Cold start: visual state is hydrated, but trackingMode (.courseUp) is preserved!
    #expect(overlayVM.activeTargetVisualState?.visualState.id == target.id)
    #expect(chartVM.trackingMode == .courseUp)

    // 2. Explicit user GoTo activation at runtime: switches trackingMode to .free and emits camera move event
    final class EventBox {
      var events: [CameraMoveEvent] = []
    }
    let box = EventBox()
    let cameraStream = chartVM.cameraMoveStream
    let collector = Task { @MainActor in
      for await event in cameraStream {
        box.events.append(event)
      }
    }
    defer { collector.cancel() }

    // Publish an unsaved shifted editPreview before explicit Go To activation: camera framing must target the
    // persisted coordinate, never the unsaved preview coordinate (`SAFETY_INVARIANTS.md` §4).
    waypointService.setEditPreview(WaypointEditPreview(
      waypointID: target.id,
      name: target.name,
      coordinate: CLLocationCoordinate2D(latitude: 48.85, longitude: 2.35),
      colorHex: target.colorHex,
      isVisible: target.isVisible
    ))
    try await activeNavigationService.setDestination(waypointID: target.id)
    try await waitUntil { box.events.count == 1 }

    if case .center(let framedCoord, _, _, _) = box.events.first {
      #expect(framedCoord == target.coordinate)
    } else {
      Issue.record("Expected .center camera framing on persisted Go To target coordinate")
    }
    #expect(chartVM.trackingMode == .free)
    #expect(preferencesService.lastMapTrackingMode == .free)

    // 3. Explicit route start also frames via the same activation stream
    chartVM.trackingMode = .northUp
    try await activeNavigationService.startRoute(
      routeID: route.id,
      direction: .forward,
      startIndex: 0,
      replacingActiveNavigation: true
    )
    try await waitUntil { box.events.count == 2 }

    #expect(chartVM.trackingMode == .free)
    #expect(preferencesService.lastMapTrackingMode == .free)
  }

  @Test("ChartViewModel and ChartOverlayViewModel ignore cached coordinate when GPS is .lost during GoTo activation")
  func testChartViewModelIgnoresDeadGPSCoordinateOnActivationAndBearingLine() async throws {
    let db = try DatabaseManager.inMemory()
    let waypointService = WaypointService(databaseManager: db)
    let routeService = RouteService(databaseManager: db)
    let target = Self.makeWaypoint(
      id: "wpt-dead-gps",
      coordinate: CLLocationCoordinate2D(latitude: 46.15, longitude: -1.16)
    )
    try await waypointService.saveWaypoint(target)

    let positioningService = MockPositioningService()
    let instrumentDampingService = InstrumentDampingService(positioningService: positioningService)
    instrumentDampingService.start()
    defer { instrumentDampingService.stop() }

    // 1. Emit an active fix in Paris, then immediately transition to .lost so damping retains a dead cached coordinate
    let staleParisFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522),
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      // Must be recent: the damping service flags a fix older than its stale threshold as `.stale`, not `.active`.
      timestamp: Date()
    )
    positioningService.yieldLocation(.active(staleParisFix))
    try await waitUntil { instrumentDampingService.state?.gpsState == .active }

    enum SimulatedGPSError: Error { case signalLost }
    positioningService.yieldLocation(.lost(SimulatedGPSError.signalLost))
    try await waitUntil { instrumentDampingService.state?.gpsState == .lost }
    // Precondition: InstrumentDampingService still holds the cached Paris coordinate while gpsState == .lost
    #expect(instrumentDampingService.state?.coordinate != nil)

    let activeNavigationService = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: instrumentDampingService
    )
    await activeNavigationService.start()
    defer { activeNavigationService.stop() }

    let preferencesService = MockPreferencesService()
    let permissionService = PermissionService(positioningService: positioningService, notificationService: LocalNotificationService())
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: preferencesService,
      notificationService: LocalNotificationService(),
      permissionService: permissionService,
      backgroundMonitoringService: DefaultBackgroundMonitoringService(positioningService: positioningService),
      stateStore: MockAnchorStateStore()
    )

    let chartVM = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )
    let overlayVM = ChartOverlayViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: preferencesService,
      anchorService: anchorService,
      databaseManager: db,
      waypointService: waypointService,
      activeNavigationService: activeNavigationService
    )

    final class EventBox {
      var lastEvent: CameraMoveEvent?
    }
    let box = EventBox()
    let cameraStream = chartVM.cameraMoveStream
    let collector = Task { @MainActor in
      for await event in cameraStream {
        box.lastEvent = event
      }
    }
    defer { collector.cancel() }

    // 2. Activate GoTo while GPS is .lost: must emit `.center` on waypoint (NOT `.fitBounds` to dead Paris coord)
    //    and bearingLineVisualState must stay nil!
    try await activeNavigationService.setDestination(waypointID: target.id)
    try await waitUntil { box.lastEvent != nil }

    if case .center(let centeredCoord, let zoom, let heading, _) = box.lastEvent {
      #expect(centeredCoord == target.coordinate)
      #expect(zoom == nil)
      #expect(heading == nil)
    } else {
      Issue.record("Expected CameraMoveEvent.center on target waypoint when GPS is .lost, got fitBounds/other")
    }
    #expect(overlayVM.bearingLineVisualState == nil)
  }

  // MARK: - Route Start, Persistence & Heartbeat

  @Test("Starting a route sets the progress, locks the geometry, persists it and emits activation")
  func startRoutePersistsAndLocks() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.45))

    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)
    await harness.service.flushPersistence()

    #expect(harness.service.activeRouteID == route.id)
    #expect(harness.routeService.lockedRouteID == route.id)
    let stored = try await persistedRouteProgress(harness.db)
    #expect(stored?.routeID == route.id)
    #expect(stored?.targetIndex == 0)
    try await waitUntil { harness.activations.count == 1 }
    if case .route(let resolved) = harness.activations.first {
      #expect(resolved.route.id == route.id)
    } else {
      Issue.record("Expected .route activation")
    }

    await harness.tearDown()
  }

  @Test("An active route requests the unfiltered positioning heartbeat, keeps it across mode switch, and releases when stopped")
  func routeRequestsPositioningHeartbeat() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-hb")
    try await waypointService.saveWaypoint(waypoint)

    harness.send(Self.routeState(longitude: -1.45))
    #expect(harness.heartbeatRequests.isEmpty)

    try await harness.service.setDestination(waypointID: waypoint.id)
    #expect(harness.heartbeatRequests == [true])

    // Switching directly from Go To to a route keeps the heartbeat continuously requested without dropping it.
    try await harness.service.startRoute(
      routeID: route.id,
      direction: .forward,
      startIndex: 0,
      replacingActiveNavigation: true
    )
    #expect(harness.heartbeatRequests == [true])

    try await harness.service.stopRoute()
    #expect(harness.heartbeatRequests == [true, false])

    await harness.tearDown()
  }

  @Test("A stale empty Go To snapshot delivered after setDestination never clears the leg nor drops the heartbeat")
  func staleEmptyGoToSnapshotKeepsHeartbeat() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-stale-nil")
    try await waypointService.saveWaypoint(waypoint)

    try await harness.service.setDestination(waypointID: waypoint.id)
    #expect(harness.heartbeatRequests == [true])

    // GRDB can read its initial (empty) snapshot before the Go To write commits and deliver it afterwards:
    // that late delivery used to clear the fresh leg and release the heartbeat ([true, false, true]).
    await harness.service.reconcileGoToLegWithDatabase()

    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.heartbeatRequests == [true])

    await harness.tearDown()
  }

  @Test("A stale Go To snapshot delivered after stopGoTo never resurrects the leg nor re-requests the heartbeat")
  func staleGoToSnapshotAfterStopDoesNotResurrect() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-stale-leg")
    try await waypointService.saveWaypoint(waypoint)

    try await harness.service.setDestination(waypointID: waypoint.id)
    try await harness.service.stopGoTo()
    #expect(harness.heartbeatRequests == [true, false])

    // Late delivery of the snapshot that still held the Go To row.
    await harness.service.reconcileGoToLegWithDatabase()

    #expect(!harness.service.isActive)
    #expect(harness.heartbeatRequests == [true, false])

    await harness.tearDown()
  }

  @Test("A Go To row deleted outside the service still ends the leg and releases the heartbeat")
  func externallyDeletedGoToEndsLeg() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-external")
    try await waypointService.saveWaypoint(waypoint)

    try await harness.service.setDestination(waypointID: waypoint.id)
    try await harness.db.write { db in
      _ = try ActiveNavigationRecord.deleteOne(db, key: ActiveNavigationRecord.singletonID)
    }
    await harness.service.reconcileGoToLegWithDatabase()

    #expect(!harness.service.isActive)
    #expect(harness.heartbeatRequests == [true, false])

    await harness.tearDown()
  }

  @Test("Concurrent Go To reconciliation alongside setDestination or stopGoTo converges and keeps the heartbeat steady")
  func concurrentReconcileAlongsideGoToTransitions() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-interleaved")
    try await waypointService.saveWaypoint(waypoint)

    // Launch setDestination and a reconciliation concurrently without awaiting between them.
    let startTask = Task { @MainActor in
      try await harness.service.setDestination(waypointID: waypoint.id)
    }
    let startReconcile = Task { @MainActor in
      await harness.service.reconcileGoToLegWithDatabase()
    }
    try await startTask.value
    await startReconcile.value

    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.heartbeatRequests == [true])

    // Same while stopping: the leg stays cleared and the heartbeat is never re-requested.
    let stopTask = Task { @MainActor in
      try await harness.service.stopGoTo()
    }
    let stopReconcile = Task { @MainActor in
      await harness.service.reconcileGoToLegWithDatabase()
    }
    try await stopTask.value
    await stopReconcile.value

    #expect(!harness.service.isActive)
    #expect(harness.heartbeatRequests == [true, false])

    await harness.tearDown()
  }

  @Test("A late Go To reconciliation after stop() never mutates state nor re-requests the positioning heartbeat")
  func reconcileAfterStopDoesNotMutateOrRequestHeartbeat() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let original = Self.makeWaypoint(id: "wpt-stop-reconcile", name: "Original")
    try await waypointService.saveWaypoint(original)

    try await harness.service.setDestination(waypointID: original.id)
    #expect(harness.heartbeatRequests == [true])

    harness.service.stop()
    #expect(harness.heartbeatRequests == [true, false])

    // Mutate the waypoint in SQLite so the persisted leg differs from the cached in-memory leg; a late reconcile
    // completing after stop() must ignore it instead of re-enabling the unfiltered GNSS heartbeat.
    let renamed = Self.makeWaypoint(id: original.id, name: "Renamed")
    try await waypointService.saveWaypoint(renamed)

    await harness.service.reconcileGoToLegWithDatabase()

    #expect(harness.service.activeLeg?.waypoint.name == "Original")
    #expect(harness.heartbeatRequests == [true, false])

    await harness.tearDown()
  }

  @Test("A cached fix inside the arrival radius flags GPS stale and never advances the route")
  func cachedFixInsideRadiusDoesNotArrive() async throws {
    let db = try DatabaseManager.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let positioning = MockPositioningService()
    let damping = InstrumentDampingService(
      positioningService: positioning,
      clock: ContinuousClock(),
      dateProvider: { now }
    )
    damping.start()
    defer { damping.stop() }

    let routeService = RouteService(databaseManager: db)
    await routeService.start()
    defer { routeService.stop() }

    let service = ActiveNavigationService(
      databaseManager: db,
      routeService: routeService,
      instrumentDampingService: damping
    )
    final class EventBox { var events: [ActiveRouteEvent] = [] }
    let eventBox = EventBox()
    let eventStream = service.routeEvents
    let eventsTask = Task { @MainActor in
      for await event in eventStream { eventBox.events.append(event) }
    }
    defer { eventsTask.cancel() }

    await service.start()
    defer { service.stop() }

    func fix(longitude: Double, age: TimeInterval) -> NavigationFix {
      NavigationFix(
        coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: longitude),
        horizontalAccuracy: Measurement(value: 5, unit: .meters),
        courseOverGround: Measurement(value: 90, unit: .degrees),
        courseOverGroundAccuracy: nil,
        speedOverGround: Measurement(value: 5, unit: .knots),
        speedOverGroundAccuracy: nil,
        timestamp: now.addingTimeInterval(-age)
      )
    }

    let points = Self.routeLongitudes.map {
      RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: $0))
    }
    let route = try await routeService.createRoute(name: "Coastal", points: points)

    // Fresh fix ~3.8 km from the first waypoint, then the route starts.
    positioning.yieldLocation(.active(fix(longitude: -1.45, age: 0)))
    try await waitUntil { damping.state?.gpsState == .active }
    try await service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)
    #expect(service.activeRoute?.targetIndex == 0)

    // CoreLocation replays a cached fix, 60 s old, that sits right on the waypoint.
    positioning.yieldLocation(.active(fix(longitude: -1.4001, age: 60)))
    try await waitUntil { damping.state?.gpsState == .stale }
    try await Task.sleep(for: .milliseconds(100))

    #expect(service.activeRoute?.targetIndex == 0)
    #expect(eventBox.events.isEmpty)
    #expect(service.metrics == .empty)

    // Control: the very same position, delivered fresh, does arrive (the test would otherwise prove nothing).
    positioning.yieldLocation(.active(fix(longitude: -1.4001, age: 0)))
    try await waitUntil { service.activeRoute?.targetIndex == 1 }
    #expect(service.activeRoute?.targetIndex == 1)
  }

  @Test("Starting an unknown route or an out-of-range point is refused")
  func startValidation() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)

    await #expect(throws: ActiveNavigationError.routeNotFound) {
      try await harness.service.startRoute(routeID: "missing", direction: .forward, startIndex: 0)
    }
    await #expect(throws: ActiveNavigationError.invalidStartIndex) {
      try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 4)
    }
    #expect(harness.service.activeRoute == nil)

    await harness.tearDown()
  }

  @Test("A failed startRoute preserves an active Go To or another active route in memory and SQLite")
  func failedStartRoutePreservesExistingNavigation() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let routeA = try await makeRoute(in: harness)
    let routeB = try await harness.routeService.createRoute(
      name: "Second",
      points: Self.routeLongitudes.prefix(2).map {
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: $0))
      }
    )
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-preserve")
    try await waypointService.saveWaypoint(waypoint)

    // 1. Active Go To must remain intact in memory and SQLite when startRoute fails
    try await harness.service.setDestination(waypointID: waypoint.id)
    await #expect(throws: ActiveNavigationError.routeNotFound) {
      try await harness.service.startRoute(
        routeID: "missing-route",
        direction: .forward,
        startIndex: 0,
        replacingActiveNavigation: true
      )
    }
    await #expect(throws: ActiveNavigationError.invalidStartIndex) {
      try await harness.service.startRoute(
        routeID: routeB.id,
        direction: .forward,
        startIndex: 5,
        replacingActiveNavigation: true
      )
    }
    await harness.service.flushPersistence()
    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.service.activeRoute == nil)
    let persistedGoTo = try await harness.db.reader.read { db in
      try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)
    }
    #expect(persistedGoTo?.waypoint_id == waypoint.id)
    #expect(try await persistedRouteProgress(harness.db) == nil)

    // 2. Active route A must remain active, locked and persisted when starting route B fails (deleted or invalid index)
    try await harness.service.startRoute(
      routeID: routeA.id,
      direction: .forward,
      startIndex: 1,
      replacingActiveNavigation: true
    )
    await #expect(throws: ActiveNavigationError.invalidStartIndex) {
      try await harness.service.startRoute(
        routeID: routeB.id,
        direction: .forward,
        startIndex: 5,
        replacingActiveNavigation: true
      )
    }
    try await harness.routeService.deleteRoute(id: routeB.id)
    await #expect(throws: ActiveNavigationError.routeNotFound) {
      try await harness.service.startRoute(
        routeID: routeB.id,
        direction: .forward,
        startIndex: 0,
        replacingActiveNavigation: true
      )
    }
    await harness.service.flushPersistence()
    #expect(harness.service.activeRouteID == routeA.id)
    #expect(harness.service.activeRoute?.targetIndex == 1)
    #expect(harness.routeService.lockedRouteID == routeA.id)
    let persistedRoute = try await persistedRouteProgress(harness.db)
    #expect(persistedRoute?.routeID == routeA.id)
    #expect(persistedRoute?.targetIndex == 1)

    await harness.tearDown()
  }

  @Test("Interleaved route progress writes during route-to-Go-To replacement cannot resurrect ActiveRouteRecord")
  func interleavedRouteWriteDoesNotResurrectRouteAfterGoToReplacement() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-replace-race")
    try await waypointService.saveWaypoint(waypoint)

    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    // Kick off route -> Go To replacement without awaiting yet, then immediately fire a synchronous route mutation
    // that queues `enqueueRoutePersistence` while the replacement write is in flight.
    let replaceTask = Task { @MainActor in
      try await harness.service.setDestination(waypointID: waypoint.id, replacingActiveNavigation: true)
    }
    _ = harness.service.nextWaypoint()

    try await replaceTask.value
    await harness.service.flushPersistence()

    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.service.activeRoute == nil)
    #expect(harness.routeService.lockedRouteID == nil)
    #expect(try await persistedRouteProgress(harness.db) == nil)
    let persistedGoTo = try await harness.db.reader.read { db in
      try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)
    }
    #expect(persistedGoTo?.waypoint_id == waypoint.id)

    await harness.tearDown()
  }

  @Test("Interleaved route progress writes during stopRoute cannot resurrect ActiveRouteRecord")
  func interleavedRouteWriteDoesNotResurrectRouteAfterStopRoute() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)

    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    // Kick off stopRoute without awaiting yet, then immediately fire a synchronous route mutation
    // that queues `enqueueRoutePersistence` while the stop delete is in flight.
    let stopTask = Task { @MainActor in
      try await harness.service.stopRoute()
    }
    _ = harness.service.nextWaypoint()

    try await stopTask.value
    await harness.service.flushPersistence()

    #expect(harness.service.activeRoute == nil)
    #expect(harness.routeService.lockedRouteID == nil)
    #expect(try await persistedRouteProgress(harness.db) == nil)

    await harness.tearDown()
  }

  @Test("The route progress survives a restart, including a locked direct-leg origin, without firing activation")
  func restartRestoresRouteProgress() async throws {
    let db = try DatabaseManager.inMemory()
    let harness = await Harness(db: db)
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.45))
    try await harness.service.startRoute(routeID: route.id, direction: .backward, startIndex: 1)
    let origin = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.45)
    try await waitUntil { harness.service.activeRoute?.origin == .boat(origin) }
    await harness.tearDown()

    let restarted = await Harness(db: db)
    #expect(restarted.service.activeRoute?.routeID == route.id)
    #expect(restarted.service.activeRoute?.direction == .backward)
    #expect(restarted.service.activeRoute?.targetIndex == 1)
    #expect(restarted.service.activeRoute?.origin == .boat(origin))
    #expect(restarted.routeService.lockedRouteID == route.id)
    #expect(restarted.activations.isEmpty)

    await restarted.tearDown()
  }

  @Test("A persisted route progress that no longer matches its route is discarded at startup")
  func danglingRouteProgressIsDiscarded() async throws {
    let db = try DatabaseManager.inMemory()
    let setup = await Harness(db: db)
    let route = try await makeRoute(in: setup)
    await setup.tearDown()

    // A target index beyond the route's points, as left by a route shortened while the app was not running.
    try await db.write { [routeID = route.id] db in
      try db.execute(
        sql: """
          INSERT INTO active_route (id, route_id, direction, target_index, origin_mode, activated_at_unix)
          VALUES (1, ?, 'forward', 99, 'planned', 0)
          """,
        arguments: [routeID]
      )
    }

    let harness = await Harness(db: db)
    await harness.service.flushPersistence()
    #expect(harness.service.activeRoute == nil)
    #expect(harness.routeService.lockedRouteID == nil)
    #expect(try await persistedRouteProgress(db) == nil)

    await harness.tearDown()
  }

  @Test("A persisted route progress is kept, not activated, when routes cannot be read at startup")
  func routeProgressKeptWhenRoutesFailToLoad() async throws {
    let db = try DatabaseManager.inMemory()
    let setup = await Harness(db: db)
    let route = try await makeRoute(in: setup)
    await setup.tearDown()

    try await db.write { [routeID = route.id] db in
      try db.execute(
        sql: """
          INSERT INTO active_route (id, route_id, direction, target_index, origin_mode, activated_at_unix)
          VALUES (1, ?, 'forward', 0, 'planned', 0)
          """,
        arguments: [routeID]
      )
      // Makes the route observation's first read fail, as a transient database error would.
      try db.execute(sql: "ALTER TABLE route_point RENAME TO route_point_unavailable")
    }

    let harness = await Harness(db: db)
    await harness.service.flushPersistence()
    #expect(harness.routeService.hasLoadedRoutes == false)
    #expect(harness.service.activeRoute == nil)
    #expect(try await persistedRouteProgress(db) != nil)

    await harness.tearDown()
  }

  // MARK: - Route Auto-Advance & Manual Commands

  @Test("Reaching a waypoint advances to the next one, alerts, and measures XTE on the planned line")
  func autoAdvance() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.45))
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    // ~77 m from the first point: inside the 0.1 nm radius.
    harness.send(Self.routeState(longitude: -1.401))
    try await waitUntil { harness.service.activeRoute?.targetIndex == 1 }

    #expect(harness.service.activeRoute?.origin == .plannedPreviousPoint)
    try await waitUntil { !harness.routeEvents.isEmpty }
    guard case .waypointReached(_, let reachedPosition, _, let nextPosition, let count) = harness.routeEvents.first else {
      Issue.record("Expected a waypointReached event")
      await harness.tearDown()
      return
    }
    #expect(reachedPosition == 1)
    #expect(nextPosition == 2)
    #expect(count == 4)

    // The boat is north of the planned line: XTE is measured against point 1 -> point 2, not against the boat origin.
    harness.send(Self.routeState(longitude: -1.35, latitude: 46.01))
    try await waitUntil { abs(harness.service.crossTrackError?.converted(to: .meters).value ?? 0) > 500 }
    let xte = try #require(harness.service.crossTrackError?.converted(to: .meters).value)
    #expect(abs(abs(xte) - 1_111) < 60)

    await harness.tearDown()
  }

  @Test("A degraded GPS never advances the route")
  func degradedGPSDoesNotAdvance() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.45))
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    harness.send(Self.routeState(longitude: -1.401, gps: .degraded))
    try await waitUntil { harness.service.rangeToWaypoint != nil }
    #expect(harness.service.activeRoute?.targetIndex == 0)

    harness.send(Self.routeState(longitude: -1.401, gps: .stale))
    try await waitUntil { harness.service.rangeToWaypoint == nil }
    #expect(harness.service.activeRoute?.targetIndex == 0)
    #expect(harness.routeEvents.isEmpty)

    await harness.tearDown()
  }

  @Test("Reaching the last waypoint finishes the route: alert, no longer active, unlocked and unpersisted")
  func routeCompletion() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.15))
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 3)

    harness.send(Self.routeState(longitude: -1.101))
    try await waitUntil { harness.service.activeRoute == nil }
    await harness.service.flushPersistence()

    try await waitUntil { !harness.routeEvents.isEmpty }
    #expect(harness.routeEvents == [.routeCompleted(routeName: "Coastal")])
    #expect(harness.routeService.lockedRouteID == nil)
    #expect(harness.service.metrics == .empty)
    #expect(try await persistedRouteProgress(harness.db) == nil)

    await harness.tearDown()
  }

  @Test("Next, previous, direct to and reverse move the target without alerting")
  func manualRouteCommands() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    harness.send(Self.routeState(longitude: -1.45))
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    #expect(harness.service.nextWaypoint())
    #expect(harness.service.activeRoute?.targetIndex == 1)
    #expect(harness.service.directTo(index: 3))
    #expect(harness.service.activeRoute?.targetIndex == 3)
    #expect(!harness.service.nextWaypoint())
    #expect(harness.service.previousWaypoint())
    #expect(harness.service.activeRoute?.targetIndex == 2)
    #expect(!harness.service.directTo(index: 9))

    #expect(harness.service.reverse())
    #expect(harness.service.activeRoute?.direction == .backward)
    #expect(harness.service.resolvedRoute?.target.id == route.points[1].id)

    try await harness.service.stopRoute()
    #expect(harness.service.activeRoute == nil)
    #expect(try await persistedRouteProgress(harness.db) == nil)
    #expect(!harness.service.nextWaypoint())
    #expect(harness.routeEvents.isEmpty)

    await harness.tearDown()
  }

  // MARK: - Exclusivity & Route Lock

  @Test("Only one navigation can be active; Go To and route commands require explicit replacement confirmation")
  func onlyOneNavigationAtATime() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    let secondRoute = try await harness.routeService.createRoute(
      name: "Offshore",
      points: Self.routeLongitudes.prefix(2).map {
        RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.2, longitude: $0))
      }
    )
    let waypointService = WaypointService(databaseManager: harness.db)
    let waypoint = Self.makeWaypoint(id: "wpt-1", name: "Phare", coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: -1.3))
    let otherWaypoint = Self.makeWaypoint(id: "wpt-2", name: "Mouillage", coordinate: CLLocationCoordinate2D(latitude: 46.2, longitude: -1.4))
    try await waypointService.saveWaypoint(waypoint)
    try await waypointService.saveWaypoint(otherWaypoint)

    // 1. Start Go To; re-targeting the same waypoint is idempotent without the replacement flag
    try await harness.service.setDestination(waypointID: waypoint.id)
    #expect(harness.service.activeLeg != nil)
    #expect(harness.service.activeRoute == nil)
    try await harness.service.setDestination(waypointID: waypoint.id)
    #expect(harness.service.goToWaypointID == waypoint.id)

    // 2. Unconfirmed Go To toward another waypoint is refused while a Go To is active
    await #expect(throws: ActiveNavigationError.navigationInProgress) {
      try await harness.service.setDestination(waypointID: otherWaypoint.id)
    }
    #expect(harness.service.goToWaypointID == waypoint.id)

    // 3. stopRoute() does NOT cancel an active Go To
    try await harness.service.stopRoute()
    #expect(harness.service.goToWaypointID == waypoint.id)

    // 4. Unconfirmed route start is refused while a Go To is active
    await #expect(throws: ActiveNavigationError.navigationInProgress) {
      try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)
    }
    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.service.activeRoute == nil)

    // 5. Confirmed route start atomically replaces Go To (and deletes active_navigation row)
    try await harness.service.startRoute(
      routeID: route.id,
      direction: .forward,
      startIndex: 0,
      replacingActiveNavigation: true
    )
    #expect(harness.service.activeLeg == nil)
    #expect(harness.service.activeRoute != nil)
    let persistedGoTo = try await harness.db.reader.read { db in
      try ActiveNavigationRecord.fetchOne(db, key: ActiveNavigationRecord.singletonID)
    }
    #expect(persistedGoTo == nil)

    // 6. Unconfirmed route start is refused while a route is active
    await #expect(throws: ActiveNavigationError.navigationInProgress) {
      try await harness.service.startRoute(routeID: secondRoute.id, direction: .backward, startIndex: 1)
    }
    #expect(harness.service.activeRouteID == route.id)
    #expect(harness.service.activeRoute?.direction == .forward)

    // 6b. Confirmed route-to-route replacement switches activeRouteID, lockedRouteID, and SQLite atomically
    try await harness.service.startRoute(
      routeID: secondRoute.id,
      direction: .backward,
      startIndex: 1,
      replacingActiveNavigation: true
    )
    #expect(harness.service.activeRouteID == secondRoute.id)
    #expect(harness.service.activeRoute?.direction == .backward)
    #expect(harness.service.activeRoute?.targetIndex == 1)
    #expect(harness.routeService.lockedRouteID == secondRoute.id)
    let persistedSecondRoute = try await persistedRouteProgress(harness.db)
    #expect(persistedSecondRoute?.routeID == secondRoute.id)
    #expect(persistedSecondRoute?.targetIndex == 1)

    // Switch back to primary route for the remaining checks
    try await harness.service.startRoute(
      routeID: route.id,
      direction: .forward,
      startIndex: 0,
      replacingActiveNavigation: true
    )

    // 7. Unconfirmed Go To is refused while a route is active
    await #expect(throws: ActiveNavigationError.navigationInProgress) {
      try await harness.service.setDestination(waypointID: waypoint.id)
    }
    #expect(harness.service.activeRoute != nil)
    #expect(harness.service.activeLeg == nil)

    // 8. stopGoTo() does NOT stop the active route
    try await harness.service.stopGoTo()
    #expect(harness.service.activeRoute != nil)

    // 9. Confirmed replacement toward a missing waypoint keeps the active route intact
    await #expect(throws: WaypointError.notFound) {
      try await harness.service.setDestination(waypointID: "missing-wpt", replacingActiveNavigation: true)
    }
    #expect(harness.service.activeRoute?.routeID == route.id)
    #expect(harness.routeService.lockedRouteID == route.id)

    // 10. Confirmed replacement toward an existing waypoint atomically switches from route to Go To
    try await harness.service.setDestination(waypointID: waypoint.id, replacingActiveNavigation: true)
    #expect(harness.service.activeRoute == nil)
    #expect(harness.service.goToWaypointID == waypoint.id)
    #expect(harness.routeService.lockedRouteID == nil)
    #expect(try await persistedRouteProgress(harness.db) == nil)

    // 11. Confirmed Go To replacement switches to another Go To waypoint
    try await harness.service.setDestination(waypointID: otherWaypoint.id, replacingActiveNavigation: true)
    #expect(harness.service.goToWaypointID == otherWaypoint.id)

    await harness.tearDown()
  }

  @Test("The active route cannot be edited, hidden, or deleted until stopped, even if in-memory lock is stale")
  func geometryIsLockedWhileActive() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let route = try await makeRoute(in: harness)
    try await harness.routeService.setRouteVisibility(id: route.id, isVisible: false)
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)

    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.replacePoints(routeID: route.id, with: route.points.reversed())
    }
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.insertPoint(
        at: CLLocationCoordinate2D(latitude: 46.05, longitude: -1.35), index: 1, inRoute: route.id
      )
    }
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.deleteRoute(id: route.id)
    }
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.setRouteVisibility(id: route.id, isVisible: true)
    }
    // No-op visibility write preserving the already-saved `false` value does not throw.
    try await harness.routeService.setRouteVisibility(id: route.id, isVisible: false)

    // Renaming is not a geometry or visibility edit and preserves `isVisible == false`.
    try await harness.routeService.renameRoute(id: route.id, to: "Renamed")
    #expect(harness.routeService.route(id: route.id)?.name == "Renamed")
    #expect(harness.routeService.route(id: route.id)?.isVisible == false)

    // Even if `lockedRouteID` is cleared in memory (simulating TOCTOU interleaving), the SQLite transaction
    // still checks `active_route` atomically and rejects mutations/deletions.
    harness.routeService.setLockedRoute(id: nil)
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.deleteRoute(id: route.id)
    }
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.replacePoints(routeID: route.id, with: route.points.reversed())
    }
    await #expect(throws: RouteError.routeIsActive) {
      try await harness.routeService.setRouteVisibility(id: route.id, isVisible: true)
    }

    try await harness.service.stopRoute()
    try await harness.routeService.setRouteVisibility(id: route.id, isVisible: true)
    try await harness.routeService.replacePoints(routeID: route.id, with: route.points.reversed())

    await harness.tearDown()
  }

  @Test("Waypoint linked to active route rejects coordinate moves (even sub-meter) while allowing metadata edits, visibility toggle, and clean detachment on deletion")
  func waypointInActiveRoute() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let originalCoord = CLLocationCoordinate2D(latitude: 46.0, longitude: -1.3)
    let waypoint = Waypoint(id: "wpt-1", name: "Phare", isVisible: true, coordinate: originalCoord)
    try await waypointService.saveWaypoint(waypoint)
    let route = try await harness.routeService.createRoute(name: "Linked", points: [
      RoutePoint(coordinate: CLLocationCoordinate2D(latitude: 46.0, longitude: -1.4)),
      RoutePoint(linkedTo: waypoint)
    ])

    #expect(!harness.routeService.isWaypointInLockedRoute(waypoint.id))
    try await harness.service.startRoute(routeID: route.id, direction: .forward, startIndex: 0)
    #expect(harness.routeService.isWaypointInLockedRoute(waypoint.id))
    #expect(!harness.routeService.isWaypointInLockedRoute("other"))

    // Moving (>= 1 m or sub-meter < 1 m, even with detachingRoutePoints = true) is rejected atomically.
    let subMeterMoved = Waypoint(
      id: waypoint.id,
      name: waypoint.name,
      isVisible: waypoint.isVisible,
      coordinate: CLLocationCoordinate2D(latitude: originalCoord.latitude + 0.000002, longitude: originalCoord.longitude)
    )
    await #expect(throws: WaypointError.linkedToActiveRoute) {
      try await waypointService.saveWaypoint(subMeterMoved)
    }
    let detachedMove = Waypoint(
      id: waypoint.id,
      name: waypoint.name,
      isVisible: waypoint.isVisible,
      coordinate: CLLocationCoordinate2D(latitude: 46.2, longitude: -1.5)
    )
    await #expect(throws: WaypointError.linkedToActiveRoute) {
      try await waypointService.saveWaypoint(detachedMove, detachingRoutePoints: true)
    }

    // Metadata edit and waypoint visibility toggle remain allowed (active route renders its own points).
    let renamed = Waypoint(id: waypoint.id, name: "Phare Nord", isVisible: false, coordinate: originalCoord)
    try await waypointService.saveWaypoint(renamed)
    try await waypointService.setWaypointVisibility(id: waypoint.id, isVisible: true)

    // Deleting a linked waypoint while a route is active still detaches the route point without breaking the route.
    try await waypointService.deleteWaypoint(id: waypoint.id)
    try await waitUntil { harness.routeService.route(id: route.id)?.points.last?.waypointID == nil }
    #expect(harness.service.activeRoute?.routeID == route.id)
    #expect(harness.routeService.route(id: route.id)?.points.count == 2)
    #expect(harness.routeService.route(id: route.id)?.points.last?.coordinate == originalCoord)

    try await harness.service.stopRoute()
    #expect(!harness.routeService.isWaypointInLockedRoute(waypoint.id))

    await harness.tearDown()
  }

  @Test("willReplaceNavigation(forGoTo:) flags active routes and different Go To waypoints only")
  func willReplaceNavigationForGoTo() async throws {
    let harness = await Harness(db: try DatabaseManager.inMemory())
    let waypointService = WaypointService(databaseManager: harness.db)
    let wp1 = Self.makeWaypoint(id: "wp-1", name: "Quiberon", coordinate: CLLocationCoordinate2D(latitude: 47.48, longitude: -3.12))
    let wp2 = Self.makeWaypoint(id: "wp-2", name: "Houat", coordinate: CLLocationCoordinate2D(latitude: 47.39, longitude: -2.96))
    try await waypointService.saveWaypoint(wp1)
    try await waypointService.saveWaypoint(wp2)
    let route = try await makeRoute(in: harness)

    // Idle: starting Go To never replaces anything.
    #expect(!harness.service.willReplaceNavigation(forGoTo: wp1.id))

    // Active Go To toward wp1: targeting wp1 again is not a replacement, targeting wp2 is.
    try await harness.service.setDestination(waypointID: wp1.id)
    #expect(!harness.service.willReplaceNavigation(forGoTo: wp1.id))
    #expect(harness.service.willReplaceNavigation(forGoTo: wp2.id))

    // Active route: any Go To replaces the route.
    try await harness.service.startRoute(
      routeID: route.id,
      direction: .forward,
      startIndex: 0,
      replacingActiveNavigation: true
    )
    #expect(harness.service.willReplaceNavigation(forGoTo: wp1.id))
    #expect(harness.service.willReplaceNavigation(forGoTo: wp2.id))

    await harness.tearDown()
  }
}

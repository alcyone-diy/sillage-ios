//
//  AnchorServiceTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreLocation
@testable import Sillage

@MainActor
final class MockBackgroundLocationToken: BackgroundLocationToken {
  var isInvalidated = false
  func invalidate() { isInvalidated = true }
}

@MainActor
final class MockPositioningService: PositioningService {
  struct LocationContinuationWrapper: Sendable {
    weak var service: MockPositioningService?
    
    @discardableResult
    @MainActor
    func yield(_ value: PositioningState) -> AsyncStream<PositioningState>.Continuation.YieldResult {
      service?.yieldLocation(value)
      return .enqueued(remaining: 0)
    }
    
    @MainActor
    func finish() {
      service?.finishLocationStreams()
    }
  }

  struct AuthContinuationWrapper: Sendable {
    weak var service: MockPositioningService?
    
    @discardableResult
    @MainActor
    func yield(_ value: PositioningAuthorizationStatus) -> AsyncStream<PositioningAuthorizationStatus>.Continuation.YieldResult {
      service?.yieldAuth(value)
      return .enqueued(remaining: 0)
    }
  }

  private var locationContinuations: [UUID: AsyncStream<PositioningState>.Continuation] = [:]
  private var authContinuations: [UUID: AsyncStream<PositioningAuthorizationStatus>.Continuation] = [:]

  private(set) var locationUpdatesAccessCount = 0

  private var bufferedStates: [PositioningState] = []

  var isSubscribed: Bool {
    !locationContinuations.isEmpty
  }

  var locationUpdates: AsyncStream<PositioningState> {
    locationUpdatesAccessCount += 1
    let (stream, continuation) = AsyncStream.makeStream(of: PositioningState.self)
    let id = UUID()
    locationContinuations[id] = continuation
    for state in bufferedStates {
      continuation.yield(state)
    }
    bufferedStates.removeAll()
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.locationContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  var authorizationStatusStream: AsyncStream<PositioningAuthorizationStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: PositioningAuthorizationStatus.self)
    let id = UUID()
    authContinuations[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.authContinuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  var locationContinuation: LocationContinuationWrapper?
  var currentDistanceFilter: PositioningDistanceFilter = .distance(Measurement(value: 10, unit: .meters))
  
  var currentAuthorizationStatus: PositioningAuthorizationStatus = .notDetermined
  
  var authContinuation: AuthContinuationWrapper?
  
  var lastKnownLocation: NavigationFix?
  
  init() {
    self.locationContinuation = LocationContinuationWrapper(service: self)
    self.authContinuation = AuthContinuationWrapper(service: self)
  }

  func yieldLocation(_ state: PositioningState) {
    if locationContinuations.isEmpty {
      bufferedStates.append(state)
    } else {
      for continuation in locationContinuations.values {
        continuation.yield(state)
      }
    }
  }

  func yieldAuth(_ status: PositioningAuthorizationStatus) {
    self.currentAuthorizationStatus = status
    for continuation in authContinuations.values {
      continuation.yield(status)
    }
  }

  func finishLocationStreams() {
    bufferedStates.removeAll()
    for continuation in locationContinuations.values {
      continuation.finish()
    }
    locationContinuations.removeAll()
  }
  
  func requestAuthorization() {}
  final class MockLocationUpdateToken: LocationUpdateToken {
    private(set) var invalidateCallCount = 0
    func invalidate() {
      invalidateCallCount += 1
    }
  }
  private(set) var requestLocationUpdatesCallCount = 0
  private(set) var lastUpdateToken: MockLocationUpdateToken?

  func requestLocationUpdates() -> any LocationUpdateToken {
    requestLocationUpdatesCallCount += 1
    let token = MockLocationUpdateToken()
    lastUpdateToken = token
    return token
  }
  
  func requestDistanceFilter(_ filter: PositioningDistanceFilter, for identifier: String) {}
  func removeDistanceFilter(for identifier: String) {}
  
  var requestedToken: MockBackgroundLocationToken?
  func requestBackgroundLocation() -> any BackgroundLocationToken {
    let token = MockBackgroundLocationToken()
    requestedToken = token
    return token
  }
  
  func simulateFix(_ fix: NavigationFix) {
    lastKnownLocation = fix
    locationContinuation?.yield(.active(fix))
  }
}



@MainActor
final class MockBackgroundMonitoringToken: BackgroundMonitoringToken {
  var isInvalidated = false
  var distanceFilter: PositioningDistanceFilter
  private(set) var updatedFilters: [PositioningDistanceFilter] = []

  init(distanceFilter: PositioningDistanceFilter = .unfiltered) {
    self.distanceFilter = distanceFilter
  }

  func update(distanceFilter: PositioningDistanceFilter) {
    self.distanceFilter = distanceFilter
    updatedFilters.append(distanceFilter)
  }
  func invalidate() { isInvalidated = true }
}

@MainActor
final class MockBackgroundMonitoringService: BackgroundMonitoringService {
  var requestedToken: MockBackgroundMonitoringToken?
  private(set) var startCallCount = 0
  func startMonitoring(ownerIdentifier: String, distanceFilter: PositioningDistanceFilter) -> any BackgroundMonitoringToken {
    startCallCount += 1
    let token = MockBackgroundMonitoringToken(distanceFilter: distanceFilter)
    requestedToken = token
    return token
  }
}

@MainActor
final class MockPermissionService: PermissionServiceProtocol {
    var locationStatus: PermissionStatus = .unknown
    var notificationStatus: PermissionStatus = .unknown
    var criticalAlertStatus: NotificationAlertCapabilityStatus = .unknown
    var timeSensitiveStatus: NotificationAlertCapabilityStatus = .unknown
    var alarmStatus: AlarmAuthorizationStatus = .unsupported
    var motionStatus: PermissionStatus = .unknown
    
    var requestLocationAuthorizationCalled = false
    func requestLocationAuthorization() async {
        requestLocationAuthorizationCalled = true
    }
    
    var requestNotificationAuthorizationResult = true
    func requestNotificationAuthorization() async -> Bool {
        return requestNotificationAuthorizationResult
    }
    
    var requestCriticalNotificationAuthorizationResult = true
    func requestCriticalNotificationAuthorization() async -> Bool {
        return requestCriticalNotificationAuthorizationResult
    }

    var requestAlarmAuthorizationCallCount = 0
    var requestAlarmAuthorizationResult = false
    func requestAlarmAuthorization() async -> Bool {
        requestAlarmAuthorizationCallCount += 1
        return requestAlarmAuthorizationResult
    }
    
    var openSystemSettingsCalled = false
    func openSystemSettings() {
        openSystemSettingsCalled = true
    }

    var openNotificationSettingsCalled = false
    func openNotificationSettings() {
        openNotificationSettingsCalled = true
    }
    
    var requestMotionAuthorizationCalled = false
    func requestMotionAuthorization() async {
        requestMotionAuthorizationCalled = true
    }
}
final class MockAnchorStateStore: AnchorStateStoreProtocol, @unchecked Sendable {
  var session = AnchorSessionData()
  func loadSession() -> AnchorSessionData { session }
  func saveSession(_ session: AnchorSessionData) { self.session = session }
}

@MainActor
final class MockAlarmAudioService: AlarmAudioServiceProtocol {
  private(set) var prepareAudioSessionCallCount = 0
  private(set) var startSirenCallCount = 0
  private(set) var stopSirenCallCount = 0
  private(set) var isPlaying = false

  func prepareAudioSession() {
    prepareAudioSessionCallCount += 1
  }

  func startSiren() {
    startSirenCallCount += 1
    isPlaying = true
  }

  func stopSiren() {
    stopSirenCallCount += 1
    isPlaying = false
  }
}

@MainActor
final class AnchorServiceTests: XCTestCase {
  
  var service: AnchorService!
  var mockGPS: MockPositioningService!
  var mockPrefs: MockPreferencesService!
  var mockNotif: MockNotificationService!
  var mockPermission: MockPermissionService!
  var mockMonitoring: MockBackgroundMonitoringService!
  var mockStateStore: MockAnchorStateStore!
  var mockAudio: MockAlarmAudioService!
  
  override func setUp() async throws {
    try await super.setUp()
    mockGPS = MockPositioningService()
    mockPrefs = MockPreferencesService()
    mockPrefs.clearAll()
    mockNotif = MockNotificationService()
    mockPermission = MockPermissionService()
    mockMonitoring = MockBackgroundMonitoringService()
    mockStateStore = MockAnchorStateStore()
    mockAudio = MockAlarmAudioService()
    service = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: mockStateStore
    )
    XCTAssertFalse(mockGPS.isSubscribed)
  }
  
  func testAnchorService_triggersAlarm_InvalidAccuracy_MinusOne() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    // Simulate a fix with INVALID accuracy (-1) while armed
    let badFixCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0)
    let badFix = NavigationFix(
      coordinate: badFixCoord,
      horizontalAccuracy: Measurement(value: -1.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    mockGPS.simulateFix(badFix)
    try await waitFor { service.status.isAlarm }
    
    // Status must change to .alarm(reason: .gpsSignalLost)
    XCTAssertEqual(service.status, .alarm(reason: .gpsSignalLost))
  }
  
  func testAnchorService_triggersAlarm_PoorAccuracy() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    // Simulate a fix with DEGRADED accuracy (> 25m) while armed
    let degradedFixCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0)
    let degradedFix = NavigationFix(
      coordinate: degradedFixCoord,
      horizontalAccuracy: Measurement(value: 26.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    mockGPS.simulateFix(degradedFix)
    try await waitFor { service.status.isAlarm }
    
    // Status must change to alarm with poorAccuracy reason
    XCTAssertTrue(service.status.isAlarm)
    if case .poorAccuracy(let acc, let req) = service.alarmReason {
      XCTAssertEqual(acc.value, 26.0)
      XCTAssertEqual(req.value, 25.0)
    } else {
      XCTFail("Expected .poorAccuracy alarm reason")
    }
  }
  
  func testAnchorService_triggersAlarm_ValidAccuracy() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    // Simulate a fix OUTSIDE the radius with VALID accuracy (<= 25m)
    let validFixCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0) // ~111m away
    let validFix = NavigationFix(
      coordinate: validFixCoord,
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    mockGPS.simulateFix(validFix)
    try await waitFor { service.status.isAlarm && mockNotif.sentNotifications.count == 1 }
    
    // Status must change to alarm
    XCTAssertTrue(service.status.isAlarm)
    if case .distanceExceeded(_, let rad) = service.alarmReason {
      XCTAssertEqual(rad.value, 50.0)
    } else {
      XCTFail("Expected .distanceExceeded alarm reason")
    }
    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
    XCTAssertEqual(mockNotif.sentNotifications.first?.title, String(localized: "⚓️ DRAGGING ANCHOR!"))
    let body = try XCTUnwrap(mockNotif.sentNotifications.first?.body)
    let expectedRadius = Measurement(value: 50, unit: UnitLength.meters).marineAnchorDistanceFormatted()
    XCTAssertTrue(
      body.contains(expectedRadius),
      "Expected notification body '\(body)' to contain formatted radius '\(expectedRadius)'"
    )
  }

  func testAnchorService_triggersAlarm_GPSSignalLost() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    struct GPSTestError: Error {}
    mockGPS.locationContinuation?.yield(.lost(GPSTestError()))
    try await waitFor { service.status.isAlarm }
    
    XCTAssertEqual(service.status, .alarm(reason: .gpsSignalLost))
  }
  
  func testAnchorService_silenceAlarm_preventsNotifications_and_resetsOnReturn() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    // Simulate valid fix outside radius
    let validFixCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0) // ~111m away
    let validFix = NavigationFix(
      coordinate: validFixCoord,
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    mockGPS.simulateFix(validFix)
    try await waitFor { service.status.isAlarm && mockNotif.sentNotifications.count == 1 }
    
    XCTAssertTrue(service.status.isAlarm)
    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
    
    // Silence the alarm
    service.silenceAlarm()
    XCTAssertTrue(service.isMuted)
    
    // Simulate another fix outside the radius
    let furtherFixCoord = CLLocationCoordinate2D(latitude: 45.002, longitude: -1.0)
    let furtherFix = NavigationFix(
      coordinate: furtherFixCoord,
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    mockGPS.simulateFix(furtherFix)
    try await waitFor { (service.currentDistance?.value ?? 0) > 200.0 }
    
    // Notification shouldn't trigger again because it is muted (and already alarming)
    XCTAssertTrue(service.status.isAlarm)
    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
    
    // Return inside radius
    let returnFixCoord = CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0) // ~11m away
    let returnFix = NavigationFix(
      coordinate: returnFixCoord,
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    // Hysteresis: fewer consecutive fixes inside the circle than required keep the alarm active.
    // Distinct timestamps so the wait below ends only once the last of these fixes has been processed.
    var lastReturnTimestamp = returnFix.timestamp
    for index in 1..<AnchorService.fixesInsideCircleToResolve {
      lastReturnTimestamp = returnFix.timestamp.addingTimeInterval(Double(index) * 0.001)
      mockGPS.simulateFix(NavigationFix(
        coordinate: returnFixCoord,
        horizontalAccuracy: returnFix.horizontalAccuracy,
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: lastReturnTimestamp
      ))
    }
    let expectedTimestamp = lastReturnTimestamp
    try await waitFor { service.latestFix?.timestamp == expectedTimestamp }
    XCTAssertTrue(service.status.isAlarm)

    mockGPS.simulateFix(returnFix)
    try await waitFor { service.status == .armed }
    
    XCTAssertEqual(service.status, .armed)
    XCTAssertFalse(service.isMuted) // Mute flag should be reset
    
    // Go back outside
    mockGPS.simulateFix(validFix)
    try await waitFor { service.status.isAlarm && mockNotif.sentNotifications.count == 2 }
    
    XCTAssertTrue(service.status.isAlarm)
    XCTAssertEqual(mockNotif.sentNotifications.count, 2) // Notification triggers again!
  }

  func testAnchorService_silenceAlarm_whenArmed_doesNotMuteOrSuppressFutureDragging() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(service.status, .armed)
    XCTAssertFalse(service.isMuted)

    // Simulate a late Lock Screen / notification silence tap arriving after auto-resolution or re-arming.
    service.silenceAlarm()

    XCTAssertFalse(service.isMuted, "silenceAlarm() outside .alarm must never arm a hidden pre-mute")
    XCTAssertEqual(mockAudio.stopSirenCallCount, 1, "Defensive siren stop should still execute")

    // A subsequent real dragging event must still trigger both siren and critical notification.
    let draggingFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0), // ~111m away
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(draggingFix)
    try await waitFor { self.service.status.isAlarm && self.mockNotif.sentNotifications.count == 1 }

    XCTAssertTrue(service.status.isAlarm)
    XCTAssertFalse(service.isMuted)
    XCTAssertEqual(mockAudio.startSirenCallCount, 1)
    XCTAssertTrue(mockAudio.isPlaying)
    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
  }
  
  func testAnchorService_hysteresis_fixOutsideResetsInsideCount() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    func makeFix(latitude: Double, at offset: TimeInterval) -> NavigationFix {
      NavigationFix(
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -1.0),
        horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
        courseOverGround: nil,
        courseOverGroundAccuracy: nil,
        speedOverGround: nil,
        speedOverGroundAccuracy: nil,
        timestamp: Date().addingTimeInterval(offset)
      )
    }

    var offset: TimeInterval = 0
    func next() -> TimeInterval { offset += 0.001; return offset }

    mockGPS.simulateFix(makeFix(latitude: 45.001, at: next())) // ~111 m: outside
    try await waitFor { service.status.isAlarm }

    let required = AnchorService.fixesInsideCircleToResolve
    for _ in 1..<required {
      mockGPS.simulateFix(makeFix(latitude: 45.0001, at: next())) // ~11 m: inside
    }
    let outside = makeFix(latitude: 45.001, at: next())
    mockGPS.simulateFix(outside)
    try await waitFor { service.latestFix?.timestamp == outside.timestamp }
    XCTAssertTrue(service.status.isAlarm)

    // The count restarted: one fewer than required still keeps the alarm.
    var lastInside = makeFix(latitude: 45.0001, at: next())
    for _ in 1..<required {
      lastInside = makeFix(latitude: 45.0001, at: next())
      mockGPS.simulateFix(lastInside)
    }
    let lastInsideTimestamp = lastInside.timestamp
    try await waitFor { service.latestFix?.timestamp == lastInsideTimestamp }
    XCTAssertTrue(service.status.isAlarm)

    mockGPS.simulateFix(makeFix(latitude: 45.0001, at: next()))
    try await waitFor { service.status == .armed }
  }

  func testAnchorService_disarmRevertsToDropped_clearRevertsToInactive() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    
    // 1. Drop anchor
    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(service.status, .dropped)
    XCTAssertNotNil(service.activeWatch)
    
    // 2. Arm alarm
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(service.status, .armed)
    XCTAssertNotNil(service.activeWatch)
    
    // 3. Disarm alarm
    service.disarm()
    XCTAssertEqual(service.status, .dropped, "Disarming should revert status to .dropped")
    XCTAssertNotNil(service.activeWatch, "Disarming should keep the active watch (coordinate and radius)")
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 45.0)
    
    // 4. Clear anchor drop
    service.clear()
    XCTAssertEqual(service.status, .inactive, "Clearing should revert status to .inactive")
    XCTAssertNil(service.activeWatch, "Clearing should remove the active watch")
  }
  
  func testAnchorService_updateRadius_modifiesActiveWatchWithoutChangingStatus() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(service.status, .dropped)
    
    // Update radius
    let newRadius = Measurement(value: 100, unit: UnitLength.meters)
    service.update(radius: newRadius)
    
    // Assert status hasn't changed, but radius has
    XCTAssertEqual(service.status, .dropped)
    XCTAssertEqual(service.activeWatch?.radius.value, 100)
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 45.0)
  }
  
  func testAnchorService_droppedState_updatesDistanceButNeverTriggersAlarm() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    
    // Drop but DO NOT arm
    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    // Simulate a fix OUTSIDE the radius (e.g. 111m away) with valid accuracy
    let outsideFixCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0)
    let fix = NavigationFix(
      coordinate: outsideFixCoord,
      horizontalAccuracy: Measurement(value: 10.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.locationContinuation?.yield(.active(fix))
    try await waitFor { service.currentDistance != nil }
    
    // The distance MUST be calculated and updated
    XCTAssertNotNil(service.currentDistance)
    XCTAssertTrue(service.currentDistance!.value > 50.0)
    
    // The status MUST remain .dropped and NO notification should be sent
    XCTAssertEqual(service.status, .dropped)
    XCTAssertEqual(mockNotif.sentNotifications.count, 0)
  }
  
  func testAnchorService_initialization_resumesDroppedStateCorrectly() async throws {
    // Setup stateStore to simulate an app launch with an existing "dropped" anchor
    let savedCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    let stateStore = MockAnchorStateStore()
    stateStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: savedCoord, radius: Measurement(value: 60, unit: .meters)),
      status: .dropped
    )
    
    // Re-initialize a new service with this mock state store
    let newService = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: stateStore
    )
    
    XCTAssertEqual(newService.status, .dropped)
    XCTAssertNotNil(newService.activeWatch)
    XCTAssertEqual(newService.activeWatch?.radius.value, 60)
    
    // Must also have requested background location to compute live distance
    XCTAssertNotNil(mockMonitoring.requestedToken)
  }
  
  func testAnchorService_bestAvailableFix_enforces15sTTL() async throws {
    let coord = CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0)

    // 1. A fix older than `maxDropFixAge` is rejected (120 s)
    mockGPS.lastKnownLocation = makeFix(coordinate: coord, horizontalAccuracyMeters: 10, timestamp: Date().addingTimeInterval(-120))
    XCTAssertNil(service.bestAvailableFix)

    // 2. 30 s used to be accepted by the former 60 s TTL; it is now too old to place an anchor
    mockGPS.lastKnownLocation = makeFix(coordinate: coord, horizontalAccuracyMeters: 10, timestamp: Date().addingTimeInterval(-30))
    XCTAssertNil(service.bestAvailableFix)

    // 3. A fix within the TTL is accepted
    mockGPS.lastKnownLocation = makeFix(coordinate: coord, horizontalAccuracyMeters: 10, timestamp: Date().addingTimeInterval(-10))
    XCTAssertEqual(service.bestAvailableFix?.coordinate.latitude, 47.0)
  }

  // MARK: - Stale Fix Protection (drop & pending resolution)

  /// Mutable clock shared with the service under test; only touched from the main actor.
  private final class TestClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    var instant = ContinuousClock.now

    func advance(_ seconds: TimeInterval) {
      date = date.addingTimeInterval(seconds)
      instant = instant.advanced(by: .seconds(seconds))
    }
  }

  private func makeClockedService(_ clock: TestClock) async throws -> AnchorService {
    service.clear()
    try await waitFor { !self.mockGPS.isSubscribed }
    let clockedService = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: mockStateStore,
      now: { clock.date },
      monotonicNow: { clock.instant }
    )
    XCTAssertFalse(mockGPS.isSubscribed)
    return clockedService
  }

  /// Delivers a fix through the GPS stream and waits until the service processed it.
  /// Each fix of a test must have a distinct latitude so the wait is unambiguous.
  private func deliver(_ fix: NavigationFix, to target: AnchorService) async throws {
    mockGPS.simulateFix(fix)
    try await waitFor { target.latestFix?.coordinate.latitude == fix.coordinate.latitude }
  }

  private func makeClockedFix(
    latitude: Double,
    clock: TestClock,
    ageSeconds: TimeInterval
  ) -> NavigationFix {
    makeFix(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -2.0),
      horizontalAccuracyMeters: 5,
      timestamp: clock.date.addingTimeInterval(-ageSeconds)
    )
  }

  func testAnchorService_drop_withStaleLatestFix_fallsBackToPendingPosition() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    clockedService.startSetupLocationUpdates()
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300), to: clockedService)
    mockGPS.lastKnownLocation = nil

    XCTAssertNil(clockedService.bestAvailableFix)
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    XCTAssertEqual(clockedService.status, .droppedPendingPosition)
    XCTAssertNil(clockedService.activeWatch?.coordinate)
  }

  func testAnchorService_bestAvailableFix_prefersFreshLastKnownLocationOverStaleLatestFix() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    clockedService.startSetupLocationUpdates()
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300), to: clockedService)
    mockGPS.lastKnownLocation = makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 5)

    XCTAssertEqual(clockedService.bestAvailableFix?.coordinate.latitude, 11.0)
  }

  func testAnchorService_bestAvailableFix_futureLatestFixDoesNotMaskFreshLastKnownLocation() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    clockedService.startSetupLocationUpdates()
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: -600), to: clockedService)
    mockGPS.lastKnownLocation = makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 2)

    XCTAssertEqual(clockedService.bestAvailableFix?.coordinate.latitude, 11.0)
  }

  func testAnchorService_bestAvailableFix_rejectsFutureTimestamp() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: -60)

    XCTAssertNil(clockedService.bestAvailableFix)
  }

  func testAnchorService_pendingDrop_bufferedStaleBatch_staysPending() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // CoreLocation buffered batch: increasing measurement times delivered within milliseconds.
    mockGPS.simulateFix(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300))
    mockGPS.simulateFix(makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 299))
    mockGPS.simulateFix(makeClockedFix(latitude: 12.0, clock: clock, ageSeconds: 298))
    try await waitFor { clockedService.latestFix?.coordinate.latitude == 12.0 }

    XCTAssertEqual(clockedService.status, .droppedPendingPosition)
    XCTAssertNil(clockedService.activeWatch?.coordinate)
  }

  func testAnchorService_pendingDrop_cachedFixThenFreshFix_anchorsOnFreshFix() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300), to: clockedService)
    XCTAssertEqual(clockedService.status, .droppedPendingPosition)

    clock.advance(1)
    try await deliver(makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 0), to: clockedService)

    XCTAssertEqual(clockedService.status, .dropped)
    XCTAssertEqual(clockedService.activeWatch?.coordinate?.latitude, 11.0)
  }

  func testAnchorService_pendingDrop_offsetClockWithLiveStream_anchorsOnSecondFix() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // System clock 5 min ahead of GNSS time: every fix looks stale, but time advances at the real pace.
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300), to: clockedService)
    XCTAssertEqual(clockedService.status, .droppedPendingPosition)

    clock.advance(1)
    try await deliver(makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 300), to: clockedService)

    XCTAssertEqual(clockedService.status, .dropped)
    XCTAssertEqual(clockedService.activeWatch?.coordinate?.latitude, 11.0)
  }

  func testAnchorService_pendingDrop_staleBatchThenOffsetClockLiveStream_anchorsOnThirdFix() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 600), to: clockedService)

    // Timestamp jump after the stale fix: rejected, but it becomes the new baseline.
    clock.advance(1)
    try await deliver(makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 300), to: clockedService)
    XCTAssertEqual(clockedService.status, .droppedPendingPosition)

    clock.advance(1)
    try await deliver(makeClockedFix(latitude: 12.0, clock: clock, ageSeconds: 300), to: clockedService)

    XCTAssertEqual(clockedService.status, .dropped)
    XCTAssertEqual(clockedService.activeWatch?.coordinate?.latitude, 12.0)
  }

  func testAnchorService_pendingDrop_duplicatedStaleFix_staysPending() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    let timestamp = clock.date.addingTimeInterval(-300)
    try await deliver(makeFix(coordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: -2.0), horizontalAccuracyMeters: 5, timestamp: timestamp), to: clockedService)
    clock.advance(1)
    try await deliver(makeFix(coordinate: CLLocationCoordinate2D(latitude: 11.0, longitude: -2.0), horizontalAccuracyMeters: 5, timestamp: timestamp), to: clockedService)

    XCTAssertEqual(clockedService.status, .droppedPendingPosition)
  }

  func testAnchorService_pendingDrop_highRateOffsetClockStream_doesNotStarveBaseline() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    mockGPS.lastKnownLocation = nil
    clockedService.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    // 2 Hz receiver on an offset clock: the 0.5 s fix must not overwrite the baseline.
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 300), to: clockedService)
    clock.advance(0.5)
    try await deliver(makeClockedFix(latitude: 11.0, clock: clock, ageSeconds: 300), to: clockedService)
    XCTAssertEqual(clockedService.status, .droppedPendingPosition)

    clock.advance(0.5)
    try await deliver(makeClockedFix(latitude: 12.0, clock: clock, ageSeconds: 300), to: clockedService)

    XCTAssertEqual(clockedService.status, .dropped)
    XCTAssertEqual(clockedService.activeWatch?.coordinate?.latitude, 12.0)
  }

  func testAnchorService_lost_discardsLatestFix() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)
    clockedService.startSetupLocationUpdates()
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 0), to: clockedService)
    XCTAssertNotNil(clockedService.gpsAccuracy)

    struct GPSTestError: Error {}
    mockGPS.locationContinuation?.yield(.lost(GPSTestError()))
    try await waitFor { clockedService.latestFix == nil }

    XCTAssertNil(clockedService.gpsAccuracy)
    XCTAssertNil(clockedService.currentState.latestFix)
  }

  func testAnchorService_clear_discardsLatestFixOnlyWhenStreamStops() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)

    // 1. Setup updates active: the live fix survives `clear()`.
    clockedService.startSetupLocationUpdates()
    try await deliver(makeClockedFix(latitude: 10.0, clock: clock, ageSeconds: 0), to: clockedService)
    clockedService.clear()
    XCTAssertNotNil(clockedService.latestFix)

    // 2. Stream really stops: the cached fix is discarded.
    clockedService.stopSetupLocationUpdates()
    try await waitFor { clockedService.latestFix == nil }
    XCTAssertNil(clockedService.gpsAccuracy)
  }

  func testAnchorService_dropWithoutFix_transitionsToDroppedPendingPosition_andFulfillsOnFirstFix() async throws {
    // 1. Drop anchor when no GPS fix is available
    mockGPS.lastKnownLocation = nil
    service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))
    
    // Status must be .droppedPendingPosition and coordinate must be nil
    XCTAssertEqual(service.status, .droppedPendingPosition)
    XCTAssertNil(service.activeWatch?.coordinate)
    
    // 2. Simulate first incoming GPS fix
    let firstFixCoord = CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0)
    let firstFix = NavigationFix(
      coordinate: firstFixCoord,
      horizontalAccuracy: Measurement(value: 18.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(firstFix)
    try await waitFor { service.status == .dropped }
    
    // Status must now be .dropped with coordinate locked
    XCTAssertEqual(service.status, .dropped)
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 48.0)
    XCTAssertEqual(service.activeWatch?.initialAccuracy?.value, 18.0)
  }
  
  func testAnchorService_pendingDrop_inaccurateFix_staysPendingUntilAccurateFix() async throws {
    mockGPS.lastKnownLocation = nil
    // Radius 40 m -> fixes worse than 20 m must not place the anchor.
    service.drop(coordinate: nil, radius: Measurement(value: 40, unit: .meters))

    let inaccurateFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.0, longitude: -3.0),
      horizontalAccuracy: Measurement(value: 80.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(inaccurateFix)
    try await waitFor { service.gpsAccuracy?.value == 80.0 }
    XCTAssertEqual(service.status, .droppedPendingPosition)
    XCTAssertNil(service.activeWatch?.coordinate)

    let accurateFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 48.001, longitude: -3.0),
      horizontalAccuracy: Measurement(value: 8.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(accurateFix)
    try await waitFor { service.status == .dropped }
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 48.001)
  }

  func testAnchorService_dropWithDegradedAccuracy_persistsInitialAccuracy() async throws {
    let degradedFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 49.0, longitude: -4.0),
      horizontalAccuracy: Measurement(value: 65.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    service.drop(
      coordinate: degradedFix.coordinate,
      radius: Measurement(value: 50, unit: .meters),
      initialAccuracy: degradedFix.horizontalAccuracy
    )
    
    XCTAssertEqual(service.status, .dropped)
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 49.0)
    XCTAssertEqual(service.activeWatch?.initialAccuracy, Measurement(value: 65.0, unit: .meters))

    // Also verify nil coordinate resolves initialAccuracy from bestAvailableFix
    service.clear()
    mockGPS.lastKnownLocation = degradedFix
    service.drop(coordinate: nil, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(service.status, .dropped)
    XCTAssertEqual(service.activeWatch?.initialAccuracy, Measurement(value: 65.0, unit: .meters))
  }
  
  func testAnchorService_adjustAnchorPosition_updatesCoordinate_clearsInitialAccuracy_andRecalculatesDistance() async throws {
    let initialFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 30.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    
    // 1. Drop anchor with initial accuracy 30m
    service.drop(coordinate: initialFix.coordinate, radius: Measurement(value: 50, unit: .meters))
    mockGPS.simulateFix(initialFix)
    try await waitFor { service.status == .dropped && service.currentDistance != nil }
    
    XCTAssertEqual(service.status, .dropped)
    
    // 2. Adjust anchor position manually
    let newCoord = CLLocationCoordinate2D(latitude: 45.0005, longitude: -1.0)
    service.adjustAnchorPosition(to: newCoord)
    
    // Verify coordinate updated
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 45.0005)
    // Verify initialAccuracy reset to nil
    XCTAssertNil(service.activeWatch?.initialAccuracy)
    // Verify status maintained
    XCTAssertEqual(service.status, .dropped)
    // Verify distance recalculated immediately
    XCTAssertNotNil(service.currentDistance)
  }

  func testAnchorService_armingClearsInitialAccuracy_andDoesNotRestoreOnDisarm() async throws {
    let degradedFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 25.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )

    // 1. Drop with degraded accuracy -> initialAccuracy is preserved before arming.
    service.drop(
      coordinate: degradedFix.coordinate,
      radius: Measurement(value: 100, unit: .meters),
      initialAccuracy: degradedFix.horizontalAccuracy
    )
    mockGPS.simulateFix(degradedFix)
    try await waitFor { service.gpsAccuracy == degradedFix.horizontalAccuracy }
    XCTAssertEqual(service.activeWatch?.initialAccuracy, degradedFix.horizontalAccuracy)

    // 2. Arming validates the anchor point and clears initialAccuracy even while live GPS is degraded.
    service.arm(coordinate: degradedFix.coordinate, radius: Measurement(value: 100, unit: .meters))
    XCTAssertEqual(service.status, .armed)
    XCTAssertNil(service.activeWatch?.initialAccuracy)
    XCTAssertNil(mockStateStore.loadSession().activeWatch?.initialAccuracy)

    // 3. Disarming back to .dropped must not resurface the pre-arm degraded-drop warning.
    service.disarm()
    XCTAssertEqual(service.status, .dropped)
    XCTAssertNil(service.activeWatch?.initialAccuracy)
    XCTAssertNil(mockStateStore.loadSession().activeWatch?.initialAccuracy)
  }

  func testAnchorService_disarmClearsLegacyPersistedInitialAccuracy_preservingCreatedAtAndSwingHistory() async throws {
    let originalCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let swingPoint = AnchorSwingPoint(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0001),
      timestamp: originalCreatedAt.addingTimeInterval(60)
    )
    let legacyWatch = AnchorWatch(
      coordinate: CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0),
      radius: Measurement(value: 80, unit: .meters),
      initialAccuracy: Measurement(value: 25, unit: .meters),
      createdAt: originalCreatedAt,
      swingHistory: [swingPoint]
    )
    let legacyStore = MockAnchorStateStore()
    legacyStore.saveSession(AnchorSessionData(activeWatch: legacyWatch, status: .armed))

    let restoredService = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: legacyStore
    )
    XCTAssertEqual(restoredService.status, .armed)
    XCTAssertEqual(restoredService.activeWatch?.initialAccuracy, Measurement(value: 25, unit: .meters))

    restoredService.disarm()
    XCTAssertEqual(restoredService.status, .dropped)
    XCTAssertNil(restoredService.activeWatch?.initialAccuracy)
    XCTAssertEqual(restoredService.activeWatch?.createdAt, originalCreatedAt)
    XCTAssertEqual(restoredService.activeWatch?.swingHistory, [swingPoint])

    let persistedWatch = legacyStore.loadSession().activeWatch
    XCTAssertNil(persistedWatch?.initialAccuracy)
    XCTAssertEqual(persistedWatch?.createdAt, originalCreatedAt)
    XCTAssertEqual(persistedWatch?.swingHistory, [swingPoint])
  }
  
  func testAnchorService_adjustAnchorPosition_whenArmed_maintainsArmedStatus_andRecalculatesDistance() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    let fix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(fix)
    try await waitFor { service.status == .armed && service.currentDistance != nil }
    
    XCTAssertEqual(service.status, .armed)
    
    // Adjust position while armed
    let adjustedCoord = CLLocationCoordinate2D(latitude: 45.0002, longitude: -1.0)
    service.adjustAnchorPosition(to: adjustedCoord)
    
    XCTAssertEqual(service.status, .armed, "Status must remain .armed after manual adjustment")
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 45.0002)
    XCTAssertNil(service.activeWatch?.initialAccuracy)
    XCTAssertNotNil(service.currentDistance)
  }

  func testAnchorService_adjustAnchorPosition_whenNoGPSFix_updatesCoordinate_andLeavesDistanceNil() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    
    XCTAssertEqual(service.status, .dropped)
    
    // Adjust position without any incoming GPS fix
    let adjustedCoord = CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0)
    service.adjustAnchorPosition(to: adjustedCoord)
    
    XCTAssertEqual(service.activeWatch?.coordinate?.latitude, 45.001)
    XCTAssertNil(service.activeWatch?.initialAccuracy)
    XCTAssertNil(service.currentDistance)
  }

  func testAnchorService_cancelsLocationTask_whenSetupStopsAndInactive() async throws {
    service.startSetupLocationUpdates()
    XCTAssertEqual(mockGPS.requestLocationUpdatesCallCount, 1)
    
    service.stopSetupLocationUpdates()
    XCTAssertEqual(mockGPS.lastUpdateToken?.invalidateCallCount, 1)
    XCTAssertEqual(service.status, .inactive)
  }

  func testAnchorService_dropAndArmRestartGPSListening_afterClear() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.clear()
    try await waitFor { !self.mockGPS.isSubscribed }

    // 1. drop() must restart GPS listening after clear()
    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    try await waitFor { self.mockGPS.isSubscribed }

    let droppedFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.0001, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(droppedFix)
    try await waitFor { self.service.currentDistance != nil }

    // 2. arm() must also restart GPS listening after clear()
    service.clear()
    try await waitFor { !self.mockGPS.isSubscribed }

    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    try await waitFor { self.mockGPS.isSubscribed }

    let draggingFix = NavigationFix(
      coordinate: CLLocationCoordinate2D(latitude: 45.001, longitude: -1.0),
      horizontalAccuracy: Measurement(value: 5.0, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: Date()
    )
    mockGPS.simulateFix(draggingFix)
    try await waitFor { self.service.status.isAlarm }
    XCTAssertTrue(service.status.isAlarm)
  }

  func testAnchorService_clearPreservingSetupUpdates_keepsTokenAndGPSListeningActive() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    service.startSetupLocationUpdates()
    let setupToken = mockGPS.lastUpdateToken
    XCTAssertEqual(mockGPS.requestLocationUpdatesCallCount, 1)
    XCTAssertNotNil(setupToken)

    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    service.clear()

    XCTAssertEqual(service.status, .inactive)
    XCTAssertNil(service.activeWatch)
    XCTAssertEqual(setupToken?.invalidateCallCount, 0)
    XCTAssertTrue(mockGPS.isSubscribed)

    let updatedFix = makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 4.0)
    mockGPS.simulateFix(updatedFix)
    try await waitFor { self.service.gpsAccuracy == Measurement(value: 4.0, unit: .meters) }

    service.stopSetupLocationUpdates()
    try await waitFor { !self.mockGPS.isSubscribed }
    XCTAssertEqual(setupToken?.invalidateCallCount, 1)
  }

  func testAnchorService_processLocationFix_emitsSingleStateUpdatePerFix() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(500))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    var emittedStates: [AnchorState] = []

    let observationTask = Task { @MainActor in
      for await state in debouncedService.stateUpdates {
        emittedStates.append(state)
      }
    }
    defer { observationTask.cancel() }

    try await waitFor { emittedStates.count == 1 }
    emittedStates.removeAll()

    // 1. Setup (.inactive) fix emits exactly once
    debouncedService.startSetupLocationUpdates()
    mockGPS.simulateFix(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 6.0))
    try await waitFor { emittedStates.count >= 1 }
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(emittedStates.count, 1)
    XCTAssertEqual(emittedStates.first?.gpsAccuracy, Measurement(value: 6.0, unit: .meters))
    emittedStates.removeAll()

    // 2. .droppedPendingPosition -> .dropped fulfillment emits exactly once with coordinate + distance populated
    debouncedService.drop(coordinate: nil, radius: Measurement(value: 50.0, unit: .meters))
    try await waitFor { emittedStates.count == 1 }
    emittedStates.removeAll()

    mockGPS.simulateFix(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0))
    try await waitFor { emittedStates.count >= 1 }
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(emittedStates.count, 1)
    XCTAssertEqual(emittedStates.first?.status, .dropped)
    XCTAssertNotNil(emittedStates.first?.activeWatch?.coordinate)
    XCTAssertNotNil(emittedStates.first?.currentDistance)
    emittedStates.removeAll()

    // 3. .degraded fix in .armed emits exactly once (including updated isSensorDegraded flag)
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 150.0, unit: .meters))
    try await waitFor { emittedStates.count == 1 }
    emittedStates.removeAll()

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { emittedStates.count >= 1 }
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(emittedStates.count, 1)
    XCTAssertTrue(emittedStates.first?.isSensorDegraded == true)
    emittedStates.removeAll()

    // 4. .active fix triggering .alarm in .armed emits exactly once
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 50.0, unit: .meters))
    try await waitFor { emittedStates.count == 1 }
    emittedStates.removeAll()

    let outsideCoord = CLLocationCoordinate2D(latitude: 45.002, longitude: -1.0)
    mockGPS.simulateFix(makeFix(coordinate: outsideCoord, horizontalAccuracyMeters: 5.0))
    try await waitFor { emittedStates.count >= 1 }
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(emittedStates.count, 1)
    XCTAssertEqual(emittedStates.first?.status.isAlarm, true)
  }

  private func makeDebouncedService(degradedAlertDelay: Duration) async throws -> AnchorService {
    service.clear()
    try await waitFor { !self.mockGPS.isSubscribed }
    let debouncedService = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: mockStateStore,
      degradedAlertDelay: degradedAlertDelay
    )
    XCTAssertFalse(mockGPS.isSubscribed)
    return debouncedService
  }

  private func makeFix(
    coordinate: CLLocationCoordinate2D,
    horizontalAccuracyMeters: Double,
    timestamp: Date = Date()
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: horizontalAccuracyMeters, unit: .meters),
      courseOverGround: nil,
      courseOverGroundAccuracy: nil,
      speedOverGround: nil,
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  func testAnchorService_degradedGPS_debouncesAndCancelsOnRecovery() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(120))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.isSensorDegraded }

    // Must NOT trigger immediate dragging/poorAccuracy alarm during 2s debounce window
    XCTAssertEqual(debouncedService.status, .armed)
    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertTrue(mockNotif.sentNotifications.isEmpty)

    // Recover before debounce expires
    mockGPS.locationContinuation?.yield(.active(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0)))
    try await waitFor { !debouncedService.isSensorDegraded }
    try await Task.sleep(for: .milliseconds(180))

    XCTAssertEqual(debouncedService.status, .armed)
    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertTrue(mockNotif.sentNotifications.isEmpty)
  }

  func testAnchorService_degradedGPS_triggersPoorAccuracyAfterDelay_withoutDuplicateNotification() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(50))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.status.isAlarm && self.mockNotif.sentNotifications.count == 1 }
    try await Task.sleep(for: .milliseconds(80))

    XCTAssertEqual(mockAudio.startSirenCallCount, 1)
    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
    XCTAssertEqual(mockNotif.sentNotifications.first?.identifier, NotificationIntent.anchorDragging.rawValue)
    if case .poorAccuracy(let acc, let req) = debouncedService.alarmReason {
      XCTAssertEqual(acc.value, 65.0)
      XCTAssertEqual(req.value, 25.0)
    } else {
      XCTFail("Expected .poorAccuracy alarm reason, got \(String(describing: debouncedService.alarmReason))")
    }
  }

  func testAnchorService_degradedGPS_largeRadiusInsideCircle_staysArmedWithoutCriticalNotification() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(50))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    // Radius 150m -> requiredAccuracy 75m; 65m accuracy stays within requiredAccuracy while inside circle
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.isSensorDegraded }
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(debouncedService.status, .armed)
    XCTAssertTrue(debouncedService.isSensorDegraded)
    XCTAssertEqual(mockAudio.startSirenCallCount, 0)
    XCTAssertTrue(mockNotif.sentNotifications.isEmpty)
  }

  func testAnchorService_degradedGPS_cancelledByClear() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(100))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.isSensorDegraded }

    debouncedService.clear()
    try await Task.sleep(for: .milliseconds(160))

    XCTAssertEqual(debouncedService.status, .inactive)
    XCTAssertTrue(mockNotif.sentNotifications.isEmpty)
  }

  func testAnchorService_degradedGPS_cancelsPendingTimerOnLost() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(100))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.isSensorDegraded }

    struct GPSTestError: Error {}
    mockGPS.locationContinuation?.yield(.lost(GPSTestError()))
    try await waitFor { debouncedService.status.isAlarm && self.mockNotif.sentNotifications.count == 1 }
    try await Task.sleep(for: .milliseconds(160))

    XCTAssertEqual(mockNotif.sentNotifications.count, 1)
    XCTAssertEqual(mockNotif.sentNotifications.first?.identifier, NotificationIntent.anchorDragging.rawValue)
    XCTAssertEqual(debouncedService.status, .alarm(reason: .gpsSignalLost))
  }

  func testAnchorService_degradedGPS_worseningAccuracyAfterDebounce_triggersPoorAccuracyAlarm() async throws {
    let debouncedService = try await makeDebouncedService(degradedAlertDelay: .milliseconds(50))
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    // Radius 150m -> requiredAccuracy 75m
    debouncedService.arm(coordinate: anchorCoord, radius: Measurement(value: 150, unit: .meters))

    // 1. Enter .degraded with 65m accuracy (<= 75m requiredAccuracy) inside circle -> stays armed, no spurious notification
    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await waitFor { debouncedService.isSensorDegraded }
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(debouncedService.status, .armed)
    XCTAssertTrue(mockNotif.sentNotifications.isEmpty)

    // 2. Subsequent .degraded fix worsens to 120m (> 75m requiredAccuracy) -> triggers .poorAccuracy immediately
    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 120.0)))
    try await waitFor { debouncedService.status.isAlarm && self.mockNotif.sentNotifications.count == 1 }

    XCTAssertEqual(mockAudio.startSirenCallCount, 1)
    XCTAssertEqual(mockNotif.sentNotifications.last?.identifier, NotificationIntent.anchorDragging.rawValue)
    if case .poorAccuracy(let acc, let req) = debouncedService.alarmReason {
      XCTAssertEqual(acc.value, 120.0)
      XCTAssertEqual(req.value, 75.0)
    } else {
      XCTFail("Expected .poorAccuracy alarm reason, got \(String(describing: debouncedService.alarmReason))")
    }

    // 3. Degraded fix back <= 75m inside circle must NOT auto-resolve while still .degraded
    mockGPS.locationContinuation?.yield(.degraded(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 65.0)))
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertTrue(debouncedService.status.isAlarm)
    XCTAssertTrue(debouncedService.isSensorDegraded)

    // 4. Reliable .active fix inside circle auto-resolves
    for _ in 0..<AnchorService.fixesInsideCircleToResolve {
      mockGPS.locationContinuation?.yield(.active(makeFix(coordinate: anchorCoord, horizontalAccuracyMeters: 5.0)))
    }
    try await waitFor { debouncedService.status == .armed }
    XCTAssertFalse(debouncedService.isSensorDegraded)
  }

  func testAnchorService_armAndResumeArmedWatch_prepareAudioSession() async throws {
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    XCTAssertEqual(mockAudio.prepareAudioSessionCallCount, 0)

    service.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(mockAudio.prepareAudioSessionCallCount, 0)

    service.arm(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertEqual(mockAudio.prepareAudioSessionCallCount, 1)

    let droppedStore = MockAnchorStateStore()
    droppedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .dropped
    )
    let droppedAudio = MockAlarmAudioService()
    let droppedGPS = MockPositioningService()
    let droppedService = AnchorService(
      positioningService: droppedGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: droppedAudio,
      stateStore: droppedStore
    )
    try await waitFor { droppedGPS.isSubscribed }
    XCTAssertEqual(droppedService.status, .dropped)
    XCTAssertEqual(droppedAudio.prepareAudioSessionCallCount, 0)

    let persistedStore = MockAnchorStateStore()
    persistedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .armed
    )
    let resumedAudio = MockAlarmAudioService()
    let resumedGPS = MockPositioningService()
    let resumedService = AnchorService(
      positioningService: resumedGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: resumedAudio,
      stateStore: persistedStore
    )
    try await waitFor { resumedGPS.isSubscribed }

    XCTAssertEqual(resumedService.status, .armed)
    XCTAssertEqual(resumedAudio.prepareAudioSessionCallCount, 1)
    XCTAssertEqual(resumedAudio.startSirenCallCount, 0)

    let draggingStore = MockAnchorStateStore()
    draggingStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(
        coordinate: anchorCoord,
        radius: Measurement(value: 50, unit: .meters),
        initialAccuracy: Measurement(value: 5, unit: .meters)
      ),
      status: .alarm(
        reason: .distanceExceeded(
          distance: Measurement(value: 75, unit: .meters),
          radius: Measurement(value: 50, unit: .meters)
        )
      )
    )
    let draggingAudio = MockAlarmAudioService()
    let draggingGPS = MockPositioningService()
    let draggingService = AnchorService(
      positioningService: draggingGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: draggingAudio,
      stateStore: draggingStore
    )
    try await waitFor { draggingGPS.isSubscribed }

    XCTAssertTrue(draggingService.status.isAlarm)
    XCTAssertEqual(draggingAudio.prepareAudioSessionCallCount, 0)
    XCTAssertEqual(draggingAudio.startSirenCallCount, 1)
    XCTAssertTrue(draggingAudio.isPlaying)
  }

  func testSetSetupPreview_BroadcastsViaStateUpdatesAndDeduplicates() async throws {
    let mockGPS = MockPositioningService()
    let mockPrefs = MockPreferencesService()
    let mockNotif = MockNotificationService()
    let mockPermission = PermissionService(positioningService: mockGPS, notificationService: mockNotif)
    let mockMonitoring = DefaultBackgroundMonitoringService(positioningService: mockGPS)

    let service = AnchorService(
      positioningService: mockGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      stateStore: MockAnchorStateStore()
    )

    XCTAssertNil(service.currentState.setupPreview)

    var receivedPreviews: [AnchorSetupPreview?] = []
    let stream = service.stateUpdates
    let collector = Task { @MainActor in
      for await state in stream {
        receivedPreviews.append(state.setupPreview)
      }
    }
    defer { collector.cancel() }

    try await waitFor { receivedPreviews.count == 1 }
    XCTAssertNil(receivedPreviews[0])

    let preview = AnchorSetupPreview(
      radius: Measurement(value: 45, unit: .meters),
      isAdjustingAnchor: false,
      isPreparingDropAnchor: true
    )
    service.setSetupPreview(preview)
    XCTAssertEqual(service.currentState.setupPreview, preview)

    // Setting an identical preview must not emit a duplicate broadcast
    service.setSetupPreview(preview)

    try await waitFor { receivedPreviews.count == 2 }
    XCTAssertEqual(receivedPreviews[1], preview)

    service.setSetupPreview(nil)
    XCTAssertNil(service.currentState.setupPreview)

    try await waitFor { receivedPreviews.count == 3 }
    XCTAssertNil(receivedPreviews[2])
  }

  func testAnchorService_lazyGPSSubscription_staysIdleWhenInactive_andSubscribesWhenActive() async throws {
    let isolatedGPS = MockPositioningService()
    let inactiveService = AnchorService(
      positioningService: isolatedGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: MockAnchorStateStore()
    )

    XCTAssertEqual(inactiveService.status, .inactive)
    XCTAssertFalse(isolatedGPS.isSubscribed)
    XCTAssertEqual(isolatedGPS.locationUpdatesAccessCount, 0)

    // Setup updates subscribe immediately and stop cleanly when closed while inactive.
    inactiveService.startSetupLocationUpdates()
    XCTAssertTrue(isolatedGPS.isSubscribed)
    XCTAssertEqual(isolatedGPS.locationUpdatesAccessCount, 1)

    inactiveService.stopSetupLocationUpdates()
    try await waitFor { !isolatedGPS.isSubscribed }

    // Drop and arm subscribe lazily when transitioning out of `.inactive`.
    let anchorCoord = CLLocationCoordinate2D(latitude: 45.0, longitude: -1.0)
    inactiveService.drop(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters))
    XCTAssertTrue(isolatedGPS.isSubscribed)

    inactiveService.clear()
    try await waitFor { !isolatedGPS.isSubscribed }

    // Restoring a persisted non-inactive session subscribes on init.
    let persistedStore = MockAnchorStateStore()
    persistedStore.session = AnchorSessionData(
      activeWatch: AnchorWatch(coordinate: anchorCoord, radius: Measurement(value: 50, unit: .meters)),
      status: .dropped
    )
    let resumedGPS = MockPositioningService()
    let resumedService = AnchorService(
      positioningService: resumedGPS,
      preferencesService: mockPrefs,
      notificationService: mockNotif,
      permissionService: mockPermission,
      backgroundMonitoringService: mockMonitoring,
      alarmAudioService: mockAudio,
      stateStore: persistedStore
    )
    XCTAssertEqual(resumedService.status, .dropped)
    XCTAssertTrue(resumedGPS.isSubscribed)
  }

  func testAnchorService_startSetupLocationUpdates_hydratesFreshDegradedFixWhenInactive() async throws {
    let clock = TestClock()
    let clockedService = try await makeClockedService(clock)

    var emittedAccuracies: [Measurement<UnitLength>?] = []
    let collector = Task { @MainActor in
      for await state in clockedService.stateUpdates {
        emittedAccuracies.append(state.gpsAccuracy)
      }
    }
    defer { collector.cancel() }

    try await waitFor { emittedAccuracies.count == 1 }
    XCTAssertNil(emittedAccuracies[0])
    emittedAccuracies.removeAll()

    // 1. Stale lastKnownLocation (> 15 s) must not hydrate setup UI or emit a spurious update.
    mockGPS.lastKnownLocation = makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.0, longitude: -2.0),
      horizontalAccuracyMeters: 35.0,
      timestamp: clock.date.addingTimeInterval(-30)
    )
    clockedService.startSetupLocationUpdates()
    XCTAssertNil(clockedService.latestFix)
    XCTAssertNil(clockedService.gpsAccuracy)
    for _ in 0..<5 { await Task.yield() }
    XCTAssertTrue(emittedAccuracies.isEmpty)

    clockedService.stopSetupLocationUpdates()
    try await waitFor { emittedAccuracies.count == 1 }
    emittedAccuracies.removeAll()

    // 2. Fresh degraded lastKnownLocation (<= 15 s) hydrates immediately so the warning banner shows while stationary.
    let freshDegradedFix = makeFix(
      coordinate: CLLocationCoordinate2D(latitude: 47.1, longitude: -2.1),
      horizontalAccuracyMeters: 35.0,
      timestamp: clock.date.addingTimeInterval(-4)
    )
    mockGPS.lastKnownLocation = freshDegradedFix

    clockedService.startSetupLocationUpdates()
    XCTAssertEqual(clockedService.latestFix?.coordinate.latitude, 47.1)
    XCTAssertEqual(clockedService.gpsAccuracy, Measurement(value: 35.0, unit: .meters))

    try await waitFor { emittedAccuracies.count == 1 }
    XCTAssertEqual(emittedAccuracies[0], Measurement(value: 35.0, unit: .meters))

    // Closing setup clears the hydrated fix again while inactive.
    clockedService.stopSetupLocationUpdates()
    XCTAssertNil(clockedService.latestFix)
    XCTAssertNil(clockedService.gpsAccuracy)
  }
}



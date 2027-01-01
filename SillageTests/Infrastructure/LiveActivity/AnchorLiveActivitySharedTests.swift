//
//  AnchorLiveActivitySharedTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import AppIntents
import Foundation
import SillageLiveActivityShared
import Testing

@Suite("AnchorLiveActivityAttributes & RadarPoint")
struct AnchorLiveActivityAttributesTests {
  typealias ContentState = AnchorLiveActivityAttributes.ContentState
  typealias RadarPoint = ContentState.RadarPoint

  @Test("RadarPoint.clamped preserves in-bounds points and direction")
  func radarPointInBounds() throws {
    let point = RadarPoint(eastRatio: 0.6, northRatio: 0.8)
    let clamped = try #require(point.clamped(maxRadiusRatio: 1.5))

    #expect(clamped.isClamped == false)
    #expect(clamped.point == point)
    let direction = try #require(clamped.unitDirection)
    #expect(abs(direction.eastRatio - 0.6) < 1e-9)
    #expect(abs(direction.northRatio - 0.8) < 1e-9)
  }

  @Test("RadarPoint.clamped clamps out-of-bounds points radially while preserving bearing")
  func radarPointClamped() throws {
    let point = RadarPoint(eastRatio: 3.0, northRatio: 4.0) // magnitude 5.0
    let clamped = try #require(point.clamped(maxRadiusRatio: 1.5))

    #expect(clamped.isClamped == true)
    #expect(abs(clamped.point.eastRatio - 0.9) < 1e-9)
    #expect(abs(clamped.point.northRatio - 1.2) < 1e-9)
    let direction = try #require(clamped.unitDirection)
    #expect(abs(direction.eastRatio - 0.6) < 1e-9)
    #expect(abs(direction.northRatio - 0.8) < 1e-9)
  }

  @Test("RadarPoint.clamped handles origin and normalizes negative zero")
  func radarPointOrigin() throws {
    let origin = RadarPoint(eastRatio: -0.0, northRatio: 0.0)
    let clamped = try #require(origin.clamped())

    #expect(clamped.isClamped == false)
    #expect(clamped.unitDirection == nil)
    #expect(clamped.point.eastRatio == 0)
    #expect(clamped.point.eastRatio.sign == .plus)
    #expect(clamped.point.northRatio == 0)
  }

  @Test("RadarPoint.clamped returns nil for invalid coordinates or radius (safety: never default to anchor center)")
  func radarPointInvalidReturnsNil() {
    #expect(RadarPoint(eastRatio: .nan, northRatio: 0.2).clamped() == nil)
    #expect(RadarPoint(eastRatio: 0.2, northRatio: .infinity).clamped() == nil)
    #expect(RadarPoint(eastRatio: -.infinity, northRatio: 0.0).clamped() == nil)
    #expect(RadarPoint(eastRatio: 0.5, northRatio: 0.5).clamped(maxRadiusRatio: 0) == nil)
    #expect(RadarPoint(eastRatio: 0.5, northRatio: 0.5).clamped(maxRadiusRatio: -1.5) == nil)
    #expect(RadarPoint(eastRatio: 0.5, northRatio: 0.5).clamped(maxRadiusRatio: .nan) == nil)
  }

  @Test("ContentState typed Measurement accessors and derived accuracyRadiusRatio")
  func contentStateValidMeasurements() throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let state = ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 18.0,
      radiusMeters: 40.0,
      gpsAccuracyMeters: 4.0,
      lastFixDate: now,
      expiresAt: now.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit),
      vesselEastRatio: 0.3,
      vesselNorthRatio: -0.2
    )

    #expect(state.distance == Measurement(value: 18.0, unit: .meters))
    #expect(state.radius == Measurement(value: 40.0, unit: .meters))
    #expect(state.gpsAccuracy == Measurement(value: 4.0, unit: .meters))
    let ratio = try #require(state.accuracyRadiusRatio)
    #expect(abs(ratio - 0.1) < 1e-9)
    let distanceRatio = try #require(state.distanceRadiusRatio)
    #expect(abs(distanceRatio - 0.45) < 1e-9)
    #expect(state.isApproachingLimit == false)
    #expect(state.vesselPoint == RadarPoint(eastRatio: 0.3, northRatio: -0.2))
    #expect(state.canSilenceAlarm == false)
  }

  @Test("isApproachingLimit triggers at >= 75% radius only while armed (not dropped or dragging)")
  func approachingLimitThreshold() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let dropped = ContentState(
      watchStatus: .dropped,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 35.0,
      radiusMeters: 40.0,
      gpsAccuracyMeters: 4.0,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(dropped.watchStatus.isArmedOrAlarming == false)
    #expect(dropped.isApproachingLimit == false)

    let pending = ContentState(
      watchStatus: .droppedPendingPosition,
      isMuted: false,
      signalHealth: .uncertain,
      distanceMeters: nil,
      radiusMeters: 40.0,
      gpsAccuracyMeters: nil,
      lastFixDate: nil,
      expiresAt: now
    )
    #expect(pending.watchStatus.isArmedOrAlarming == false)
    #expect(pending.isApproachingLimit == false)

    let approaching = ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 30.0,
      radiusMeters: 40.0,
      gpsAccuracyMeters: 4.0,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(approaching.watchStatus.isArmedOrAlarming == true)
    #expect(approaching.isApproachingLimit == true)

    let alarming = ContentState(
      watchStatus: .alarm(reason: .distanceExceeded),
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 45.0,
      radiusMeters: 40.0,
      gpsAccuracyMeters: 4.0,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(alarming.watchStatus.isArmedOrAlarming == true)
    #expect(alarming.isApproachingLimit == false)
  }

  @Test("ContentState returns nil for invalid measurements and normalizes negative zero")
  func contentStateInvalidMeasurements() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let invalid = ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .degraded,
      distanceMeters: .nan,
      radiusMeters: 0,
      gpsAccuracyMeters: -5,
      lastFixDate: nil,
      expiresAt: now,
      vesselEastRatio: .infinity,
      vesselNorthRatio: 0.1
    )

    #expect(invalid.distance == nil)
    #expect(invalid.radius == nil)
    #expect(invalid.gpsAccuracy == nil)
    #expect(invalid.accuracyRadiusRatio == nil)
    #expect(invalid.distanceRadiusRatio == nil)
    #expect(invalid.isApproachingLimit == false)
    #expect(invalid.vesselPoint == nil)

    let negZero = ContentState(
      watchStatus: .armed,
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: -0.0,
      radiusMeters: 30,
      gpsAccuracyMeters: -0.0,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(negZero.distance?.value == 0)
    #expect(negZero.distance?.value.sign == .plus)
    #expect(negZero.gpsAccuracy?.value == 0)
    #expect(negZero.gpsAccuracy?.value.sign == .plus)
  }

  @Test("watchStatus remains alarm when siren is muted while canSilenceAlarm turns false")
  func watchStatusOrthogonalToMuted() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let unmutedAlarm = ContentState(
      watchStatus: .alarm(reason: .distanceExceeded),
      isMuted: false,
      signalHealth: .nominal,
      distanceMeters: 42,
      radiusMeters: 35,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(unmutedAlarm.watchStatus.isAlarm == true)
    #expect(unmutedAlarm.watchStatus.alarmReason == .distanceExceeded)
    #expect(unmutedAlarm.canSilenceAlarm == true)

    let mutedAlarm = ContentState(
      watchStatus: .alarm(reason: .distanceExceeded),
      isMuted: true,
      signalHealth: .nominal,
      distanceMeters: 42,
      radiusMeters: 35,
      gpsAccuracyMeters: 4,
      lastFixDate: now,
      expiresAt: now
    )
    #expect(mutedAlarm.watchStatus.isAlarm == true)
    #expect(mutedAlarm.canSilenceAlarm == false)
  }

  @Test("WatchStatus decodes legacy 'dragging' ActivityKit payloads into .alarm(reason:)")
  func watchStatusLegacyDraggingDecoding() throws {
    let legacyJSON = #"{"dragging":{"reason":"poorAccuracy"}}"#
    let decoded = try JSONDecoder().decode(ContentState.WatchStatus.self, from: Data(legacyJSON.utf8))
    #expect(decoded == .alarm(reason: .poorAccuracy))
  }

  @Test("isDistanceAlert and isAccuracyAlert distinguish radius breaches from GPS sensor alarms")
  func distanceAndAccuracyAlertFlags() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    func makeState(_ status: ContentState.WatchStatus) -> ContentState {
      ContentState(
        watchStatus: status,
        isMuted: false,
        signalHealth: .degraded,
        distanceMeters: 10,
        radiusMeters: 300,
        gpsAccuracyMeters: 300,
        lastFixDate: now,
        expiresAt: now
      )
    }

    // Radius breaches highlight distance, not accuracy.
    #expect(makeState(.alarm(reason: .distanceExceeded)).isDistanceAlert == true)
    #expect(makeState(.alarm(reason: .distanceExceeded)).isAccuracyAlert == false)
    #expect(makeState(.alarm(reason: .debugSimulation)).isDistanceAlert == true)
    #expect(makeState(.alarm(reason: .debugSimulation)).isAccuracyAlert == false)

    // Poor accuracy highlights accuracy, never an in-circle distance.
    #expect(makeState(.alarm(reason: .poorAccuracy)).isDistanceAlert == false)
    #expect(makeState(.alarm(reason: .poorAccuracy)).isAccuracyAlert == true)

    // GPS loss highlights neither distance nor accuracy.
    #expect(makeState(.alarm(reason: .gpsSignalLost)).isDistanceAlert == false)
    #expect(makeState(.alarm(reason: .gpsSignalLost)).isAccuracyAlert == false)

    // Non-alarm statuses set both alert flags to false.
    for nonAlarm: ContentState.WatchStatus in [.droppedPendingPosition, .dropped, .armed] {
      #expect(makeState(nonAlarm).isDistanceAlert == false)
      #expect(makeState(nonAlarm).isAccuracyAlert == false)
    }
  }

  @Test("Encoded ContentState with 16 swingTrail points round-trips well below ActivityKit 4 KB cap")
  func payloadRoundTripAndSizeBudget() throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let trail = (0..<16).map { index in
      RadarPoint(
        eastRatio: Double(index) * 0.051234,
        northRatio: -Double(index) * 0.043219
      )
    }
    let state = ContentState(
      watchStatus: .alarm(reason: .distanceExceeded),
      isMuted: false,
      signalHealth: .uncertain,
      distanceMeters: 52.4,
      radiusMeters: 35.0,
      gpsAccuracyMeters: 6.5,
      lastFixDate: now,
      expiresAt: now.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit),
      vesselEastRatio: 1.15,
      vesselNorthRatio: -0.95,
      swingTrail: trail
    )

    let data = try JSONEncoder().encode(state)
    #expect(data.count < 4096)

    let jsonString = try #require(String(data: data, encoding: .utf8))
    #expect(!jsonString.contains("accuracyRadiusRatio"))
    #expect(!jsonString.contains("distanceRadiusRatio"))

    let decoded = try JSONDecoder().decode(ContentState.self, from: data)
    #expect(decoded == state)

    // Verify round-trip encoding for `.dropped` and `.droppedPendingPosition` as well.
    for unarmedStatus: ContentState.WatchStatus in [.dropped, .droppedPendingPosition] {
      let unarmedState = ContentState(
        watchStatus: unarmedStatus,
        isMuted: false,
        signalHealth: unarmedStatus == .dropped ? .nominal : .uncertain,
        distanceMeters: unarmedStatus == .dropped ? 14.0 : nil,
        radiusMeters: 35.0,
        gpsAccuracyMeters: unarmedStatus == .dropped ? 4.0 : nil,
        lastFixDate: unarmedStatus == .dropped ? now : nil,
        expiresAt: now.addingTimeInterval(AnchorLiveActivityAttributes.activityDurationLimit)
      )
      let unarmedData = try JSONEncoder().encode(unarmedState)
      #expect(unarmedData.count < 4096)
      let unarmedDecoded = try JSONDecoder().decode(ContentState.self, from: unarmedData)
      #expect(unarmedDecoded == unarmedState)
    }
  }
}

@Suite("AnchorLiveActivityFormatters")
struct AnchorLiveActivityFormattersTests {
  private let metricLocale = Locale(identifier: "fr_FR")
  private let usLocale = Locale(identifier: "en_US")

  @Test("Formats anchor distances in meters for metric locale and feet for US locale")
  func metricAndImperialFormatting() {
    let distance = Measurement<UnitLength>(value: 35, unit: .meters)

    let metricFormatted = AnchorLiveActivityFormatters.anchorDistance(distance, locale: metricLocale)
    #expect(metricFormatted.contains("35"))
    #expect(metricFormatted.contains("m"))

    let usFormatted = AnchorLiveActivityFormatters.anchorDistance(distance, locale: usLocale)
    #expect(usFormatted.contains("115"))
    #expect(usFormatted.contains("ft"))
  }

  @Test("compactAnchorDistance omits grouping separators so 1600 ft fits Dynamic Island compact")
  func compactImperialFormatting() {
    let maxImperialRadius = Measurement<UnitLength>(value: 1600, unit: .feet)
    let compact = AnchorLiveActivityFormatters.compactAnchorDistance(
      maxImperialRadius,
      locale: usLocale
    )
    #expect(compact == "1600 ft")

    let compactMetric = AnchorLiveActivityFormatters.compactAnchorDistance(
      Measurement(value: 1200, unit: .meters),
      locale: metricLocale
    )
    // In `fr_FR`, `\u{202F}` separates the number from `"m"`; verifying the `"1200"` prefix
    // directly confirms that no thousands grouping separator was inserted inside the digits.
    #expect(compactMetric.hasPrefix("1200"))
    #expect(compactMetric.hasSuffix("m"))
  }

  @Test("fixTime formats static 24-hour HH:mm across locales")
  func fixTimeFormatting() throws {
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc

    let morningDate = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 3, minute: 7))
    )
    #expect(AnchorLiveActivityFormatters.fixTime(morningDate, timeZone: utc, calendar: calendar) == "03:07")

    let nightDate = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 45))
    )
    #expect(AnchorLiveActivityFormatters.fixTime(nightDate, timeZone: utc, calendar: calendar) == "23:45")
  }

  @Test("Handles nil, negative, non-finite, and negative zero safely")
  func edgeCasesFormatting() {
    #expect(AnchorLiveActivityFormatters.anchorDistance(nil, locale: metricLocale) == "—")
    #expect(
      AnchorLiveActivityFormatters.anchorDistance(
        Measurement(value: -1, unit: .meters),
        locale: metricLocale
      ) == "—"
    )
    #expect(
      AnchorLiveActivityFormatters.anchorDistance(
        Measurement(value: .nan, unit: .meters),
        locale: metricLocale
      ) == "—"
    )
    #expect(
      AnchorLiveActivityFormatters.anchorDistance(
        Measurement(value: .infinity, unit: .meters),
        locale: metricLocale
      ) == "—"
    )

    let zeroFormatted = AnchorLiveActivityFormatters.anchorDistance(
      Measurement(value: -0.0, unit: .meters),
      locale: metricLocale
    )
    #expect(!zeroFormatted.contains("-"))
    #expect(zeroFormatted.contains("0"))
  }

  @Test("distanceOverRadius rejects non-positive or missing radius")
  func distanceOverRadiusFormatting() {
    let dist = Measurement<UnitLength>(value: 18, unit: .meters)
    let radius = Measurement<UnitLength>(value: 35, unit: .meters)

    let nominal = AnchorLiveActivityFormatters.distanceOverRadius(
      distance: dist,
      radius: radius,
      locale: metricLocale
    )
    #expect(nominal.contains("18"))
    #expect(nominal.contains("35"))
    #expect(nominal.contains(" / "))

    let zeroRadius = AnchorLiveActivityFormatters.distanceOverRadius(
      distance: dist,
      radius: Measurement(value: 0, unit: .meters),
      locale: metricLocale
    )
    #expect(zeroRadius.hasSuffix(" / —"))

    let nilDistance = AnchorLiveActivityFormatters.distanceOverRadius(
      distance: nil,
      radius: radius,
      locale: metricLocale
    )
    #expect(nilDistance.hasPrefix("— / "))
  }

  @Test("gpsAccuracy formats valid accuracy with ± prefix and returns nil on invalid inputs")
  func gpsAccuracyFormatting() throws {
    let formatted = try #require(
      AnchorLiveActivityFormatters.gpsAccuracy(
        Measurement(value: 4, unit: .meters),
        locale: metricLocale
      )
    )
    #expect(formatted.hasPrefix("±"))
    #expect(formatted.contains("4"))

    #expect(AnchorLiveActivityFormatters.gpsAccuracy(nil, locale: metricLocale) == nil)
    #expect(
      AnchorLiveActivityFormatters.gpsAccuracy(
        Measurement(value: -2, unit: .meters),
        locale: metricLocale
      ) == nil
    )
    #expect(
      AnchorLiveActivityFormatters.gpsAccuracy(
        Measurement(value: .nan, unit: .meters),
        locale: metricLocale
      ) == nil
    )
  }
}

@Suite("AnchorLiveActivityCommandBridge & SilenceAnchorAlarmIntent", .serialized)
struct AnchorLiveActivityCommandBridgeTests {
  private actor SpyCommandHandler: AnchorLiveActivityCommandHandling {
    private(set) var silenceCallCount = 0

    func silenceAnchorAlarm() async {
      silenceCallCount += 1
    }
  }

  @Test("SilenceAnchorAlarmIntent declares Lock Screen non-foreground configuration")
  func intentConfiguration() {
    #expect(SilenceAnchorAlarmIntent.openAppWhenRun == false)
    #expect(SilenceAnchorAlarmIntent.isDiscoverable == false)
    #expect(SilenceAnchorAlarmIntent.authenticationPolicy == .alwaysAllowed)
  }

  @Test("SilenceAnchorAlarmIntent invokes registered command handler")
  func intentInvokesRegisteredHandler() async throws {
    defer { AnchorLiveActivityCommandBridge.clear() }

    let spy = SpyCommandHandler()
    AnchorLiveActivityCommandBridge.register(spy)

    _ = try await SilenceAnchorAlarmIntent().perform()

    let count = await spy.silenceCallCount
    #expect(count == 1)
  }

  @Test("SilenceAnchorAlarmIntent completes gracefully when no handler is registered")
  func intentWithNoHandlerDoesNotThrow() async throws {
    AnchorLiveActivityCommandBridge.clear()
    defer { AnchorLiveActivityCommandBridge.clear() }

    #expect(AnchorLiveActivityCommandBridge.currentHandler() == nil)
    _ = try await SilenceAnchorAlarmIntent().perform()
  }
}

@Suite("AnchorLiveActivityDeepLink")
struct AnchorLiveActivityDeepLinkTests {
  @Test("Recognizes production and debug anchor deep-link URLs regardless of case, trailing slash, or query")
  func recognizesValidAnchorURLs() throws {
    let validURLStrings = [
      "sillage://anchor",
      "sillage-debug://anchor",
      "SILLAGE://ANCHOR",
      "sillage://anchor/",
      "sillage-debug://anchor?source=live_activity"
    ]
    for raw in validURLStrings {
      let url = try #require(URL(string: raw))
      #expect(AnchorLiveActivityDeepLink.isSupportedScheme(url))
      #expect(AnchorLiveActivityDeepLink.isAnchorURL(url))
    }
  }

  @Test("Rejects unrelated schemes, unknown hosts, and unexpected subpaths")
  func rejectsInvalidAnchorURLs() throws {
    let nonAnchorSillageURLs = [
      "sillage://settings",
      "sillage-debug://anchor/details",
      "sillage://"
    ]
    for raw in nonAnchorSillageURLs {
      let url = try #require(URL(string: raw))
      #expect(AnchorLiveActivityDeepLink.isSupportedScheme(url))
      #expect(!AnchorLiveActivityDeepLink.isAnchorURL(url))
    }

    let externalURLs = [
      "https://anchor",
      "http://alcyone-sillage.com/anchor",
      "file:///tmp/chart.mbtiles"
    ]
    for raw in externalURLs {
      let url = try #require(URL(string: raw))
      #expect(!AnchorLiveActivityDeepLink.isSupportedScheme(url))
      #expect(!AnchorLiveActivityDeepLink.isAnchorURL(url))
    }
  }

  @Test("Resolves configured bundle URL scheme and produces a valid anchor deep-link URL")
  func resolvesAnchorURLFromHostBundle() throws {
    let url = try #require(AnchorLiveActivityDeepLink.anchorURL())
    #expect(AnchorLiveActivityDeepLink.isAnchorURL(url))
    #expect(url.host == AnchorLiveActivityDeepLink.anchorHost)
    #if DEBUG
    #expect(url.scheme == AnchorLiveActivityDeepLink.debugScheme)
    #else
    #expect(url.scheme == AnchorLiveActivityDeepLink.productionScheme)
    #endif
  }
}

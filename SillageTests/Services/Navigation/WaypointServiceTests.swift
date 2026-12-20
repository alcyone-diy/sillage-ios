//
//  WaypointServiceTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
@Suite("Waypoint Service Tests")
struct WaypointServiceTests {

  private static let laRochelle = CLLocationCoordinate2D(latitude: 46.1591, longitude: -1.1520)

  @Test("setWaypointVisibility updates only visibility and preserves other fields")
  func setWaypointVisibilityPreservesOtherFields() async throws {
    let db = try DatabaseManager.inMemory()
    let service = WaypointService(databaseManager: db)

    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    let waypoint = Waypoint(
      id: "wpt-vis-1",
      name: "Boyard",
      description: "Cardinal buoy",
      symbol: "buoy",
      colorHex: "#FF9500",
      isVisible: true,
      coordinate: Self.laRochelle,
      timestamp: timestamp
    )
    try await service.saveWaypoint(waypoint)

    try await service.setWaypointVisibility(id: waypoint.id, isVisible: false)
    let hidden = try #require(try await service.fetchWaypoint(id: waypoint.id))
    #expect(!hidden.isVisible)
    #expect(hidden.name == waypoint.name)
    #expect(hidden.description == waypoint.description)
    #expect(hidden.symbol == waypoint.symbol)
    #expect(hidden.colorHex == waypoint.colorHex)
    #expect(hidden.coordinate == waypoint.coordinate)
    #expect(hidden.timestamp == waypoint.timestamp)

    try await service.setWaypointVisibility(id: waypoint.id, isVisible: true)
    let shown = try #require(try await service.fetchWaypoint(id: waypoint.id))
    #expect(shown.isVisible)
  }

  @Test("setWaypointVisibility throws notFound for an unknown waypoint ID")
  func setWaypointVisibilityThrowsNotFoundForUnknownID() async throws {
    let db = try DatabaseManager.inMemory()
    let service = WaypointService(databaseManager: db)

    await #expect(throws: WaypointError.notFound) {
      try await service.setWaypointVisibility(id: "missing-waypoint", isVisible: false)
    }
  }
}

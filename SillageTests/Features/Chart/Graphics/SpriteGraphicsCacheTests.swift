//
//  SpriteGraphicsCacheTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Sillage

@MainActor
@Suite("Sprite Graphics Cache Tests")
struct SpriteGraphicsCacheTests {

  private static let light2x = UITraitCollection { mutableTraits in
    mutableTraits.userInterfaceStyle = .light
    mutableTraits.displayScale = 2.0
  }
  private static let dark2x = UITraitCollection { mutableTraits in
    mutableTraits.userInterfaceStyle = .dark
    mutableTraits.displayScale = 2.0
  }
  private static let light3x = UITraitCollection { mutableTraits in
    mutableTraits.userInterfaceStyle = .light
    mutableTraits.displayScale = 3.0
  }

  @Test("VesselGraphicsFactory caches images across identical calls and isolates traits")
  func testVesselGraphicsFactoryCaching() throws {
    let size = MarineTheme.ChartMetrics.vesselCursorBaseSize
    let fill1 = UIColor(MarineTheme.standard.colors.accent)
    let fill2 = UIColor(MarineTheme.standard.colors.accent)
    let halo = UIColor(MarineTheme.standard.colors.chartSymbolHalo)

    let first = try #require(
      VesselGraphicsFactory.createVesselImage(size: size, color: fill1, strokeColor: halo, traitCollection: Self.light2x)
    )
    let second = try #require(
      VesselGraphicsFactory.createVesselImage(size: size, color: fill2, strokeColor: halo, traitCollection: Self.light2x)
    )
    let dark = try #require(
      VesselGraphicsFactory.createVesselImage(size: size, color: fill1, strokeColor: halo, traitCollection: Self.dark2x)
    )
    let scale3x = try #require(
      VesselGraphicsFactory.createVesselImage(size: size, color: fill1, strokeColor: halo, traitCollection: Self.light3x)
    )

    #expect(first === second)
    #expect(first !== dark)
    #expect(first !== scale3x)
    #expect(first.size == size)
    #expect(scale3x.scale == 3.0)
    #expect(VesselGraphicsFactory.createVesselImage(size: .zero, color: .blue) == nil)

    // Stationary cursor sprite shares the cache safely without colliding with the directional arrow
    // and isolates Light/Dark appearance and 2x/3x display scale identically.
    let stationarySize = MarineTheme.ChartMetrics.vesselStationaryCursorBaseSize
    let stationaryFirst = try #require(
      VesselGraphicsFactory.createStationaryVesselImage(
        size: stationarySize, color: fill1, strokeColor: halo, traitCollection: Self.light2x
      )
    )
    let stationarySecond = try #require(
      VesselGraphicsFactory.createStationaryVesselImage(
        size: stationarySize, color: fill2, strokeColor: halo, traitCollection: Self.light2x
      )
    )
    let stationaryDark = try #require(
      VesselGraphicsFactory.createStationaryVesselImage(
        size: stationarySize, color: fill1, strokeColor: halo, traitCollection: Self.dark2x
      )
    )
    let stationary3x = try #require(
      VesselGraphicsFactory.createStationaryVesselImage(
        size: stationarySize, color: fill1, strokeColor: halo, traitCollection: Self.light3x
      )
    )

    #expect(stationaryFirst === stationarySecond)
    #expect(stationaryFirst !== first)
    #expect(stationaryFirst !== stationaryDark)
    #expect(stationaryFirst !== stationary3x)
    #expect(stationaryFirst.size == stationarySize)
    #expect(stationary3x.scale == 3.0)
    #expect(VesselGraphicsFactory.createStationaryVesselImage(size: .zero, color: .blue) == nil)
  }

  @Test("RouteGraphicsFactory caches direction arrows and numbered point badges")
  func testRouteGraphicsFactoryCaching() throws {
    let halo1 = UIColor(MarineTheme.standard.colors.chartSymbolHalo)
    let halo2 = UIColor(MarineTheme.standard.colors.chartSymbolHalo)

    let arrow1 = try #require(
      RouteGraphicsFactory.createDirectionArrowImage(fill: .white, halo: halo1, traitCollection: Self.light2x)
    )
    let arrow2 = try #require(
      RouteGraphicsFactory.createDirectionArrowImage(fill: .white, halo: halo2, traitCollection: Self.light2x)
    )
    let arrowDark = try #require(
      RouteGraphicsFactory.createDirectionArrowImage(fill: .white, halo: halo1, traitCollection: Self.dark2x)
    )

    #expect(arrow1 === arrow2)
    #expect(arrow1 !== arrowDark)

    let blue = UIColor(red: 0.0, green: 0.3, blue: 0.9, alpha: 1.0)
    let red = UIColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1.0)
    let badge1 = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: blue, halo: halo1, traitCollection: Self.light2x)
    )
    let badge2 = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: blue, halo: halo2, traitCollection: Self.light2x)
    )
    let badgeOtherNumber = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 8, fill: blue, halo: halo1, traitCollection: Self.light2x)
    )
    let badgeOtherColor = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: red, halo: halo1, traitCollection: Self.light2x)
    )
    let badgeOtherHalo = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: blue, halo: .black, traitCollection: Self.light2x)
    )
    let badgeDark = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: blue, halo: halo1, traitCollection: Self.dark2x)
    )
    let badge3x = try #require(
      RouteGraphicsFactory.createPointBadgeImage(number: 7, fill: blue, halo: halo1, traitCollection: Self.light3x)
    )

    #expect(badge1 === badge2)
    #expect(badge1 !== badgeOtherNumber)
    #expect(badge1 !== badgeOtherColor)
    #expect(badge1 !== badgeOtherHalo)
    #expect(badge1 !== badgeDark)
    #expect(badge1 !== badge3x)
    #expect(badge3x.scale == 3.0)
    #expect(RouteGraphicsFactory.createPointBadgeImage(number: 0, fill: blue, halo: halo1) == nil)

    // The variant token must change with appearance, halo, and display scale so `StyleSpriteRegistry` re-uploads in place.
    let variant = RouteGraphicsFactory.pointBadgeVariant(halo: halo1, traitCollection: Self.light2x)
    #expect(variant == RouteGraphicsFactory.pointBadgeVariant(halo: halo2, traitCollection: Self.light2x))
    #expect(variant != RouteGraphicsFactory.pointBadgeVariant(halo: halo1, traitCollection: Self.dark2x))
    #expect(variant != RouteGraphicsFactory.pointBadgeVariant(halo: .black, traitCollection: Self.light2x))
    #expect(variant != RouteGraphicsFactory.pointBadgeVariant(halo: halo1, traitCollection: Self.light3x))
  }

  @Test("ChartToolsStyleRenderer caches target aiming crosshair sprite per theme and traits")
  func testTargetAimingCrosshairCaching() throws {
    let crosshair1 = try #require(
      ChartToolsStyleRenderer.targetAimingCrosshairImage(for: .standard, traitCollection: Self.light2x)
    )
    let crosshair2 = try #require(
      ChartToolsStyleRenderer.targetAimingCrosshairImage(for: .standard, traitCollection: Self.light2x)
    )
    let crosshairDark = try #require(
      ChartToolsStyleRenderer.targetAimingCrosshairImage(for: .standard, traitCollection: Self.dark2x)
    )
    let crosshair3x = try #require(
      ChartToolsStyleRenderer.targetAimingCrosshairImage(for: .standard, traitCollection: Self.light3x)
    )
    let crosshairGlove = try #require(
      ChartToolsStyleRenderer.targetAimingCrosshairImage(for: .gloveMode, traitCollection: Self.light2x)
    )

    #expect(crosshair1 === crosshair2)
    #expect(crosshair1 !== crosshairDark)
    #expect(crosshair1 !== crosshair3x)
    #expect(crosshair1 !== crosshairGlove)
    #expect(crosshair3x.scale == 3.0)
  }
}

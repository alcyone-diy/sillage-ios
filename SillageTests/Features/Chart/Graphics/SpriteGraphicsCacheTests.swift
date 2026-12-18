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

  private static let light2x = UITraitCollection(traitsFrom: [
    UITraitCollection(userInterfaceStyle: .light),
    UITraitCollection(displayScale: 2.0)
  ])
  private static let dark2x = UITraitCollection(traitsFrom: [
    UITraitCollection(userInterfaceStyle: .dark),
    UITraitCollection(displayScale: 2.0)
  ])
  private static let light3x = UITraitCollection(traitsFrom: [
    UITraitCollection(userInterfaceStyle: .light),
    UITraitCollection(displayScale: 3.0)
  ])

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
  }

  @Test("RouteGraphicsFactory caches direction arrows and numbered point labels")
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

    let label1 = try #require(RouteGraphicsFactory.createPointLabelImage(number: 7, traitCollection: Self.light2x))
    let label2 = try #require(RouteGraphicsFactory.createPointLabelImage(number: 7, traitCollection: Self.light2x))
    let labelOther = try #require(RouteGraphicsFactory.createPointLabelImage(number: 8, traitCollection: Self.light2x))
    let label3x = try #require(RouteGraphicsFactory.createPointLabelImage(number: 7, traitCollection: Self.light3x))

    #expect(label1 === label2)
    #expect(label1 !== labelOther)
    #expect(label1 !== label3x)
    #expect(label3x.scale == 3.0)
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

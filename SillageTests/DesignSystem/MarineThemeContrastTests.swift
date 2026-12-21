//
//  MarineThemeContrastTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import Sillage

@Suite("MarineTheme Warning Contrast")
@MainActor
struct MarineThemeContrastTests {

  private struct SRGBColor {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    /// Relative luminance per WCAG 2.1 §1.4.3.
    var relativeLuminance: Double {
      func linearize(_ channel: Double) -> Double {
        let clamped = min(max(channel, 0), 1)
        return clamped <= 0.04045
          ? clamped / 12.92
          : pow((clamped + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linearize(red)
        + 0.7152 * linearize(green)
        + 0.0722 * linearize(blue)
    }

    func composited(over background: SRGBColor) -> SRGBColor {
      let invAlpha = 1.0 - alpha
      return SRGBColor(
        red: red * alpha + background.red * invAlpha,
        green: green * alpha + background.green * invAlpha,
        blue: blue * alpha + background.blue * invAlpha,
        alpha: 1.0
      )
    }
  }

  private nonisolated static let interfaceStyles: [UIUserInterfaceStyle] = [.light, .dark]
  private nonisolated static let interfaceLevels: [UIUserInterfaceLevel] = [.base, .elevated]

  private func resolveSRGB(
    _ color: Color,
    style: UIUserInterfaceStyle,
    level: UIUserInterfaceLevel = .base
  ) throws -> SRGBColor {
    let traits = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: style),
      UITraitCollection(userInterfaceLevel: level)
    ])
    let resolved = UIColor(color).resolvedColor(with: traits)
    let srgbSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let converted = try #require(
      resolved.cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil)
    )
    let components = try #require(converted.components)
    try #require(components.count >= 4)
    return SRGBColor(
      red: Double(components[0]),
      green: Double(components[1]),
      blue: Double(components[2]),
      alpha: Double(components[3])
    )
  }

  private func contrastRatio(_ foreground: SRGBColor, against background: SRGBColor) -> Double {
    let fg = foreground.alpha < 1.0 ? foreground.composited(over: background) : foreground
    let lighter = max(fg.relativeLuminance, background.relativeLuminance)
    let darker = min(fg.relativeLuminance, background.relativeLuminance)
    return (lighter + 0.05) / (darker + 0.05)
  }

  @Test(
    "Warning foreground meets WCAG AA (4.5:1) against surfaceBackground and panelBackground across styles and elevation levels",
    arguments: interfaceStyles, interfaceLevels
  )
  func warningForegroundContrastAgainstSurfaces(
    style: UIUserInterfaceStyle,
    level: UIUserInterfaceLevel
  ) throws {
    let colors = MarineTheme.standard.colors
    let warning = try resolveSRGB(colors.warning, style: style, level: level)

    let surface = try resolveSRGB(colors.surfaceBackground, style: style, level: level)
    let surfaceRatio = contrastRatio(warning, against: surface)
    #expect(
      surfaceRatio >= 4.5,
      "Expected warning contrast >= 4.5:1 against surfaceBackground (style=\(style.rawValue), level=\(level.rawValue)), got \(surfaceRatio)"
    )

    let panel = try resolveSRGB(colors.panelBackground, style: style, level: level)
    let panelRatio = contrastRatio(warning, against: panel)
    #expect(
      panelRatio >= 4.5,
      "Expected warning contrast >= 4.5:1 against panelBackground (style=\(style.rawValue), level=\(level.rawValue)), got \(panelRatio)"
    )
  }

  @Test(
    "Warning banner icon and primary text meet high-contrast thresholds on warningBackground across styles and elevation levels",
    arguments: interfaceStyles, interfaceLevels
  )
  func warningBannerContrast(
    style: UIUserInterfaceStyle,
    level: UIUserInterfaceLevel
  ) throws {
    let colors = MarineTheme.standard.colors
    let surface = try resolveSRGB(colors.surfaceBackground, style: style, level: level)
    let bannerBackground = try resolveSRGB(colors.warningBackground, style: style, level: level)
      .composited(over: surface)
    let warningIcon = try resolveSRGB(colors.warning, style: style, level: level)
    let bannerText = try resolveSRGB(colors.textPrimary, style: style, level: level)

    let iconRatio = contrastRatio(warningIcon, against: bannerBackground)
    #expect(
      iconRatio >= 4.5,
      "Expected warning icon contrast >= 4.5:1 (style=\(style.rawValue), level=\(level.rawValue)), got \(iconRatio)"
    )

    let textRatio = contrastRatio(bannerText, against: bannerBackground)
    #expect(
      textRatio >= 7.0,
      "Expected banner text contrast >= 7.0:1 (WCAG AAA) (style=\(style.rawValue), level=\(level.rawValue)), got \(textRatio)"
    )
  }

  @Test(
    "Foreground on solid warning surface meets WCAG AA (4.5:1) in Light and Dark Mode",
    arguments: interfaceStyles
  )
  func onWarningButtonContrast(style: UIUserInterfaceStyle) throws {
    let colors = MarineTheme.standard.colors
    let warningFill = try resolveSRGB(colors.warning, style: style)
    let onWarning = try resolveSRGB(colors.onWarning, style: style)

    let ratio = contrastRatio(onWarning, against: warningFill)
    #expect(ratio >= 4.5, "Expected onWarning contrast >= 4.5:1 in style \(style.rawValue), got \(ratio)")
  }
}

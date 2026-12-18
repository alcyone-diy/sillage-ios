//
//  MarinePinGraphicsFactoryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-10-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import UIKit
import XCTest
@testable import Sillage

@MainActor
final class MarinePinGraphicsFactoryTests: XCTestCase {

  func testCanvasDimensionsAre52x84() {
    XCTAssertEqual(MarinePinGraphicsFactory.canvasSize.width, 52.0)
    XCTAssertEqual(MarinePinGraphicsFactory.canvasSize.height, 84.0)
  }

  func testCreateMeasurePinImage_returnsValidDimensions() {
    let theme = MarineTheme.standard
    let imageA = MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: theme)
    let imageB = MarinePinGraphicsFactory.createMeasurePinImage(for: .end, isSelected: true, theme: theme)

    XCTAssertNotNil(imageA)
    XCTAssertNotNil(imageB)
    XCTAssertEqual(imageA?.size.width, 52.0)
    XCTAssertEqual(imageA?.size.height, 84.0)
    XCTAssertEqual(imageB?.size.width, 52.0)
    XCTAssertEqual(imageB?.size.height, 84.0)
  }

  func testCreatePinImage_cachingMechanism() {
    let theme = MarineTheme.standard
    let img1 = MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: theme)
    let img2 = MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: theme)

    XCTAssertNotNil(img1)
    XCTAssertNotNil(img2)
    XCTAssertTrue(img1 === img2, "MarinePinGraphicsFactory should return cached image pointer for identical parameters")
  }

  func testCreatePinImage_differentStylesProduceDifferentImages() {
    let style1 = MarinePinGraphicsFactory.Style(
      fillColor: .white,
      strokeColor: .blue,
      badgeColor: .blue,
      reticleColor: .blue,
      centerDotColor: .blue
    )
    let style2 = MarinePinGraphicsFactory.Style(
      fillColor: .black,
      strokeColor: .red,
      badgeColor: .red,
      reticleColor: .red,
      centerDotColor: .red
    )

    let img1 = MarinePinGraphicsFactory.createPinImage(badge: .icon(.crosshair), style: style1, cacheKey: "test-style1-\(style1.colorSignature)")
    let img2 = MarinePinGraphicsFactory.createPinImage(badge: .icon(.crosshair), style: style2, cacheKey: "test-style2-\(style2.colorSignature)")

    XCTAssertNotNil(img1)
    XCTAssertNotNil(img2)
    XCTAssertFalse(img1 === img2, "Different styles must not return the same cached instance")
  }

  func testColorSignatureIncludesCenterDotColorAndScaleAndIsDeterministic() {
    let traits = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .light),
      UITraitCollection(displayScale: 3.0)
    ])
    let styleYellow = MarinePinGraphicsFactory.Style(
      fillColor: UIColor(MarineTheme.standard.colors.surfaceBackground),
      strokeColor: .blue,
      badgeColor: .blue,
      reticleColor: .cyan,
      centerDotColor: .yellow,
      scale: 1.08
    )
    let styleYellowDuplicate = MarinePinGraphicsFactory.Style(
      fillColor: UIColor(MarineTheme.standard.colors.surfaceBackground),
      strokeColor: .blue,
      badgeColor: .blue,
      reticleColor: .cyan,
      centerDotColor: .yellow,
      scale: 1.08
    )
    let styleRed = MarinePinGraphicsFactory.Style(
      fillColor: UIColor(MarineTheme.standard.colors.surfaceBackground),
      strokeColor: .blue,
      badgeColor: .blue,
      reticleColor: .cyan,
      centerDotColor: .red,
      scale: 1.08
    )

    let signature = styleYellow.colorSignature(for: traits)
    XCTAssertTrue(signature.contains("1.08"), "Signature must include scale")
    XCTAssertEqual(signature, styleYellowDuplicate.colorSignature(for: traits), "Dynamic color signatures must be deterministic")
    XCTAssertNotEqual(signature, styleRed.colorSignature(for: traits), "Signature must reflect centerDotColor")
    XCTAssertFalse(signature.contains("0x"), "Signature must never embed heap pointer addresses")
  }

  func testMeasurePinCacheDifferentiatesInterfaceStyleScaleAndGloveMode() throws {
    let light2x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .light),
      UITraitCollection(displayScale: 2.0)
    ])
    let dark2x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .dark),
      UITraitCollection(displayScale: 2.0)
    ])
    let light3x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .light),
      UITraitCollection(displayScale: 3.0)
    ])

    let keyLight = MarinePinGraphicsFactory.measurePinCacheKey(for: .start, isSelected: false, theme: .standard, traitCollection: light2x)
    let keyDark = MarinePinGraphicsFactory.measurePinCacheKey(for: .start, isSelected: false, theme: .standard, traitCollection: dark2x)
    let key3x = MarinePinGraphicsFactory.measurePinCacheKey(for: .start, isSelected: false, theme: .standard, traitCollection: light3x)
    let keyGlove = MarinePinGraphicsFactory.measurePinCacheKey(for: .start, isSelected: false, theme: .gloveMode, traitCollection: light2x)

    XCTAssertNotEqual(keyLight, keyDark)
    XCTAssertNotEqual(keyLight, key3x)
    XCTAssertNotEqual(keyLight, keyGlove)
    XCTAssertFalse(keyLight.contains("0x"))

    let imgLight1 = try XCTUnwrap(MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: .standard, traitCollection: light2x))
    let imgLight2 = try XCTUnwrap(MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: .standard, traitCollection: light2x))
    let imgDark = try XCTUnwrap(MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: .standard, traitCollection: dark2x))
    let img3x = try XCTUnwrap(MarinePinGraphicsFactory.createMeasurePinImage(for: .start, isSelected: false, theme: .standard, traitCollection: light3x))

    XCTAssertTrue(imgLight1 === imgLight2, "Identical measure pin requests must hit NSCache")
    XCTAssertFalse(imgLight1 === imgDark, "Light and Dark mode sprites must not collide in NSCache")
    XCTAssertFalse(imgLight1 === img3x, "Different display scales must not collide in NSCache")
    XCTAssertEqual(img3x.scale, 3.0)
  }

  func testCreatePinImage_qualifiesCustomCacheKeyWithTraits() throws {
    let light2x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .light),
      UITraitCollection(displayScale: 2.0)
    ])
    let dark2x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .dark),
      UITraitCollection(displayScale: 2.0)
    ])
    let light3x = UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: .light),
      UITraitCollection(displayScale: 3.0)
    ])
    let style = MarinePinGraphicsFactory.Style(
      fillColor: UIColor(MarineTheme.standard.colors.surfaceBackground),
      strokeColor: .blue,
      badgeColor: .blue,
      reticleColor: .blue,
      centerDotColor: .blue
    )

    let imgLight1 = try XCTUnwrap(MarinePinGraphicsFactory.createPinImage(badge: .text("X"), style: style, cacheKey: "custom-key", traitCollection: light2x))
    let imgLight2 = try XCTUnwrap(MarinePinGraphicsFactory.createPinImage(badge: .text("X"), style: style, cacheKey: "custom-key", traitCollection: light2x))
    let imgDark = try XCTUnwrap(MarinePinGraphicsFactory.createPinImage(badge: .text("X"), style: style, cacheKey: "custom-key", traitCollection: dark2x))
    let img3x = try XCTUnwrap(MarinePinGraphicsFactory.createPinImage(badge: .text("X"), style: style, cacheKey: "custom-key", traitCollection: light3x))

    XCTAssertTrue(imgLight1 === imgLight2)
    XCTAssertFalse(imgLight1 === imgDark, "Custom cacheKey must still isolate Light and Dark modes")
    XCTAssertFalse(imgLight1 === img3x, "Custom cacheKey must still isolate display scales")
    XCTAssertEqual(img3x.scale, 3.0)
  }
}

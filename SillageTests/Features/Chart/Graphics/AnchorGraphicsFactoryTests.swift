//
//  AnchorGraphicsFactoryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-08-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import UIKit
@testable import Sillage

@MainActor
final class AnchorGraphicsFactoryTests: XCTestCase {

  func testCreateAnchorImage_returnsValidImage() {
    let size = CGSize(width: 32, height: 32)
    let color = UIColor.cyan

    let image = AnchorGraphicsFactory.createAnchorImage(size: size, color: color)

    XCTAssertNotNil(image)
    XCTAssertEqual(image?.size.width, 32)
    XCTAssertEqual(image?.size.height, 32)
  }

  func testCreateAnchorImage_usesCacheForSameParameters() {
    let size = CGSize(width: 32, height: 32)
    let color = UIColor.green

    let image1 = AnchorGraphicsFactory.createAnchorImage(size: size, color: color)
    let image2 = AnchorGraphicsFactory.createAnchorImage(size: size, color: color)

    XCTAssertNotNil(image1)
    XCTAssertNotNil(image2)
    XCTAssertTrue(image1 === image2, "AnchorGraphicsFactory should return cached image instance for identical color and size")
  }

  func testCreateAnchorImageForTheme_usesDeterministicCacheAcrossInterfaceStyleAndScale() throws {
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

    let key = AnchorGraphicsFactory.anchorCacheKey(
      for: .armed,
      theme: .standard,
      size: CGSize(width: 44, height: 44),
      traitCollection: light2x
    )
    XCTAssertEqual(key, "anchor-day-light-2.0-standard-armed-44.00x44.00")

    let image1 = try XCTUnwrap(AnchorGraphicsFactory.createAnchorImage(for: .armed, theme: .standard, traitCollection: light2x))
    let image2 = try XCTUnwrap(AnchorGraphicsFactory.createAnchorImage(for: .armed, theme: .standard, traitCollection: light2x))
    let darkImage = try XCTUnwrap(AnchorGraphicsFactory.createAnchorImage(for: .armed, theme: .standard, traitCollection: dark2x))
    let image3x = try XCTUnwrap(AnchorGraphicsFactory.createAnchorImage(for: .armed, theme: .standard, traitCollection: light3x))

    XCTAssertTrue(image1 === image2)
    XCTAssertFalse(image1 === darkImage)
    XCTAssertFalse(image1 === image3x)
    XCTAssertEqual(image3x.scale, 3.0)
  }
}

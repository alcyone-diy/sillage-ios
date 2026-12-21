//
//  StyleSpriteRegistryTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@Suite("Style Sprite Registry Tests")
struct StyleSpriteRegistryTests {

  private final class StyleStub {}

  @Test("Names are remembered for the style and variant they were uploaded to")
  func remembersNamesForSameStyleAndVariant() {
    let style = StyleStub()
    var registry = StyleSpriteRegistry()

    let hasBadgeBeforeUpload = registry.contains("badge-1", in: style, variant: "v1")
    #expect(!hasBadgeBeforeUpload)
    registry.insert("badge-1", in: style, variant: "v1")
    let hasUploadedBadge = registry.contains("badge-1", in: style, variant: "v1")
    #expect(hasUploadedBadge)
    let hasOtherBadge = registry.contains("badge-2", in: style, variant: "v1")
    #expect(!hasOtherBadge)
  }

  @Test("A new style starts empty, so its badges are uploaded again instead of silently missing")
  func newStyleStartsEmpty() {
    let oldStyle = StyleStub()
    let newStyle = StyleStub()
    var registry = StyleSpriteRegistry()
    registry.insert("badge-1", in: oldStyle, variant: "v1")

    let hasBadgeOnNewStyle = registry.contains("badge-1", in: newStyle, variant: "v1")
    #expect(!hasBadgeOnNewStyle)
    // Rebinding dropped the old list: going back does not resurrect it.
    let hasBadgeBackOnOldStyle = registry.contains("badge-1", in: oldStyle, variant: "v1")
    #expect(!hasBadgeBackOnOldStyle)
  }

  @Test("Changing variant clears tracked names on the same style so sprites are overwritten in place")
  func variantChangeClearsTrackedNames() {
    let style = StyleStub()
    var registry = StyleSpriteRegistry()
    registry.insert("badge-1", in: style, variant: "light@2.0")

    let hasBadgeOnNewVariant = registry.contains("badge-1", in: style, variant: "dark@2.0")
    #expect(!hasBadgeOnNewVariant)
    registry.insert("badge-1", in: style, variant: "dark@2.0")
    let hasBadgeAfterReupload = registry.contains("badge-1", in: style, variant: "dark@2.0")
    #expect(hasBadgeAfterReupload)
    // Returning to the previous variant also re-uploads because those names were overwritten in place.
    let hasBadgeBackOnOldVariant = registry.contains("badge-1", in: style, variant: "light@2.0")
    #expect(!hasBadgeBackOnOldVariant)
  }

  @Test("Reset clears tracked names even for the same style and variant")
  func resetClearsTrackedNames() {
    let style = StyleStub()
    var registry = StyleSpriteRegistry()
    registry.insert("badge-1", in: style, variant: "v1")

    registry.reset()
    #expect(!registry.isBound)
    let hasBadgeAfterReset = registry.contains("badge-1", in: style, variant: "v1")
    #expect(!hasBadgeAfterReset)
  }

  @Test("Deallocating the tracked style unbinds the registry without retaining it")
  func freedStyleUnbindsRegistry() {
    var registry = StyleSpriteRegistry()
    weak var weakStyle: StyleStub?

    do {
      let style = StyleStub()
      weakStyle = style
      registry.insert("badge-1", in: style, variant: "v1")
      #expect(registry.isBound)
    }

    // Weak binding guarantees both zero retention and no stale identity match even if a later style reuses the address.
    #expect(weakStyle == nil)
    #expect(!registry.isBound)

    let nextStyle = StyleStub()
    let hasBadgeOnNextStyle = registry.contains("badge-1", in: nextStyle, variant: "v1")
    #expect(!hasBadgeOnNextStyle)
  }
}

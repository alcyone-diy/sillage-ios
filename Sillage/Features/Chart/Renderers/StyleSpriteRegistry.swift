//
//  StyleSpriteRegistry.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Names of the sprites already uploaded to one map style for a given visual variant, so renderers skip
/// `MLNStyle.image(forName:)`, which copies the stored bitmap into a new `UIImage` instead of only checking presence.
///
/// Why bound to the style's identity and active variant instead of only a reset hook on style reload: a reload path
/// that forgot the reset would leave names marked as uploaded on a style that lacks them, and the matching route
/// badges would silently vanish from the chart. The style is held weakly, so even a new style allocated at a freed
/// style's address (where an `ObjectIdentifier` would collide) starts with an empty list. Changing `variant` clears
/// the list so sprites are overwritten in place via `MLNStyle.setImage(_:forName:)` under stable names without
/// growing the GPU sprite atlas.
struct StyleSpriteRegistry {
  private weak var style: AnyObject?
  private var variant: String?
  private var names: Set<String> = []

  var isBound: Bool {
    style != nil
  }

  mutating func contains(_ name: String, in style: AnyObject, variant: String) -> Bool {
    bind(to: style, variant: variant)
    return names.contains(name)
  }

  mutating func insert(_ name: String, in style: AnyObject, variant: String) {
    bind(to: style, variant: variant)
    names.insert(name)
  }

  mutating func reset() {
    style = nil
    variant = nil
    names = []
  }

  private mutating func bind(to style: AnyObject, variant: String) {
    guard self.style !== style || self.variant != variant else { return }
    self.style = style
    self.variant = variant
    names = []
  }
}

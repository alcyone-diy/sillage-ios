//
//  SpriteCacheKey.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-17.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import UIKit

/// Deterministic, pointer-free cache key components for MapLibre GPU sprite caches.
/// Why: `UIColor.description` embeds heap pointers for SwiftUI-bridged dynamic colors (causing 0% `NSCache` hit rates)
/// and ignores `userInterfaceStyle`, which could serve light-mode sprites in dark mode.
@MainActor
enum SpriteCacheKey {

  static func resolvedDisplayScale(for traitCollection: UITraitCollection) -> CGFloat {
    if traitCollection.displayScale > 0 {
      return traitCollection.displayScale
    }
    let currentScale = UITraitCollection.current.displayScale
    if currentScale > 0 {
      return currentScale
    }
    return UIGraphicsImageRendererFormat.preferred().scale
  }

  static func paletteToken(for palette: MarineTheme.Palette) -> String {
    switch palette {
    case .day:
      return "day"
    }
  }

  static func interfaceStyleToken(for style: UIUserInterfaceStyle) -> String {
    switch style {
    case .light:
      return "light"
    case .dark:
      return "dark"
    case .unspecified:
      return "unspecified"
    @unknown default:
      return "unknown-\(style.rawValue)"
    }
  }

  static func gloveToken(isGloveMode: Bool) -> String {
    isGloveMode ? "glove" : "standard"
  }

  static func sizeToken(for size: CGSize) -> String {
    String(format: "%.2fx%.2f", size.width, size.height)
  }

  static func colorSignature(for color: UIColor, traitCollection: UITraitCollection) -> String {
    let resolved = color.resolvedColor(with: traitCollection)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    if resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
      return String(format: "%.4f,%.4f,%.4f,%.4f", red, green, blue, alpha)
    }
    var white: CGFloat = 0
    if resolved.getWhite(&white, alpha: &alpha) {
      return String(format: "w%.4f,%.4f", white, alpha)
    }
    if let components = resolved.cgColor.components {
      let spaceName = (resolved.cgColor.colorSpace?.name as String?) ?? "unknown"
      let formatted = components.map { String(format: "%.4f", $0) }.joined(separator: ",")
      return "cg[\(spaceName):\(formatted)]"
    }
    return "unresolved"
  }
}

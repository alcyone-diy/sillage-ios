//
//  RouteGraphicsFactory.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-28.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import UIKit

/// Generates the GPU sprites used by route layers: the direction chevron repeated along each leg
/// and the numbered label drawn on every route point.
///
/// Why sprites instead of text layers: the blank base style declares no glyph source, so MapLibre text cannot render.
@MainActor
enum RouteGraphicsFactory {

  static let arrowCacheCountLimit = 16
  static let pointLabelCacheCountLimit = 128

  private static let arrowCache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = arrowCacheCountLimit
    return cache
  }()

  private static let pointLabelCache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = pointLabelCacheCountLimit
    return cache
  }()

  private static let arrowSize = CGSize(width: 18.0, height: 18.0)
  private static let labelSize = CGSize(width: 24.0, height: 24.0)

  /// Chevron pointing to +X (east). With `symbol-placement: line` MapLibre rotates it along the leg direction.
  static func createDirectionArrowImage(
    fill: UIColor,
    halo: UIColor,
    traitCollection: UITraitCollection = .current
  ) -> UIImage? {
    let interfaceStyleKey = SpriteCacheKey.interfaceStyleToken(for: traitCollection.userInterfaceStyle)
    let displayScale = SpriteCacheKey.resolvedDisplayScale(for: traitCollection)
    let fillKey = SpriteCacheKey.colorSignature(for: fill, traitCollection: traitCollection)
    let haloKey = SpriteCacheKey.colorSignature(for: halo, traitCollection: traitCollection)
    let key = "route-arrow-\(interfaceStyleKey)-\(displayScale)-\(fillKey)-\(haloKey)" as NSString

    if let cached = arrowCache.object(forKey: key) {
      return cached
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = displayScale
    format.opaque = false

    let renderer = UIGraphicsImageRenderer(size: arrowSize, format: format)
    var renderedImage: UIImage?
    traitCollection.performAsCurrent {
      renderedImage = renderer.image { context in
        let cgContext = context.cgContext
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 4.0, y: 3.0))
        path.addLine(to: CGPoint(x: 14.0, y: 9.0))
        path.addLine(to: CGPoint(x: 4.0, y: 15.0))

        cgContext.setLineCap(.round)
        cgContext.setLineJoin(.round)

        // Halo first so the chevron stays legible over both light and dark charts.
        cgContext.setLineWidth(5.0)
        halo.setStroke()
        cgContext.addPath(path.cgPath)
        cgContext.strokePath()

        cgContext.setLineWidth(2.5)
        fill.setStroke()
        cgContext.addPath(path.cgPath)
        cgContext.strokePath()
      }
    }

    guard let image = renderedImage else { return nil }
    arrowCache.setObject(image, forKey: key)
    return image
  }

  /// Bold white ordinal with a dark outline, centered, to be drawn above a colored circle.
  static func createPointLabelImage(
    number: Int,
    traitCollection: UITraitCollection = .current
  ) -> UIImage? {
    let displayScale = SpriteCacheKey.resolvedDisplayScale(for: traitCollection)
    let key = "route-point-label-\(number)-\(displayScale)" as NSString

    if let cached = pointLabelCache.object(forKey: key) {
      return cached
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = displayScale
    format.opaque = false

    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.alignment = .center
    let font = UIFont.systemFont(ofSize: number >= 100 ? 9.0 : (number >= 10 ? 11.0 : 13.0), weight: .heavy)
    let text = NSString(string: String(number))

    let outlineAttributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: UIColor.black.withAlphaComponent(0.85),
      .strokeColor: UIColor.black.withAlphaComponent(0.85),
      .strokeWidth: 6.0,
      .paragraphStyle: paragraphStyle
    ]
    let fillAttributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: UIColor.white,
      .paragraphStyle: paragraphStyle
    ]

    let image = UIGraphicsImageRenderer(size: labelSize, format: format).image { _ in
      let textSize = text.size(withAttributes: fillAttributes)
      let rect = CGRect(
        x: 0.0,
        y: (labelSize.height - textSize.height) / 2.0,
        width: labelSize.width,
        height: textSize.height
      )
      text.draw(in: rect, withAttributes: outlineAttributes)
      text.draw(in: rect, withAttributes: fillAttributes)
    }

    pointLabelCache.setObject(image, forKey: key)
    return image
  }
}

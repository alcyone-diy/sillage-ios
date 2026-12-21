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
/// and the numbered badge drawn on every route point.
///
/// Why sprites instead of text layers: the blank base style declares no glyph source, so MapLibre text cannot render.
@MainActor
enum RouteGraphicsFactory {

  static let arrowCacheCountLimit = 16
  static let pointBadgeCacheCountLimit = 256

  private static let arrowCache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = arrowCacheCountLimit
    return cache
  }()

  private static let pointBadgeCache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = pointBadgeCacheCountLimit
    return cache
  }()

  private static let arrowSize = CGSize(width: 18.0, height: 18.0)
  private static let pointBadgeDiscRadius: CGFloat = 11.0
  private static let pointBadgeHaloWidth: CGFloat = 2.0
  /// Disc plus halo ring (26 pt), with 1 pt of room for anti-aliasing.
  private static let pointBadgeSize = CGSize(width: 28.0, height: 28.0)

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

  /// Token naming the theme-, appearance- and display-dependent look of the point badges. Tracked by
  /// `StyleSpriteRegistry` so theme or scale changes overwrite existing sprites in place without renaming them.
  static func pointBadgeVariant(halo: UIColor, traitCollection: UITraitCollection = .current) -> String {
    let interfaceStyleKey = SpriteCacheKey.interfaceStyleToken(for: traitCollection.userInterfaceStyle)
    let haloKey = SpriteCacheKey.colorSignature(for: halo, traitCollection: traitCollection)
    let displayScale = SpriteCacheKey.resolvedDisplayScale(for: traitCollection)
    return "\(interfaceStyleKey)-\(haloKey)@\(displayScale)"
  }

  /// Complete route point badge: colored disc, halo ring, and bold white ordinal with a dark outline.
  ///
  /// Why one sprite instead of a circle layer under a label layer: MapLibre draws layer by layer, so with two layers
  /// every disc was painted before every digit and the digit of a point leaked over the disc of a nearby point when
  /// zoomed out. One opaque sprite per point lets a badge cover its neighbour whole, at the same GPU cost.
  static func createPointBadgeImage(
    number: Int,
    fill: UIColor,
    halo: UIColor,
    traitCollection: UITraitCollection = .current
  ) -> UIImage? {
    guard number > 0 else { return nil }
    let interfaceStyleKey = SpriteCacheKey.interfaceStyleToken(for: traitCollection.userInterfaceStyle)
    let displayScale = SpriteCacheKey.resolvedDisplayScale(for: traitCollection)
    let fillKey = SpriteCacheKey.colorSignature(for: fill, traitCollection: traitCollection)
    let haloKey = SpriteCacheKey.colorSignature(for: halo, traitCollection: traitCollection)
    let key = "route-point-badge-\(number)-\(interfaceStyleKey)-\(displayScale)-\(fillKey)-\(haloKey)" as NSString

    if let cached = pointBadgeCache.object(forKey: key) {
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

    var renderedImage: UIImage?
    traitCollection.performAsCurrent {
      renderedImage = UIGraphicsImageRenderer(size: pointBadgeSize, format: format).image { context in
        let cgContext = context.cgContext
        let center = CGPoint(x: pointBadgeSize.width / 2.0, y: pointBadgeSize.height / 2.0)

        // Same outer geometry as the former MapLibre circle layer; filling the outer halo disc instead of stroking
        // edge-to-edge prevents an anti-aliasing seam between the halo and the colored disc.
        let outerRadius = pointBadgeDiscRadius + pointBadgeHaloWidth
        cgContext.addEllipse(in: CGRect(
          x: center.x - outerRadius, y: center.y - outerRadius, width: outerRadius * 2.0, height: outerRadius * 2.0
        ))
        halo.setFill()
        cgContext.fillPath()

        cgContext.addEllipse(in: CGRect(
          x: center.x - pointBadgeDiscRadius,
          y: center.y - pointBadgeDiscRadius,
          width: pointBadgeDiscRadius * 2.0,
          height: pointBadgeDiscRadius * 2.0
        ))
        fill.setFill()
        cgContext.fillPath()

        let textSize = text.size(withAttributes: fillAttributes)
        let rect = CGRect(
          x: 0.0,
          y: (pointBadgeSize.height - textSize.height) / 2.0,
          width: pointBadgeSize.width,
          height: textSize.height
        )
        text.draw(in: rect, withAttributes: outlineAttributes)
        text.draw(in: rect, withAttributes: fillAttributes)
      }
    }

    guard let image = renderedImage else { return nil }
    pointBadgeCache.setObject(image, forKey: key)
    return image
  }
}

//
//  VesselGraphicsFactory.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import UIKit

@MainActor
enum VesselGraphicsFactory {

  static let cacheCountLimit = 16

  private static let cache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = cacheCountLimit
    return cache
  }()

  /// Draws a sleek isosceles triangle pointing upwards and returns it as a UIImage.
  /// The center of the generated image matches the vessel's pivot point.
  static func createVesselImage(
    size: CGSize,
    color: UIColor,
    strokeColor: UIColor = .white,
    traitCollection: UITraitCollection = .current
  ) -> UIImage? {
    guard size.width > 0, size.height > 0 else { return nil }

    let sizeKey = SpriteCacheKey.sizeToken(for: size)
    let interfaceStyleKey = SpriteCacheKey.interfaceStyleToken(for: traitCollection.userInterfaceStyle)
    let displayScale = SpriteCacheKey.resolvedDisplayScale(for: traitCollection)
    let fillKey = SpriteCacheKey.colorSignature(for: color, traitCollection: traitCollection)
    let strokeKey = SpriteCacheKey.colorSignature(for: strokeColor, traitCollection: traitCollection)
    let key = "vessel-\(sizeKey)-\(interfaceStyleKey)-\(displayScale)-\(fillKey)-\(strokeKey)" as NSString

    if let cached = cache.object(forKey: key) {
      return cached
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = displayScale
    format.opaque = false

    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    var renderedImage: UIImage?
    traitCollection.performAsCurrent {
      renderedImage = renderer.image { _ in
        // Draw an isosceles triangle with a V-cut at the bottom whose visual center of mass
        // lands at the canvas center (w/2, h/2) so MapLibre pivots around the vessel's center.
        let shapeHeight = size.height * 0.8
        let shapeWidth = size.width * 0.8

        let centerX = size.width / 2
        let centerY = size.height / 2

        // An isosceles triangle with height H has its centroid at H/3 from the base:
        // top point is 2/3 H above center, base is 1/3 H below center.
        let topY = centerY - (shapeHeight * 2.0 / 3.0)
        let bottomY = centerY + (shapeHeight * 1.0 / 3.0)

        let topPoint = CGPoint(x: centerX, y: topY)
        let bottomLeft = CGPoint(x: centerX - shapeWidth / 2, y: bottomY)
        let bottomRight = CGPoint(x: centerX + shapeWidth / 2, y: bottomY)
        let bottomCenter = CGPoint(x: centerX, y: centerY + (shapeHeight * 0.1))

        let path = UIBezierPath()
        path.move(to: topPoint)
        path.addLine(to: bottomRight)
        path.addLine(to: bottomCenter)
        path.addLine(to: bottomLeft)
        path.close()

        color.setFill()
        path.fill()

        strokeColor.setStroke()
        path.lineWidth = 1.5
        path.stroke()
      }
    }

    guard let image = renderedImage else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }
}

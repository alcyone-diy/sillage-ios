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

  static let cacheCountLimit = 32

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

  /// Draws a non-directional marine GPS position dot (translucent outer halo, crisp border with subtle shadow,
  /// and bold accent core) for when the vessel has no valid COG (stopped, invalid course, or stale/lost GPS).
  static func createStationaryVesselImage(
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
    let key = "vessel-stationary-\(sizeKey)-\(interfaceStyleKey)-\(displayScale)-\(fillKey)-\(strokeKey)" as NSString

    if let cached = cache.object(forKey: key) {
      return cached
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = displayScale
    format.opaque = false

    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    var renderedImage: UIImage?
    traitCollection.performAsCurrent {
      renderedImage = renderer.image { context in
        let cgContext = context.cgContext
        let center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
        // Leave 1 pt margin for anti-aliasing; scale all rings proportionally so future chart symbol scaling stays uniform.
        // At 34×34 pt (`maxRadius = 16 pt`): Ø 32 pt halo, Ø 21.1 pt border (2.2 pt ring matching the moving chevron's crispness),
        // and Ø 16.7 pt blue core (~220 pt², balanced with the moving chevron's ~212 pt² blue area).
        let maxRadius = max(1.0, min(size.width, size.height) / 2.0 - 1.0)
        let borderRadius = maxRadius * (10.57 / 16.0)
        let coreRadius = maxRadius * (8.37 / 16.0)

        // 1. Soft translucent outer halo
        let outerRect = CGRect(
          x: center.x - maxRadius,
          y: center.y - maxRadius,
          width: maxRadius * 2.0,
          height: maxRadius * 2.0
        )
        cgContext.addEllipse(in: outerRect)
        color.withAlphaComponent(0.22).setFill()
        cgContext.fillPath()

        // 2. Crisp halo border with subtle drop shadow (blur kept inside canvas bounds so edges never clip)
        cgContext.saveGState()
        cgContext.setShadow(
          offset: CGSize(width: 0.0, height: maxRadius * (1.1 / 16.0)),
          blur: maxRadius * (3.4 / 16.0),
          color: UIColor.black.withAlphaComponent(0.28).cgColor
        )
        let borderRect = CGRect(
          x: center.x - borderRadius,
          y: center.y - borderRadius,
          width: borderRadius * 2.0,
          height: borderRadius * 2.0
        )
        cgContext.addEllipse(in: borderRect)
        strokeColor.setFill()
        cgContext.fillPath()
        cgContext.restoreGState()

        // 3. Bold accent core disc
        let coreRect = CGRect(
          x: center.x - coreRadius,
          y: center.y - coreRadius,
          width: coreRadius * 2.0,
          height: coreRadius * 2.0
        )
        cgContext.addEllipse(in: coreRect)
        color.setFill()
        cgContext.fillPath()
      }
    }

    guard let image = renderedImage else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }
}

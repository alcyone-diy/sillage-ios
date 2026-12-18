//
//  OpenSeaMapRasterFetchPipelineTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics
import Foundation
import os
import Testing
import UIKit
@testable import Sillage

@Suite("OpenSeaMapRasterFetchPipeline")
struct OpenSeaMapRasterFetchPipelineTests {

  private final class MockTileURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let handlers = OSAllocatedUnfairLock<[String: Handler]>(initialState: [:])

    static func register(token: String, handler: @escaping Handler) {
      handlers.withLock { $0[token] = handler }
    }

    static func unregister(token: String) {
      handlers.withLock { _ = $0.removeValue(forKey: token) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
      true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
      request
    }

    override func startLoading() {
      guard let url = request.url else {
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        return
      }
      let token = url.host ?? ""
      let handler = Self.handlers.withLock { $0[token] }
      guard let handler else {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        return
      }

      do {
        let (response, data) = try handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    override func stopLoading() {}
  }

  private func makePNGTile(opaque: Bool, draw: (CGContext) -> Void) throws -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = opaque
    format.preferredRange = .standard
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
    let image = renderer.image { context in
      draw(context.cgContext)
    }
    return try #require(image.pngData())
  }

  private func pixelRGBA(in cgImage: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    var pixel: [UInt8] = [0, 0, 0, 0]
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(
      CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.draw(
      cgImage,
      in: CGRect(x: -CGFloat(x), y: -CGFloat(cgImage.height - 1 - y), width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
    )
    return (pixel[0], pixel[1], pixel[2], pixel[3])
  }

  @Test("Default URLSession configuration disables URLCache, ignores local cache, and sends OSM User-Agent")
  func defaultSessionConfigurationDisablesDiskCaching() throws {
    let config = OpenSeaMapRasterFetchPipeline.makeDefaultSessionConfiguration()
    #expect(config.urlCache == nil)
    #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(config.httpMaximumConnectionsPerHost == 2)
    #expect(config.timeoutIntervalForRequest == 25)
    #expect(config.timeoutIntervalForResource == 45)

    let userAgent = try #require(config.httpAdditionalHeaders?["User-Agent"] as? String)
    #expect(userAgent.contains("Alcyone Sillage"))
    #expect(userAgent.contains(AppConstants.appURLString))
  }

  @Test("Composite OSM + OpenSeaMap tile renders as opaque 8-bit standard RGB 256x256 PNG")
  func compositeRasterProducesOpaqueStandard8BitPNG() async throws {
    let token = "tile-test-\(UUID().uuidString.lowercased())"
    let baseData = try makePNGTile(opaque: true) { ctx in
      ctx.setFillColor(red: 0.0, green: 0.2, blue: 0.8, alpha: 1.0)
      ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
    }
    let seamarkData = try makePNGTile(opaque: false) { ctx in
      ctx.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1.0)
      ctx.fill(CGRect(x: 100, y: 100, width: 56, height: 56))
    }

    MockTileURLProtocol.register(token: token) { request in
      let url = try #require(request.url)
      let response = try #require(
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])
      )
      if url.path.hasPrefix("/seamark/") {
        return (response, seamarkData)
      }
      return (response, baseData)
    }
    defer { MockTileURLProtocol.unregister(token: token) }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockTileURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }

    let pipeline = OpenSeaMapRasterFetchPipeline(
      session: session,
      baseTemplate: "https://\(token)/base/{z}/{x}/{y}.png",
      seamarkTemplate: "https://\(token)/seamark/{z}/{x}/{y}.png"
    )

    let mergedData = try #require(try await pipeline.fetchTileData(zoom: 12, x: 2034, y: 1445))
    let decodedImage = try #require(UIImage(data: mergedData))
    let cgImage = try #require(decodedImage.cgImage)

    #expect(cgImage.width == 256)
    #expect(cgImage.height == 256)
    #expect(cgImage.bitsPerComponent == 8)
    #expect(
      cgImage.alphaInfo == .none ||
      cgImage.alphaInfo == .noneSkipFirst ||
      cgImage.alphaInfo == .noneSkipLast
    )

    let cornerPixel = try pixelRGBA(in: cgImage, x: 10, y: 10)
    #expect(cornerPixel.b > 180)
    #expect(cornerPixel.r < 20)

    let centerPixel = try pixelRGBA(in: cgImage, x: 128, y: 128)
    #expect(centerPixel.r > 200)
    #expect(centerPixel.b < 40)
  }

  @Test("Missing seamark overlay (HTTP 404) returns base OSM tile bytes unmodified")
  func missingSeamarkReturnsBaseDataUnmodified() async throws {
    let token = "tile-404-\(UUID().uuidString.lowercased())"
    let baseData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])

    MockTileURLProtocol.register(token: token) { request in
      let url = try #require(request.url)
      if url.path.hasPrefix("/seamark/") {
        let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
        return (response, Data())
      }
      let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
      return (response, baseData)
    }
    defer { MockTileURLProtocol.unregister(token: token) }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockTileURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }

    let pipeline = OpenSeaMapRasterFetchPipeline(
      session: session,
      baseTemplate: "https://\(token)/base/{z}/{x}/{y}.png",
      seamarkTemplate: "https://\(token)/seamark/{z}/{x}/{y}.png"
    )

    let result = try await pipeline.fetchTileData(zoom: 12, x: 2034, y: 1445)
    #expect(result == baseData)
  }
}

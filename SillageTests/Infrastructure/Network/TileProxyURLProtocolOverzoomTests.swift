//
//  TileProxyURLProtocolOverzoomTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-27.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreGraphics
import CoreLocation
import ImageIO
import UniformTypeIdentifiers
import SQLCipher
import Synchronization
@testable import Sillage

// MARK: - Uncapped Local Ancestor Overzoom & Offline Failure Fallback Tests

extension TileProxyURLProtocolTests {

  func testTileProxyURLProtocol_networkErrorFallsBackToUncappedLocalAncestorOverzoom() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // Local package has a 256×256 tile at z=11; request z=15 (zoomOffset=4, beyond online 2-level cap).
    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 11, x: 50, y: 100)
    mockNetworkManager.setError(URLError(.notConnectedToInternet))

    let subX = 11
    let subY = 6
    let tileX = (50 << 4) + subX
    let tileY = (100 << 4) + subY
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))

    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 1, "Must not issue additional network calls after network error")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(resultImage.width, 256)
    XCTAssertEqual(resultImage.height, 256)

    // Crop width at zoomOffset=4 is 256/16 = 16 px; top-left pixel of the cropped sub-tile
    // originates from pixel (subX * 16, subY * 16) in the ancestor tile.
    let topLeft = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expectedTopLeft = expectedPixelIndexedRGBA(x: subX * 16, y: subY * 16)
    XCTAssertEqual(topLeft.r, expectedTopLeft.r)
    XCTAssertEqual(topLeft.g, expectedTopLeft.g)
    XCTAssertEqual(topLeft.b, expectedTopLeft.b)
    XCTAssertEqual(topLeft.a, expectedTopLeft.a)

    let bottomRight = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 255, y: 255))
    let expectedBottomRight = expectedPixelIndexedRGBA(x: subX * 16 + 15, y: subY * 16 + 15)
    XCTAssertEqual(bottomRight.r, expectedBottomRight.r)
    XCTAssertEqual(bottomRight.g, expectedBottomRight.g)
    XCTAssertEqual(bottomRight.b, expectedBottomRight.b)
    XCTAssertEqual(bottomRight.a, expectedBottomRight.a)
  }

  func testTileProxyURLProtocol_missingTokenFallsBackToLocalAncestorUpTo1PxCropLimit() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)

    // 256×256 tile at z=8, requesting z=16 (zoomOffset=8 -> exact 1×1 px crop boundary).
    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 8, x: 10, y: 20)

    let subX = 173
    let subY = 94
    let tileX = (10 << 8) + subX
    let tileY = (20 << 8) + subY
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/16/\(tileX)/\(tileY).png"))

    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 0, "Must never hit network when OAuth token is missing")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(resultImage.width, 256)
    XCTAssertEqual(resultImage.height, 256)

    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX, y: subY)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
    XCTAssertEqual(pixel.a, expected.a)
  }

  func testTileProxyURLProtocol_localAncestorBeyond1PxCropLimitFailsClosedWithoutPollutingCache() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    // 256×256 tile at z=7, requesting z=16 (zoomOffset=9 -> 256 / 512 = 0 px < 1 px).
    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 7, x: 5, y: 10)
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/16/\(5 << 9)/\(10 << 9).png"))

    // 1. Missing token -> fails closed with fileDoesNotExist.
    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)
    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected fail-closed error when local ancestor crop is < 1 px and token is missing")
    } catch {
      let urlError = try XCTUnwrap(error as? URLError)
      XCTAssertEqual(urlError.code, .fileDoesNotExist)
      XCTAssertEqual(mockNetworkManager.callCount, 0)
    }

    // 2. Verify the rejected <1 px tile did NOT enter ancestorImageCache:
    //    a valid z=12 request (zoomOffset=5) over the same z=7 tile must still read from offlineProvider.
    let z7LookupsBeforeValid = mockOfflineProvider.requestedKeys.filter { $0 == "shom/7/5/10" }.count
    XCTAssertEqual(z7LookupsBeforeValid, 1)

    let validChildURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/\(5 << 5)/\(10 << 5).png"))
    let (_, validResponse) = try await customSession.data(from: validChildURL)
    let validHTTP = try XCTUnwrap(validResponse as? HTTPURLResponse)
    XCTAssertEqual(validHTTP.statusCode, 200)
    let z7LookupsAfterValid = mockOfflineProvider.requestedKeys.filter { $0 == "shom/7/5/10" }.count
    XCTAssertEqual(
      z7LookupsAfterValid,
      2,
      "Uncroppable <1 px ancestor must not be cached on the rejected z=16 request"
    )

    // 3. Network error on z=16 -> still rejects even though z=7 is now cached from the z=12 request.
    try await mockKeychain.save(token: "test_valid_token", for: GeoGarageKeychainKeys.accessToken)
    mockNetworkManager.setError(URLError(.notConnectedToInternet))
    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected network error to propagate when local ancestor crop is < 1 px")
    } catch {
      let urlError = try XCTUnwrap(error as? URLError)
      XCTAssertEqual(urlError.code, .notConnectedToInternet)
      XCTAssertEqual(mockNetworkManager.callCount, 1)
    }
  }

  func testTileProxyURLProtocol_auth401And403FallBackToLocalAncestorAndNotifyAuthHandlerOnce() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 12, x: 100, y: 200)

    for statusCode in [401, 403] {
      let authFailureCount = Mutex<Int>(0)
      TileProxyURLProtocol.configure(
        offlineTileProvider: mockOfflineProvider,
        tileProxyManager: mockNetworkManager,
        keychainManager: mockKeychain,
        onAuthenticationFailure: {
          authFailureCount.withLock { $0 += 1 }
        }
      )
      mockNetworkManager.setError(TileProxyError.authenticationRequired(statusCode: statusCode))

      // zoomOffset=3 (z=15 from z=12) -> cropWidth = 32 px.
      let subX = 5
      let subY = 2
      let tileX = (100 << 3) + subX
      let tileY = (200 << 3) + subY
      let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))

      let callsBefore = mockNetworkManager.callCount
      let (data, response) = try await customSession.data(from: tileURL)
      let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
      XCTAssertEqual(httpResponse.statusCode, 200, "HTTP \(statusCode) must fall back to local ancestor")
      XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
      XCTAssertEqual(mockNetworkManager.callCount, callsBefore + 1, "Must not retry network after HTTP \(statusCode)")
      XCTAssertEqual(
        authFailureCount.withLock { $0 },
        1,
        "Must still notify auth failure handler once on HTTP \(statusCode) so token refresh can run"
      )

      let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
      let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
      let expected = expectedPixelIndexedRGBA(x: subX * 32, y: subY * 32)
      XCTAssertEqual(pixel.r, expected.r)
      XCTAssertEqual(pixel.g, expected.g)
      XCTAssertEqual(pixel.b, expected.b)
    }
  }

  func testTileProxyURLProtocol_auth401WithUncoveredLocalPackagePropagatesAuthErrorOnce() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // Layer has a local package registered, but for a different region (no covering ancestor).
    mockOfflineProvider.setHasPackages(true, forLayerID: "shom")

    let authFailureCount = Mutex<Int>(0)
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain,
      onAuthenticationFailure: {
        authFailureCount.withLock { $0 += 1 }
      }
    )
    mockNetworkManager.setError(TileProxyError.authenticationRequired(statusCode: 401))

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/1000/2000.png"))
    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected 401 error to propagate when local package does not cover the requested tile")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 1)
      XCTAssertEqual(authFailureCount.withLock { $0 }, 1, "Must notify auth failure handler exactly once")
    }
  }

  func testTileProxyURLProtocol_http503FallsBackToLocalAncestorWhenCoveredAndPropagatesWhenUncovered() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 12, x: 100, y: 200)
    mockNetworkManager.setError(TileProxyError.httpError(statusCode: 503))

    // 1. Covered by local ancestor -> serves local pixelated fallback instead of blank tile on 503.
    let subX = 4
    let subY = 3
    let coveredURL = try XCTUnwrap(
      URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\((100 << 3) + subX)/\((200 << 3) + subY).png")
    )
    let (data, response) = try await customSession.data(from: coveredURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 1)

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX * 32, y: subY * 32)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)

    // 2. Same layer with local package, but outside covered region -> propagates 503 (no transparent tile).
    let uncoveredURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/9999/9999.png"))
    do {
      _ = try await customSession.data(from: uncoveredURL)
      XCTFail("Expected 503 to propagate when no local ancestor covers the tile")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 2)
    }
  }

  func testTileProxyURLProtocol_corruptLocalAncestorSkipsToNextValidLocalAncestorOffline() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)

    // z=14 has corrupt PNG bytes, z=12 has a valid 256×256 tile.
    let validAncestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    let subX = 6
    let subY = 1
    let tileX = (50 << 3) + subX
    let tileY = (80 << 3) + subY

    mockOfflineProvider.setTileData(Data("NOT_A_VALID_PNG".utf8), layerID: "shom", z: 14, x: tileX >> 1, y: tileY >> 1)
    mockOfflineProvider.setTileData(validAncestorPNG, layerID: "shom", z: 12, x: 50, y: 80)

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))
    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX * 32, y: subY * 32)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
  }

  func testTileProxyURLProtocol_corruptLocalAncestorOnOnline404StillAttemptsRemoteAtSameZoomOffset() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // z=12 returns 404; local z=11 is corrupt; remote z=11 is valid and must be attempted at zoomOffset=1.
    let remoteParentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockOfflineProvider.setTileData(Data("CORRUPT_LOCAL_PNG".utf8), layerID: "shom", z: 11, x: 200, y: 400)
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(remoteParentPNG, forPath: "/cus_999/shom/11/200/400.png")

    let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/400/800.png"))
    let (data, response) = try await customSession.data(from: childURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths,
      ["/cus_999/shom/12/400/800.png", "/cus_999/shom/11/200/400.png"],
      "Corrupt local ancestor at zoomOffset=1 must still fall back to remote ancestor at zoomOffset=1"
    )

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    XCTAssertGreaterThan(pixel.r, 200)
    XCTAssertLessThan(pixel.b, 50)
  }

  func testTileProxyURLProtocol_online404CapsNetworkAt2LevelsWhileStillFindingDeeperLocalAncestor() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let remoteDepth3PNG = try XCTUnwrap(makeQuadrantTestPNG())
    let localDepth5PNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))

    let subX = 19
    let subY = 7
    let tileX = (25 << 5) + subX
    let tileY = (40 << 5) + subY
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))

    // 1. Online-only (no local package): network has a tile at depth 3 (z=12), which MUST NOT be fetched.
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(
      remoteDepth3PNG,
      forPath: "/cus_999/shom/12/\(tileX >> 3)/\(tileY >> 3).png"
    )

    let (transparentData, transparentResponse) = try await customSession.data(from: tileURL)
    let httpTransparent = try XCTUnwrap(transparentResponse as? HTTPURLResponse)
    XCTAssertEqual(httpTransparent.statusCode, 200)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths,
      [
        "/cus_999/shom/15/\(tileX)/\(tileY).png",
        "/cus_999/shom/14/\(tileX >> 1)/\(tileY >> 1).png",
        "/cus_999/shom/13/\(tileX >> 2)/\(tileY >> 2).png"
      ],
      "Online 404 lookups must remain strictly capped at 2 ancestor levels (z-1, z-2)"
    )
    let transparentSource = try XCTUnwrap(CGImageSourceCreateWithData(transparentData as CFData, nil))
    let transparentImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(transparentSource, 0, nil))
    let transparentPixel = try XCTUnwrap(sampleTopLeftPixelRGBA(of: transparentImage))
    XCTAssertEqual(transparentPixel.a, 0, "Without a local package, depth > 2 online 404 must return transparent tile")

    // 2. With a local package having an ancestor at depth 5 (z=10): network still capped at 2 levels,
    //    then uncapped local walk finds z=10 and returns cropped local pixels.
    mockOfflineProvider.setTileData(localDepth5PNG, layerID: "shom", z: 10, x: 25, y: 40)

    let (localData, localResponse) = try await customSession.data(from: tileURL)
    let httpLocal = try XCTUnwrap(localResponse as? HTTPURLResponse)
    XCTAssertEqual(httpLocal.statusCode, 200)
    XCTAssertEqual(httpLocal.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertFalse(
      mockNetworkManager.requestedPaths.contains("/cus_999/shom/12/\(tileX >> 3)/\(tileY >> 3).png"),
      "Network must never be queried beyond 2 levels even when local ancestor search continues deeper"
    )

    let localSource = try XCTUnwrap(CGImageSourceCreateWithData(localData as CFData, nil))
    let localImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(localSource, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: localImage, x: 0, y: 0))
    // zoomOffset=5 -> cropWidth = 256/32 = 8 px.
    let expected = expectedPixelIndexedRGBA(x: subX * 8, y: subY * 8)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
  }

  func testTileProxyURLProtocol_online404FollowedByAncestor401FallsBackToDeeperLocalAncestor() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let authFailureCount = Mutex<Int>(0)
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain,
      onAuthenticationFailure: {
        authFailureCount.withLock { $0 += 1 }
      }
    )

    // z=15 returns 404, z=14 returns 401, local package has ancestor at z=12 (zoomOffset=3).
    let localAncestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    mockOfflineProvider.setTileData(localAncestorPNG, layerID: "shom", z: 12, x: 50, y: 80)

    let subX = 3
    let subY = 6
    let tileX = (50 << 3) + subX
    let tileY = (80 << 3) + subY
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))

    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setError(
      TileProxyError.authenticationRequired(statusCode: 401),
      forPath: "/cus_999/shom/14/\(tileX >> 1)/\(tileY >> 1).png"
    )

    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths,
      [
        "/cus_999/shom/15/\(tileX)/\(tileY).png",
        "/cus_999/shom/14/\(tileX >> 1)/\(tileY >> 1).png"
      ],
      "Must stop network requests immediately on ancestor 401 and finish walk locally"
    )
    XCTAssertEqual(authFailureCount.withLock { $0 }, 1)

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX * 32, y: subY * 32)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
  }

  func testTileProxyURLProtocol_ancestorNetworkErrorWithUncoveredLocalPackageDoesNotDuplicateLocalWalk() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // Layer has a local package registered, but no tile covers (z=3, x=7, y=7) or its ancestors.
    mockOfflineProvider.setHasPackages(true, forLayerID: "shom")
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setError(
      TileProxyError.httpError(statusCode: 503),
      forPath: "/cus_999/shom/2/3/3.png"
    )

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/3/7/7.png"))
    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected 503 on z=2 ancestor to propagate when no local ancestor covers the tile")
    } catch {
      XCTAssertEqual(
        mockOfflineProvider.requestedKeys,
        ["shom/3/7/7", "shom/2/3/3", "shom/1/1/1", "shom/0/0/0"],
        "Each ancestor zoom level must be queried locally at most once without a duplicate outer catch walk"
      )
      XCTAssertEqual(
        mockNetworkManager.requestedPaths,
        ["/cus_999/shom/3/7/7.png", "/cus_999/shom/2/3/3.png"]
      )
    }
  }

  func testTileProxyURLProtocol_cachedRemoteAncestorIsNotLeakedWhenUnauthenticated() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    // 1. Online-only layer caches a remote ancestor at z=11 during an authenticated 404.
    let remoteParentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(remoteParentPNG, forPath: "/cus_999/ukho/11/200/400.png")

    let firstChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/ukho/12/400/800.png"))
    let (_, firstResponse) = try await customSession.data(from: firstChild)
    let firstHTTP = try XCTUnwrap(firstResponse as? HTTPURLResponse)
    XCTAssertEqual(firstHTTP.statusCode, 200)

    // 2. Token is removed: sibling tile on this online-only layer must fail closed and never
    //    serve the cached remote ancestor.
    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)
    let secondChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/ukho/12/401/800.png"))
    do {
      _ = try await customSession.data(from: secondChild)
      XCTFail("Unauthenticated request for online-only layer must fail closed even if a remote ancestor was cached")
    } catch {
      let urlError = try XCTUnwrap(error as? URLError)
      XCTAssertEqual(urlError.code, .fileDoesNotExist)
    }
  }

  func testTileProxyURLProtocol_realOfflineProviderChainServesUncappedSQLCipherAncestorOffline() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    let appSupportDir = try XCTUnwrap(
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    )
    let testSubdir = "TileProxyRealChainTests_\(UUID().uuidString)"
    let tempDir = appSupportDir.appendingPathComponent(testSubdir, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let sharedSecret = "partnerSecretRealChain"
    let customerID = "cus_real_chain"
    let encryptionKey = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: sharedSecret, customerID: customerID)
    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    let mbtilesURL = try createEncryptedMBTiles(
      in: tempDir,
      fileName: "shom_partial_z10.mbtiles",
      encryptionKey: encryptionKey,
      tiles: [(z: 10, x: 100, y: 200, data: ancestorPNG)]
    )

    let realProvider = GeoGarageOfflineTileProvider()
    let download = OfflineChartDownload(
      id: UUID(),
      layerID: "shom",
      layerName: "SHOM Partial",
      downloadDate: Date(),
      relativePath: "\(testSubdir)/\(mbtilesURL.lastPathComponent)",
      md5: "md5_real_chain",
      zoomMax: 10,
      boundsWKT: "",
      requiresV3Compatibility: true
    )
    await realProvider.reloadDownloads([download], sharedSecret: sharedSecret, customerID: customerID)
    var didCloseProvider = false
    defer {
      if !didCloseProvider {
        Task { await realProvider.close() }
      }
    }

    TileProxyURLProtocol.configure(
      offlineTileProvider: realProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain
    )

    // Request z=15 (zoomOffset=5) over the z=10 encrypted SQLCipher tile with NO token and NO network.
    try await mockKeychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)
    let subX = 23
    let subY = 14
    let tileX = (100 << 5) + subX
    let tileY = (200 << 5) + subY
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/\(customerID)/shom/15/\(tileX)/\(tileY).png"))

    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 0)

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX * 8, y: subY * 8)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
    XCTAssertEqual(pixel.a, expected.a)

    // Also verify offline network error with a token present uses the same real provider chain.
    try await mockKeychain.save(token: "test_valid_token", for: GeoGarageKeychainKeys.accessToken)
    mockNetworkManager.setError(URLError(.notConnectedToInternet))
    TileProxyURLProtocol.clearAncestorImageCache()

    let (data2, response2) = try await customSession.data(from: tileURL)
    let httpResponse2 = try XCTUnwrap(response2 as? HTTPURLResponse)
    XCTAssertEqual(httpResponse2.statusCode, 200)
    XCTAssertEqual(mockNetworkManager.callCount, 1)
    let source2 = try XCTUnwrap(CGImageSourceCreateWithData(data2 as CFData, nil))
    let resultImage2 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source2, 0, nil))
    let pixel2 = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage2, x: 0, y: 0))
    XCTAssertEqual(pixel2.r, expected.r)
    XCTAssertEqual(pixel2.g, expected.g)
    XCTAssertEqual(pixel2.b, expected.b)

    await realProvider.close()
    didCloseProvider = true
  }

  // MARK: - Strictly-Covered Offline Zone Fast Path Tests

  func testTileProxyURLProtocol_coveredOfflineZoneShortCircuitsNetworkWithoutKeychainOrTimeout() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    // Local package covers z=15 strictly and contains a z=12 ancestor (simulating SHOM offshore cap).
    let ancestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    let subX = 5
    let subY = 3
    let tileX = (100 << 3) + subX
    let tileY = (200 << 3) + subY
    mockOfflineProvider.setTileData(ancestorPNG, layerID: "shom", z: 12, x: 100, y: 200)
    mockOfflineProvider.setCoversTile(true, layerID: "shom", z: 15, x: tileX, y: tileY)

    // Simulate a stalled coastal 4G/5G link: any network call would fail the test.
    mockNetworkManager.setBeforeReturnHook { url in
      XCTFail("Covered offline zone must serve local overzoom immediately without hitting network (\(url.path))")
    }
    mockNetworkManager.setError(URLError(.timedOut))

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/15/\(tileX)/\(tileY).png"))
    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)

    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 0, "Zero network calls permitted inside covered offline zone")
    XCTAssertEqual(mockKeychain.retrieveCallCount, 0, "Zero Keychain lookups needed when served locally")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    let expected = expectedPixelIndexedRGBA(x: subX * 32, y: subY * 32)
    XCTAssertEqual(pixel.r, expected.r)
    XCTAssertEqual(pixel.g, expected.g)
    XCTAssertEqual(pixel.b, expected.b)
    XCTAssertEqual(pixel.a, expected.a)
  }

  func testTileProxyURLProtocol_coveredOfflineZoneWithoutLocalAncestorFallsThroughWithoutDuplicateLocalWalk() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // Covered zone, but no local tiles exist for (z=3, x=7, y=7) or its ancestors (e.g. corrupt archive or empty ocean).
    mockOfflineProvider.setHasPackages(true, forLayerID: "shom")
    mockOfflineProvider.setCoversTile(true, layerID: "shom", z: 3, x: 7, y: 7)
    mockNetworkManager.setError(TileProxyError.httpError(statusCode: 503))

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/3/7/7.png"))
    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected 503 to propagate when covered zone has no local ancestor")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 1)
      XCTAssertEqual(
        mockOfflineProvider.requestedKeys,
        ["shom/3/7/7", "shom/2/3/3", "shom/1/1/1", "shom/0/0/0"],
        "Exhausted local ancestor walk must not be repeated after remote failure"
      )
    }
  }

  func testTileProxyURLProtocol_coveredOfflineZoneWithoutLocalAncestorOn404SkipsDuplicateLocalWalkAndUsesRemoteFallback() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    // 1. Covered zone with no local tiles: remote z=3 returns 404, remote z=2 returns valid quadrant PNG.
    //    `generateFallbackTile(..., skipLocalAncestors: true)` must NOT re-query local ancestors and must
    //    still crop the remote z=2 ancestor cleanly.
    let remoteParentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockOfflineProvider.setHasPackages(true, forLayerID: "shom")
    mockOfflineProvider.setCoversTile(true, layerID: "shom", z: 3, x: 4, y: 4)
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(remoteParentPNG, forPath: "/cus_999/shom/2/2/2.png")

    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/3/4/4.png"))
    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(
      mockOfflineProvider.requestedKeys,
      ["shom/3/4/4", "shom/2/2/2", "shom/1/1/1", "shom/0/0/0"],
      "Exhausted local walk must not be repeated inside generateFallbackTile on 404"
    )
    XCTAssertEqual(
      mockNetworkManager.requestedPaths,
      ["/cus_999/shom/3/4/4.png", "/cus_999/shom/2/2/2.png"]
    )
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try XCTUnwrap(sampleExactPixelRGBA(of: resultImage, x: 0, y: 0))
    XCTAssertGreaterThan(pixel.r, 200)
    XCTAssertLessThan(pixel.b, 50)

    // 2. Covered zone with no local tiles and all remote 404s (z=4, z=3, z=2): must return transparent PNG
    //    without repeating the local walk beyond maxOnlineOverzoomDepth.
    mockOfflineProvider.setCoversTile(true, layerID: "shom", z: 4, x: 15, y: 15)
    let uncovered404URL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/4/15/15.png"))
    let localCountBefore = mockOfflineProvider.requestedKeys.count
    let (transparentData, transparentResp) = try await customSession.data(from: uncovered404URL)
    let transparentHTTP = try XCTUnwrap(transparentResp as? HTTPURLResponse)
    XCTAssertEqual(transparentHTTP.statusCode, 200)
    let addedLocalKeys = Array(mockOfflineProvider.requestedKeys.dropFirst(localCountBefore))
    XCTAssertEqual(
      addedLocalKeys,
      ["shom/4/15/15", "shom/3/7/7", "shom/2/3/3", "shom/1/1/1", "shom/0/0/0"],
      "Each local zoom level must be queried at most once when all remote ancestors 404"
    )
    let transparentSource = try XCTUnwrap(CGImageSourceCreateWithData(transparentData as CFData, nil))
    let transparentImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(transparentSource, 0, nil))
    let transparentPixel = try XCTUnwrap(sampleTopLeftPixelRGBA(of: transparentImage))
    XCTAssertEqual(transparentPixel.a, 0)
  }

  func testTileProxyURLProtocol_realOfflineProviderChainShortCircuitsInteriorAndAntiMeridianButFetchesBorderOutsideAndPartial() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    let appSupportDir = try XCTUnwrap(
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    )
    let testSubdir = "TileProxyCoveredZoneRealChain_\(UUID().uuidString)"
    let tempDir = appSupportDir.appendingPathComponent(testSubdir, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let sharedSecret = "partnerSecretCoveredZone"
    let customerID = "cus_covered_zone"
    let encryptionKey = GeoGarageKeyDeriver.derivePassphrase(sharedSecret: sharedSecret, customerID: customerID)
    let localAncestorPNG = try XCTUnwrap(makePixelIndexedPNG(size: 256))
    let remoteCrispPNG = try XCTUnwrap(makeQuadrantTestPNG())

    // 1. Belle-Ile z16 pack containing a z13 ancestor (and a broad z10 overview tile extending outside the box).
    let belleIleBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 47.20, longitude: -3.30),
      northEast: CLLocationCoordinate2D(latitude: 47.45, longitude: -3.00)
    )
    let interiorZ15X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.15, zoom: 15))
    let interiorZ15Y = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 47.32, zoom: 15))
    let borderZ15X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -3.30, zoom: 15))
    let outsideZ15X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -2.90, zoom: 15))

    let belleIleMBTiles = try createEncryptedMBTiles(
      in: tempDir,
      fileName: "shom_belle_ile_z16.mbtiles",
      encryptionKey: encryptionKey,
      tiles: [
        (z: 13, x: interiorZ15X >> 2, y: interiorZ15Y >> 2, data: localAncestorPNG),
        (z: 10, x: outsideZ15X >> 5, y: interiorZ15Y >> 5, data: localAncestorPNG)
      ]
    )

    // 2. Fiji z16 pack crossing the ±180° anti-meridian with z12 ancestors on both sides of the date line.
    let fijiBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: -18.0, longitude: 179.0),
      northEast: CLLocationCoordinate2D(latitude: -16.0, longitude: -179.0)
    )
    let fijiZ15Y = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: -17.0, zoom: 15))
    let fijiWestZ15X = (1 << 15) - 1
    let fijiEastZ15X = 0

    let fijiMBTiles = try createEncryptedMBTiles(
      in: tempDir,
      fileName: "shom_fiji_z16.mbtiles",
      encryptionKey: encryptionKey,
      tiles: [
        (z: 12, x: fijiWestZ15X >> 3, y: fijiZ15Y >> 3, data: localAncestorPNG),
        (z: 12, x: fijiEastZ15X >> 3, y: fijiZ15Y >> 3, data: localAncestorPNG)
      ]
    )

    // 3. Legacy/partial UKHO z12 pack covering an area where z15 > zoomMax must still fetch online.
    let partialBox = GeographicBoundingBox(
      southWest: CLLocationCoordinate2D(latitude: 46.00, longitude: -1.50),
      northEast: CLLocationCoordinate2D(latitude: 46.30, longitude: -1.00)
    )
    let partialZ15X = try XCTUnwrap(MBTilesCoordinateMath.tileX(longitude: -1.25, zoom: 15))
    let partialZ15Y = try XCTUnwrap(MBTilesCoordinateMath.tileY(latitude: 46.15, zoom: 15))
    let partialMBTiles = try createEncryptedMBTiles(
      in: tempDir,
      fileName: "ukho_partial_z12.mbtiles",
      encryptionKey: encryptionKey,
      tiles: [
        (z: 12, x: partialZ15X >> 3, y: partialZ15Y >> 3, data: localAncestorPNG)
      ]
    )

    let realProvider = GeoGarageOfflineTileProvider()
    let downloads = [
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "SHOM Belle-Ile",
        downloadDate: Date(),
        relativePath: "\(testSubdir)/\(belleIleMBTiles.lastPathComponent)",
        md5: "md5_belle_ile",
        zoomMax: 16,
        boundsWKT: belleIleBox.toWKT(),
        requiresV3Compatibility: true
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "shom",
        layerName: "SHOM Fiji",
        downloadDate: Date(),
        relativePath: "\(testSubdir)/\(fijiMBTiles.lastPathComponent)",
        md5: "md5_fiji",
        zoomMax: 16,
        boundsWKT: fijiBox.toWKT(),
        requiresV3Compatibility: true
      ),
      OfflineChartDownload(
        id: UUID(),
        layerID: "ukho",
        layerName: "UKHO Partial",
        downloadDate: Date(),
        relativePath: "\(testSubdir)/\(partialMBTiles.lastPathComponent)",
        md5: "md5_ukho_partial",
        zoomMax: 12,
        boundsWKT: partialBox.toWKT(),
        requiresV3Compatibility: true
      )
    ]
    await realProvider.reloadDownloads(downloads, sharedSecret: sharedSecret, customerID: customerID)
    var didCloseProvider = false
    defer {
      if !didCloseProvider {
        Task { await realProvider.close() }
      }
    }

    TileProxyURLProtocol.configure(
      offlineTileProvider: realProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain
    )
    mockNetworkManager.setResponseData(remoteCrispPNG)

    // A. Interior z15 tile in Belle-Ile z16 pack -> instant local overzoom from z13, ZERO network calls!
    let interiorURL = try XCTUnwrap(
      URL(string: "https://tiles.geogarage.com/\(customerID)/shom/15/\(interiorZ15X)/\(interiorZ15Y).png")
    )
    let (interiorData, interiorResp) = try await customSession.data(from: interiorURL)
    let interiorHTTP = try XCTUnwrap(interiorResp as? HTTPURLResponse)
    XCTAssertEqual(interiorHTTP.statusCode, 200)
    XCTAssertEqual(interiorHTTP.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 0, "Interior z15 tile in z16 pack must never hit network")

    let interiorSource = try XCTUnwrap(CGImageSourceCreateWithData(interiorData as CFData, nil))
    let interiorImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(interiorSource, 0, nil))
    let interiorPixel = try XCTUnwrap(sampleExactPixelRGBA(of: interiorImg, x: 0, y: 0))
    let expectedInterior = expectedPixelIndexedRGBA(
      x: (interiorZ15X & 3) * 64,
      y: (interiorZ15Y & 3) * 64
    )
    XCTAssertEqual(interiorPixel.r, expectedInterior.r)
    XCTAssertEqual(interiorPixel.g, expectedInterior.g)
    XCTAssertEqual(interiorPixel.b, expectedInterior.b)

    // B. Anti-meridian z15 tiles on both West (+180°) and East (-180°) sides of Fiji z16 pack -> ZERO network calls!
    for fijiX in [fijiWestZ15X, fijiEastZ15X] {
      let fijiURL = try XCTUnwrap(
        URL(string: "https://tiles.geogarage.com/\(customerID)/shom/15/\(fijiX)/\(fijiZ15Y).png")
      )
      let (fijiData, fijiResp) = try await customSession.data(from: fijiURL)
      let fijiHTTP = try XCTUnwrap(fijiResp as? HTTPURLResponse)
      XCTAssertEqual(fijiHTTP.statusCode, 200)
      XCTAssertEqual(mockNetworkManager.callCount, 0, "Anti-meridian interior tile x=\(fijiX) must never hit network")

      let fijiSource = try XCTUnwrap(CGImageSourceCreateWithData(fijiData as CFData, nil))
      let fijiImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(fijiSource, 0, nil))
      let fijiPixel = try XCTUnwrap(sampleExactPixelRGBA(of: fijiImg, x: 0, y: 0))
      let expectedFiji = expectedPixelIndexedRGBA(x: (fijiX & 7) * 32, y: (fijiZ15Y & 7) * 32)
      XCTAssertEqual(fijiPixel.r, expectedFiji.r)
      XCTAssertEqual(fijiPixel.g, expectedFiji.g)
      XCTAssertEqual(fijiPixel.b, expectedFiji.b)
    }

    // C. Border-straddling z15 tile -> MUST still hit network (strict containment).
    let borderURL = try XCTUnwrap(
      URL(string: "https://tiles.geogarage.com/\(customerID)/shom/15/\(borderZ15X)/\(interiorZ15Y).png")
    )
    let (borderData, borderResp) = try await customSession.data(from: borderURL)
    let borderHTTP = try XCTUnwrap(borderResp as? HTTPURLResponse)
    XCTAssertEqual(borderHTTP.statusCode, 200)
    XCTAssertEqual(borderData, remoteCrispPNG)
    XCTAssertEqual(mockNetworkManager.callCount, 1, "Border tile straddling pack boundary must still fetch online")

    // D. Outside z15 tile (even with overlapping local z10 overview tile) -> MUST still fetch crisp online z15.
    let outsideURL = try XCTUnwrap(
      URL(string: "https://tiles.geogarage.com/\(customerID)/shom/15/\(outsideZ15X)/\(interiorZ15Y).png")
    )
    let (outsideData, outsideResp) = try await customSession.data(from: outsideURL)
    let outsideHTTP = try XCTUnwrap(outsideResp as? HTTPURLResponse)
    XCTAssertEqual(outsideHTTP.statusCode, 200)
    XCTAssertEqual(outsideData, remoteCrispPNG)
    XCTAssertEqual(mockNetworkManager.callCount, 2, "Outside tile must still fetch crisp online z15")

    // E. Partial pack (zoomMax = 12) requested at z15 -> MUST still fetch crisp online z15.
    let partialURL = try XCTUnwrap(
      URL(string: "https://tiles.geogarage.com/\(customerID)/ukho/15/\(partialZ15X)/\(partialZ15Y).png")
    )
    let (partialData, partialResp) = try await customSession.data(from: partialURL)
    let partialHTTP = try XCTUnwrap(partialResp as? HTTPURLResponse)
    XCTAssertEqual(partialHTTP.statusCode, 200)
    XCTAssertEqual(partialData, remoteCrispPNG)
    XCTAssertEqual(mockNetworkManager.callCount, 3, "Requested zoom above package zoomMax must still fetch online")

    await realProvider.close()
    didCloseProvider = true
  }

  // MARK: - Overzoom Test Helpers

  private func expectedPixelIndexedRGBA(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    (
      r: UInt8(x & 0xFF),
      g: UInt8(y & 0xFF),
      b: UInt8((x ^ y) & 0xFF),
      a: 255
    )
  }

  private func makePixelIndexedPNG(size: Int) -> Data? {
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for y in 0..<size {
      for x in 0..<size {
        let idx = (y * size + x) * 4
        let rgba = expectedPixelIndexedRGBA(x: x, y: y)
        pixels[idx] = rgba.r
        pixels[idx + 1] = rgba.g
        pixels[idx + 2] = rgba.b
        pixels[idx + 3] = rgba.a
      }
    }
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          ) else { return nil }

    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
  }

  private func createEncryptedMBTiles(
    in directory: URL,
    fileName: String,
    encryptionKey: String,
    tiles: [(z: Int, x: Int, y: Int, data: Data)]
  ) throws -> URL {
    let fileURL = directory.appendingPathComponent(fileName)
    var db: OpaquePointer?
    guard sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
      throw CaasError.fileSystemError(underlying: "Failed to create sqlite db")
    }
    defer { sqlite3_close_v2(db) }

    let keyData = Data(encryptionKey.utf8)
    let keyResult = keyData.withUnsafeBytes { rawBuffer in
      sqlite3_key(db, rawBuffer.baseAddress, Int32(keyData.count))
    }
    guard keyResult == SQLITE_OK else {
      throw CaasError.decryptionFailed(reason: "sqlite3_key failed")
    }
    guard sqlite3_exec(db, "PRAGMA cipher_compatibility = 3;", nil, nil, nil) == SQLITE_OK else {
      throw CaasError.decryptionFailed(reason: "PRAGMA cipher_compatibility = 3 failed")
    }

    let createTableSQL = """
    CREATE TABLE metadata (name text, value text);
    CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
    """
    guard sqlite3_exec(db, createTableSQL, nil, nil, nil) == SQLITE_OK else {
      throw CaasError.fileSystemError(underlying: "Create tables failed")
    }

    let insertSQL = "INSERT INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?);"
    for tile in tiles {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
        throw CaasError.fileSystemError(underlying: "Prepare insert failed")
      }
      defer { sqlite3_finalize(stmt) }

      let tmsY = (1 << tile.z) - 1 - tile.y
      sqlite3_bind_int(stmt, 1, Int32(tile.z))
      sqlite3_bind_int(stmt, 2, Int32(tile.x))
      sqlite3_bind_int(stmt, 3, Int32(tmsY))
      tile.data.withUnsafeBytes { rawBuffer in
        sqlite3_bind_blob(stmt, 4, rawBuffer.baseAddress, Int32(tile.data.count), nil)
        _ = sqlite3_step(stmt)
      }
    }

    return fileURL
  }
}

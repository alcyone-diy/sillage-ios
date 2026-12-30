//
//  TileProxyURLProtocolTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-21.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Synchronization
import os
@testable import Sillage

// MARK: - Mock Providers

final class MockOfflineTileProvider: GeoGarageOfflineTileProviderProtocol, Sendable {
  private struct State: Sendable {
    var tiles: [String: Data] = [:]
    var hasPackagesByLayer: [String: Bool] = [:]
    var coveredLayers: Set<String> = []
    var coveredKeys: Set<String> = []
    var requestedKeys: [String] = []
  }

  private let lock = Mutex<State>(State())

  func setTileData(_ data: Data?, layerID: String, z: Int, x: Int, y: Int) {
    let key = "\(layerID)/\(z)/\(x)/\(y)"
    lock.withLock { state in
      if let data {
        state.tiles[key] = data
      } else {
        state.tiles.removeValue(forKey: key)
      }
    }
  }

  func setHasPackages(_ hasPackages: Bool?, forLayerID layerID: String) {
    let normalized = layerID.lowercased()
    lock.withLock { state in
      if let hasPackages {
        state.hasPackagesByLayer[normalized] = hasPackages
      } else {
        state.hasPackagesByLayer.removeValue(forKey: normalized)
      }
    }
  }

  func setCoversAllTiles(_ covers: Bool, forLayerID layerID: String) {
    let normalized = layerID.lowercased()
    lock.withLock { state in
      if covers {
        state.coveredLayers.insert(normalized)
      } else {
        state.coveredLayers.remove(normalized)
      }
    }
  }

  func setCoversTile(_ covers: Bool, layerID: String, z: Int, x: Int, y: Int) {
    let key = "\(layerID.lowercased())/\(z)/\(x)/\(y)"
    lock.withLock { state in
      if covers {
        state.coveredKeys.insert(key)
      } else {
        state.coveredKeys.remove(key)
      }
    }
  }

  var requestedKeys: [String] {
    lock.withLock { $0.requestedKeys }
  }

  func hasPackages(forLayerID layerID: String) async -> Bool {
    let normalized = layerID.lowercased()
    let prefix = "\(normalized)/"
    return lock.withLock { state in
      if let explicit = state.hasPackagesByLayer[normalized] {
        return explicit
      }
      return state.tiles.keys.contains { $0.lowercased().hasPrefix(prefix) }
    }
  }

  func coversTile(layerID: String, z: Int, x: Int, y: Int) async -> Bool {
    let normalized = layerID.lowercased()
    let key = "\(normalized)/\(z)/\(x)/\(y)"
    return lock.withLock { state in
      state.coveredLayers.contains(normalized) || state.coveredKeys.contains(key)
    }
  }

  func tile(layerID: String, z: Int, x: Int, y: Int) async -> Data? {
    let key = "\(layerID)/\(z)/\(x)/\(y)"
    return lock.withLock { state in
      state.requestedKeys.append(key)
      return state.tiles[key]
    }
  }

  func reloadDownloads(_ downloads: [OfflineChartDownload], sharedSecret: String, customerID: String) async {}
  func close() async {}
}

final class MockTileProxyManager: TileProxyManagerProtocol, @unchecked Sendable {
  private struct State: Sendable {
    var data: Data?
    var dataByPath: [String: Data] = [:]
    var errorToThrow: Error?
    var errorByPath: [String: Error] = [:]
    var lastRequestedURL: URL?
    var requestedPaths: [String] = []
    var receivedAccessTokens: [String?] = []
    var callCount: Int = 0
    var beforeReturnHook: (@Sendable (URL) async -> Void)?
  }

  private let lock = OSAllocatedUnfairLock<State>(initialState: State())

  func setResponseData(_ data: Data?) {
    lock.withLock { $0.data = data }
  }

  func setResponseData(_ data: Data?, forPath path: String) {
    lock.withLock { $0.dataByPath[path] = data }
  }

  func setError(_ error: Error?) {
    lock.withLock { $0.errorToThrow = error }
  }

  func setError(_ error: Error?, forPath path: String) {
    lock.withLock { $0.errorByPath[path] = error }
  }

  func setBeforeReturnHook(_ hook: (@Sendable (URL) async -> Void)?) {
    lock.withLock { $0.beforeReturnHook = hook }
  }

  var lastRequestedURL: URL? {
    lock.withLock { $0.lastRequestedURL }
  }

  var requestedPaths: [String] {
    lock.withLock { $0.requestedPaths }
  }

  var lastAccessToken: String? {
    lock.withLock { $0.receivedAccessTokens.last ?? nil }
  }

  var receivedAccessTokens: [String?] {
    lock.withLock { $0.receivedAccessTokens }
  }

  var callCount: Int {
    lock.withLock { $0.callCount }
  }

  func fetchTile(z: Int, x: Int, y: Int, layerID: String) async throws -> Data? {
    guard let url = URL(string: "https://tiles.geogarage.com/mockClient/\(layerID)/\(z)/\(x)/\(y).png") else {
      return nil
    }
    return try await fetchTile(url: url, accessToken: nil)
  }

  func fetchTile(url: URL, accessToken: String?) async throws -> Data? {
    let hook = lock.withLock { $0.beforeReturnHook }
    if let hook {
      await hook(url)
    }
    return try lock.withLock { state in
      state.lastRequestedURL = url
      state.requestedPaths.append(url.path)
      state.receivedAccessTokens.append(accessToken)
      state.callCount += 1
      if let pathError = state.errorByPath[url.path] {
        throw pathError
      }
      if let errorToThrow = state.errorToThrow {
        throw errorToThrow
      }
      if let pathData = state.dataByPath[url.path] {
        return pathData
      }
      return state.data
    }
  }
}

// MARK: - Test Suite

@MainActor
final class TileProxyURLProtocolTests: XCTestCase {

  var mockOfflineProvider: MockOfflineTileProvider?
  var mockNetworkManager: MockTileProxyManager?
  var mockKeychain: MockKeychainManager?
  var customSession: URLSession?

  override func setUp() async throws {
    try await super.setUp()
    let offline = MockOfflineTileProvider()
    let network = MockTileProxyManager()
    let keychain = MockKeychainManager()
    mockOfflineProvider = offline
    mockNetworkManager = network
    mockKeychain = keychain

    try await keychain.save(token: "test_valid_token", for: GeoGarageKeychainKeys.accessToken)

    TileProxyURLProtocol.configure(
      offlineTileProvider: offline,
      tileProxyManager: network,
      keychainManager: keychain
    )

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TileProxyURLProtocol.self]
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    customSession = URLSession(configuration: config)
  }

  override func tearDown() async throws {
    customSession?.invalidateAndCancel()
    customSession = nil
    TileProxyURLProtocol.resetForTesting()
    mockOfflineProvider = nil
    mockNetworkManager = nil
    mockKeychain = nil
    URLCache.shared.removeAllCachedResponses()
    try await super.tearDown()
  }

  // MARK: - canInit Tests

  func testCanInit_handlesGeoGarageHostOnly() {
    guard let validURL = URL(string: "https://tiles.geogarage.com/client123/shom/10/512/340.png"),
          let invalidURL = URL(string: "https://api.mapbox.com/v4/mapbox.satellite/10/512/340.png") else {
      XCTFail("Failed to initialize test URLs")
      return
    }

    XCTAssertTrue(TileProxyURLProtocol.canInit(with: URLRequest(url: validURL)))
    XCTAssertFalse(TileProxyURLProtocol.canInit(with: URLRequest(url: invalidURL)))
  }

  // MARK: - Offline Hit Tests

  func testTileProxyURLProtocol_returnsLocalOfflineTileWhenAvailable() async throws {
    guard let mockOfflineProvider, let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    guard let sampleOfflineData = "LOCAL_OFFLINE_MBTILES_TILE_BYTES".data(using: .utf8) else {
      XCTFail("Failed to encode test tile data")
      return
    }

    mockOfflineProvider.setTileData(sampleOfflineData, layerID: "shom", z: 12, x: 2048, y: 1360)
    mockNetworkManager.setResponseData(nil) // Network should not be hit

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/12/2048/1360.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    let (data, response) = try await customSession.data(from: tileURL)

    guard let httpResponse = response as? HTTPURLResponse else {
      XCTFail("Response must be HTTPURLResponse")
      return
    }

    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(data, sampleOfflineData, "Must return exact local offline tile data")
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store", "Local offline tiles must be flagged no-store")
    XCTAssertNil(mockNetworkManager.lastRequestedURL, "Network must not be requested when offline tile is found")
  }

  // MARK: - Network Fallback Tests

  func testTileProxyURLProtocol_fallsBackToNetworkWhenOfflineTileNotFound() async throws {
    guard let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    guard let sampleNetworkData = "REMOTE_ONLINE_TILE_BYTES".data(using: .utf8) else {
      XCTFail("Failed to encode test tile data")
      return
    }

    // Offline provider does NOT have the tile
    mockNetworkManager.setResponseData(sampleNetworkData)

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/ukho/10/512/340.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    let (data, response) = try await customSession.data(from: tileURL)

    guard let httpResponse = response as? HTTPURLResponse else {
      XCTFail("Response must be HTTPURLResponse")
      return
    }

    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(data, sampleNetworkData, "Must return remote network tile data")
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "max-age=604800, public", "Remote network tiles must be cacheable")
    XCTAssertEqual(mockNetworkManager.lastRequestedURL, tileURL, "Network manager must have received the tile URL")
    XCTAssertEqual(mockNetworkManager.lastAccessToken, "test_valid_token", "Validated access token must be forwarded to TileProxyManager")
    XCTAssertEqual(mockKeychain?.retrieveCallCount, 1, "Keychain must be queried once per tile fetch")
  }

  func testTileProxyURLProtocol_failsClosedWhenTileProxyManagerNotConfigured() async {
    guard let mockOfflineProvider, let mockKeychain, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    TileProxyURLProtocol.resetForTesting()
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: nil,
      keychainManager: mockKeychain
    )
    XCTAssertNil(TileProxyURLProtocol.tileProxyManager, "TileProxyManager must be nil after reset and nil configure")

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/ukho/10/512/340.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected tile request to fail closed when TileProxyManager is not configured")
    } catch {
      guard let urlError = error as? URLError else {
        XCTFail("Expected URLError, got \(error)")
        return
      }
      XCTAssertEqual(urlError.code, .fileDoesNotExist)
    }
  }

  func testTileProxyURLProtocol_failsClosedWhenKeychainManagerNotConfigured() async {
    guard let mockOfflineProvider, let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    mockNetworkManager.setResponseData(Data([0x89, 0x50, 0x4E, 0x47]))
    TileProxyURLProtocol.resetForTesting()
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: nil
    )
    XCTAssertNil(TileProxyURLProtocol.keychainManager, "KeychainManager must be nil after reset and nil configure")

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/ukho/10/512/340.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected tile request to fail closed when KeychainManager is not configured")
    } catch {
      guard let urlError = error as? URLError else {
        XCTFail("Expected URLError, got \(error)")
        return
      }
      XCTAssertEqual(urlError.code, .fileDoesNotExist)
    }
    XCTAssertNil(mockNetworkManager.lastRequestedURL, "No remote request may be sent without a token check")
  }

  // MARK: - Defensive Parsing Tests

  func testTileProxyURLProtocol_handlesMalformedURLDefensively() async {
    guard let customSession else {
      XCTFail("Missing customSession")
      return
    }

    guard let malformedURL = URL(string: "https://tiles.geogarage.com/invalid/path/format.png") else {
      XCTFail("Failed to create malformed URL")
      return
    }

    do {
      _ = try await customSession.data(from: malformedURL)
      XCTFail("Should have thrown error on 404 / fileDoesNotExist")
    } catch {
      // Must fail safely without crash or forced unwrap
      XCTAssertNotNil(error)
    }
  }

  // MARK: - Cancellation Tests

  func testTileProxyURLProtocol_cancelsGracefully() async {
    guard let customSession else {
      XCTFail("Missing customSession")
      return
    }

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/cancel/14/4096/2720.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    let task = Task { () -> (Data, URLResponse)? in
      return try? await customSession.data(from: tileURL)
    }

    task.cancel()
    let result = await task.value
    // If task was cancelled early, it should complete gracefully returning nil or throwing URLError.cancelled
    XCTAssertNil(result)
  }

  // MARK: - Offline Resilience (Airplane Mode / Sea Navigation)

  func testTileProxyURLProtocol_servesOfflineTileEvenWithoutNetworkToken() async throws {
    guard let mockOfflineProvider, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    // Simulate airplane mode or expired token
    try await mockKeychain?.deleteToken(for: GeoGarageKeychainKeys.accessToken)

    guard let sampleOfflineData = "OFFLINE_LA_ROCHELLE_BYTES".data(using: .utf8) else {
      XCTFail("Failed to encode test tile data")
      return
    }

    mockOfflineProvider.setTileData(sampleOfflineData, layerID: "shom", z: 12, x: 2048, y: 1360)

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/12/2048/1360.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    let (data, response) = try await customSession.data(from: tileURL)

    guard let httpResponse = response as? HTTPURLResponse else {
      XCTFail("Response must be HTTPURLResponse")
      return
    }

    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(data, sampleOfflineData, "Must serve local offline tile without network token")
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
  }

  // MARK: - Anti-Loop Guard Tests

  func testCanInit_rejectsAlreadyHandledRequests() {
    guard let validURL = URL(string: "https://tiles.geogarage.com/client123/shom/10/512/340.png"),
          let mutableRequest = (URLRequest(url: validURL) as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
      XCTFail("Failed to create mutable request")
      return
    }

    URLProtocol.setProperty(true, forKey: TileProxyURLProtocol.handledRequestPropertyKey, in: mutableRequest)
    XCTAssertFalse(TileProxyURLProtocol.canInit(with: mutableRequest as URLRequest))
  }

  // MARK: - HTTP Error & Auth Failure Propagation Tests

  func testTileProxyURLProtocol_propagatesAuthErrorWithoutFallbackOrTransparentTile() async {
    guard let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    let authFailureCount = OSAllocatedUnfairLock(initialState: 0)
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain,
      onAuthenticationFailure: {
        authFailureCount.withLock { $0 += 1 }
      }
    )
    mockNetworkManager.setError(TileProxyError.authenticationRequired(statusCode: 401))

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/12/2048/1360.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected authentication error to be thrown instead of 200 OK transparent tile")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 1, "Must fail fast without recursive overzoom requests")
      XCTAssertEqual(authFailureCount.withLock { $0 }, 1, "Must notify auth failure handler once")
    }
  }

  func testTileProxyURLProtocol_propagatesHTTPErrorWithoutFallbackOrTransparentTile() async {
    guard let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    mockNetworkManager.setError(TileProxyError.httpError(statusCode: 503))

    guard let tileURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/12/2048/1360.png") else {
      XCTFail("Failed to create tile URL")
      return
    }

    do {
      _ = try await customSession.data(from: tileURL)
      XCTFail("Expected HTTP error to be thrown instead of 200 OK transparent tile")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 1, "Must not trigger recursive overzoom on 5xx errors")
    }
  }

  // MARK: - Overzoom Orientation Tests

  func testTileProxyURLProtocol_overzoomPreservesTopBottomOrientation() async throws {
    guard let mockNetworkManager, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    // Create a 4x4 PNG where top-left (y=0..1) is RED and bottom-left (y=2..3) is BLUE
    guard let parentPNG = makeQuadrantTestPNG() else {
      XCTFail("Failed to create parent PNG")
      return
    }

    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(parentPNG, forPath: "/cus_999/shom/10/100/200.png")

    // Child (z=11, x=200, y=400) has quadrantX=0 (left), quadrantY=0 (top) -> must be RED, not BLUE
    guard let childURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/11/200/400.png") else {
      XCTFail("Failed to create child URL")
      return
    }

    let (data, response) = try await customSession.data(from: childURL)
    guard let httpResponse = response as? HTTPURLResponse else {
      XCTFail("Expected HTTPURLResponse")
      return
    }
    XCTAssertEqual(httpResponse.statusCode, 200)

    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let resultImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let topLeftPixel = sampleTopLeftPixelRGBA(of: resultImage) else {
      XCTFail("Failed to decode overzoomed PNG")
      return
    }

    XCTAssertGreaterThan(topLeftPixel.r, 200, "Top-left quadrant must be red (not vertically flipped to blue)")
    XCTAssertLessThan(topLeftPixel.b, 50, "Top-left quadrant must not contain bottom-left blue pixels")
  }

  func testTileProxyURLProtocol_reusesAccessTokenAcrossOverzoomRecursionWithoutRequeryingKeychain() async throws {
    guard let mockNetworkManager, let mockKeychain, let customSession else {
      XCTFail("Missing test fixtures")
      return
    }

    guard let grandparentPNG = makeQuadrantTestPNG() else {
      XCTFail("Failed to create grandparent PNG")
      return
    }

    // z=12 and z=11 return 404 (nil); z=10 returns the grandparent PNG.
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(grandparentPNG, forPath: "/cus_999/shom/10/100/200.png")

    guard let childURL = URL(string: "https://tiles.geogarage.com/cus_999/shom/12/400/800.png") else {
      XCTFail("Failed to create child URL")
      return
    }

    let (_, response) = try await customSession.data(from: childURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(mockNetworkManager.callCount, 3, "Should attempt z=12, z=11, and z=10")
    XCTAssertEqual(
      mockNetworkManager.receivedAccessTokens,
      ["test_valid_token", "test_valid_token", "test_valid_token"],
      "Should pass the validated access token through every overzoom recursion level"
    )
    XCTAssertEqual(
      mockKeychain.retrieveCallCount,
      1,
      "Should read the access token from Keychain only once across the entire overzoom fallback chain"
    )
  }

  func testTileProxyURLProtocol_overzoomTwoLevelsCropsExactSubTileAndCachesGrandparent() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let grandparentPNG = try XCTUnwrap(makeUniqueGridTestPNG())
    let grandparentPath = "/cus_999/shom/10/100/200.png"
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(grandparentPNG, forPath: grandparentPath)

    // Test corners and interior sub-tiles at z=12 (k=2 overzoom -> 4x4 sub-tile grid).
    let testCases: [(subX: Int, subY: Int)] = [
      (0, 0),
      (3, 0),
      (0, 3),
      (3, 3),
      (2, 1)
    ]

    for testCase in testCases {
      let tileX = 400 + testCase.subX
      let tileY = 800 + testCase.subY
      let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/\(tileX)/\(tileY).png"))

      let (data, response) = try await customSession.data(from: childURL)
      let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
      XCTAssertEqual(httpResponse.statusCode, 200)
      XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")

      let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      let resultImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
      XCTAssertEqual(resultImage.width, 4)
      XCTAssertEqual(resultImage.height, 4)

      let pixel = try XCTUnwrap(sampleTopLeftPixelRGBA(of: resultImage))
      let expected = expectedUniqueGridRGBA(x: testCase.subX, y: testCase.subY)
      XCTAssertEqual(pixel.r, expected.r, "Unexpected R for sub-tile (\(testCase.subX), \(testCase.subY))")
      XCTAssertEqual(pixel.g, expected.g, "Unexpected G for sub-tile (\(testCase.subX), \(testCase.subY))")
      XCTAssertEqual(pixel.b, expected.b, "Unexpected B for sub-tile (\(testCase.subX), \(testCase.subY))")
      XCTAssertEqual(pixel.a, expected.a, "Unexpected A for sub-tile (\(testCase.subX), \(testCase.subY))")
    }

    let grandparentFetchCount = mockNetworkManager.requestedPaths.filter { $0 == grandparentPath }.count
    XCTAssertEqual(
      grandparentFetchCount,
      1,
      "Grandparent tile must be fetched once and served from the decoded ancestor CGImage cache for sibling overzoom requests"
    )
  }

  func testTileProxyURLProtocol_cachesDecodedParentAcrossSiblingOverzoomRequests() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let parentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    let parentPath = "/cus_999/shom/10/100/200.png"
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(parentPNG, forPath: parentPath)

    let siblingCoords = [(200, 400), (201, 400), (200, 401), (201, 401)]
    for (x, y) in siblingCoords {
      let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/\(x)/\(y).png"))
      let (_, response) = try await customSession.data(from: childURL)
      let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
      XCTAssertEqual(httpResponse.statusCode, 200)
    }

    let parentFetchCount = mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count
    XCTAssertEqual(parentFetchCount, 1, "All 4 sibling children should reuse the cached decoded parent CGImage")
    XCTAssertEqual(mockNetworkManager.callCount, 5, "4 child 404s + 1 parent fetch")
  }

  func testTileProxyURLProtocol_cachesDecodedOfflineAncestorAcrossSiblingOverzoomRequests() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let parentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockOfflineProvider.setTileData(parentPNG, layerID: "shom", z: 10, x: 100, y: 200)
    mockNetworkManager.setResponseData(nil)

    for (x, y) in [(200, 400), (201, 401)] {
      let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/\(x)/\(y).png"))
      let (_, response) = try await customSession.data(from: childURL)
      let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
      XCTAssertEqual(httpResponse.statusCode, 200)
    }

    let offlineParentLookups = mockOfflineProvider.requestedKeys.filter { $0 == "shom/10/100/200" }.count
    XCTAssertEqual(offlineParentLookups, 1, "Offline parent tile should be read and decoded once across siblings")
    XCTAssertFalse(
      mockNetworkManager.requestedPaths.contains("/cus_999/shom/10/100/200.png"),
      "Network must not be queried for an ancestor already served by offline MBTiles"
    )
  }

  func testTileProxyURLProtocol_returnsTransparentTileWhenAllOverzoomLevelsReturn404() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    mockNetworkManager.setResponseData(nil)
    let tileURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/400/800.png"))

    let (data, response) = try await customSession.data(from: tileURL)
    let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
    XCTAssertEqual(httpResponse.statusCode, 200)
    XCTAssertEqual(httpResponse.allHeaderFields["Cache-Control"] as? String, "no-store")
    XCTAssertEqual(mockNetworkManager.callCount, 3, "Should check z=12, z=11, and z=10 before falling back to transparent tile")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 256)
    XCTAssertEqual(image.height, 256)
    let pixel = try XCTUnwrap(sampleTopLeftPixelRGBA(of: image))
    XCTAssertEqual(pixel.a, 0, "Fallback tile must be fully transparent when all overzoom levels 404")
  }

  func testTileProxyURLProtocol_failsWithFileDoesNotExistWhenZoomCannotAscendPastZero() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    mockNetworkManager.setResponseData(nil)
    let z1URL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/1/0/0.png"))

    do {
      _ = try await customSession.data(from: z1URL)
      XCTFail("Expected URLError.fileDoesNotExist when ancestor zoom drops below 0")
    } catch {
      let urlError = try XCTUnwrap(error as? URLError)
      XCTAssertEqual(urlError.code, .fileDoesNotExist)
      XCTAssertEqual(mockNetworkManager.callCount, 2, "Should check z=1 and z=0 only")
    }
  }

  func testTileProxyURLProtocol_resetClearsAncestorImageCache() async throws {
    let mockOfflineProvider = try XCTUnwrap(mockOfflineProvider)
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let mockKeychain = try XCTUnwrap(mockKeychain)
    let customSession = try XCTUnwrap(customSession)

    let parentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    let parentPath = "/cus_999/shom/10/100/200.png"
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(parentPNG, forPath: parentPath)

    let firstChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/200/400.png"))
    _ = try await customSession.data(from: firstChild)
    XCTAssertEqual(mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count, 1)

    TileProxyURLProtocol.resetForTesting()
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain
    )

    let secondChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/201/400.png"))
    _ = try await customSession.data(from: secondChild)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count,
      2,
      "reset() must evict cached ancestor tiles so fresh sessions re-fetch"
    )
  }

  func testTileProxyURLProtocol_propagatesAncestorHTTPErrorWithoutContinuingOverzoom() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let grandparentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setError(TileProxyError.httpError(statusCode: 503), forPath: "/cus_999/shom/11/200/400.png")
    mockNetworkManager.setResponseData(grandparentPNG, forPath: "/cus_999/shom/10/100/200.png")

    let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/400/800.png"))
    do {
      _ = try await customSession.data(from: childURL)
      XCTFail("Expected 503 on z=11 ancestor to propagate instead of ascending to z=10")
    } catch {
      XCTAssertEqual(mockNetworkManager.callCount, 2, "Must stop immediately on ancestor 5xx error without requesting z=10")
      XCTAssertEqual(
        mockNetworkManager.requestedPaths,
        ["/cus_999/shom/12/400/800.png", "/cus_999/shom/11/200/400.png"]
      )
    }
  }

  func testTileProxyURLProtocol_propagatesAncestorAuthErrorAndNotifiesHandlerWithoutContinuingOverzoom() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let authFailureCount = OSAllocatedUnfairLock(initialState: 0)
    TileProxyURLProtocol.configure(
      offlineTileProvider: mockOfflineProvider,
      tileProxyManager: mockNetworkManager,
      keychainManager: mockKeychain,
      onAuthenticationFailure: {
        authFailureCount.withLock { $0 += 1 }
      }
    )

    let grandparentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setError(
      TileProxyError.authenticationRequired(statusCode: 401),
      forPath: "/cus_999/shom/11/200/400.png"
    )
    mockNetworkManager.setResponseData(grandparentPNG, forPath: "/cus_999/shom/10/100/200.png")

    let childURL = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/12/400/800.png"))
    do {
      _ = try await customSession.data(from: childURL)
      XCTFail("Expected 401 on z=11 ancestor to propagate instead of ascending to z=10")
    } catch {
      XCTAssertEqual(
        mockNetworkManager.requestedPaths,
        ["/cus_999/shom/12/400/800.png", "/cus_999/shom/11/200/400.png"]
      )
      XCTAssertEqual(authFailureCount.withLock { $0 }, 1, "Must notify auth failure handler once on ancestor 401")
    }
  }

  func testTileProxyURLProtocol_clearAncestorImageCacheEvictsWithoutDisturbingDependencies() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let parentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    let parentPath = "/cus_999/shom/10/100/200.png"
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(parentPNG, forPath: parentPath)

    let firstChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/200/400.png"))
    _ = try await customSession.data(from: firstChild)
    XCTAssertEqual(mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count, 1)

    TileProxyURLProtocol.clearAncestorImageCache()

    XCTAssertNotNil(TileProxyURLProtocol.offlineTileProvider)
    XCTAssertNotNil(TileProxyURLProtocol.tileProxyManager)
    XCTAssertNotNil(TileProxyURLProtocol.keychainManager)

    let secondChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/201/400.png"))
    _ = try await customSession.data(from: secondChild)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count,
      2,
      "clearAncestorImageCache() must force subsequent overzoom requests to re-fetch the ancestor"
    )
  }

  func testTileProxyURLProtocol_inFlightOverzoomDoesNotPolluteFreshCacheAfterClear() async throws {
    let mockNetworkManager = try XCTUnwrap(mockNetworkManager)
    let customSession = try XCTUnwrap(customSession)

    let parentPNG = try XCTUnwrap(makeQuadrantTestPNG())
    let parentPath = "/cus_999/shom/10/100/200.png"
    mockNetworkManager.setResponseData(nil)
    mockNetworkManager.setResponseData(parentPNG, forPath: parentPath)

    // Clear the cache while the first request's ancestor fetch is already in flight:
    // its snapshot must write only to the superseded cache instance, never the fresh one.
    let didClearDuringParentFetch = OSAllocatedUnfairLock(initialState: false)
    mockNetworkManager.setBeforeReturnHook { url in
      guard url.path == parentPath else { return }
      let shouldClear = didClearDuringParentFetch.withLock { cleared -> Bool in
        if cleared { return false }
        cleared = true
        return true
      }
      if shouldClear {
        TileProxyURLProtocol.clearAncestorImageCache()
      }
    }

    let firstChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/200/400.png"))
    _ = try await customSession.data(from: firstChild)
    XCTAssertEqual(mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count, 1)

    let secondChild = try XCTUnwrap(URL(string: "https://tiles.geogarage.com/cus_999/shom/11/201/400.png"))
    _ = try await customSession.data(from: secondChild)
    XCTAssertEqual(
      mockNetworkManager.requestedPaths.filter { $0 == parentPath }.count,
      2,
      "An in-flight request that finishes after clearAncestorImageCache() must not pollute the fresh cache"
    )
  }

  // MARK: - Helpers

  private func expectedUniqueGridRGBA(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    (
      r: UInt8(x * 60 + 20),
      g: UInt8(y * 60 + 20),
      b: UInt8((x + y) * 30 + 10),
      a: 255
    )
  }

  private func makeUniqueGridTestPNG() -> Data? {
    let size = 4
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for y in 0..<size {
      for x in 0..<size {
        let idx = (y * size + x) * 4
        let rgba = expectedUniqueGridRGBA(x: x, y: y)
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

  func makeQuadrantTestPNG() -> Data? {
    let size = 4
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for y in 0..<size {
      for x in 0..<size {
        let idx = (y * size + x) * 4
        if y < 2 {
          // Top half: Red
          pixels[idx] = 255
          pixels[idx + 1] = 0
          pixels[idx + 2] = 0
          pixels[idx + 3] = 255
        } else {
          // Bottom half: Blue
          pixels[idx] = 0
          pixels[idx + 1] = 0
          pixels[idx + 2] = 255
          pixels[idx + 3] = 255
        }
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

  func sampleExactPixelRGBA(
    of image: CGImage,
    x: Int,
    y: Int
  ) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
    guard let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
      return nil
    }
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (pixel[0], pixel[1], pixel[2], pixel[3])
  }

  func sampleTopLeftPixelRGBA(of image: CGImage) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (pixel[0], pixel[1], pixel[2], pixel[3])
  }
}

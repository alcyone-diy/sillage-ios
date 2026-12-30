//
//  TileProxyURLProtocol.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-05-03.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import OSLog
import Synchronization

private enum TilePayloadSource: Sendable {
  case localPackage
  case network
  case fallback
  case transparent
}

struct TileURLComponents: Sendable {
  let clientID: String
  let layerID: String
  let z: Int
  let x: Int
  let y: Int
}

final class TileProxyURLProtocol: URLProtocol, @unchecked Sendable {
  static let handledRequestPropertyKey = "com.alcyone.sillage.TileProxyURLProtocol.handled"

  private struct AuthFailureHandler: Sendable {
    let call: @Sendable () -> Void
  }

  /// Maximum number of ancestor zoom levels queried over the remote network on a 404 response.
  /// Local offline packages are not subject to this cap and walk up to the nearest available
  /// ancestor whose cropped sub-tile is at least 1×1 px (`SAFETY_INVARIANTS.md` §3).
  private static let maxOnlineOverzoomDepth = 2
  private static let ancestorCacheCountLimit = 24
  private static let ancestorCacheTotalCostLimit = 6 * 1024 * 1024

  private static func makeAncestorImageCache() -> AncestorTileImageCache {
    AncestorTileImageCache(
      countLimit: ancestorCacheCountLimit,
      totalCostLimit: ancestorCacheTotalCostLimit
    )
  }

  private struct Dependencies: Sendable {
    var offlineTileProvider: (any GeoGarageOfflineTileProviderProtocol)?
    var tileProxyManager: (any TileProxyManagerProtocol)?
    var keychainManager: (any KeychainManaging)?
    var authFailureHandler: AuthFailureHandler?
    var ancestorImageCache: AncestorTileImageCache = TileProxyURLProtocol.makeAncestorImageCache()
  }

  /// Thread-safe bounded cache of eagerly decoded ancestor `CGImage` tiles shared across 404 overzoom requests.
  /// `NSCache` is thread-safe per Foundation documentation and automatically evicts under memory pressure.
  private final class AncestorTileImageCache: @unchecked Sendable {
    private let cache: NSCache<NSString, CGImage>

    init(countLimit: Int, totalCostLimit: Int) {
      let cache = NSCache<NSString, CGImage>()
      cache.countLimit = countLimit
      cache.totalCostLimit = totalCostLimit
      self.cache = cache
    }

    func image(forKey key: String) -> CGImage? {
      cache.object(forKey: key as NSString)
    }

    func setImage(_ image: CGImage, forKey key: String) {
      let rowBytes = image.bytesPerRow > 0 ? image.bytesPerRow : image.width * 4
      let cost = max(1, rowBytes * image.height)
      cache.setObject(image, forKey: key as NSString, cost: cost)
    }
  }

  private let taskLock = Mutex<(task: Task<Void, Never>?, isStopped: Bool)>((task: nil, isStopped: false))

  private static let dependenciesLock = Mutex<Dependencies>(Dependencies())

  static var offlineTileProvider: (any GeoGarageOfflineTileProviderProtocol)? {
    dependenciesLock.withLock { $0.offlineTileProvider }
  }

  static var tileProxyManager: (any TileProxyManagerProtocol)? {
    dependenciesLock.withLock { $0.tileProxyManager }
  }

  static var keychainManager: (any KeychainManaging)? {
    dependenciesLock.withLock { $0.keychainManager }
  }

  static var onAuthenticationFailure: (@Sendable () -> Void)? {
    dependenciesLock.withLock { $0.authFailureHandler }?.call
  }

  /// Injects runtime dependencies without singletons.
  static func configure(
    offlineTileProvider: (any GeoGarageOfflineTileProviderProtocol)?,
    tileProxyManager: (any TileProxyManagerProtocol)? = nil,
    keychainManager: (any KeychainManaging)? = nil,
    onAuthenticationFailure: (@Sendable () -> Void)? = nil
  ) {
    dependenciesLock.withLock { state in
      state.offlineTileProvider = offlineTileProvider
      if let tileProxyManager {
        state.tileProxyManager = tileProxyManager
      }
      if let keychainManager {
        state.keychainManager = keychainManager
      }
      if let onAuthenticationFailure {
        state.authFailureHandler = AuthFailureHandler(call: onAuthenticationFailure)
      }
      // Replace the cache instance atomically under dependenciesLock so in-flight requests from
      // a prior configuration cannot write stale ancestors into the new session's cache.
      state.ancestorImageCache = Self.makeAncestorImageCache()
    }
  }

  /// Replaces the decoded ancestor tile cache atomically without altering other dependencies.
  /// Call after offline package reloads/closes or account logout so subsequent overzoom requests
  /// never reuse stale imagery and in-flight requests cannot repopulate the fresh cache.
  static func clearAncestorImageCache() {
    dependenciesLock.withLock { state in
      state.ancestorImageCache = Self.makeAncestorImageCache()
    }
  }

  /// Resets all injected dependencies atomically.
  static func reset() {
    dependenciesLock.withLock { state in
      state = Dependencies()
    }
  }

  #if DEBUG
  private static let debugInFlightLock = Mutex<Int>(0)

  /// Number of active GeoGarage tile requests currently in flight (used by `ScreenshotShotDriver`
  /// to wait until remote tiles finish downloading before signaling capture readiness).
  static var debugInFlightRequestCount: Int {
    debugInFlightLock.withLock { $0 }
  }

  /// Resets all injected dependencies atomically (for testing).
  static func resetForTesting() {
    reset()
  }
  #endif

  // MARK: - URLProtocol Lifecycle

  override class func canInit(with request: URLRequest) -> Bool {
    if URLProtocol.property(forKey: Self.handledRequestPropertyKey, in: request) != nil {
      return false
    }
    guard let url = request.url else { return false }
    return url.host == "tiles.geogarage.com"
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    return request
  }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }

    // Snapshot dependencies when the request starts so an in-flight or cancelling request
    // uses a consistent configuration and never leaks into a newly configured session.
    let dependencies = Self.dependenciesLock.withLock { $0 }

    // URLProtocol bridging to Swift Concurrency:
    // We encapsulate the async work inside a standard Task and store it in taskLock.
    // When MapLibre calls stopLoading(), we explicitly cancel this Task.
    // This top-level cancellation propagates down the entire hierarchy (including child Tasks).
    taskLock.withLock { lockState in
      guard !lockState.isStopped else { return }
      #if DEBUG
      Self.debugInFlightLock.withLock { $0 += 1 }
      #endif
      lockState.task = Task.detached { @Sendable [weak self] in
        #if DEBUG
        defer {
          Self.debugInFlightLock.withLock { $0 = max(0, $0 - 1) }
        }
        #endif
        guard let self = self else { return }
        defer {
          self.taskLock.withLock { $0.task = nil }
        }

        do {
          try Task.checkCancellation()
          guard let (data, source) = try await Self.fetchTileData(for: url, dependencies: dependencies) else {
            try Task.checkCancellation()
            self.client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
          }

          // URLProtocol contract: do not send messages if cancelled
          guard !Task.isCancelled else { return }

          let cacheControl: String
          let storagePolicy: URLCache.StoragePolicy
          switch source {
          case .network:
            cacheControl = "max-age=604800, public"
            storagePolicy = .allowed
          case .localPackage, .fallback, .transparent:
            cacheControl = "no-store"
            storagePolicy = .notAllowed
          }
          let headers = [
            "Content-Type": "image/png",
            "Cache-Control": cacheControl
          ]
          guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else {
            Logger.network.error("Failed to create HTTPURLResponse for tile: \(url.absoluteString, privacy: .private)")
            self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
          }
          
          // URLProtocol contract: do not send messages if cancelled
          guard !Task.isCancelled else { return }
          self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: storagePolicy)
          
          guard !Task.isCancelled else { return }
          self.client?.urlProtocol(self, didLoad: data)
          
          guard !Task.isCancelled else { return }
          self.client?.urlProtocolDidFinishLoading(self)

        } catch is CancellationError {
          // URLProtocol contract: do not call didFailWithError if stopped by the client
          return
        } catch let urlError as URLError where urlError.code == .cancelled {
          // URLSession throws URLError(.cancelled) when the parent Task is cancelled
          return
        } catch let proxyError as TileProxyError {
          guard !Task.isCancelled else { return }
          if case .authenticationRequired = proxyError {
            dependencies.authFailureHandler?.call()
          }
          self.client?.urlProtocol(self, didFailWithError: proxyError)
        } catch {
          guard !Task.isCancelled else { return }
          self.client?.urlProtocol(self, didFailWithError: error)
        }
      }
    }
  }

  override func stopLoading() {
    // Explicitly cancel the top-level Task when MapLibre aborts the request.
    // This triggers Task.checkCancellation() in child operations to abort immediately.
    taskLock.withLock { lockState in
      lockState.isStopped = true
      lockState.task?.cancel()
      lockState.task = nil
    }
  }

  // MARK: - Tile Resolution (Hybrid Offline/Online Pipeline)

  private enum RemoteTileAttempt: Sendable {
    case hit(Data)
    case notFound(accessToken: String, networkManager: any TileProxyManagerProtocol)
    case unavailable(warning: String?)
  }

  private enum AncestorDecodeOutcome: Sendable {
    case image(CGImage)
    case uncroppable
    case invalidData
  }

  private enum LocalAncestorLookupResult: Sendable {
    case image(CGImage)
    case uncroppable
    case missing
  }

  @concurrent
  private static func fetchTileData(
    for url: URL,
    dependencies: Dependencies
  ) async throws -> (Data, TilePayloadSource)? {
    try Task.checkCancellation()
    guard let host = url.host, host == "tiles.geogarage.com" else { return nil }

    // 1. Safe parsing of XYZ tile coordinates and offline-first exact tile lookup.
    let components = Self.parseTileURL(url)
    var didExhaustLocalAncestors = false
    if let components,
       let offlineProvider = dependencies.offlineTileProvider {
      if let offlineData = await offlineProvider.tile(
           layerID: components.layerID,
           z: components.z,
           x: components.x,
           y: components.y
         ),
         !offlineData.isEmpty {
        return (offlineData, .localPackage)
      }

      try Task.checkCancellation()

      // 1b. Strictly-covered offline zone fast path (`SAFETY_INVARIANTS.md` §3):
      //     When a downloaded package already covers this tile's full geographic footprint up to
      //     `zoomMax >= z` (e.g. hydrographic charts capping at z12–z14 inside a z16 download),
      //     serve local ancestor overzoom immediately without hitting the network so weak/stalled
      //     coastal cellular connections never block zoomed-in offline charts waiting on 404/timeout.
      if components.z >= 1,
         await offlineProvider.coversTile(
           layerID: components.layerID,
           z: components.z,
           x: components.x,
           y: components.y
         ) {
        didExhaustLocalAncestors = true
        if let localFallback = try await Self.generateLocalAncestorFallbackTile(
          components: components,
          hasKnownLocalPackages: true,
          dependencies: dependencies
        ) {
          return localFallback
        }
      }
    }

    try Task.checkCancellation()

    // 2. Remote network fetch gated by the local Authorization Firewall.
    //    When remote streaming is unavailable (missing Keychain/token/manager, Keychain error,
    //    401/403, network error, or 5xx), attempt uncapped local ancestor overzoom if a
    //    downloaded GeoGarage package exists for the layer before failing closed (`SAFETY_INVARIANTS.md` §3).
    //    Keep `generateFallbackTile` outside this `do/catch` so an ancestor-level network error
    //    re-thrown after its own local walk does not trigger a duplicate local walk.
    let remoteAttempt: RemoteTileAttempt
    do {
      remoteAttempt = try await Self.attemptRemoteTile(for: url, dependencies: dependencies)
    } catch {
      if Self.isCancellationError(error) { throw error }
      if !didExhaustLocalAncestors,
         let fallback = try await Self.generateLocalAncestorFallbackTile(
           components: components,
           dependencies: dependencies
         ) {
        // Still notify the rate-limited auth refresh handler on 401/403 so online streaming
        // recovers once back in range, even though the local ancestor keeps the chart visible.
        if case TileProxyError.authenticationRequired = error {
          dependencies.authFailureHandler?.call()
        }
        return fallback
      }
      throw error
    }

    switch remoteAttempt {
    case .hit(let data):
      return (data, .network)
    case .notFound(let accessToken, let networkManager):
      try Task.checkCancellation()
      guard let components else { return nil }
      return try await Self.generateFallbackTile(
        host: host,
        components: components,
        accessToken: accessToken,
        networkManager: networkManager,
        skipLocalAncestors: didExhaustLocalAncestors,
        dependencies: dependencies
      )
    case .unavailable(let warning):
      if !didExhaustLocalAncestors,
         let fallback = try await Self.generateLocalAncestorFallbackTile(
           components: components,
           dependencies: dependencies
         ) {
        return fallback
      }
      if let warning {
        Logger.network.warning("\(warning, privacy: .public) for \(url.path, privacy: .private)")
      }
      return nil
    }
  }

  /// Validates the local OAuth token once per tile request and attempts the remote network fetch.
  @concurrent
  private static func attemptRemoteTile(
    for url: URL,
    dependencies: Dependencies
  ) async throws -> RemoteTileAttempt {
    guard let keychain = dependencies.keychainManager else {
      return .unavailable(warning: "TileProxyURLProtocol invoked without a configured KeychainManager; failing closed")
    }
    guard let accessToken = try await keychain.retrieveValidToken(for: GeoGarageKeychainKeys.accessToken) else {
      // Rule 2: Fail-Closed for remote network streaming if unauthenticated.
      return .unavailable(warning: nil)
    }

    try Task.checkCancellation()

    guard let networkManager = dependencies.tileProxyManager else {
      return .unavailable(warning: "TileProxyURLProtocol invoked without a configured TileProxyManager; failing closed")
    }
    if let data = try await networkManager.fetchTile(url: url, accessToken: accessToken) {
      return .hit(data)
    }
    return .notFound(accessToken: accessToken, networkManager: networkManager)
  }

  // MARK: - URL Parsing

  private static func parseTileURL(_ url: URL) -> TileURLComponents? {
    let tilePathRegex = #/^/([^/]+)/([^/]+)/(\d+)/(\d+)/(\d+)\.png$/#
    guard let match = url.path.firstMatch(of: tilePathRegex) else {
      Logger.network.warning("Failed to match GeoGarage tile URL path format: \(url.path, privacy: .private)")
      return nil
    }

    let clientID = String(match.output.1)
    let layerID = String(match.output.2)
    guard let z = Int(String(match.output.3)),
          let x = Int(String(match.output.4)),
          let y = Int(String(match.output.5)),
          z >= 0, x >= 0, y >= 0 else {
      Logger.network.warning("Invalid coordinate integers in GeoGarage tile URL: \(url.path, privacy: .private)")
      return nil
    }

    return TileURLComponents(clientID: clientID, layerID: layerID, z: z, x: x, y: y)
  }

  // MARK: - Fallback & Overzooming

  private static func isCancellationError(_ error: Error) -> Bool {
    if error is CancellationError {
      return true
    }
    if let urlError = error as? URLError, urlError.code == .cancelled {
      return true
    }
    return false
  }

  /// Cache key for decoded local-package ancestors, isolated from remote cache keys so
  /// unauthenticated/offline requests can never serve previously cached online-only ancestors.
  private static func localAncestorCacheKey(
    layerID: String,
    z: Int,
    x: Int,
    y: Int
  ) -> String {
    "local|\(layerID.lowercased())/\(z)/\(x)/\(y)"
  }

  private static func remoteAncestorCacheKey(for ancestorURL: URL) -> String {
    "remote|\(ancestorURL.absoluteString)"
  }

  private static func canCrop(width: Int, height: Int, zoomOffset: Int) -> Bool {
    guard zoomOffset > 0, zoomOffset < Int.bitWidth - 1 else { return false }
    let divisor = 1 << zoomOffset
    return width / divisor > 0 && height / divisor > 0
  }

  /// Resolves a single local ancestor level from the decoded cache or `offlineProvider`.
  /// Corrupt local blobs are logged and reported as `.missing` so higher ancestors or online
  /// lookups can still recover; tiles too small for a 1×1 px crop are reported as `.uncroppable`
  /// without entering `ancestorImageCache`.
  @concurrent
  private static func resolveLocalAncestorImage(
    components: TileURLComponents,
    zoomOffset: Int,
    offlineProvider: any GeoGarageOfflineTileProviderProtocol,
    dependencies: Dependencies
  ) async throws -> LocalAncestorLookupResult {
    try Task.checkCancellation()

    let ancestorZ = components.z - zoomOffset
    let ancestorX = components.x >> zoomOffset
    let ancestorY = components.y >> zoomOffset

    let cacheKey = Self.localAncestorCacheKey(
      layerID: components.layerID,
      z: ancestorZ,
      x: ancestorX,
      y: ancestorY
    )

    if let cachedImage = dependencies.ancestorImageCache.image(forKey: cacheKey) {
      return Self.canCrop(width: cachedImage.width, height: cachedImage.height, zoomOffset: zoomOffset)
        ? .image(cachedImage)
        : .uncroppable
    }

    guard let offlineData = await offlineProvider.tile(
      layerID: components.layerID,
      z: ancestorZ,
      x: ancestorX,
      y: ancestorY
    ), !offlineData.isEmpty else {
      return .missing
    }

    try Task.checkCancellation()
    switch Self.decodeCroppableAncestorImage(from: offlineData, zoomOffset: zoomOffset) {
    case .image(let decodedImage):
      dependencies.ancestorImageCache.setImage(decodedImage, forKey: cacheKey)
      return .image(decodedImage)
    case .uncroppable:
      return .uncroppable
    case .invalidData:
      Logger.network.warning(
        "Corrupt local GeoGarage ancestor tile ignored for \(components.layerID, privacy: .public) at z=\(ancestorZ, privacy: .public), x=\(ancestorX, privacy: .public), y=\(ancestorY, privacy: .public)"
      )
      return .missing
    }
  }

  /// Walks upward through local downloaded GeoGarage packages only (no remote network calls,
  /// no `maxOnlineOverzoomDepth` cap) starting at `startZoomOffset` until the nearest local
  /// ancestor tile is found and cropped to at least 1×1 px (`SAFETY_INVARIANTS.md` §3).
  @concurrent
  private static func generateLocalAncestorFallbackTile(
    components: TileURLComponents?,
    startZoomOffset: Int = 1,
    hasKnownLocalPackages: Bool? = nil,
    dependencies: Dependencies
  ) async throws -> (Data, TilePayloadSource)? {
    guard let components, startZoomOffset >= 1, components.z >= startZoomOffset else { return nil }
    guard let offlineProvider = dependencies.offlineTileProvider else { return nil }

    let hasPackages: Bool
    if let hasKnownLocalPackages {
      hasPackages = hasKnownLocalPackages
    } else {
      hasPackages = await offlineProvider.hasPackages(forLayerID: components.layerID)
    }
    guard hasPackages else { return nil }

    let maxZoomOffset = min(components.z, Int.bitWidth - 2)
    guard startZoomOffset <= maxZoomOffset else { return nil }

    for zoomOffset in startZoomOffset...maxZoomOffset {
      switch try await Self.resolveLocalAncestorImage(
        components: components,
        zoomOffset: zoomOffset,
        offlineProvider: offlineProvider,
        dependencies: dependencies
      ) {
      case .missing:
        continue
      case .uncroppable:
        // Nearest local ancestor yields < 1 px sub-tile (e.g. zoomOffset > 8 for 256×256);
        // higher ancestors with the same tile dimensions cannot yield >= 1 px either.
        return nil
      case .image(let ancestorImage):
        try Task.checkCancellation()
        guard let data = Self.cropAndScaleImage(
          ancestorImage,
          zoomOffset: zoomOffset,
          tileX: components.x,
          tileY: components.y
        ) else {
          return nil
        }
        return (data, .fallback)
      }
    }

    return nil
  }

  /// Ascends zoom levels to locate a real ancestor tile and crops/encodes the target sub-tile
  /// in a single PNG pass.
  /// - Within `1...maxOnlineOverzoomDepth`, checks local offline packages first and then the
  ///   remote network; if a local blob is corrupt at `zoomOffset`, still attempts the remote
  ///   ancestor at that same level. If a remote lookup fails while a local package exists,
  ///   finishes the walk locally without further network calls.
  /// - Beyond `maxOnlineOverzoomDepth`, continues through local offline packages only without a
  ///   2-level cap (while cropped sub-tile width ≥ 1 px, `SAFETY_INVARIANTS.md` §3).
  /// Why: avoids repeated ancestor fetches and intermediate PNG re-encoding across sibling tiles.
  @concurrent
  private static func generateFallbackTile(
    host: String,
    components: TileURLComponents,
    accessToken: String,
    networkManager: any TileProxyManagerProtocol,
    skipLocalAncestors: Bool = false,
    dependencies: Dependencies
  ) async throws -> (Data, TilePayloadSource)? {
    let hasLocalPackages: Bool
    if !skipLocalAncestors, let offlineProvider = dependencies.offlineTileProvider {
      hasLocalPackages = await offlineProvider.hasPackages(forLayerID: components.layerID)
    } else {
      hasLocalPackages = false
    }

    for zoomOffset in 1...Self.maxOnlineOverzoomDepth {
      try Task.checkCancellation()

      let ancestorZ = components.z - zoomOffset
      guard ancestorZ >= 0 else { return nil }
      let ancestorX = components.x >> zoomOffset
      let ancestorY = components.y >> zoomOffset

      // Check local decoded ancestor cache and offline MBTiles first before hitting the network.
      if hasLocalPackages, let offlineProvider = dependencies.offlineTileProvider {
        switch try await Self.resolveLocalAncestorImage(
          components: components,
          zoomOffset: zoomOffset,
          offlineProvider: offlineProvider,
          dependencies: dependencies
        ) {
        case .image(let localAncestorImage):
          try Task.checkCancellation()
          guard let data = Self.cropAndScaleImage(
            localAncestorImage,
            zoomOffset: zoomOffset,
            tileX: components.x,
            tileY: components.y
          ) else {
            return nil
          }
          return (data, .fallback)
        case .missing, .uncroppable:
          break
        }
      }

      guard let ancestorURL = URL(
        string: "https://\(host)/\(components.clientID)/\(components.layerID)/\(ancestorZ)/\(ancestorX)/\(ancestorY).png"
      ) else {
        return nil
      }

      let remoteCacheKey = Self.remoteAncestorCacheKey(for: ancestorURL)
      let remoteAncestorImage: CGImage
      if let cachedImage = dependencies.ancestorImageCache.image(forKey: remoteCacheKey) {
        guard Self.canCrop(width: cachedImage.width, height: cachedImage.height, zoomOffset: zoomOffset) else {
          return nil
        }
        remoteAncestorImage = cachedImage
      } else {
        try Task.checkCancellation()
        let ancestorData: Data?
        do {
          ancestorData = try await networkManager.fetchTile(url: ancestorURL, accessToken: accessToken)
        } catch {
          if Self.isCancellationError(error) { throw error }
          if hasLocalPackages,
             let localFallback = try await Self.generateLocalAncestorFallbackTile(
               components: components,
               startZoomOffset: zoomOffset + 1,
               hasKnownLocalPackages: true,
               dependencies: dependencies
             ) {
            if case TileProxyError.authenticationRequired = error {
              dependencies.authFailureHandler?.call()
            }
            return localFallback
          }
          throw error
        }

        guard let ancestorData else {
          continue
        }

        try Task.checkCancellation()
        switch Self.decodeCroppableAncestorImage(from: ancestorData, zoomOffset: zoomOffset) {
        case .image(let decodedImage):
          dependencies.ancestorImageCache.setImage(decodedImage, forKey: remoteCacheKey)
          remoteAncestorImage = decodedImage
        case .uncroppable:
          return nil
        case .invalidData:
          Logger.network.warning(
            "Corrupt remote GeoGarage ancestor tile ignored for \(components.layerID, privacy: .public) at z=\(ancestorZ, privacy: .public), x=\(ancestorX, privacy: .public), y=\(ancestorY, privacy: .public)"
          )
          continue
        }
      }

      try Task.checkCancellation()
      guard let data = Self.cropAndScaleImage(
        remoteAncestorImage,
        zoomOffset: zoomOffset,
        tileX: components.x,
        tileY: components.y
      ) else {
        return nil
      }
      return (data, .fallback)
    }

    // Beyond the online 2-level cap, continue searching local offline packages without a depth cap.
    if hasLocalPackages,
       let localFallback = try await Self.generateLocalAncestorFallbackTile(
         components: components,
         startZoomOffset: Self.maxOnlineOverzoomDepth + 1,
         hasKnownLocalPackages: true,
         dependencies: dependencies
       ) {
      return localFallback
    }

    if let data = Self.transparentTileData {
      return (data, .transparent)
    }
    return nil
  }

  /// Decodes an ancestor tile only if its dimensions yield at least a 1×1 px crop at `zoomOffset`.
  /// Inspects image header properties first (fail-open if absent) so uncroppable tiles skip
  /// full bitmap decoding and never pollute `ancestorImageCache`.
  private static func decodeCroppableAncestorImage(
    from data: Data,
    zoomOffset: Int
  ) -> AncestorDecodeOutcome {
    guard zoomOffset > 0, zoomOffset < Int.bitWidth - 1 else { return .uncroppable }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return .invalidData }

    if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
       let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
       pixelWidth > 0, pixelHeight > 0,
       !Self.canCrop(width: pixelWidth, height: pixelHeight, zoomOffset: zoomOffset) {
      return .uncroppable
    }

    // Force immediate PNG decoding so concurrent sibling crops share a ready bitmap and
    // corrupt payloads fail fast instead of entering the ancestor cache lazily.
    let options: CFDictionary = [
      kCGImageSourceShouldCache: true,
      kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
      return .invalidData
    }
    guard Self.canCrop(width: image.width, height: image.height, zoomOffset: zoomOffset) else {
      return .uncroppable
    }
    return .image(image)
  }

  /// Pure pixel crop geometry for overzooming a target `(z, x, y)` tile from an ancestor tile `zoomOffset` levels above.
  nonisolated struct AncestorCropGeometry: Equatable, Sendable {
    let ancestorZ: Int
    let ancestorX: Int
    let ancestorY: Int
    let cropX: Int
    let cropY: Int
    let cropWidth: Int
    let cropHeight: Int
  }

  /// Computes the ancestor tile coordinates and pixel crop rectangle within an ancestor bitmap,
  /// returning `nil` when `zoomOffset` is out of range or produces a `< 1 px` sub-tile.
  nonisolated static func ancestorCropGeometry(
    targetZ: Int,
    targetX: Int,
    targetY: Int,
    zoomOffset: Int,
    tileWidth: Int,
    tileHeight: Int
  ) -> AncestorCropGeometry? {
    guard zoomOffset > 0, zoomOffset < Int.bitWidth - 1,
          targetZ >= zoomOffset,
          targetX >= 0, targetY >= 0,
          tileWidth > 0, tileHeight > 0 else {
      return nil
    }
    let divisor = 1 << zoomOffset
    let cropWidth = tileWidth / divisor
    let cropHeight = tileHeight / divisor
    guard cropWidth > 0, cropHeight > 0 else { return nil }

    let mask = divisor - 1
    let subX = targetX & mask
    let subY = targetY & mask

    return AncestorCropGeometry(
      ancestorZ: targetZ - zoomOffset,
      ancestorX: targetX >> zoomOffset,
      ancestorY: targetY >> zoomOffset,
      cropX: subX * cropWidth,
      cropY: subY * cropHeight,
      cropWidth: cropWidth,
      cropHeight: cropHeight
    )
  }

  private static func cropAndScaleImage(
    _ image: CGImage,
    zoomOffset: Int,
    tileX: Int,
    tileY: Int
  ) -> Data? {
    guard let geometry = ancestorCropGeometry(
      targetZ: zoomOffset,
      targetX: tileX,
      targetY: tileY,
      zoomOffset: zoomOffset,
      tileWidth: image.width,
      tileHeight: image.height
    ) else {
      return nil
    }

    let cropRect = CGRect(
      x: geometry.cropX,
      y: geometry.cropY,
      width: geometry.cropWidth,
      height: geometry.cropHeight
    )

    guard let croppedImage = image.cropping(to: cropRect) else { return nil }

    let targetWidth = image.width
    let targetHeight = image.height

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    context.interpolationQuality = .none

    let targetRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
    context.draw(croppedImage, in: targetRect)

    guard let scaledImage = context.makeImage() else { return nil }

    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(mutableData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, scaledImage, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }

    return mutableData as Data
  }

  private static let transparentTileData: Data? = {
    let size = 256
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    guard let image = context.makeImage() else { return nil }

    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(mutableData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }

    return mutableData as Data
  }()
}

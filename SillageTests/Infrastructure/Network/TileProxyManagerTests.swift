//
//  TileProxyManagerTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-18.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os
import Testing
@testable import Sillage

private final class TileProxyStubURLProtocol: URLProtocol {
  private struct State: Sendable {
    var statusCode: Int = 200
    var body: Data = Data()
    var capturedRequests: [URLRequest] = []
  }

  private static let lock = OSAllocatedUnfairLock<State>(initialState: State())

  static func reset(statusCode: Int = 200, body: Data = Data()) {
    lock.withLock { state in
      state.statusCode = statusCode
      state.body = body
      state.capturedRequests.removeAll()
    }
  }

  static var capturedRequests: [URLRequest] {
    lock.withLock { $0.capturedRequests }
  }

  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    let capturedRequest = request
    let (statusCode, body) = Self.lock.withLock { state -> (Int, Data) in
      state.capturedRequests.append(capturedRequest)
      return (state.statusCode, state.body)
    }

    guard let url = request.url,
          let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "image/png"]
          ) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }

    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if !body.isEmpty {
      client?.urlProtocol(self, didLoad: body)
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite("TileProxyManager Tests", .serialized)
struct TileProxyManagerTests {
  private func makeSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TileProxyStubURLProtocol.self]
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
  }

  @Test("fetchTile(url:accessToken:) uses passed token without querying Keychain")
  func fetchTileWithProvidedTokenSkipsKeychain() async throws {
    let expectedBytes = Data([0x89, 0x50, 0x4E, 0x47])
    TileProxyStubURLProtocol.reset(statusCode: 200, body: expectedBytes)

    let session = makeSession()
    defer { session.invalidateAndCancel() }

    let keychain = MockKeychainManager(initialTokens: [
      GeoGarageKeychainKeys.accessToken: "keychain_token_should_not_be_read"
    ])
    let manager = TileProxyManager(
      session: session,
      keychainManager: keychain,
      configuration: AppConfiguration(geoGarageClientID: "client_123")
    )

    let url = try #require(URL(string: "https://tiles.geogarage.com/client_123/shom/10/512/340.png"))
    let data = try await manager.fetchTile(url: url, accessToken: "passed_access_token")

    #expect(data == expectedBytes)
    #expect(keychain.retrieveCallCount == 0)

    let request = try #require(TileProxyStubURLProtocol.capturedRequests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer passed_access_token")
    #expect(URLProtocol.property(forKey: TileProxyURLProtocol.handledRequestPropertyKey, in: request) as? Bool == true)
  }

  @Test("fetchTile(url:) falls back to Keychain when no accessToken is passed")
  func fetchTileWithoutProvidedTokenReadsKeychain() async throws {
    let expectedBytes = Data([0x01, 0x02, 0x03])
    TileProxyStubURLProtocol.reset(statusCode: 200, body: expectedBytes)

    let session = makeSession()
    defer { session.invalidateAndCancel() }

    let keychain = MockKeychainManager(initialTokens: [
      GeoGarageKeychainKeys.accessToken: "stored_keychain_token"
    ])
    let manager = TileProxyManager(
      session: session,
      keychainManager: keychain,
      configuration: AppConfiguration(geoGarageClientID: "client_123")
    )

    let url = try #require(URL(string: "https://tiles.geogarage.com/client_123/shom/10/512/340.png"))
    let data = try await manager.fetchTile(url: url)

    #expect(data == expectedBytes)
    #expect(keychain.retrieveCallCount == 1)

    let request = try #require(TileProxyStubURLProtocol.capturedRequests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer stored_keychain_token")
  }

  @Test("fetchTile(url:accessToken:) trims whitespace on valid token and falls back to Keychain on blank token")
  func fetchTileTrimsProvidedTokenAndFallsBackWhenBlank() async throws {
    let expectedBytes = Data([0x04, 0x05])
    let session = makeSession()
    defer { session.invalidateAndCancel() }

    let keychain = MockKeychainManager(initialTokens: [
      GeoGarageKeychainKeys.accessToken: "fallback_keychain_token"
    ])
    let manager = TileProxyManager(
      session: session,
      keychainManager: keychain,
      configuration: AppConfiguration(geoGarageClientID: "client_123")
    )
    let url = try #require(URL(string: "https://tiles.geogarage.com/client_123/shom/10/512/340.png"))

    // 1. Token surrounded by whitespace is trimmed and skips Keychain.
    TileProxyStubURLProtocol.reset(statusCode: 200, body: expectedBytes)
    _ = try await manager.fetchTile(url: url, accessToken: "  trimmed_token \n\t")
    #expect(keychain.retrieveCallCount == 0)
    let trimmedRequest = try #require(TileProxyStubURLProtocol.capturedRequests.first)
    #expect(trimmedRequest.value(forHTTPHeaderField: "Authorization") == "Bearer trimmed_token")

    // 2. Empty or whitespace-only token falls back to Keychain.
    TileProxyStubURLProtocol.reset(statusCode: 200, body: expectedBytes)
    _ = try await manager.fetchTile(url: url, accessToken: "   \n ")
    #expect(keychain.retrieveCallCount == 1)
    let fallbackRequest = try #require(TileProxyStubURLProtocol.capturedRequests.first)
    #expect(fallbackRequest.value(forHTTPHeaderField: "Authorization") == "Bearer fallback_keychain_token")

    // 3. Blank token with empty Keychain omits Authorization header cleanly.
    try await keychain.deleteToken(for: GeoGarageKeychainKeys.accessToken)
    TileProxyStubURLProtocol.reset(statusCode: 200, body: expectedBytes)
    _ = try await manager.fetchTile(url: url, accessToken: "")
    #expect(keychain.retrieveCallCount == 2)
    let unauthenticatedRequest = try #require(TileProxyStubURLProtocol.capturedRequests.first)
    #expect(unauthenticatedRequest.value(forHTTPHeaderField: "Authorization") == nil)
  }

  @Test("fetchTile(url:accessToken:) handles 404, 401, and 5xx responses accurately")
  func fetchTileHTTPStatusHandling() async throws {
    let session = makeSession()
    defer { session.invalidateAndCancel() }

    let keychain = MockKeychainManager()
    let manager = TileProxyManager(
      session: session,
      keychainManager: keychain,
      configuration: AppConfiguration(geoGarageClientID: "client_123")
    )
    let url = try #require(URL(string: "https://tiles.geogarage.com/client_123/shom/10/512/340.png"))

    TileProxyStubURLProtocol.reset(statusCode: 404)
    let notFoundResult = try await manager.fetchTile(url: url, accessToken: "tok")
    #expect(notFoundResult == nil)
    #expect(keychain.retrieveCallCount == 0)

    TileProxyStubURLProtocol.reset(statusCode: 401)
    await #expect(throws: TileProxyError.authenticationRequired(statusCode: 401)) {
      _ = try await manager.fetchTile(url: url, accessToken: "tok")
    }

    TileProxyStubURLProtocol.reset(statusCode: 503)
    await #expect(throws: TileProxyError.httpError(statusCode: 503)) {
      _ = try await manager.fetchTile(url: url, accessToken: "tok")
    }
  }
}

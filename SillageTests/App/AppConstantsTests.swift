//
//  AppConstantsTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-14.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@Suite("AppConstants URLs")
struct AppConstantsTests {

  @Test("Public web URLs and OAuth callback resolve to expected canonical HTTPS endpoints")
  func publicWebURLsShareCanonicalHost() throws {
    let expectedHost = "alcyone-sillage.com"
    let appURL = try #require(URL(string: AppConstants.appURLString))
    let supportURL = try #require(URL(string: AppConstants.supportURLString))
    let privacyURL = try #require(URL(string: AppConstants.privacyPolicyURLString))
    let oauthRedirectURL = try #require(URL(string: AppConstants.GeoGarage.oauthRedirectURI))

    #expect(appURL.scheme == "https")
    #expect(appURL.host == expectedHost)
    #expect(appURL.path.isEmpty)

    #expect(supportURL.scheme == "https")
    #expect(supportURL.host == expectedHost)
    #expect(supportURL.path == "/app")
    #expect(supportURL.fragment == nil)

    #expect(privacyURL.scheme == "https")
    #expect(privacyURL.host == expectedHost)
    #expect(privacyURL.path == "/app")
    #expect(privacyURL.fragment == "privacy")

    #expect(oauthRedirectURL.scheme == "https")
    #expect(oauthRedirectURL.host == expectedHost)
  }
}

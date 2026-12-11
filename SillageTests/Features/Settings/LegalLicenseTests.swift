//
//  LegalLicenseTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-11-11.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
@testable import Sillage

final class LegalLicenseTests: XCTestCase {

  @MainActor
  func testLegalListViewModelDoesNotIncludeRemovedSolarLicense() {
    let viewModel = LegalListViewModel()

    let solarDoc = viewModel.thirdPartyLicenseDocuments.first {
      $0.filename == "License_Solar"
    }

    XCTAssertNil(solarDoc, "Removed Solar SPM dependency license should not be present")
  }

  @MainActor
  func testLegalListViewModelExcludesTestOnlyDependencyLicenses() {
    let viewModel = LegalListViewModel()
    let testOnlyFilenames: Set<String> = [
      "License_swift-clocks",
      "License_swift-concurrency-extras",
      "License_xctest-dynamic-overlay",
    ]

    for filename in testOnlyFilenames {
      XCTAssertFalse(
        viewModel.thirdPartyLicenseDocuments.contains { $0.filename == filename },
        "Test-only dependency license \(filename) should not be exposed in Release UI"
      )
      XCTAssertNil(
        Bundle.main.url(forResource: filename, withExtension: "txt"),
        "Test-only dependency license \(filename).txt should not be bundled in Release app"
      )
    }
  }

  @MainActor
  func testLegalListViewModelIncludesSQLCipherBSD3ClauseLicense() async {
    let viewModel = LegalListViewModel()

    guard let sqlCipherDoc = viewModel.thirdPartyLicenseDocuments.first(where: { $0.id == .sqlCipher }) else {
      XCTFail("SQLCipher must be exposed in third-party licenses")
      return
    }

    let detailVM = LegalDetailViewModel(document: sqlCipherDoc)
    await detailVM.loadContent()
    if case .loaded(let text) = detailVM.state {
      XCTAssertTrue(text.contains("ZETETIC LLC"), "SQLCipher license must reproduce Zetetic LLC copyright notice")
    } else {
      XCTFail("Expected SQLCipher license text to load from main bundle")
    }
  }

  func testAllLegalDocumentIDsResolveToMatchingDocuments() {
    for documentID in LegalDocumentID.allCases {
      let document = LegalDocument.document(for: documentID)
      XCTAssertEqual(document.id, documentID)
      let hasContentOrFile = document.content != nil || (document.filename != nil && document.fileExtension != nil)
      XCTAssertTrue(hasContentOrFile, "Document \(documentID.rawValue) must have inline content or a bundle file reference")
    }
  }

  @MainActor
  func testLegalListViewModelExposesAllLegalDocumentIDsWithoutDuplicates() {
    let viewModel = LegalListViewModel()
    let exposedIDs = [
      viewModel.navigationWarningDocument.id,
      viewModel.sillageLicenseDocument.id,
    ] + viewModel.thirdPartyLicenseDocuments.map(\.id)

    XCTAssertEqual(
      exposedIDs.count,
      Set(exposedIDs).count,
      "LegalListViewModel must not expose duplicate LegalDocumentIDs"
    )
    XCTAssertEqual(
      Set(exposedIDs),
      Set(LegalDocumentID.allCases),
      "LegalListViewModel must expose every LegalDocumentID case"
    )
  }

  @MainActor
  func testAllBundledLicensesAndMapStylesResolveInMainBundle() async {
    for documentID in LegalDocumentID.allCases {
      let document = LegalDocument.document(for: documentID)
      if let filename = document.filename, let ext = document.fileExtension {
        let resourceURL = Bundle.main.url(forResource: filename, withExtension: ext)
        XCTAssertNotNil(resourceURL, "Missing bundled license resource \(filename).\(ext)")

        let detailVM = LegalDetailViewModel(document: document)
        await detailVM.loadContent()
        if case .loaded(let text) = detailVM.state {
          XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } else {
          XCTFail("Expected LegalDetailViewModel to load \(filename).\(ext), got \(detailVM.state)")
        }
      }
    }

    XCTAssertNotNil(Bundle.main.url(forResource: "blank-style", withExtension: "json"))
    XCTAssertNotNil(Bundle.main.url(forResource: "geogarage", withExtension: "json"))
  }
}

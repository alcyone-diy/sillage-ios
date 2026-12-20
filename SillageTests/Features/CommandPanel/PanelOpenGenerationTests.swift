//
//  PanelOpenGenerationTests.swift
//  SillageTests
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Testing
@testable import Sillage

@MainActor
struct PanelOpenGenerationTests {
  @Test func openingFromClosedStartsANewGeneration() {
    let viewModel = PanelManagerViewModel()
    viewModel.openPanel(.command)
    #expect(viewModel.openGeneration == 1)
    viewModel.closePanel()
    viewModel.openPanel(.command)
    #expect(viewModel.openGeneration == 2)
  }

  /// A destination pushed while the panel is open (anchor icon, notification) must not rebuild the open card.
  @Test func openingWhileOpenKeepsTheGeneration() {
    let viewModel = PanelManagerViewModel()
    viewModel.openPanel(.command)
    viewModel.openAnchorAlarmPanel()
    #expect(viewModel.openGeneration == 1)
  }

  /// Resuming after a waypoint position adjustment restores the same panel, detent included.
  @Test func resumingAfterSuspensionKeepsTheGeneration() {
    let viewModel = PanelManagerViewModel()
    viewModel.openPanel(.command)
    viewModel.suspendPanel()
    viewModel.resumePanel()
    #expect(viewModel.activePanel == .command)
    #expect(viewModel.openGeneration == 1)
  }

  @Test func toggleOpeningStartsANewGeneration() {
    let viewModel = PanelManagerViewModel()
    viewModel.togglePanel(.command)
    viewModel.togglePanel(.command)
    viewModel.togglePanel(.command)
    #expect(viewModel.openGeneration == 2)
  }
}

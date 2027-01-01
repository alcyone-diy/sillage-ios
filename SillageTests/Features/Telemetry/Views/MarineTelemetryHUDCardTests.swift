//
//  MarineTelemetryHUDCardTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-08-09.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import XCTest
import SwiftUI
@testable import Sillage

@MainActor
final class MarineTelemetryHUDCardTests: XCTestCase {

  func testItemInitialization_WithDefaultParameters() {
    let item = MarineTelemetryItem(label: "SOG", value: "5.4 kn")
    XCTAssertEqual(item.id, "SOG")
    XCTAssertEqual(item.label.key, "SOG")
    XCTAssertEqual(item.value, "5.4 kn")
    XCTAssertFalse(item.isPlaceholder)
  }

  func testItemInitialization_WithCustomParameters() {
    let item = MarineTelemetryItem(id: "custom-id", label: "DISTANCE", value: "---", isPlaceholder: true)
    XCTAssertEqual(item.id, "custom-id")
    XCTAssertEqual(item.label.key, "DISTANCE")
    XCTAssertEqual(item.value, "---")
    XCTAssertTrue(item.isPlaceholder)
  }

  func testHUDCardInitialization_WithDefaultHorizontalLayout() {
    let sogItem = MarineTelemetryItem(label: "SOG", value: "10.2 kn")
    let cogItem = MarineTelemetryItem(label: "COG", value: "180°")
    let card = MarineTelemetryHUDCard(items: [sogItem, cogItem])

    XCTAssertEqual(card.layout, .horizontal)

    let host = UIHostingController(rootView: card)
    XCTAssertNotNil(host.view)
  }

  func testHUDCardInitialization_WithExplicitHorizontalLayout() {
    let sogItem = MarineTelemetryItem(label: "SOG", value: "10.2 kn")
    let cogItem = MarineTelemetryItem(label: "COG", value: "180°")
    let card = MarineTelemetryHUDCard(items: [sogItem, cogItem], layout: .horizontal)

    XCTAssertEqual(card.layout, .horizontal)

    let host = UIHostingController(rootView: card)
    XCTAssertNotNil(host.view)
  }

  func testHUDCardInitialization_WithTwoColumnGridLayout() {
    let sogItem = MarineTelemetryItem(label: "SOG", value: "10.2 kn")
    let cogItem = MarineTelemetryItem(label: "COG", value: "180°")
    let card = MarineTelemetryHUDCard(items: [sogItem, cogItem], layout: .grid(columns: 2))

    XCTAssertEqual(card.layout, .grid(columns: 2))

    let host = UIHostingController(rootView: card)
    XCTAssertNotNil(host.view)
  }

  func testHUDCardInitialization_WithSingleColumnGridLayout() {
    let item = MarineTelemetryItem(label: "SOG", value: "12.0 kn")
    let card = MarineTelemetryHUDCard(items: [item], layout: .grid(columns: 1))

    XCTAssertEqual(card.layout, .grid(columns: 1))

    let host = UIHostingController(rootView: card)
    XCTAssertNotNil(host.view)
  }

  func testHUDCardInitialization_WithZeroOrNegativeGridColumns_FailsafeEvaluation() {
    let item = MarineTelemetryItem(label: "SOG", value: "12.0 kn")
    let cardZero = MarineTelemetryHUDCard(items: [item], layout: .grid(columns: 0))
    let cardNegative = MarineTelemetryHUDCard(items: [item], layout: .grid(columns: -2))

    XCTAssertEqual(cardZero.layout, .grid(columns: 0))
    XCTAssertEqual(cardNegative.layout, .grid(columns: -2))

    let hostZero = UIHostingController(rootView: cardZero)
    let hostNegative = UIHostingController(rootView: cardNegative)
    XCTAssertNotNil(hostZero.view)
    XCTAssertNotNil(hostNegative.view)
  }

  func testHUDCardInitialization_WithEmptyItems() {
    let emptyHorizontalCard = MarineTelemetryHUDCard(items: [], layout: .horizontal)
    let emptyGridCard = MarineTelemetryHUDCard(items: [], layout: .grid(columns: 2))

    let hostHorizontal = UIHostingController(rootView: emptyHorizontalCard)
    let hostGrid = UIHostingController(rootView: emptyGridCard)
    XCTAssertNotNil(hostHorizontal.view)
    XCTAssertNotNil(hostGrid.view)
  }

  func testCellJiggleStopsCleanlyWhenSuppressedWithoutAnimationUnderFullScreenCover() async throws {
    try XCTSkipIf(
      UIAccessibility.isReduceMotionEnabled,
      "Jiggle animation is disabled when Reduce Motion is enabled"
    )
    let scene = try XCTUnwrap(
      UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene
    )
    let model = HUDCardJiggleHarnessModel()
    let window = UIWindow(windowScene: scene)
    window.frame = scene.coordinateSpace.bounds
    let host = UIHostingController(rootView: HUDCardJiggleHarnessView(model: model))
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    func captureHUDStrip() -> Data {
      let width = max(1, Int(host.view.bounds.width))
      let height = min(max(1, Int(host.view.bounds.height)), 240)
      let captureBounds = CGRect(x: 0, y: 0, width: width, height: height)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(bounds: captureBounds, format: format)
      let image = renderer.image { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: false)
      }
      return image.cgImage?.dataProvider?.data as Data? ?? Data()
    }

    func countDistinctFrames(samples: Int, intervalMs: Int) async throws -> Int {
      var unique: [Data] = []
      for _ in 0..<samples {
        let data = captureHUDStrip()
        if !data.isEmpty, !unique.contains(data) {
          unique.append(data)
        }
        try await Task.sleep(for: .milliseconds(intervalMs))
      }
      return unique.count
    }

    /// Waits until `requiredConsecutive` frames sampled `intervalMs` apart are byte-identical and
    /// returns the settled frame buffer. Avoids timing flakes under parallel simulator load while
    /// still failing deterministically if a repeating animation remains active or settles tilted.
    func waitUntilStatic(
      requiredConsecutive: Int = 6,
      intervalMs: Int = 50,
      timeoutMs: Int = 3_000
    ) async throws -> Data? {
      let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
      var previous: Data?
      var consecutive = 0
      while ContinuousClock.now < deadline {
        let current = captureHUDStrip()
        if !current.isEmpty {
          if current == previous {
            consecutive += 1
            if consecutive >= requiredConsecutive {
              return current
            }
          } else {
            previous = current
            consecutive = 1
          }
        }
        try await Task.sleep(for: .milliseconds(intervalMs))
      }
      return nil
    }

    host.view.layoutIfNeeded()
    let initialSettled = try await waitUntilStatic()
    let initialFrame = try XCTUnwrap(
      initialSettled,
      "Idle HUD cells must settle to a completely static frame"
    )

    // Step 2: Enter edit mode (cells jiggle)
    withAnimation(.spring()) {
      model.isEditing = true
    }
    try await Task.sleep(for: .milliseconds(400))
    let editingUnique = try await countDistinctFrames(samples: 8, intervalMs: 45)
    XCTAssertGreaterThan(editingUnique, 1, "HUD cells must jiggle while edit mode is active")

    // Step 3: Trigger anchor alarm -> fullScreenCover + closeEditMode(animated: false)
    model.isAlertPresented = true
    try await Task.sleep(for: .milliseconds(700))

    // Step 4: Silence alarm -> dismiss fullScreenCover
    model.isAlertPresented = false
    let afterSuppressedSettled = try await waitUntilStatic()
    let afterSuppressedFrame = try XCTUnwrap(
      afterSuppressedSettled,
      "HUD cells must stop jiggling cleanly after non-animated alarm suppression and alert dismissal"
    )
    XCTAssertEqual(
      afterSuppressedFrame,
      initialFrame,
      "HUD cells must return to 0° (matching the initial idle frame) after alarm suppression"
    )

    // Subsequent live telemetry ticks must also remain completely static
    model.sogText = "6.8"
    let afterTickSettled = try await waitUntilStatic()
    let afterTickFrame = try XCTUnwrap(
      afterTickSettled,
      "HUD cells must remain static on subsequent telemetry updates"
    )

    // Re-enter edit mode and close normally with spring animation
    withAnimation(.spring()) {
      model.isEditing = true
    }
    try await Task.sleep(for: .milliseconds(400))
    let reEditingUnique = try await countDistinctFrames(samples: 8, intervalMs: 45)
    XCTAssertGreaterThan(reEditingUnique, 1, "HUD cells must jiggle again when re-entering edit mode")

    withAnimation(.spring()) {
      model.isEditing = false
    }
    let afterAnimatedCloseSettled = try await waitUntilStatic()
    let afterAnimatedCloseFrame = try XCTUnwrap(
      afterAnimatedCloseSettled,
      "HUD cells must stop jiggling cleanly after animated Done"
    )
    XCTAssertEqual(
      afterAnimatedCloseFrame,
      afterTickFrame,
      "HUD cells must return to 0° (matching the pre-edit frame) after animated Done"
    )
  }
}

@Observable
@MainActor
private final class HUDCardJiggleHarnessModel {
  var isEditing = false
  var isAlertPresented = false
  var sogText = "5.4"
}

private struct HUDCardJiggleHarnessView: View {
  var model: HUDCardJiggleHarnessModel
  @State private var isFlashingAlert = false

  var body: some View {
    let items = [
      MarineTelemetryItem(id: "sog", label: "SOG", value: "\(model.sogText) kn"),
      MarineTelemetryItem(id: "cog", label: "COG", value: "---", isPlaceholder: true),
      MarineTelemetryItem(id: "btw", label: "BTW", value: "---", isPlaceholder: true),
      MarineTelemetryItem(id: "rng", label: "RNG", value: "---", isPlaceholder: true)
    ]
    ZStack {
      Color.white.ignoresSafeArea()
      VStack {
        MarineTelemetryHUDCard(
          items: items,
          layout: .grid(columns: 4),
          editMode: model.isEditing ? .remove : .none
        )
        .padding()
        Spacer()
      }
    }
    .onChange(of: model.isAlertPresented, initial: true) { _, suppressed in
      guard suppressed, model.isEditing else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        model.isEditing = false
      }
    }
    .fullScreenCover(
      isPresented: Binding(
        get: { model.isAlertPresented },
        set: { model.isAlertPresented = $0 }
      )
    ) {
      (isFlashingAlert ? Color.red : Color.black)
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true), value: isFlashingAlert)
        .onAppear { isFlashingAlert = true }
    }
  }
}

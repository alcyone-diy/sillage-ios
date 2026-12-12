//
//  ScreenRegionsReader.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Size of the whole screen and the areas iOS reserves on it.
struct ScreenRegions: Equatable {
  var size: CGSize
  var occlusions: [CGRect]
  var folds: [CGRect]
  var isFoldable: Bool
}

/// Reports the screen's reserved regions, and again whenever they change (fold, rotation, Live Activity).
/// Reports nothing below iOS 27.1, where no foldable iPhone runs.
struct ScreenRegionsReader: View {
  let onChange: (ScreenRegions) -> Void

  var body: some View {
    if #available(iOS 27.1, *) {
      GeometryReader { geometry in
        Color.clear
          .onChange(of: regions(in: geometry), initial: true) { _, newRegions in
            onChange(newRegions)
          }
      }
      .ignoresSafeArea()
      .allowsHitTesting(false)
    }
  }

  @available(iOS 27.1, *)
  private func regions(in geometry: GeometryProxy) -> ScreenRegions {
    // A flat unfolded screen still lists its fold, as inactive: that is how a foldable screen is told apart.
    let folds = geometry.reservedRegions(kind: .division, options: .includeInactive)
    return ScreenRegions(
      size: geometry.size,
      occlusions: geometry.reservedRegions(kind: .occlusion).map(\.frame),
      folds: folds.filter(\.isActive).map(\.frame),
      isFoldable: !folds.isEmpty
    )
  }
}

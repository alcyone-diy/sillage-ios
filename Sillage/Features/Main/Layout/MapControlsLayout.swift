//
//  MapControlsLayout.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-12.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreGraphics

/// Floating controls of the chart, in placement order: the first ones sit lowest, where the thumb rests.
/// Why: the permanent ones come first so that a route or a checklist appearing never moves them.
enum MapControl: CaseIterable {
  case command, location, compass, route, checklist
}

/// Places the floating controls on screens that need more than the two bottom corners:
/// the system side column (iPhone Duo outer screen, inner screen in landscape) and the unfolded inner screen.
struct MapControlsLayout: Equatable {
  /// What iOS reports about the screen, in full-screen coordinates (safe areas included).
  struct Screen: Equatable {
    var size: CGSize
    var leadingInset: CGFloat
    var trailingInset: CGFloat
    var bottomInset: CGFloat
    /// Areas taken by the hardware and the system (camera, status items, Dynamic Island), margins included.
    var occlusions: [CGRect]
    /// Fold bands, only while the device is partially open.
    var folds: [CGRect]
    var isFoldable: Bool
  }

  /// The system centres its camera and status items this far inside the middle of the side column
  /// (measured on both iPhone Duo screens). The buttons follow the same axis.
  private static let systemAxisShift: CGFloat = 6

  let centers: [MapControl: CGPoint]

  /// Returns `nil` when the screen has neither a side column nor a fold, or when a control would not fit anywhere:
  /// the caller then keeps its two-corner layout, so a control is never hidden or shrunk.
  ///
  /// - Parameters:
  ///   - topLimit: bottom edge of the top overlays (HUD). Only applies to controls drawn over the chart.
  ///   - bottomClearance: height taken from the bottom edge by an action card, `0` without one.
  init?(
    screen: Screen,
    controls: Set<MapControl>,
    diameter: CGFloat,
    spacing: CGFloat,
    topLimit: CGFloat,
    bottomClearance: CGFloat
  ) {
    let half = diameter / 2
    // The main column, then the one that takes what does not fit, right next to it on the chart.
    let columns: [(x: CGFloat, topLimit: CGFloat)]

    // Never shifted so far that a large button would leave the column.
    let shift = { (inset: CGFloat) in min(Self.systemAxisShift, max(inset - diameter, 0) / 2) }

    if screen.trailingInset >= diameter {
      columns = [
        (screen.size.width - screen.trailingInset / 2 - shift(screen.trailingInset), 0),
        (screen.size.width - screen.trailingInset - spacing - half, topLimit)
      ]
    } else if screen.leadingInset >= diameter {
      // In Split View the system column follows the outer edge, which can be the leading one.
      columns = [
        (screen.leadingInset / 2 + shift(screen.leadingInset), 0),
        (screen.leadingInset + spacing + half, topLimit)
      ]
    } else if screen.isFoldable {
      // Unfolded in portrait there is no column: stack on the same side anyway, so controls do not jump across.
      let x = screen.size.width - screen.trailingInset - spacing - half
      columns = [(x, topLimit), (x - diameter - spacing, topLimit)]
    } else {
      return nil
    }

    var bottom = screen.size.height - max(screen.bottomInset, spacing)
    if bottomClearance > 0 {
      bottom = min(bottom, screen.size.height - bottomClearance - spacing)
    }

    let obstacles = screen.occlusions + screen.folds
    var centers: [MapControl: CGPoint] = [:]
    var columnIndex = 0
    var edge = bottom

    for control in MapControl.allCases where controls.contains(control) {
      while true {
        guard columnIndex < columns.count else { return nil }
        let column = columns[columnIndex]
        let frame = CGRect(x: column.x - half, y: edge - diameter, width: diameter, height: diameter)

        if frame.minY < column.topLimit {
          columnIndex += 1
          edge = bottom
        } else if let obstacle = obstacles.first(where: { $0.intersects(frame) }) {
          edge = obstacle.minY
        } else {
          centers[control] = CGPoint(x: frame.midX, y: frame.midY)
          edge = frame.minY - spacing
          break
        }
      }
    }

    self.centers = centers
  }
}

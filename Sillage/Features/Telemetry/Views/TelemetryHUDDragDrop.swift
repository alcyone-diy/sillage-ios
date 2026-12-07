//
//  TelemetryHUDDragDrop.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-07.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Drag-and-drop hooks of the HUD editing, expressed on instrument ids so the card stays free of preference logic.
/// Why `onDrag` / `DropDelegate` rather than `.draggable`: validated on the lot 0 prototype (live reorder while hovering).
public struct TelemetryHUDDragDrop {
  /// A cell started to be dragged (from the HUD or from the tray).
  public let began: (String) -> Void
  /// The dragged cell hovers a HUD cell: live reorder if it is already in the HUD.
  public let hovered: (_ target: String) -> Void
  /// The dragged cell is dropped on a HUD cell: inserts it before that cell if it came from the tray.
  public let dropped: (_ target: String) -> Void

  public init(
    began: @escaping (String) -> Void,
    hovered: @escaping (String) -> Void,
    dropped: @escaping (String) -> Void
  ) {
    self.began = began
    self.hovered = hovered
    self.dropped = dropped
  }
}

/// Drop target of one HUD cell.
struct TelemetryCellDropDelegate: DropDelegate {
  let targetID: String
  let dragDrop: TelemetryHUDDragDrop

  func dropEntered(info: DropInfo) {
    dragDrop.hovered(targetID)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    dragDrop.dropped(targetID)
    return true
  }
}

/// Drop target covering a whole zone (HUD background, empty HUD, tray) with one action on drop.
struct TelemetryZoneDropDelegate: DropDelegate {
  let onTargetChange: (Bool) -> Void
  let onDrop: () -> Void

  func dropEntered(info: DropInfo) {
    onTargetChange(true)
  }

  func dropExited(info: DropInfo) {
    onTargetChange(false)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    onTargetChange(false)
    onDrop()
    return true
  }
}

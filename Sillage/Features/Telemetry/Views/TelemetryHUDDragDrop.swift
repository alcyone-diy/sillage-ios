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
import UIKit

/// Drag-and-drop hooks of the HUD editing, expressed on instrument ids so the card stays free of preference logic.
/// Points are in `TelemetryHUDDragDrop.coordinateSpace`, which the HUD sets on the area holding the card and the tray.
///
/// Why a pan gesture rather than `onDrag` / `.draggable`: the system drag only lifts after a long press
/// (about 0.5 s on iPhone, not adjustable from SwiftUI), which made reordering sluggish. Edit mode is already an
/// explicit, jiggling state, so in it a cell follows the finger as soon as it moves (Home Screen idiom).
public struct TelemetryHUDDragDrop {
  public static let coordinateSpaceName = "TelemetryHUDEditing"

  public static var coordinateSpace: NamedCoordinateSpace {
    .named(coordinateSpaceName)
  }

  /// Instrument being dragged: its cell stays in place, faded, while a copy follows the finger.
  public let draggedID: String?
  /// A cell reported its frame (HUD and tray cells), so the HUD can find what lies under the finger.
  public let frameChanged: (_ id: String, _ frame: CGRect) -> Void
  /// The finger moved while dragging `id`; `start` is where the touch went down.
  public let changed: (_ id: String, _ start: CGPoint, _ location: CGPoint) -> Void
  /// The finger lifted (`isCancelled` when the system took the touch away: nothing is dropped then).
  public let ended: (_ id: String, _ location: CGPoint, _ isCancelled: Bool) -> Void

  public init(
    draggedID: String?,
    frameChanged: @escaping (String, CGRect) -> Void,
    changed: @escaping (String, CGPoint, CGPoint) -> Void,
    ended: @escaping (String, CGPoint, Bool) -> Void
  ) {
    self.draggedID = draggedID
    self.frameChanged = frameChanged
    self.changed = changed
    self.ended = ended
  }
}

/// What lies under the finger during a drag.
enum TelemetryHUDDropTarget: Equatable {
  /// An HUD cell (reorder, or insert before it when the instrument comes from the tray).
  case cell(String)
  /// The HUD outside its cells, or the empty-HUD drop zone (append).
  case hud
  /// The tray of available instruments (remove).
  case tray
}

/// Frames of the drop targets, in `TelemetryHUDDragDrop.coordinateSpace`.
/// Why a plain class and not observed state: tray cell frames change on every scroll frame, and only the drag reads
/// them, so storing them in `@State` would re-render the whole HUD while scrolling for nothing.
@MainActor
final class TelemetryHUDDragGeometry {
  /// Kept apart from the tray: while a tray instrument hovers the HUD, it has a cell (its slot) in both.
  var hudCellFrames: [String: CGRect] = [:]
  var trayCellFrames: [String: CGRect] = [:]
  var hudFrame: CGRect?
  var trayFrame: CGRect?

  /// The tray first (it is a separate panel), then the HUD cells, then the rest of the HUD.
  /// Only `hudCellIDs` count as cells: frames left by instruments now in the tray are ignored.
  func target(at point: CGPoint, hudCellIDs: [String]) -> TelemetryHUDDropTarget? {
    if let trayFrame, trayFrame.contains(point) {
      return .tray
    }
    if let id = hudCellIDs.first(where: { hudCellFrames[$0]?.contains(point) == true }) {
      return .cell(id)
    }
    if let hudFrame, hudFrame.contains(point) {
      return .hud
    }
    return nil
  }

  /// Closest active HUD cell to `point` (by squared distance to its frame center).
  /// Used so a tap landing on a divider gap or inner margin still opens the intended instrument.
  func nearestHUDCell(to point: CGPoint, hudCellIDs: [String]) -> String? {
    var bestID: String?
    var bestDistanceSquared = CGFloat.greatestFiniteMagnitude
    for id in hudCellIDs {
      guard let frame = hudCellFrames[id] else { continue }
      let dx = point.x - frame.midX
      let dy = point.y - frame.midY
      let distanceSquared = dx * dx + dy * dy
      if distanceSquared < bestDistanceSquared {
        bestDistanceSquared = distanceSquared
        bestID = id
      }
    }
    return bestID
  }
}

/// Pan that drags a cell while editing, reported in `TelemetryHUDDragDrop.coordinateSpace`.
/// UIKit rather than a SwiftUI `DragGesture`: only a recognizer can decline to begin, which lets the tray's
/// horizontal scroll view keep sideways swipes.
struct TelemetryCellDragGesture: UIGestureRecognizerRepresentable {
  /// Disabled outside edit mode instead of conditionally detaching the gesture via `if/else`,
  /// keeping the cell's structural view identity intact across edit-mode transitions.
  let isEnabled: Bool
  /// Tray cells sit in a horizontal scroll view: they start a drag only on a mostly vertical movement.
  let requiresVerticalStart: Bool
  let onChanged: (_ start: CGPoint, _ location: CGPoint) -> Void
  let onEnded: (_ location: CGPoint, _ isCancelled: Bool) -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator()
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let recognizer = UIPanGestureRecognizer()
    recognizer.maximumNumberOfTouches = 1
    recognizer.isEnabled = isEnabled
    context.coordinator.requiresVerticalStart = requiresVerticalStart
    recognizer.delegate = context.coordinator
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
    recognizer.isEnabled = isEnabled
    context.coordinator.requiresVerticalStart = requiresVerticalStart
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let space = TelemetryHUDDragDrop.coordinateSpace
    let location = context.converter.location(in: space)
    switch recognizer.state {
    case .began, .changed:
      guard let translation = context.converter.translation(in: space) else { return }
      let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
      onChanged(start, location)
    case .ended:
      onEnded(location, false)
    case .cancelled, .failed:
      onEnded(location, true)
    default:
      break
    }
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var requiresVerticalStart = false

    /// No hold delay: the pan begins after UIKit's own small movement hysteresis, so a tap stays a tap and a
    /// drag starts at once. Accidental moves are prevented by edit mode itself, not by a timer.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard requiresVerticalStart, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
      let translation = pan.translation(in: pan.view)
      // Vertical must dominate (steeper than 45°): adding drags a tray cell up to the HUD, while a sideways swipe
      // must keep scrolling the tray. A diagonal grab at exactly 45° scrolls, the safer outcome.
      return abs(translation.y) > abs(translation.x)
    }
  }
}

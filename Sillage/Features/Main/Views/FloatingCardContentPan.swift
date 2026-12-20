//
//  FloatingCardContentPan.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import UIKit

/// Vertical one-finger pan anywhere on the floating card's content that moves the card instead of scrolling, like a
/// system sheet: down when the content under the finger is already at its top, up while the card can still grow.
/// Why UIKit: a SwiftUI gesture cannot share a touch with the `UIScrollView` behind a `List`, and only UIKit tells
/// which scroll view is under the finger and where it is scrolled. Horizontal pans never begin, so the NavigationStack
/// back swipe and row swipe actions keep working; nor does a pan on a list in edit mode, where it reorders rows.
struct FloatingCardContentPan: UIGestureRecognizerRepresentable {
  /// False at the largest detent, where an upward pan scrolls the content.
  let canGrow: Bool
  /// Finger travel in window points, positive down.
  let onChanged: (CGFloat) -> Void
  /// Finger travel and velocity (points per second) at release, positive down.
  let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void
  let onCancelled: () -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator()
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let recognizer = UIPanGestureRecognizer()
    recognizer.maximumNumberOfTouches = 1
    recognizer.delegate = context.coordinator
    context.coordinator.canGrow = canGrow
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
    context.coordinator.canGrow = canGrow
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let translation = recognizer.translation(in: nil).y
    switch recognizer.state {
    case .began, .changed:
      context.coordinator.holdScrollView()
      onChanged(translation)
    case .ended:
      onEnded(translation, recognizer.velocity(in: nil).y)
      context.coordinator.scrollView = nil
    case .cancelled, .failed:
      onCancelled()
      context.coordinator.scrollView = nil
    default:
      break
    }
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var canGrow = true
    /// Vertical scroll view under the finger for the current pan, held still while the card moves.
    weak var scrollView: UIScrollView?
    /// Offset the scroll view is held at: where it was when the pan began (its top for a downward pan).
    /// Why not always its top: growing the card from medium must not jump a list the user had scrolled.
    private var heldOffsetY: CGFloat = 0

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
      let velocity = pan.velocity(in: view)
      guard abs(velocity.y) > abs(velocity.x) else { return false }
      let scrollView = Self.verticalScrollView(at: pan.location(in: view), in: view)
      if let collectionView = scrollView as? UICollectionView, collectionView.isEditing { return false }
      let shouldBegin = velocity.y > 0 ? (scrollView.map(Self.isAtTop) ?? true) : canGrow
      guard shouldBegin else { return false }
      self.scrollView = scrollView
      if let scrollView {
        heldOffsetY = max(scrollView.contentOffset.y, -scrollView.adjustedContentInset.top)
        // Cancels the scroll that started with the same touch, as a sheet does when it takes over.
        scrollView.panGestureRecognizer.isEnabled = false
        scrollView.panGestureRecognizer.isEnabled = true
      }
      return true
    }

    /// Only alongside a scroll view's own pan, so the card can take over a scroll that started with the same touch.
    /// Any other recognizer (row reordering, a slider, a SwiftUI drag) keeps the touch to itself.
    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      guard let scrollView = otherGestureRecognizer.view as? UIScrollView else { return false }
      return otherGestureRecognizer === scrollView.panGestureRecognizer
    }

    func holdScrollView() {
      guard let scrollView, scrollView.contentOffset.y != heldOffsetY else { return }
      scrollView.contentOffset.y = heldOffsetY
    }

    private static func isAtTop(_ scrollView: UIScrollView) -> Bool {
      scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1
    }

    /// Innermost scroll view under `point` that scrolls vertically (horizontal pickers and carousels are skipped).
    private static func verticalScrollView(at point: CGPoint, in view: UIView) -> UIScrollView? {
      var candidate = view.hitTest(point, with: nil)
      while let current = candidate {
        if let scrollView = current as? UIScrollView, scrollsVertically(scrollView) {
          return scrollView
        }
        if current === view { return nil }
        candidate = current.superview
      }
      return nil
    }

    private static func scrollsVertically(_ scrollView: UIScrollView) -> Bool {
      let visibleHeight = scrollView.bounds.height - scrollView.adjustedContentInset.top
        - scrollView.adjustedContentInset.bottom
      return scrollView.alwaysBounceVertical || scrollView.contentSize.height > visibleHeight + 1
    }
  }
}

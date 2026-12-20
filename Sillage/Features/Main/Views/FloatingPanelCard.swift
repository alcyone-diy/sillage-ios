//
//  FloatingPanelCard.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

/// Maps-style floating card hosting the Command Panel on iPad and the iPhone Duo inner screen: it floats over the
/// chart with margins, rests at a medium or large height like the iPhone sheet, and a vertical swipe moves it from its
/// grab strip or from anywhere on its content (when that content is scrolled to its top). Swiping down past medium, or
/// a quick downward flick, closes the panel from any screen.
/// Why a custom card: no public API gives a non-modal, swipe-to-collapse sheet in regular width (`.sheet` turns into a
/// centered modal form, `.inspector` has no dismiss gesture).
struct FloatingPanelCard<Content: View>: View {
  @Binding var detent: FloatingCardDetent
  let availableHeight: CGFloat
  let onClose: () -> Void
  @ViewBuilder let content: Content

  @Environment(\.marineTheme) private var marineTheme

  /// Live finger travel on the grab strip. `GestureState` resets itself on end or cancel; the reset is animated so a
  /// release that lands on the same detent glides back instead of jumping.
  @GestureState(resetTransaction: Transaction(animation: MarineTheme.Metrics.floatingCardSettleAnimation))
  private var stripDrag: CGFloat = 0
  /// Live finger travel of the content pan (UIKit), `nil` when no content pan is active.
  @State private var contentDrag: CGFloat?
  /// Travel frozen at the release that closes the panel. Why: the drag state resets to 0 as the card leaves, which
  /// would pull it back to its detent before the exit transition; frozen, it slides out from where it was dropped.
  @State private var closingDrag: CGFloat?

  private var stripHeight: CGFloat {
    MarineTheme.Spacing.grabHandleEdgeGap * 2 + MarineTheme.Spacing.grabHandleHeight
  }

  var body: some View {
    let layout = FloatingCardLayout(availableHeight: availableHeight)
    let drag = closingDrag ?? contentDrag ?? stripDrag
    let geometry = layout.geometry(from: detent, translation: drag)
    let shape = RoundedRectangle(cornerRadius: MarineTheme.Metrics.floatingCardCornerRadius, style: .continuous)

    VStack(spacing: 0) {
      Color.clear.frame(height: stripHeight)
      content
        // On the content only: on the grab strip it would run alongside the strip's own drag and release twice.
        .gesture(
          FloatingCardContentPan(
            canGrow: detent != .large,
            onChanged: { contentDrag = $0 },
            onEnded: { translation, velocity in
              release(layout: layout, translation: translation, velocity: velocity)
            },
            onCancelled: {
              withAnimation(MarineTheme.Metrics.floatingCardSettleAnimation) { contentDrag = nil }
            }
          )
        )
    }
    // Laid out at the resting height (or taller while growing) and clipped to the live height: dragging down then
    // never relays out the panel's lists on every frame.
    .frame(height: max(geometry.height, layout.height(for: detent)), alignment: .top)
    .frame(height: geometry.height, alignment: .top)
    .clipShape(shape)
    // Shadow cast by the shape alone, behind the clipped content: on the whole hierarchy it would render the panel
    // offscreen on every frame of a drag. Filled with the panel's own opaque background, not a material: the grab
    // strip shows this fill while the content paints `panelBackground`, so a translucent material made a visible seam
    // (and let the chart tint the strip).
    .background {
      shape
        .fill(marineTheme.colors.panelBackground)
        .shadow(radius: MarineTheme.Metrics.shadowRadius)
    }
    // After the clip: the grab zone reaches above the card, over the chart, to meet the touch target size.
    .overlay(alignment: .top) { grabStrip(layout: layout) }
    .offset(y: geometry.offset)
    .animation(MarineTheme.Metrics.floatingCardSettleAnimation, value: detent)
  }

  private func grabStrip(layout: FloatingCardLayout) -> some View {
    let hitHeight = max(marineTheme.minTouchTarget, MarineTheme.Spacing.grabHandleMinHitHeight)
    return Capsule()
      .fill(Color.secondary.opacity(MarineTheme.Metrics.grabHandleOpacity))
      .frame(width: MarineTheme.Spacing.grabHandleWidth, height: MarineTheme.Spacing.grabHandleHeight)
      .frame(maxWidth: .infinity)
      .frame(height: stripHeight)
      .contentShape(TopExtendedRectangle(extraHeight: max(hitHeight - stripHeight, 0)))
      .onTapGesture { cycleDetent() }
      // Global space: the strip moves with the card, a local translation would feed back on itself.
      .gesture(
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
          .updating($stripDrag) { value, state, _ in
            state = value.translation.height
          }
          .onEnded { value in
            release(layout: layout, translation: value.translation.height, velocity: value.velocity.height)
          }
      )
      .accessibilityElement()
      .accessibilityLabel("Resize panel")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { cycleDetent() }
  }

  private func release(layout: FloatingCardLayout, translation: CGFloat, velocity: CGFloat) {
    if let settled = layout.settle(from: detent, translation: translation, velocity: velocity) {
      // Animated from the live height: the card glides to the detent instead of jumping.
      withAnimation(MarineTheme.Metrics.floatingCardSettleAnimation) {
        detent = settled
        contentDrag = nil
      }
    } else {
      closingDrag = translation
      contentDrag = nil
      onClose()
    }
  }

  /// Tap on the grab strip: switches between medium and large.
  private func cycleDetent() {
    detent = detent == .medium ? .large : .medium
  }
}

/// Hit shape of a grab strip: its own frame plus `extraHeight` above it.
private struct TopExtendedRectangle: Shape {
  let extraHeight: CGFloat

  func path(in rect: CGRect) -> Path {
    Path(CGRect(x: rect.minX, y: rect.minY - extraHeight, width: rect.width, height: rect.height + extraHeight))
  }
}

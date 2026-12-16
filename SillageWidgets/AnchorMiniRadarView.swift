//
//  AnchorMiniRadarView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SillageLiveActivityShared
import SwiftUI
import WidgetKit

/// Vector ENU mini-radar rendered via `Canvas` for Lock Screen, StandBy, Expanded Dynamic Island,
/// and Apple Watch Smart Stack.
///
/// Plots the safety swing circle (`1.0 × R`), central anchor crosshair, recent swing trail,
/// GPS uncertainty halo, and current vessel marker with radial clamping (`1.5 × R`) plus an
/// outward directional arrowhead during severe dragging so the vessel never leaves the frame.
struct AnchorMiniRadarView: View {
  let state: AnchorLiveActivityAttributes.ContentState
  let palette: AnchorLiveActivityPalette
  let isSimplified: Bool

  private static let maxRadiusRatio = AnchorLiveActivityAttributes.defaultRadarClampRatio

  var body: some View {
    Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
      drawRadar(in: &context, size: size)
    }
    .aspectRatio(1, contentMode: .fit)
    .widgetAccentable()
    .accessibilityHidden(true)
  }

  private func drawRadar(in context: inout GraphicsContext, size: CGSize) {
    let side = min(size.width, size.height)
    guard side > 4 else { return }

    let center = CGPoint(x: size.width / 2, y: size.height / 2)
    // Reserve perimeter clearance so a clamped vessel dot or outward chevron at 1.5·R never clips.
    let edgeInset = max(4.5, side * 0.085)
    let outerRadius = max(1, (side / 2) - edgeInset)
    let scale = outerRadius / CGFloat(Self.maxRadiusRatio)
    let swingRadius = scale

    let outerCircleRect = CGRect(
      x: center.x - outerRadius,
      y: center.y - outerRadius,
      width: outerRadius * 2,
      height: outerRadius * 2
    )
    let outerCirclePath = Path(ellipseIn: outerCircleRect)

    let swingCircleRect = CGRect(
      x: center.x - swingRadius,
      y: center.y - swingRadius,
      width: swingRadius * 2,
      height: swingRadius * 2
    )
    let swingCirclePath = Path(ellipseIn: swingCircleRect)

    // 1. Background well, outer 1.5·R reference ring, and North tick (full mode only).
    if !isSimplified {
      if palette.radarWellFill != .clear {
        context.fill(outerCirclePath, with: .color(palette.radarWellFill))
      }
      context.stroke(
        outerCirclePath,
        with: .color(palette.radarOuterRingStroke),
        style: StrokeStyle(lineWidth: 0.9, dash: [2.5, 3.0])
      )
      drawNorthTick(in: &context, center: center, outerRadius: outerRadius)
    }

    // 2. Safety swing circle (1.0·R).
    // Draw a solid circle only when the alarm is actively watching; use a dashed outline while
    // dropped/pending so an unarmed reference radius is visually distinct from an armed fence.
    let isArmedFence = state.watchStatus.isArmedOrDragging
    if isArmedFence, !isSimplified, palette.radarSwingCircleFill != .clear {
      context.fill(swingCirclePath, with: .color(palette.radarSwingCircleFill))
    }
    if isArmedFence {
      context.stroke(
        swingCirclePath,
        with: .color(palette.radarSwingCircleStroke),
        lineWidth: isSimplified ? 1.5 : 1.75
      )
    } else {
      context.stroke(
        swingCirclePath,
        with: .color(palette.radarSwingCircleStroke),
        style: StrokeStyle(
          lineWidth: isSimplified ? 1.35 : 1.5,
          lineCap: .round,
          dash: isSimplified ? [3.0, 2.5] : [4.0, 3.0]
        )
      )
    }

    let clampedVessel = state.vesselPoint?.clamped(maxRadiusRatio: Self.maxRadiusRatio)

    // 3. Sub-sampled swing trail (full mode only) showing recent boat arc around the anchor.
    if !isSimplified {
      drawSwingTrail(
        in: &context,
        center: center,
        scale: scale,
        clampedVessel: clampedVessel
      )
    }

    // 4. Central anchor crosshair (+) once an anchor coordinate is locked.
    if state.watchStatus != .droppedPendingPosition {
      drawAnchorCross(in: &context, center: center, side: side)
    }

    // 5. GPS horizontal accuracy halo & vessel marker (never plot at origin if fix is missing).
    guard let clampedVessel else { return }
    let vesselPosition = canvasPoint(for: clampedVessel.point, center: center, scale: scale)

    if !isSimplified,
       !clampedVessel.isClamped,
       let accuracyRatio = state.accuracyRadiusRatio,
       accuracyRatio > 0 {
      // Bound halo radius before CoreGraphics ellipse construction so severely degraded GPS
      // accuracy (e.g. > 1 km) never generates extreme off-canvas geometry.
      let haloRadius = min(CGFloat(accuracyRatio) * scale, outerRadius * 3)
      if haloRadius >= 2.5 {
        drawAccuracyHalo(
          in: &context,
          vesselPosition: vesselPosition,
          haloRadius: haloRadius,
          clipPath: outerCirclePath
        )
      }
    }

    if clampedVessel.isClamped, let direction = clampedVessel.unitDirection {
      drawClampedDirectionalIndicator(
        in: &context,
        center: center,
        swingRadius: swingRadius,
        edgePosition: vesselPosition,
        direction: direction,
        side: side
      )
    } else {
      drawVesselDot(in: &context, position: vesselPosition, side: side)
    }
  }

  private func canvasPoint(
    for point: AnchorLiveActivityAttributes.ContentState.RadarPoint,
    center: CGPoint,
    scale: CGFloat
  ) -> CGPoint {
    // ENU convention: +East maps to +X, +North maps to -Y (screen up).
    CGPoint(
      x: center.x + CGFloat(point.eastRatio) * scale,
      y: center.y - CGFloat(point.northRatio) * scale
    )
  }

  private func drawNorthTick(
    in context: inout GraphicsContext,
    center: CGPoint,
    outerRadius: CGFloat
  ) {
    var tick = Path()
    tick.move(to: CGPoint(x: center.x, y: center.y - outerRadius - 2.0))
    tick.addLine(to: CGPoint(x: center.x, y: center.y - outerRadius + 2.5))
    context.stroke(
      tick,
      with: .color(palette.radarAnchorCross.opacity(0.65)),
      style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
    )
  }

  private func drawAnchorCross(
    in context: inout GraphicsContext,
    center: CGPoint,
    side: CGFloat
  ) {
    let arm = max(2.5, side * 0.055)
    var cross = Path()
    cross.move(to: CGPoint(x: center.x - arm, y: center.y))
    cross.addLine(to: CGPoint(x: center.x + arm, y: center.y))
    cross.move(to: CGPoint(x: center.x, y: center.y - arm))
    cross.addLine(to: CGPoint(x: center.x, y: center.y + arm))
    context.stroke(
      cross,
      with: .color(palette.radarAnchorCross),
      style: StrokeStyle(lineWidth: isSimplified ? 1.25 : 1.5, lineCap: .round)
    )
  }

  private func drawSwingTrail(
    in context: inout GraphicsContext,
    center: CGPoint,
    scale: CGFloat,
    clampedVessel: AnchorLiveActivityAttributes.ContentState.RadarPoint.ClampedPosition?
  ) {
    var points: [CGPoint] = state.swingTrail.compactMap { rawPoint in
      guard let clamped = rawPoint.clamped(maxRadiusRatio: Self.maxRadiusRatio) else {
        return nil
      }
      return canvasPoint(for: clamped.point, center: center, scale: scale)
    }

    if let clampedVessel {
      let currentPoint = canvasPoint(for: clampedVessel.point, center: center, scale: scale)
      if let last = points.last {
        let delta = hypot(currentPoint.x - last.x, currentPoint.y - last.y)
        if delta > 0.5 {
          points.append(currentPoint)
        }
      }
    }

    guard points.count >= 2 else { return }
    let segmentCount = points.count - 1
    for index in 0..<segmentCount {
      let progress = Double(index + 1) / Double(segmentCount)
      let segmentOpacity = 0.22 + (0.68 * progress)
      var segment = Path()
      segment.move(to: points[index])
      segment.addLine(to: points[index + 1])
      context.stroke(
        segment,
        with: .color(palette.radarSwingTrail.opacity(segmentOpacity)),
        style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
      )
    }
  }

  private func drawAccuracyHalo(
    in context: inout GraphicsContext,
    vesselPosition: CGPoint,
    haloRadius: CGFloat,
    clipPath: Path
  ) {
    let haloRect = CGRect(
      x: vesselPosition.x - haloRadius,
      y: vesselPosition.y - haloRadius,
      width: haloRadius * 2,
      height: haloRadius * 2
    )
    let haloPath = Path(ellipseIn: haloRect)
    // Clip to the radar well so degraded GPS accuracy (e.g. > 100 m) never bleeds past the frame.
    context.drawLayer { layer in
      layer.clip(to: clipPath)
      if palette.radarAccuracyHaloFill != .clear {
        layer.fill(haloPath, with: .color(palette.radarAccuracyHaloFill))
      }
      layer.stroke(haloPath, with: .color(palette.radarAccuracyHaloStroke), lineWidth: 1.0)
    }
  }

  private func drawVesselDot(
    in context: inout GraphicsContext,
    position: CGPoint,
    side: CGFloat
  ) {
    let dotRadius = max(3.0, side * (isSimplified ? 0.08 : 0.068))
    let dotRect = CGRect(
      x: position.x - dotRadius,
      y: position.y - dotRadius,
      width: dotRadius * 2,
      height: dotRadius * 2
    )
    let dotPath = Path(ellipseIn: dotRect)
    context.fill(dotPath, with: .color(palette.radarVesselFill))
    context.stroke(
      dotPath,
      with: .color(palette.radarVesselStroke),
      lineWidth: isSimplified ? 1.25 : 1.5
    )
  }

  private func drawClampedDirectionalIndicator(
    in context: inout GraphicsContext,
    center: CGPoint,
    swingRadius: CGFloat,
    edgePosition: CGPoint,
    direction: AnchorLiveActivityAttributes.ContentState.RadarPoint,
    side: CGFloat
  ) {
    let dx = CGFloat(direction.eastRatio)
    let dy = CGFloat(-direction.northRatio)
    let px = -dy
    let py = dx

    let arrowLength = max(6.5, side * 0.14)
    let arrowHalfWidth = max(3.5, side * 0.08)

    // Outward arrowhead tip slightly past the 1.5·R perimeter while staying inside `edgeInset`.
    let tip = CGPoint(
      x: edgePosition.x + dx * (arrowLength * 0.35),
      y: edgePosition.y + dy * (arrowLength * 0.35)
    )
    let baseCenter = CGPoint(
      x: tip.x - dx * arrowLength,
      y: tip.y - dy * arrowLength
    )
    let leftWing = CGPoint(
      x: baseCenter.x + px * arrowHalfWidth,
      y: baseCenter.y + py * arrowHalfWidth
    )
    let rightWing = CGPoint(
      x: baseCenter.x - px * arrowHalfWidth,
      y: baseCenter.y - py * arrowHalfWidth
    )

    // Radial tether connecting the safety circle edge to the clamped indicator along the drag bearing.
    let circleEdge = CGPoint(
      x: center.x + dx * swingRadius,
      y: center.y + dy * swingRadius
    )
    var tether = Path()
    tether.move(to: circleEdge)
    tether.addLine(to: baseCenter)
    context.stroke(
      tether,
      with: .color(palette.radarClampIndicator.opacity(0.65)),
      style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
    )

    var arrow = Path()
    arrow.move(to: tip)
    arrow.addLine(to: leftWing)
    arrow.addLine(to: rightWing)
    arrow.closeSubpath()

    context.fill(arrow, with: .color(palette.radarClampIndicator))
    context.stroke(
      arrow,
      with: .color(palette.primaryText.opacity(0.9)),
      style: StrokeStyle(lineWidth: 0.9, lineJoin: .round)
    )
  }
}

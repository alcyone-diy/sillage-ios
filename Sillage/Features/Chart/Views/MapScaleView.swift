//
//  MapScaleView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-02.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct MapScaleView: View {
  /// Read `ChartViewModel` directly here rather than passing `mapScale`/`zoomLevel` from `ContentView`
  /// so 10 Hz pan/zoom updates never invalidate the root view hierarchy.
  @Environment(ChartViewModel.self) private var chartViewModel

  struct ScaleData: Equatable {
    let width: CGFloat
    let measurement: Measurement<UnitLength>
  }

  @State private var scaleData: ScaleData? = nil
  @State private var showOverlay: Bool = false
  @State private var hideTask: Task<Void, Never>? = nil
  @State private var anchorZoom: Double? = nil

  private nonisolated static let maxScaleWidth: CGFloat = 150.0
  private nonisolated static let contentHorizontalPadding: CGFloat = 10
  private nonisolated static let outerPadding: CGFloat = 16
  /// Leading offset applied by `MainView` around this view.
  nonisolated static let leadingOffset: CGFloat = 8

  /// Widest horizontal footprint of the scale (leading offset, paddings, longest bar), so layouts can keep room for it
  /// without measuring it: its width changes at 10 Hz while zooming.
  nonisolated static var maxFootprintWidth: CGFloat {
    leadingOffset + 2 * outerPadding + 2 * contentHorizontalPadding + maxScaleWidth
  }

  var body: some View {
    Group {
      if let scaleData = scaleData, showOverlay {
        VStack(alignment: .leading, spacing: 4) {
          Text(scaleData.measurement.formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1)))
          ))
            .marineFont(.instrumentData)
            .foregroundColor(.white)
          
          // Segmented Scale Bar
          SegmentedScaleBar(width: scaleData.width)
            .animation(.linear(duration: 0.05), value: scaleData.width)
        }
        .padding(.horizontal, Self.contentHorizontalPadding)
        .padding(.vertical, 7)
        .background(
          RoundedRectangle(cornerRadius: 8)
            .fill(Material.ultraThinMaterial)
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
            )
        )
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, Self.outerPadding)
        .padding(.bottom, Self.outerPadding)
        .transition(.opacity)
      }
    }
    .allowsHitTesting(false)
    .animation(.easeInOut(duration: 0.3), value: showOverlay)
    // Short-circuit `mapScale` tracking while hidden so steady-zoom panning never recalculates `scaleData`
    // or invalidates this view.
    .onChange(of: showOverlay ? chartViewModel.mapScale : nil) { _, newValue in
      guard showOverlay, let newMeasurement = newValue else { return }
      updateScale(mpp: newMeasurement.converted(to: .meters).value)
    }
    .onChange(of: chartViewModel.zoomLevel) { _, newZoom in
      if anchorZoom == nil {
        anchorZoom = newZoom
      }
      
      let oldZoom = anchorZoom ?? newZoom
      let zoomDelta = abs(newZoom - oldZoom)
      
      if zoomDelta > 0.05 || showOverlay {
        if !showOverlay {
          // Compute scale immediately on reveal so the very first visible frame displays the current scale.
          if let mpp = chartViewModel.mapScale?.converted(to: .meters).value {
            updateScale(mpp: mpp)
          }
          showOverlay = true
        }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
          do {
            try await Task.sleep(for: .seconds(1.5))
            
            anchorZoom = nil
            
            withAnimation(.easeInOut(duration: 0.3)) {
              showOverlay = false
            }
          } catch is CancellationError {
            // Task cancelled
          } catch {
            // Ignore other errors
          }
        }
      }
    }
    .onAppear {
      anchorZoom = chartViewModel.zoomLevel
      if showOverlay, let mpp = chartViewModel.mapScale?.converted(to: .meters).value {
        updateScale(mpp: mpp)
      }
    }
    .onDisappear {
      hideTask?.cancel()
    }
  }
  
  private func calculateNiceValue(for maxValue: Double) -> Double {
    let logVal = floor(log10(maxValue))
    let pow10 = pow(10, logVal)
    let fraction = maxValue / pow10
    
    if fraction >= 5 {
      return 5 * pow10
    } else if fraction >= 2 {
      return 2 * pow10
    } else {
      return 1 * pow10
    }
  }

  private func updateScale(mpp: Double) {
    guard mpp > 0 else { return }
    
    let maxDistanceMeters = Measurement(value: Self.maxScaleWidth * mpp, unit: UnitLength.meters)
    guard maxDistanceMeters.value > 0 else { return }
    
    let niceMeasurement: Measurement<UnitLength>
    
    if maxDistanceMeters < MarineFormatters.shortDistanceThreshold {
      let isMetric = Locale.current.measurementSystem == .metric
      let targetUnit: UnitLength = isMetric ? .meters : .feet
      let maxDistInTargetUnit = maxDistanceMeters.converted(to: targetUnit).value
      let niceVal = calculateNiceValue(for: maxDistInTargetUnit)
      niceMeasurement = Measurement(value: niceVal, unit: targetUnit)
    } else {
      let maxNM = maxDistanceMeters.converted(to: .nauticalMiles).value
      let niceVal = calculateNiceValue(for: maxNM)
      niceMeasurement = Measurement(value: niceVal, unit: UnitLength.nauticalMiles)
    }
    
    let width = CGFloat(niceMeasurement.converted(to: .meters).value / mpp)
    let nextScaleData = ScaleData(width: width, measurement: niceMeasurement)
    if self.scaleData != nextScaleData {
      self.scaleData = nextScaleData
    }
  }
}

struct SegmentedScaleBar: View {
  let width: CGFloat
  private let segments: Int = 4 // Division en quarts (moitié, quart)
  private let barHeight: CGFloat = 3.0

  var body: some View {
    // Barre segmentée (alternance Noir / Blanc)
    HStack(spacing: 0) {
      ForEach(0..<segments, id: \.self) { index in
        if index % 2 == 0 {
          Color.black
        } else {
          Color.white
        }
      }
    }
    .frame(width: width, height: barHeight)
    .overlay(
      Rectangle()
        .strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5)
    )
  }
}

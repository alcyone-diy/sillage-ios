//
//  BarometricHistoryChartYAxisTests.swift
//  Alcyone SillageTests
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Testing
@testable import Sillage

@MainActor
struct BarometricHistoryChartYAxisTests {

  @Test func formatsPressureAsIntegerWithoutDecimalsOrGrouping() {
    #expect(BarometricHistoryChartView.formatYAxisPressure(1016.0) == "1016")
    #expect(BarometricHistoryChartView.formatYAxisPressure(1017.0) == "1017")
    #expect(BarometricHistoryChartView.formatYAxisPressure(998.0) == "998")
    #expect(!BarometricHistoryChartView.formatYAxisPressure(1016.0).contains("."))
  }

  @Test func narrowSubIntegerDomainExpandsToConsecutiveIntegers() {
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1016.2...1016.6)

    #expect(scale.domain == 1016.0...1017.0)
    #expect(scale.ticks == [1016.0, 1017.0])
    #expect(scale.ticks.map(BarometricHistoryChartView.formatYAxisPressure) == ["1016", "1017"])
  }

  @Test func zeroSpanIntegerDomainExpandsToNextInteger() {
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1016.0...1016.0)

    #expect(scale.domain == 1016.0...1017.0)
    #expect(scale.ticks == [1016.0, 1017.0])
  }

  @Test func narrowDomainStraddlingSingleIntegerExpandsToSurroundingIntegers() {
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1015.8...1016.2)

    #expect(scale.domain == 1015.0...1017.0)
    #expect(scale.ticks == [1015.0, 1016.0, 1017.0])
  }

  @Test func exactOneHPaDomainKeepsBottomAndTopIntegers() {
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1016.0...1017.0)

    #expect(scale.domain == 1016.0...1017.0)
    #expect(scale.ticks == [1016.0, 1017.0])
  }

  @Test func standardFiveHPaDomainProducesExactIntegerTicks() {
    let aligned = BarometricHistoryChartView.resolvedYAxisScale(for: 1010.0...1015.0, maxTickCount: 6)
    #expect(aligned.domain == 1010.0...1015.0)
    #expect(aligned.ticks == [1010.0, 1011.0, 1012.0, 1013.0, 1014.0, 1015.0])

    let fractional = BarometricHistoryChartView.resolvedYAxisScale(for: 1009.5...1014.5, maxTickCount: 6)
    #expect(fractional.domain == 1009.5...1014.5)
    #expect(fractional.ticks == [1010.0, 1011.0, 1012.0, 1013.0, 1014.0])
  }

  @Test func accessibilityDensityUsesWiderIntegerStride() {
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1010.0...1015.0, maxTickCount: 4)

    #expect(scale.domain == 1010.0...1015.0)
    #expect(scale.ticks == [1010.0, 1012.0, 1014.0])
  }

  @Test func largeStormDomainsUseNiceIntegerStrides() {
    let moderate = BarometricHistoryChartView.resolvedYAxisScale(for: 994.0...1006.0, maxTickCount: 6)
    #expect(moderate.ticks == [995.0, 1000.0, 1005.0])

    let storm = BarometricHistoryChartView.resolvedYAxisScale(for: 994.0...1031.0, maxTickCount: 6)
    #expect(storm.ticks == [1000.0, 1010.0, 1020.0, 1030.0])
  }

  @Test func handlesStrideJumpGapWithoutDroppingBelowTwoTicks() {
    // [1006, 1014] has 5 multiples of 2 (> 4) and only 1 multiple of 5 (< 2).
    let scale = BarometricHistoryChartView.resolvedYAxisScale(for: 1006.0...1014.0, maxTickCount: 4)

    #expect(scale.ticks.count >= 2)
    #expect(scale.ticks.count <= 4)
    #expect(scale.ticks.allSatisfy { $0.rounded() == $0 })
    #expect(scale.ticks == [1008.0, 1011.0, 1014.0])
  }

  @Test func invariantsHoldAcrossVarietyOfDomains() {
    let domains: [ClosedRange<Double>] = [
      1016.0...1016.0,
      1016.1...1016.2,
      1016.0...1016.9,
      1015.9...1016.1,
      1016.0...1017.0,
      1010.75...1015.75,
      1006.0...1014.0,
      980.3...1025.7,
      950.0...1050.0
    ]

    for maxTicks in [2, 4, 6] {
      for raw in domains {
        let scale = BarometricHistoryChartView.resolvedYAxisScale(for: raw, maxTickCount: maxTicks)

        #expect(scale.domain.lowerBound <= raw.lowerBound)
        #expect(scale.domain.upperBound >= raw.upperBound)
        #expect(scale.ticks.count >= 2)
        #expect(scale.ticks.count <= maxTicks)

        // Every tick must be an exact integer inside the domain, strictly increasing, with unique labels.
        var previous: Double?
        for tick in scale.ticks {
          #expect(tick.rounded() == tick)
          #expect(scale.domain.contains(tick))
          if let previous {
            #expect(tick > previous)
          }
          previous = tick
        }

        let formatted = scale.ticks.map(BarometricHistoryChartView.formatYAxisPressure)
        #expect(Set(formatted).count == formatted.count)
      }
    }
  }

  @Test func nonRepresentableAndHugeDomainsDoNotTrap() {
    let infiniteScale = BarometricHistoryChartView.resolvedYAxisScale(
      for: 1000.0...Double.infinity
    )
    #expect(infiniteScale.ticks.count >= 2)

    let hugeScale = BarometricHistoryChartView.resolvedYAxisScale(
      for: 0.0...Double.greatestFiniteMagnitude
    )
    #expect(hugeScale.ticks.count >= 2)

    let wideFiniteScale = BarometricHistoryChartView.resolvedYAxisScale(
      for: 0.0...1_000_000_000.0,
      maxTickCount: 6
    )
    #expect(wideFiniteScale.ticks.count >= 2)
    #expect(wideFiniteScale.ticks.count <= 6)
    #expect(wideFiniteScale.ticks.allSatisfy { $0.rounded() == $0 })
  }
}

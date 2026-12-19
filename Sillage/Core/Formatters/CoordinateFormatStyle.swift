//
//  CoordinateFormatStyle.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

public struct CoordinateFormatStyle: FormatStyle {
  public typealias FormatInput = CLLocationCoordinate2D
  public typealias FormatOutput = String

  public let format: CoordinateFormat

  public init(format: CoordinateFormat = .ddm) {
    self.format = format
  }

  public func format(_ value: CLLocationCoordinate2D) -> String {
    guard CLLocationCoordinate2DIsValid(value) else {
      return "\(placeholder(for: .latitude)) / \(placeholder(for: .longitude))"
    }
    return "\(formatLatitude(value.latitude)) / \(formatLongitude(value.longitude))"
  }

  /// Formats a single latitude value in the active `format` (or returns a placeholder if invalid).
  public func formatLatitude(_ latitude: CLLocationDegrees) -> String {
    formatAxis(latitude, axis: .latitude)
  }

  /// Formats a single longitude value in the active `format` (or returns a placeholder if invalid).
  public func formatLongitude(_ longitude: CLLocationDegrees) -> String {
    formatAxis(longitude, axis: .longitude)
  }

  private func formatAxis(_ degrees: CLLocationDegrees, axis: CoordinateAxis) -> String {
    let degreePattern = "%0\(axis.degreeDigitWidth)d"
    switch format {
    case .ddm:
      guard let components = DDMAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return placeholder(for: axis)
      }
      let formattedDegrees = String(format: degreePattern, components.degrees)
      return "\(formattedDegrees)° \(components.formattedMinutes)' \(components.hemisphere.localizedSymbol)"

    case .dms:
      guard let components = DMSAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return placeholder(for: axis)
      }
      let formattedDegrees = String(format: degreePattern, components.degrees)
      return "\(formattedDegrees)° \(components.formattedMinutes)' \(components.formattedSeconds)\" \(components.hemisphere.localizedSymbol)"

    case .dd:
      guard let components = DDAxisComponents(decimalDegrees: degrees, axis: axis) else {
        return placeholder(for: axis)
      }
      return "\(components.formattedDegrees)° \(components.hemisphere.localizedSymbol)"
    }
  }

  private func placeholder(for axis: CoordinateAxis) -> String {
    let degreeDashes = String(repeating: "-", count: axis.degreeDigitWidth)
    switch format {
    case .ddm:
      return "\(degreeDashes)° --.---'"
    case .dms:
      return "\(degreeDashes)° --' --.-\""
    case .dd:
      return "\(degreeDashes).-----°"
    }
  }
}

public extension FormatStyle where Self == CoordinateFormatStyle {
  static var marineCoordinate: CoordinateFormatStyle { .init() }

  static func marineCoordinate(_ format: CoordinateFormat) -> CoordinateFormatStyle {
    .init(format: format)
  }
}

public extension CLLocationCoordinate2D {
  func formatted(_ style: CoordinateFormatStyle = .init()) -> String {
    return style.format(self)
  }
}

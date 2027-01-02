//
//  AnchorAlertPayloadBuilder.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Builds localized notification content and `AnchorAlarmAlertPayload` values for anchor alarm triggers.
/// Uses `marineAnchorDistanceFormatted()` on `Measurement<UnitLength>` so unit representation
/// (meters vs feet) follows the user's locale settings.
enum AnchorAlertPayloadBuilder {
  static func notificationContent(for reason: AnchorAlarmReason) -> (title: String, body: String) {
    switch reason {
    case .distanceExceeded(let distance, let radius):
      let distStr = distance.marineAnchorDistanceFormatted()
      let radStr = radius.marineAnchorDistanceFormatted()
      return (
        title: String(localized: "⚓️ DRAGGING ANCHOR!"),
        body: String(localized: "Vessel position is \(distStr) from anchor point (radius limit: \(radStr)).")
      )
    case .poorAccuracy(let accuracy, let requiredAccuracy):
      let accStr = accuracy.marineAnchorDistanceFormatted()
      let reqStr = requiredAccuracy.marineAnchorDistanceFormatted()
      return (
        title: String(localized: "⚠️ Anchor Alarm: GPS Degraded"),
        body: String(localized: "GPS accuracy degraded to \(accStr) (required: \(reqStr)).")
      )
    case .gpsSignalLost:
      return (
        title: String(localized: "⚠️ Anchor Alarm: GPS Lost"),
        body: String(localized: "GPS position signal lost during active anchor watch.")
      )
    case .debugSimulation:
      return (
        title: String(localized: "⚓️ DRAGGING ANCHOR! (Debug)"),
        body: String(localized: "Debug simulation anchor alarm triggered.")
      )
    }
  }

  static func makePayload(
    for reason: AnchorAlarmReason,
    isResumed: Bool
  ) -> AnchorAlarmAlertPayload {
    let content = notificationContent(for: reason)
    return AnchorAlarmAlertPayload(
      reason: reason,
      notificationTitle: content.title,
      notificationBody: content.body,
      isResumed: isResumed
    )
  }
}

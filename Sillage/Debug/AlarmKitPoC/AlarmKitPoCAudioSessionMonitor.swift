//
//  AlarmKitPoCAudioSessionMonitor.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

#if DEBUG
import AVFoundation
import Foundation

/// Seam isolating `AVAudioSession` diagnostic notifications from `AlarmKitPoCViewModel`.
protocol AlarmKitPoCAudioSessionMonitoring: Sendable {
  func diagnosticEvents() -> AsyncStream<String>
}

/// Observes `AVAudioSession` interruptions and audio route changes for Section 2.1 Item 2
/// audio co-execution diagnostics, cleaning up notification tokens automatically on stream termination.
nonisolated struct AlarmKitPoCAudioSessionMonitor: AlarmKitPoCAudioSessionMonitoring {
  private struct ObserverTokenBox: @unchecked Sendable {
    let tokens: [any NSObjectProtocol]
  }

  func diagnosticEvents() -> AsyncStream<String> {
    AsyncStream<String> { continuation in
      let center = NotificationCenter.default

      let interruptionToken = center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil,
        queue: nil
      ) { notification in
        let userInfo = notification.userInfo
        let typeRaw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let optionsRaw = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
        let reasonRaw = userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
        let session = AVAudioSession.sharedInstance()
        let otherAudio = session.isOtherAudioPlaying
        let silenceHint = session.secondaryAudioShouldBeSilencedHint

        let typeLabel: String
        if let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) {
          typeLabel = (type == .began) ? "began" : "ended"
        } else {
          typeLabel = "unknown(\(typeRaw.map(String.init) ?? "nil"))"
        }
        let shouldResume = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) }
        let reasonLabel = reasonRaw.map(Self.interruptionReasonLabel) ?? "nil"
        continuation.yield(
          "AVAudioSession interruption: type=\(typeLabel), shouldResume=\(shouldResume.map(String.init) ?? "nil"), reason=\(reasonLabel), otherAudio=\(otherAudio), silenceHint=\(silenceHint)"
        )
      }

      let routeToken = center.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: nil
      ) { notification in
        let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
          .map { "\($0.portType.rawValue):\($0.portName)" }
          .joined(separator: ",")
        continuation.yield(
          "AVAudioSession routeChange: reasonRaw=\(reasonRaw.map(String.init) ?? "nil"), outputs=[\(outputs)]"
        )
      }

      let box = ObserverTokenBox(tokens: [interruptionToken, routeToken])
      continuation.onTermination = { _ in
        for token in box.tokens {
          NotificationCenter.default.removeObserver(token)
        }
      }
    }
  }

  static func interruptionReasonLabel(_ rawValue: UInt) -> String {
    guard let reason = AVAudioSession.InterruptionReason(rawValue: rawValue) else {
      return "unknown(\(rawValue))"
    }
    switch reason {
    case .default: return "default"
    case .appWasSuspended: return "appWasSuspended"
    case .builtInMicMuted: return "builtInMicMuted"
    case .routeDisconnected: return "routeDisconnected"
    @unknown default: return "unknown(\(rawValue))"
    }
  }
}
#endif

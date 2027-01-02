//
//  AnchorAlertView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-04.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct AnchorAlertView: View {
  @Environment(AnchorViewModel.self) private var anchorViewModel
  @Environment(\.marineTheme) private var marineTheme
  @Environment(\.locale) private var locale

  @State private var isFlashing = false

  var body: some View {
    ZStack {
      // Flashing Background
      (isFlashing ? Color(UIColor.systemRed) : Color.black)
        .ignoresSafeArea()
        .animation(
          Animation.easeInOut(duration: 0.5).repeatForever(autoreverses: true),
          value: isFlashing
        )
        .onAppear {
          isFlashing = true
        }

      VStack(spacing: 0) {
        GeometryReader { geo in
          ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 24) {
              Spacer(minLength: 8)

              // Critical Alert Header
              VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .font(.system(size: 64, weight: .heavy))
                  .foregroundColor(.white)

                Text(anchorViewModel.fullScreenAlertTitle)
                  .font(.system(size: 32, weight: .black, design: .default))
                  .foregroundColor(.white)
                  .lineLimit(1)
                  .minimumScaleFactor(0.5)
                  .padding(.horizontal, 16)
                  .multilineTextAlignment(.center)

                if let reasonDesc = anchorViewModel.alarmReasonDescription(locale: locale) {
                  Text(reasonDesc)
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.4))
                    .cornerRadius(12)
                    .multilineTextAlignment(.center)
                }

                if anchorViewModel.isSignalUncertain, anchorViewModel.alarmReason?.kind != .gpsLost {
                  HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                      .foregroundColor(marineTheme.colors.warning)
                    Text("No GPS fix — GPS-loss alarm imminent")
                      .marineFont(.subheadline)
                      .bold()
                      .foregroundColor(.white)
                      .multilineTextAlignment(.center)
                  }
                  .padding(.horizontal, 16)
                  .padding(.vertical, 8)
                  .background(Color.black.opacity(0.65))
                  .cornerRadius(12)
                  .overlay(
                    RoundedRectangle(cornerRadius: 12)
                      .stroke(marineTheme.colors.warning, lineWidth: 1.5)
                  )
                  .padding(.horizontal, 24)
                } else if let degradedDesc = anchorViewModel.dragDegradedGpsDescription(locale: locale) {
                  HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                      .foregroundColor(marineTheme.colors.warning)
                    Text(degradedDesc)
                      .marineFont(.subheadline)
                      .bold()
                      .monospacedDigit()
                      .foregroundColor(.white)
                      .multilineTextAlignment(.center)
                  }
                  .padding(.horizontal, 16)
                  .padding(.vertical, 8)
                  .background(Color.black.opacity(0.65))
                  .cornerRadius(12)
                  .overlay(
                    RoundedRectangle(cornerRadius: 12)
                      .stroke(marineTheme.colors.warning, lineWidth: 1.5)
                  )
                  .padding(.horizontal, 24)
                }

                if !anchorViewModel.isSignalUncertain,
                   let progress = anchorViewModel.autoResolveProgress,
                   let countdownText = anchorViewModel.autoResolveDescription {
                  VStack(spacing: 8) {
                    HStack(spacing: 8) {
                      Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.white)
                      Text(countdownText)
                        .marineFont(.subheadline)
                        .bold()
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                    }

                    ProgressView(
                      value: Double(progress.currentFixes),
                      total: Double(progress.requiredFixes)
                    )
                    .tint(marineTheme.colors.primary)
                  }
                  .padding(.horizontal, 16)
                  .padding(.vertical, 10)
                  .background(Color.black.opacity(0.65))
                  .cornerRadius(12)
                  .overlay(
                    RoundedRectangle(cornerRadius: 12)
                      .stroke(Color.white.opacity(0.85), lineWidth: 1.5)
                  )
                  .padding(.horizontal, 24)
                }
              }

              // Telemetry Data
              VStack(spacing: 24) {
                HStack(spacing: 0) {
                  Spacer()

                  // Speed (SOG)
                  VStack(spacing: 8) {
                    Text("SOG")
                      .marineFont(.instrumentLabel)
                      .foregroundColor(.white.opacity(0.8))

                    if let sog = anchorViewModel.sog {
                      Text(sog.marineFormatted)
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundColor(.white)
                    } else {
                      Text(verbatim: "---")
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .foregroundColor(.white)
                    }
                  }

                  Spacer()

                  // Distance
                  VStack(spacing: 8) {
                    Text("DISTANCE")
                      .marineFont(.instrumentLabel)
                      .foregroundColor(.white.opacity(0.8))

                    if let dist = anchorViewModel.currentDistance {
                      Text(dist.marineAnchorDistanceFormatted(locale: locale))
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundColor(.white)
                    } else {
                      Text(verbatim: "---")
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .foregroundColor(.white)
                    }
                  }

                  Spacer()

                  // Limit
                  VStack(spacing: 8) {
                    Text("LIMIT")
                      .marineFont(.instrumentLabel)
                      .foregroundColor(.white.opacity(0.8))

                    Text(anchorViewModel.configuredRadius.marineAnchorDistanceFormatted(locale: locale))
                      .font(.system(size: 32, weight: .bold, design: .monospaced))
                      .lineLimit(1)
                      .minimumScaleFactor(0.6)
                      .foregroundColor(.white)
                  }

                  Spacer()
                }
              }
              .padding(.vertical, 24)
              .padding(.horizontal, 16)
              .background(Color.black.opacity(0.5))
              .cornerRadius(20)

              Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, minHeight: geo.size.height)
          }
          .scrollBounceBehavior(.basedOnSize)
        }

        // Action Buttons pinned outside ScrollView so SILENCE ALERT and DISARM ANCHOR
        // remain immediately reachable without scrolling under large text or multiple banners.
        VStack(spacing: 16) {
          Button(action: {
            anchorViewModel.silenceAlert()
          }) {
            Text(anchorViewModel.isAlertSilenced ? "ALERT SILENCED" : "SILENCE ALERT")
              .font(.system(size: 28, weight: .bold))
              .foregroundColor(anchorViewModel.isAlertSilenced ? .gray : .white)
              .frame(maxWidth: .infinity)
              .frame(height: max(80, marineTheme.minTouchTarget))
              .background(anchorViewModel.isAlertSilenced ? Color.black.opacity(0.5) : Color(UIColor.systemRed))
              .cornerRadius(16)
              .overlay(
                RoundedRectangle(cornerRadius: 16)
                  .stroke(Color.white.opacity(0.5), lineWidth: 2)
              )
          }
          .disabled(anchorViewModel.isAlertSilenced)

          Button(action: {
            anchorViewModel.disarmAlarm()
          }) {
            Text("DISARM ANCHOR")
              .font(.system(size: 24, weight: .bold))
              .foregroundColor(Color(UIColor.systemRed))
              .frame(maxWidth: .infinity)
              .frame(height: max(60, marineTheme.minTouchTarget))
              .background(Color.black.opacity(0.7))
              .cornerRadius(16)
              .overlay(
                RoundedRectangle(cornerRadius: 16)
                  .stroke(Color(UIColor.systemRed).opacity(0.8), lineWidth: 2)
              )
          }
        }
        .padding(.horizontal, 40)
        .padding(.top, 12)
        .padding(.bottom, 40)
      }
    }
    // Always resolve dark-surface tokens (e.g. bright amber warning) over the black/red alert backdrop,
    // even when the device is in daytime Light Mode (`MarineTheme.dayColors.warning`).
    .environment(\.colorScheme, .dark)
    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
  }
}

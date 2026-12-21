//
//  PointInformationDestinationView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-13.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import CoreLocation

/// Detail screen pushed inside the map callout sheet displaying GPS coordinates,
/// magnetic declination, and solar ephemeris for an open-water target coordinate.
struct PointInformationDestinationView: View {
  @Environment(\.marineTheme) private var marineTheme
  let calloutViewModel: MapCalloutViewModel

  var body: some View {
    ScrollView {
      VStack(spacing: MarineTheme.Spacing.medium) {
        if let targetCoord = calloutViewModel.targetCoordinate {
          PointInfoGPSSection(coordinate: targetCoord)
          PointInfoMagneticDeclinationSection(
            declination: calloutViewModel.magneticDeclination,
            footerText: calloutViewModel.magneticDeclinationFooterText,
            isLoading: calloutViewModel.isPointInfoLoading
          )
          PointInfoEphemerisSection(
            ephemeris: calloutViewModel.sunEphemeris,
            isLoading: calloutViewModel.isPointInfoLoading
          )
        }
      }
      .padding(.horizontal, MarineTheme.Spacing.medium)
      .padding(.top, MarineTheme.Spacing.small)
      .padding(.bottom, MarineTheme.Spacing.medium)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(marineTheme.colors.panelBackground)
    .navigationTitle("Point Information")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        MarineCloseButton {
          calloutViewModel.dismiss()
        }
      }
    }
  }
}

// MARK: - Point Information Subviews

private struct PointInfoGPSSection: View {
  @Environment(\.marineTheme) private var marineTheme
  let coordinate: CLLocationCoordinate2D

  @State private var isCopied: Bool = false
  @State private var copyActionCount: Int = 0

  var body: some View {
    let validCoordinate = CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    let formattedText = coordinate.formatted(.marineCoordinate)

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("GPS POSITION")
        .marineSectionHeader()
        .padding(.leading, MarineTheme.Spacing.small)

      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        Text(verbatim: formattedText)
          .monospacedDigit()
          .marineFont(.body)
          .foregroundColor(marineTheme.colors.textPrimary)
          .lineLimit(2)
          .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
          .transaction { $0.animation = nil }

        Spacer(minLength: MarineTheme.Spacing.small)

        if let validCoordinate {
          Menu {
            MarineCoordinateCopyMenuItems(coordinate: validCoordinate, onCopy: copyCoordinateToClipboard)
          } label: {
            Image(marineIcon: isCopied ? .save : .copy)
              .marineFont(.body)
              .bold(isCopied)
              .foregroundColor(isCopied ? marineTheme.colors.primary : marineTheme.colors.textSecondary)
              .contentTransition(.symbolEffect(.replace))
              .frame(minWidth: marineTheme.minTouchTarget, minHeight: marineTheme.minTouchTarget)
              .background(
                marineTheme.colors.panelBackground,
                in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
              )
              .contentShape(Rectangle())
          } primaryAction: {
            copyCoordinateToClipboard(formattedText)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isCopied ? Text("Coordinates copied") : Text("Copy coordinates"))
        }
      }
      .padding(MarineTheme.Spacing.small)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        marineTheme.colors.surfaceBackground,
        in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
      )
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contextMenu {
      if let validCoordinate {
        MarineCoordinateCopyMenuItems(coordinate: validCoordinate, onCopy: copyCoordinateToClipboard)
      }
    }
    .sensoryFeedback(.impact(weight: .medium), trigger: copyActionCount)
    .task(id: copyActionCount) {
      guard copyActionCount > 0 else { return }
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.2)) {
        isCopied = false
      }
    }
  }

  private func copyCoordinateToClipboard(_ text: String) {
    UIPasteboard.general.string = text
    withAnimation(.easeInOut(duration: 0.2)) {
      isCopied = true
    }
    copyActionCount &+= 1
  }
}

private struct PointInfoMagneticDeclinationSection: View {
  @Environment(\.marineTheme) private var marineTheme
  let declination: Measurement<UnitAngle>?
  let footerText: String?
  let isLoading: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("MAGNETIC DECLINATION")
        .marineSectionHeader()
        .padding(.leading, MarineTheme.Spacing.small)

      HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
        Text("Variation")
          .marineFont(.body)
          .foregroundColor(marineTheme.colors.textSecondary)

        Spacer(minLength: MarineTheme.Spacing.small)

        if let declination {
          Text(verbatim: declination.marineDeclinationFormatted)
            .monospacedDigit()
            .marineFont(.body)
            .foregroundColor(marineTheme.colors.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
            .transaction { $0.animation = nil }
        } else if isLoading {
          Text(verbatim: "1.5° W")
            .monospacedDigit()
            .marineFont(.body)
            .redacted(reason: .placeholder)
        } else {
          Text(verbatim: "---")
            .monospacedDigit()
            .marineFont(.body)
            .foregroundColor(marineTheme.colors.textSecondary)
        }
      }
      .padding(.horizontal, MarineTheme.Spacing.small)
      .padding(.vertical, MarineTheme.Spacing.medium)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        marineTheme.colors.surfaceBackground,
        in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
      )

      if let footerText {
        Text(verbatim: footerText)
          .marineFont(.footnote)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .padding(.horizontal, MarineTheme.Spacing.small)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct PointInfoEphemerisSection: View {
  @Environment(\.marineTheme) private var marineTheme
  let ephemeris: SunEphemeris?
  let isLoading: Bool

  var body: some View {
    let referenceDate = ephemeris?.referenceDate ?? Date()
    let displayTimeZone = ephemeris?.timeZone ?? .current
    let headerFormat = Date.FormatStyle(timeZone: displayTimeZone).weekday(.abbreviated).day().month(.abbreviated)
    let dateString = referenceDate.formatted(headerFormat).uppercased()
    let displayRows = SunEphemerisDisplayRow.rows(for: ephemeris)
    let footerText = SunEphemerisDisplayRow.footerText(for: ephemeris)

    VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
      Text("SOLAR EPHEMERIS - \(dateString)")
        .marineSectionHeader()
        .padding(.leading, MarineTheme.Spacing.small)

      // Always render all 4 ephemeris rows (using "---" when unavailable) to keep layout and scanning predictable.
      VStack(spacing: 0) {
        ForEach(Array(displayRows.enumerated()), id: \.element.id) { index, row in
          if index > 0 {
            Divider()
              .padding(.leading, separatorLeadingInset)
          }

          ephemerisRow(row)
        }
      }
      .background(
        marineTheme.colors.surfaceBackground,
        in: RoundedRectangle(cornerRadius: MarineTheme.Metrics.cornerRadius, style: .continuous)
      )

      if let footerText {
        Text(verbatim: footerText)
          .marineFont(.footnote)
          .foregroundStyle(marineTheme.colors.textSecondary)
          .padding(.horizontal, MarineTheme.Spacing.small)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var separatorLeadingInset: CGFloat {
    MarineTheme.Spacing.small * 2 + MarineTheme.Spacing.large
  }

  @ViewBuilder
  private func ephemerisRow(_ row: SunEphemerisDisplayRow) -> some View {
    HStack(alignment: .center, spacing: MarineTheme.Spacing.small) {
      Image(systemName: row.icon)
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textSecondary)
        .frame(width: MarineTheme.Spacing.large)

      Text(row.title)
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)

      Spacer(minLength: MarineTheme.Spacing.small)

      ephemerisValueView(row.value)
    }
    .padding(.horizontal, MarineTheme.Spacing.small)
    .padding(.vertical, MarineTheme.Spacing.medium)
  }

  @ViewBuilder
  private func ephemerisValueView(_ value: SunEphemerisRowValue) -> some View {
    switch value {
    case let .time(date, referenceDate, timeZone):
      Text(verbatim: date.marineEphemerisTimeFormatted(relativeTo: referenceDate, timeZone: timeZone))
        .monospacedDigit()
        .marineFont(.body)
        .foregroundColor(marineTheme.colors.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(MarineTheme.Metrics.compactTextScaleFactor)
        .transaction { $0.animation = nil }
    case .unavailable:
      Text(verbatim: "---")
        .marineFont(.body)
        .foregroundStyle(marineTheme.colors.textSecondary)
        .transaction { $0.animation = nil }
    case .missing:
      if isLoading {
        let tzAbbr = TimeZone.current.abbreviation() ?? "UTC"
        Text(verbatim: "06:00 \(tzAbbr)")
          .monospacedDigit()
          .marineFont(.body)
          .redacted(reason: .placeholder)
      } else {
        Text(verbatim: "---")
          .monospacedDigit()
          .marineFont(.body)
          .foregroundColor(marineTheme.colors.textSecondary)
      }
    }
  }
}

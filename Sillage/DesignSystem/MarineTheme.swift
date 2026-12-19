//
//  MarineTheme.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import UIKit

struct MarineTheme: Equatable, Hashable, Sendable {
  enum Palette: Hashable, Sendable {
    case day
  }

  let palette: Palette
  let minTouchTarget: CGFloat
  let isGloveMode: Bool
  let colors: Colors

  struct Colors: Sendable {
    let primary: Color
    let inactive: Color
    let warning: Color
    let cancelAction: Color
    let background: Color
    let overlay: Color
    let shadow: Color
    
    let surfaceBackground: Color
    let activeToggle: Color
    let textOnActive: Color
    let onPrimary: Color
    let textPrimary: Color
    let textSecondary: Color
    let panelBackground: Color
    let sheetBackground: Color
    let secondarySurface: Color
    let destructive: Color
    let destructiveBackground: Color
    let disabledBackground: Color
    let border: Color

    // Marine Navigation Vectors
    let vectorCOG: Color
    let vectorHDG: Color
    let vectorTick: Color
    
    // Anchor & Safety
    let anchorArmed: Color
    let anchorDragging: Color
    let anchorDropped: Color

    // Cartographic Tracks & Symbol Halos
    // Dedicated tokens prevent Night/Red palettes from inheriting bright blue or pure white glare.
    let trackActive: Color
    let trackSaved: Color
    let routeActive: Color
    let chartSymbolHalo: Color

    // Computed properties for derived colors and aliases
    var accent: Color { primary }
    var error: Color { destructive }
    var caution: Color { cancelAction }
    var primaryFaded: Color { primary.opacity(0.4) }
    var secondaryActionBackground: Color { primary.opacity(0.15) }
    var planningLine: Color { primary.opacity(0.5) }

    /// Tint of an action that exists but is unavailable right now. A disabled swipe button barely changes
    /// appearance on its own, so the colour itself has to carry the state.
    func unavailable(_ color: Color) -> Color { color.opacity(0.3) }
  }
  
  static let dayColors = Colors(
    primary: .blue,
    inactive: .gray,
    warning: .yellow,
    cancelAction: .orange,
    background: .black,
    overlay: Color.black.opacity(0.3),
    shadow: Color.black.opacity(0.1),
    surfaceBackground: Color(uiColor: .secondarySystemGroupedBackground),
    activeToggle: .cyan,
    textOnActive: .white,
    onPrimary: .white,
    textPrimary: .primary,
    textSecondary: .secondary,
    panelBackground: Color(uiColor: .systemGroupedBackground),
    // Elevated modal sheet background: white in Light Mode, #1C1C1E in Dark Mode (unlike surfaceBackground which resolves to grouped-cell #2C2C2E).
    sheetBackground: Color(uiColor: .systemBackground),
    secondarySurface: Color(uiColor: .secondarySystemGroupedBackground),
    destructive: Color(uiColor: .systemRed),
    destructiveBackground: Color(uiColor: .systemRed).opacity(0.15),
    disabledBackground: Color.gray.opacity(0.15),
    border: Color(uiColor: .separator),
    vectorCOG: Color(red: 1.0, green: 0.0, blue: 1.0), // Magenta
    vectorHDG: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark ? .systemYellow : .darkGray
    }), // Amber for dark mode, dark gray for light mode
    vectorTick: .black,
    anchorArmed: Color(red: 0.17, green: 0.24, blue: 0.31), // Navy / Slate #2C3E50
    anchorDragging: Color(red: 0.90, green: 0.11, blue: 0.14), // Alert Red #E61C24
    anchorDropped: Color(red: 0.82, green: 0.0, blue: 0.45), // Magenta #D10074
    trackActive: Color(uiColor: .systemRed),
    trackSaved: Color(uiColor: .systemBlue),
    routeActive: Color(uiColor: .systemPurple),
    chartSymbolHalo: .white
  )

  struct Metrics {
    let touchTarget: CGFloat
    /// Touch hit-test radius around interactive map handles (measure pins, offline selection corners).
    /// Standard 36pt radius = 72pt diameter; Glove Mode 48pt radius = 96pt diameter.
    let mapHandleHitRadius: CGFloat
    
    /// The visual size of the interaction handles, dynamically adjusted for Glove Mode visibility.
    let handleSize: CGFloat
    /// Visual size for contextual callout header icon badges, dynamically scaled for Glove Mode.
    let calloutHeaderBadgeSize: CGFloat
    
    static let cornerRadius: CGFloat = 12.0
    /// Width of a system navigation bar button, used to balance a centered title against it.
    static let systemBarButtonWidth: CGFloat = 44.0
    static let borderWidth: CGFloat = 1.0
    static let heroIconSize: CGFloat = 56.0
    static let largeHeroIconSize: CGFloat = 80.0
    /// Comfortable reading and primary-CTA width for centered modal prompt sheets on iPad / wide displays.
    static let modalContentMaxWidth: CGFloat = 440.0
    static let paginationDotSize: CGFloat = 6.0

    /// Drawer detents, as a share of the screen: landscape trailing drawer width, iPad portrait drawer height.
    static let landscapeDrawerNarrowFraction: CGFloat = 1.0 / 3.0
    static let landscapeDrawerWideFraction: CGFloat = 1.0 / 2.0
    /// Narrowest trailing drawer: below this, Command Panel row labels wrap letter by letter.
    static let landscapeDrawerMinWidth: CGFloat = 320.0
    /// Chart width kept visible next to the trailing drawer; narrower windows show the panel from the bottom instead.
    /// Why the HUD width: the HUD sits in that column and only absorbs a few points below it (its middle gap);
    /// a narrower column made the HUD overflow, which widened the overlay and pushed the drawer partly out of the window.
    static let panelMinimumChartWidth: CGFloat = Spacing.hudFullWidth
    static let portraitDrawerMediumFraction: CGFloat = 0.40
    static let portraitDrawerLargeFraction: CGFloat = 0.85
    /// A released drawer closes when its projected size falls below this share of its smallest detent.
    static let drawerCloseThreshold: CGFloat = 0.7
    /// Grab handle capsule opacities (portrait handle / landscape side handle, the latter being the more visible one).
    static let drawerHandleOpacity: Double = 0.5
    static let drawerSideHandleOpacity: Double = 0.8
    /// Spring used when a drawer settles on a detent after a drag (also the reset animation of the drag state).
    static let drawerSettleAnimation: Animation = .spring(response: 0.35, dampingFraction: 0.85)
    static let shadowRadius: CGFloat = 4.0
    static let shadowOffset: CGFloat = 2.0

    // MARK: - Button & Interaction Animation Metrics
    static let pressedOpacity: Double = 0.6
    static let pressedScale: CGFloat = 0.98
    static let animationDuration: Double = 0.1

    // MARK: - Map Target Callout Overlay Metrics
    /// Standard size for map target crosshair aiming view
    static let crosshairSize: CGFloat = MarineCrosshairView.defaultSize
    /// Standard width for map target callout overlay menu cards
    static let calloutCardWidth: CGFloat = 270.0
    /// Vertical clearance from top toolbar to invert callout card placement
    static let topToolbarClearance: CGFloat = 160.0
    /// Vertical offset from target screen point to callout card center
    static let calloutVerticalOffset: CGFloat = 110.0
    /// Standard divider height in floating top telemetry HUD cards
    static let hudDividerHeight: CGFloat = 28.0
    /// Minimum touch target of the telemetry HUD. Independent of `isGloveMode`: the HUD is exempt from Glove Mode (AGENTS.md).
    static let hudTouchTarget: CGFloat = 44.0

    /// Subdued background tint opacity for contextual icon badges
    static let badgeBackgroundOpacity: Double = 0.15
    /// Standard indicator dot size for active measure pin selection
    static let indicatorDotSize: CGFloat = 8.0
    /// Minimum text scale factor for compact telemetry cells
    static let compactTextScaleFactor: CGFloat = 0.8
    /// Floor for HUD figures: a 4-digit distance must shrink to fit a ~65 pt cell rather than be cut.
    static let hudFigureMinScaleFactor: CGFloat = 0.5
    /// Minimum text scale factor for action row labels
    static let actionTextScaleFactor: CGFloat = 0.85
    /// Large cockpit-repeater font size for the temporary telemetry spotlight overlay
    static let spotlightValueFontSize: CGFloat = 88.0
    /// Minimum text scale factor for spotlight figures so long strings ("1.2k NM") never truncate
    static let spotlightFigureMinScaleFactor: CGFloat = 0.45
    /// Maximum width of the floating spotlight card on wide displays (landscape / iPad)
    static let spotlightCardMaxWidth: CGFloat = 460.0
    /// Height of the auto-dismiss countdown progress bar on the spotlight card
    static let spotlightProgressHeight: CGFloat = 3.0
  }

  var metrics: Metrics {
    Metrics(
      touchTarget: minTouchTarget,
      mapHandleHitRadius: isGloveMode ? 48.0 : 36.0,
      handleSize: isGloveMode ? 36.0 : 24.0,
      calloutHeaderBadgeSize: isGloveMode ? 44.0 : 36.0
    )
  }

  struct Spacing: Sendable {
    nonisolated static let tiny: CGFloat = 4
    nonisolated static let small: CGFloat = 8
    nonisolated static let actionRowHorizontal: CGFloat = 14.0
    nonisolated static let medium: CGFloat = 16
    nonisolated static let large: CGFloat = 24
    nonisolated static let extraLarge: CGFloat = 32

    /// Grab handle of the iPad portrait drawer (visible capsule, and the narrow strip that receives the gesture).
    nonisolated static let drawerHandleWidth: CGFloat = 36
    nonisolated static let drawerHandleHeight: CGFloat = 5
    /// Gap between the drawer's top edge and the portrait handle.
    nonisolated static let drawerHandleEdgeGap: CGFloat = 8
    /// How far the portrait handle's grab strip reaches into the drawer (edge gap + capsule); the rest lies over the map.
    nonisolated static let drawerHandleOverlap: CGFloat = drawerHandleEdgeGap + drawerHandleHeight
    nonisolated static let drawerHandleMinHitHeight: CGFloat = 66
    /// Grab handle on the leading edge of the landscape drawer (visible capsule, and the strip that receives the gesture).
    nonisolated static let drawerSideHandleThickness: CGFloat = 5
    nonisolated static let drawerSideHandleLength: CGFloat = 56
    nonisolated static let drawerSideHandleMinHitWidth: CGFloat = 66
    /// Gap between the drawer's edge and the side handle, so the handle never touches the border.
    nonisolated static let drawerSideHandleEdgeGap: CGFloat = 6
    /// How far the side handle's hit strip reaches into the drawer (edge gap + capsule); the rest lies over the map.
    nonisolated static let drawerSideHandleOverlap: CGFloat = drawerSideHandleEdgeGap + drawerSideHandleThickness
    /// Leading inset of the landscape drawer's content, keeping it clear of the side handle.
    nonisolated static let drawerSideHandleContentInset: CGFloat = 12

    /// Standard top offset for floating top telemetry HUD cards below the safe area
    nonisolated static let hudCardTopPadding: CGFloat = 10.0

    /// Fallback vertical space reserved at the top of the screen for the telemetry HUD overlay, used until the real HUD height is measured.
    /// Camera framings (navigation target, offline region selection) add it to their top inset so the framed content stays clear of the HUD.
    nonisolated static let hudTopClearance: CGFloat = 90.0

    /// Top inset for camera framings. Uses the measured bottom edge of the HUD (screen coordinates) when known,
    /// because the HUD is 1 or 2 rows high; otherwise falls back to `hudTopClearance`.
    nonisolated static func hudFramingTopInset(hudBottomEdge: CGFloat?) -> CGFloat {
      if let hudBottomEdge, hudBottomEdge > 0 {
        return hudBottomEdge + hudCardTopPadding
      }
      return hudTopClearance + hudCardTopPadding
    }

    /// Width of the 4-column HUD at its target cell width: 4 cells of 88 pt + 3 gaps of 8 pt.
    /// Why: a 28 pt value needs 88 pt per cell; an iPhone SE (375 pt) has no room left for margins,
    /// so the HUD goes edge to edge there and the screen's extra width becomes margins on larger iPhones.
    nonisolated static let hudFullWidth: CGFloat = 376.0

    /// Cell width the 4-column HUD aims for (28 pt values).
    nonisolated static let hudCellWidth: CGFloat = 88.0

    /// Gaps between the HUD columns (`columns - 1` values, each applied after its column).
    /// Every gap is `small` (8 pt), except below `hudFullWidth` (iPhone SE, 375 pt): the missing points all come out of
    /// the middle gap (8, 7, 8), not out of the cells. Why: cells and the two outer gaps stay on whole pixels,
    /// and a 1 pt difference in the middle goes unnoticed.
    nonisolated static func hudColumnGaps(containerWidth: CGFloat, columns: Int) -> [CGFloat] {
      guard columns > 1 else { return [] }
      var gaps = Array(repeating: small, count: columns - 1)
      guard containerWidth > 0, columns == 4 else { return gaps }
      let deficit = max(hudFullWidth - containerWidth, 0)
      gaps[1] = max(small - deficit, 0)
      return gaps
    }

    /// Largest width shared out as margins (screen 440 pt = 376 + 64).
    nonisolated static let hudMaxMarginReserve: CGFloat = 64.0

    /// Splits the screen width beyond `hudFullWidth` equally between the outer margin (HUD to screen edge)
    /// and the inner padding (card edge to cells). Both are 0 on a 375 pt screen.
    /// Values are per side: each one is applied left and right, so each gets a quarter of the spare width.
    /// Why: with a half each, the margins took twice the spare width and the cells shrank as the screen grew
    /// (about 81 pt on a 402 pt iPhone, 72 pt at 440 pt) instead of keeping `hudCellWidth`.
    nonisolated static func hudHorizontalMargins(containerWidth: CGFloat) -> (outer: CGFloat, inner: CGFloat) {
      let reserve = min(max(containerWidth - hudFullWidth, 0), hudMaxMarginReserve)
      return (outer: reserve / 4, inner: reserve / 4)
    }

    /// Side of the native MapLibre compass (fixed by the SDK). The SwiftUI overlay reserves this space above the locate button.
    nonisolated static let compassSize: CGFloat = 40.0

    /// Gap between the native compass and the locate button it sits on top of.
    /// Same as the spacing between the stacked checklist / command panel buttons on the right, for a symmetric look.
    nonisolated static let compassButtonGap: CGFloat = extraLarge

    /// Standard margin for full-screen overlay action cards
    nonisolated static let overlayCardBottom: CGFloat = 40.0

    /// Default bottom safe area clearance for floating action buttons (FAB)
    nonisolated static let fabBottomDefault: CGFloat = 32.0
  }

  struct ChartMetrics: Sendable {
    nonisolated static let vesselCursorBaseSize = CGSize(width: 24, height: 36)
    nonisolated static let headingLineWidth: Double = 2.5
    nonisolated static let planningLineWidth: Double = 1.0
    nonisolated static let gpsAccuracyFillOpacity: Double = 0.15
    nonisolated static let gpsAccuracyStrokeOpacity: Double = 0.4
    nonisolated static let gpsAccuracyLineWidth: Double = 1.0
    nonisolated static let offlineMaskFillOpacity: Double = 0.55
    nonisolated static let offlineRegionsBorderLineWidth: Double = 1.5
    nonisolated static let offlineRegionsBorderOpacity: Double = 0.85

    /// Standard edge insets for framing vessel and active navigation targets (GoTo waypoint) cleanly within viewport panels.
    nonisolated static let navigationTargetFramingPadding = navigationTargetFramingPadding(hudBottomEdge: nil)

    /// Same insets, with the top following the measured bottom edge of the HUD when known.
    nonisolated static func navigationTargetFramingPadding(hudBottomEdge: CGFloat?) -> UIEdgeInsets {
      UIEdgeInsets(
        top: MarineTheme.Spacing.hudFramingTopInset(hudBottomEdge: hudBottomEdge),
        left: MarineTheme.Spacing.extraLarge * 3,
        bottom: MarineTheme.Spacing.overlayCardBottom + MarineTheme.Spacing.extraLarge * 2,
        right: MarineTheme.Spacing.extraLarge * 3
      )
    }
  }

  struct Icons: Sendable {
    nonisolated static let checklistCategoryDefaults: [String] = [
      "checklist",
      "exclamationmark.shield.fill",
      "steeringwheel",
      "wrench.and.screwdriver.fill",
      "snowflake",
      "sailboat.fill",
      "ferry.fill",
      "safari.fill",
      "location.north.line.fill",
      "wind",
      "drop.fill",
      "bolt.fill",
      "antenna.radiowaves.left.and.right",
      "cross.case.fill",
      "flame.fill",
      "lifepreserver.fill",
      "bell.fill",
      "flag.fill",
      "tag.fill"
    ]
  }

  // Private initializer enforces that `colors` and `minTouchTarget` derive strictly from `(palette, isGloveMode)`,
  // keeping O(1) Equatable/Hashable comparisons sound at compile time.
  private init(palette: Palette, isGloveMode: Bool) {
    self.palette = palette
    self.isGloveMode = isGloveMode
    self.minTouchTarget = isGloveMode ? 66 : 44
    switch palette {
    case .day:
      self.colors = Self.dayColors
    }
  }

  static let standard = MarineTheme(palette: .day, isGloveMode: false)
  static let gloveMode = MarineTheme(palette: .day, isGloveMode: true)

  static func == (lhs: MarineTheme, rhs: MarineTheme) -> Bool {
    lhs.palette == rhs.palette && lhs.isGloveMode == rhs.isGloveMode
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(palette)
    hasher.combine(isGloveMode)
  }

  /// Sizing strategy for a `MarineTextStyle`: either a Dynamic Type semantic text style or fixed points.
  enum FontSize: Equatable, Sendable {
    case textStyle(Font.TextStyle)
    case fixedPoints(CGFloat)
  }

  struct FontSettings: Equatable, Sendable {
    let size: FontSize
    let weight: Font.Weight?
    let usesMonospacedDigits: Bool
    let locksDynamicType: Bool

    init(
      size: FontSize,
      weight: Font.Weight? = nil,
      usesMonospacedDigits: Bool = false,
      locksDynamicType: Bool = false
    ) {
      self.size = size
      self.weight = weight
      self.usesMonospacedDigits = usesMonospacedDigits
      self.locksDynamicType = locksDynamicType
    }
  }

  /// Resolves semantic typography settings for a `MarineTextStyle`.
  /// Declared `static` so typography is guaranteed at compile time to remain invariant to `isGloveMode`;
  /// standard styles scale with iOS Dynamic Type while compact instrument, HUD, and spotlight styles lock `.large`.
  static func fontSettings(for style: MarineTextStyle) -> FontSettings {
    switch style {
    case .largeTitle: return FontSettings(size: .textStyle(.largeTitle))
    case .title: return FontSettings(size: .textStyle(.title))
    case .title2: return FontSettings(size: .textStyle(.title2))
    case .title3: return FontSettings(size: .textStyle(.title3))
    case .headline: return FontSettings(size: .textStyle(.headline))
    case .body: return FontSettings(size: .textStyle(.body))
    case .callout: return FontSettings(size: .textStyle(.callout))
    case .subheadline: return FontSettings(size: .textStyle(.subheadline))
    case .footnote: return FontSettings(size: .textStyle(.footnote))
    case .caption: return FontSettings(size: .textStyle(.caption))
    case .caption2: return FontSettings(size: .textStyle(.caption2))
    case .instrumentData:
      return FontSettings(
        size: .textStyle(.title3),
        weight: .semibold,
        usesMonospacedDigits: true,
        locksDynamicType: true
      )
    case .instrumentLabel:
      return FontSettings(
        size: .textStyle(.caption2),
        weight: .bold,
        locksDynamicType: true
      )
    case .hudValue:
      return FontSettings(
        size: .textStyle(.title),
        weight: .semibold,
        usesMonospacedDigits: true,
        locksDynamicType: true
      )
    case .hudUnit:
      // Tabular digits stay enabled on unit segments because waypoint progress renders `/total` (e.g., "2/12") as a unit segment.
      return FontSettings(
        size: .textStyle(.subheadline),
        weight: .semibold,
        usesMonospacedDigits: true,
        locksDynamicType: true
      )
    case .spotlightValue:
      return FontSettings(
        size: .fixedPoints(Metrics.spotlightValueFontSize),
        weight: .bold,
        usesMonospacedDigits: true,
        locksDynamicType: true
      )
    case .spotlightUnit:
      // Same rationale as `.hudUnit`: spotlight also displays `/total` waypoint progress using the unit segment style.
      return FontSettings(
        size: .textStyle(.title),
        weight: .semibold,
        usesMonospacedDigits: true,
        locksDynamicType: true
      )
    case .spotlightLabel:
      return FontSettings(
        size: .textStyle(.title3),
        weight: .bold,
        locksDynamicType: true
      )
    }
  }

  /// Computes the dynamic UIEdgeInsets for framing an offline region selection comfortably within the interactive chart viewport.
  /// Dynamically accounts for top telemetry HUD clearance, horizontal touch targets (including Glove Mode),
  /// and the bottom action confirmation card (`MarineActionConfirmationCard`).
  var offlineSelectionEdgeInsets: UIEdgeInsets {
    offlineSelectionEdgeInsets(hudBottomEdge: nil)
  }

  /// Same insets, with the top following the measured bottom edge of the HUD when known.
  func offlineSelectionEdgeInsets(hudBottomEdge: CGFloat?) -> UIEdgeInsets {
    let top = MarineTheme.Spacing.hudFramingTopInset(hudBottomEdge: hudBottomEdge)
    let horizontal = minTouchTarget + MarineTheme.Spacing.medium
    let estimatedCardHeight: CGFloat = isGloveMode ? 170.0 : 140.0
    let bottom = estimatedCardHeight + MarineTheme.Spacing.overlayCardBottom + MarineTheme.Spacing.large
    return UIEdgeInsets(top: top, left: horizontal, bottom: bottom, right: horizontal)
  }

  /// Standard edge insets for framing vessel and active navigation targets (GoTo waypoint) cleanly within viewport panels.
  static let navigationTargetFramingPadding = ChartMetrics.navigationTargetFramingPadding

  /// Framing insets whose top follows the measured bottom edge of the HUD when known.
  static func navigationTargetFramingPadding(hudBottomEdge: CGFloat?) -> UIEdgeInsets {
    ChartMetrics.navigationTargetFramingPadding(hudBottomEdge: hudBottomEdge)
  }
}

private struct MarineThemeKey: EnvironmentKey {
  static let defaultValue: MarineTheme = .standard
}

extension EnvironmentValues {
  var marineTheme: MarineTheme {
    get { self[MarineThemeKey.self] }
    set { self[MarineThemeKey.self] = newValue }
  }
}

public extension View {
  /// Adds a small red badge indicator to the top-trailing corner of the view when `isPresent` is true.
  @ViewBuilder
  func marineBadge(isPresent: Bool) -> some View {
    if isPresent {
      self.overlay(alignment: .topTrailing) {
        Circle()
          .fill(Color.red)
          .frame(width: 16, height: 16)
          .alignmentGuide(.top) { $0[.top] }
          .alignmentGuide(.trailing) { $0[.trailing]}
      }
    } else {
      self
    }
  }
}

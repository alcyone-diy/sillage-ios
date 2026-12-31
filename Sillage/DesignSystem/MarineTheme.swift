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
    let warningBackground: Color
    let onWarning: Color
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
    /// Docked tray background behind custom marine keypads (mirrors the system keyboard surface in Light and Dark Mode).
    let keypadTrayBackground: Color
    /// Elevated keycap background for digit keys on custom marine keypads.
    let keypadDigitBackground: Color
    /// Neutral keycap background for active utility keys on custom marine keypads,
    /// kept distinct from `disabledBackground` so future Night/Red palettes can style disabled states independently.
    let keypadUtilityBackground: Color
    /// Recessed keycap background for disabled keypad controls on top of `keypadTrayBackground`.
    let keypadDisabledBackground: Color
    /// Recessed well background for inactive digit tiles inside coordinate mask strips (daylight-readable without borders).
    let maskTileBackground: Color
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
    var warningBorder: Color { warning.opacity(0.35) }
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
    // Raw `.yellow` yields ~1.5:1 contrast on light surfaces and disappears in marine glare;
    // adaptive amber maintains WCAG AA (>= 4.5:1) in both Light and Dark Mode.
    warning: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark
        ? UIColor(red: 1.0, green: 179.0 / 255.0, blue: 64.0 / 255.0, alpha: 1.0)
        : UIColor(red: 154.0 / 255.0, green: 77.0 / 255.0, blue: 0.0, alpha: 1.0)
    }),
    warningBackground: Color(UIColor { traitCollection in
      UIColor.systemOrange
        .resolvedColor(with: traitCollection)
        .withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.18 : 0.12)
    }),
    onWarning: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark ? .black : .white
    }),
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
    keypadTrayBackground: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark ? .systemGroupedBackground : .systemGray5
    }),
    keypadDigitBackground: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark ? .tertiarySystemGroupedBackground : .secondarySystemGroupedBackground
    }),
    keypadUtilityBackground: Color(UIColor { traitCollection in
      traitCollection.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .systemGray4
    }),
    keypadDisabledBackground: Color(uiColor: .secondarySystemGroupedBackground).opacity(0.45),
    maskTileBackground: Color(uiColor: .tertiarySystemFill),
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
    /// Key height for the coordinate mask keypad (`50 pt` standard, `66 pt` in Glove Mode).
    let keypadKeyHeight: CGFloat
    /// Visual height of a digit tile inside the coordinate mask strip (`46 pt` standard, `54 pt` in Glove Mode).
    /// Why `54 pt` rather than `66 pt` in Glove Mode: 8 longitude tiles on a 375 pt iPhone SE cannot be 66 pt wide
    /// anyway, and taller tiles would crowd out the active card above the 4×66 pt keypad. Like `grabHandleHeight` vs
    /// `grabHandleMinHitHeight`, the enclosing strip provides a `>= minTouchTarget` (66 pt) hit zone with continuous
    /// selection, backed by 66 pt `◀`/`▶` cursor keys.
    let maskDigitTileVisualHeight: CGFloat
    /// Fallback square size for the coordinate editor Paste button before the neighboring segmented `Picker`
    /// reports its measured height.
    let pasteButtonFallbackHeight: CGFloat
    
    static let cornerRadius: CGFloat = 12.0
    /// Width of a system navigation bar button, used to balance a centered title against it.
    static let systemBarButtonWidth: CGFloat = 44.0
    static let borderWidth: CGFloat = 1.0
    /// Border width for focused or actively selected controls (e.g. coordinate mask tiles and active axis card).
    static let activeBorderWidth: CGFloat = 1.5
    static let heroIconSize: CGFloat = 56.0
    static let largeHeroIconSize: CGFloat = 80.0
    /// Comfortable reading and primary-CTA width for centered modal prompt sheets on iPad / wide displays.
    static let modalContentMaxWidth: CGFloat = 440.0
    /// Width cap of the chart action overlays (confirmation card and the sightline instruments above it) on iPad and
    /// the iPhone Duo inner screen. Why: stretched across a wide window the two buttons become huge slabs far apart and
    /// the card hides the chart for nothing. At least as wide as the widest iPhone, so iPhones keep full-width cards.
    static let actionOverlayMaxWidth: CGFloat = 460.0
    static let paginationDotSize: CGFloat = 6.0

    /// Floating Command Panel card (iPad, iPhone Duo inner screen). Width beside the chart: a share of the window,
    /// never below `floatingCardMinWidth` (Command Panel row labels wrap letter by letter below it) nor above
    /// `floatingCardMaxWidth` (wider rows only add empty space, and the chart stays visible beside the card).
    static let floatingCardWidthFraction: CGFloat = 1.0 / 3.0
    static let floatingCardMinWidth: CGFloat = 320.0
    static let floatingCardMaxWidth: CGFloat = 420.0
    /// Chart width kept visible beside the floating card; narrower windows get a full-width card, like the iPhone sheet.
    /// Why the HUD width: the HUD sits in that column and only absorbs a few points below it (its middle gap);
    /// a narrower column made the HUD overflow, which widened the overlay and pushed the panel partly out of the window.
    static let panelMinimumChartWidth: CGFloat = Spacing.hudFullWidth
    /// Medium detent as a share of the room available to the card.
    static let floatingCardMediumFraction: CGFloat = 0.5
    static let floatingCardCornerRadius: CGFloat = 24.0
    /// A released card closes when its projected height falls below this share of its medium height.
    static let floatingCardCloseThreshold: CGFloat = 0.7
    /// Grab handle capsule opacity.
    static let grabHandleOpacity: Double = 0.5
    /// Spring used when the card settles on a detent after a drag (also the reset animation of the drag state).
    static let floatingCardSettleAnimation: Animation = .spring(response: 0.35, dampingFraction: 0.85)
    /// Downward release speed (points per second) at which a swipe closes the floating card from any detent.
    /// Why: the panel must close in one quick gesture from any screen; slower drags settle on the nearest detent.
    static let floatingCardCloseVelocity: CGFloat = 2500.0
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

    // MARK: - Coordinate Mask Editor Metrics
    /// Corner radius for individual digit tiles in the coordinate mask strip.
    static let maskDigitTileCornerRadius: CGFloat = 8.0
    /// Subtle bottom keycap lip shadow for enabled digit keys on the docked marine keypad.
    static let keypadKeyShadowRadius: CGFloat = 0.5
    static let keypadKeyShadowOffset: CGFloat = 1.0
    /// Pressed fill opacity for tinted keypad actions (Clear, LON/LAT).
    static let keypadPressedTintOpacity: Double = 0.28
  }

  var metrics: Metrics {
    Metrics(
      touchTarget: minTouchTarget,
      mapHandleHitRadius: isGloveMode ? 48.0 : 36.0,
      handleSize: isGloveMode ? 36.0 : 24.0,
      calloutHeaderBadgeSize: isGloveMode ? 44.0 : 36.0,
      keypadKeyHeight: isGloveMode ? minTouchTarget : 50.0,
      maskDigitTileVisualHeight: isGloveMode ? 54.0 : 46.0,
      pasteButtonFallbackHeight: isGloveMode ? 50.0 : 36.0
    )
  }

  struct Spacing: Sendable {
    nonisolated static let tiny: CGFloat = 4
    nonisolated static let small: CGFloat = 8
    /// Tight intra-group spacing between adjacent digit tiles in the coordinate mask strip
    /// so 8 longitude tiles fit comfortably on a 375 pt iPhone SE while staying visually grouped.
    nonisolated static let maskTileSpacing: CGFloat = 3
    /// Minimal spacing attaching punctuation (`.`, `°`, `'`, `"`) to its neighboring digit tile.
    nonisolated static let maskPunctuationSpacing: CGFloat = 2
    nonisolated static let actionRowHorizontal: CGFloat = 14.0
    nonisolated static let medium: CGFloat = 16
    nonisolated static let large: CGFloat = 24
    nonisolated static let extraLarge: CGFloat = 32

    /// Grab handle of the floating card (visible capsule, and the strip that receives the gesture).
    nonisolated static let grabHandleWidth: CGFloat = 36
    nonisolated static let grabHandleHeight: CGFloat = 5
    /// Gap above and below the capsule inside the card.
    nonisolated static let grabHandleEdgeGap: CGFloat = 8
    /// Minimum height of the grab zone; it reaches above the card, over the chart, to get there.
    nonisolated static let grabHandleMinHitHeight: CGFloat = 66
    /// Gap between the floating Command Panel card and the window edges (and the chart controls beside it).
    nonisolated static let floatingCardMargin: CGFloat = 12

    /// Standard top offset for floating top telemetry HUD cards below the safe area
    nonisolated static let hudCardTopPadding: CGFloat = 10.0

    /// Top padding of an overlay pinned below the top safe area, clear of the iPadOS window controls.
    /// The larger of the two, not their sum: the window controls inset already ends with a gap below the controls.
    nonisolated static func hudCardTopPadding(windowControlsInset: CGFloat) -> CGFloat {
      max(hudCardTopPadding, windowControlsInset)
    }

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
    nonisolated static let vesselStationaryCursorBaseSize = CGSize(width: 34, height: 34)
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

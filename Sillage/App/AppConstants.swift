//
//  AppConstants.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import CoreLocation

public enum AppConstants {
  nonisolated public static let appName = "Sillage"
  nonisolated public static let appURLString = "https://alcyone-sillage.com"
  nonisolated public static let supportURLString = "\(appURLString)/app"
  nonisolated public static let privacyPolicyURLString = "\(supportURLString)#privacy"
  nonisolated public static let defaultMapCenter = CLLocationCoordinate2D(latitude: 46.1378, longitude: -1.1792)
  
  public struct Cartography {
    public static var defaultStyleURL: URL? {
      Bundle.main.url(forResource: "geogarage", withExtension: "json")
    }
    
    public struct Zoom {
      // Global view limits (enables overzooming)
      public static let globalMinimum: Double = 0.0
      public static let globalMaximum: Double = 22.0
      
      // Offline download bounds
      public static let offlineMinimum: Double = 0.0
      public static let offlineMaximum: Double = 16.0
      /// It is critical that `defaultOfflineZoomMax` strictly matches `offlineMaximum` so that
      /// downloaded offline charts deliver the exact same hydrographic detail level as online navigation without user surprise.
      public static let defaultOfflineZoomMax: Int = Int(offlineMaximum)
      
      // Specific remote source limits
      public static let geoGarageMaximum: Float = 16.0
      public static let openSeaMapMaximum: Float = 18.0
    }
    
    public struct Tile {
      /// Tile size (in points) used for rendering raster tile sources.
      /// 128 compresses 256px raster tiles into 128 points (256 physical pixels on @2x), doubling the pixel density for Retina displays.
      public static let rasterTileSize: CGFloat = 128
    }
    
    public struct Offline {
      public static let maxDownloadArea = Measurement(value: 15000, unit: UnitArea.squareNauticalMiles)
      /// Minimum geographic span (500 m) enforced along both latitude and longitude axes when resizing an offline selection box.
      nonisolated public static let minimumSelectionSpan = Measurement(value: 500, unit: UnitLength.meters)
    }
  }

  public struct Map {
    /// Throttling duration for high-frequency map region projection and telemetry updates (e.g. callout / overlay calculations).
    nonisolated public static let regionThrottleInterval: Duration = .milliseconds(100)

    /// Coalescing interval for persisting camera state to `UserDefaults` during continuous auto-follow tracking.
    /// Prevents 1 Hz GPS fixes from flooding `cfprefsd` while user gestures and `.background` still flush immediately.
    nonisolated public static let autoFollowCameraSaveInterval: Duration = .seconds(20)

    /// Minimum projected screen displacement (in points) required before auto-follow dispatches an animated `setCenter`.
    /// Below 0.5 pt (sub-pixel on Retina displays), skipping avoids waking the Metal GPU every second when nearly stationary.
    nonisolated public static let autoFollowCenterOffsetThreshold: CGFloat = 0.5

    /// Minimum heading delta required before auto-follow `.courseUp` dispatches an animated `setCenter` when position is stationary.
    nonisolated public static let autoFollowHeadingDeltaThreshold = Measurement(value: 0.25, unit: UnitAngle.degrees)

    /// Minimum geographic movement required to trigger telemetric coordinate updates during map gestures.
    nonisolated public static let coordinateUpdateThreshold = Measurement(value: 1.0, unit: UnitLength.meters)
    
    /// Technical Design Choice: Vessel Centering Tolerance Margins
    /// In marine environments, vessel motions, wet fingers, or vibrations frequently cause accidental micro-drags
    /// when tapping or touching the display. These thresholds specify the minimum pan displacement (in screen points)
    /// required before breaking automated vessel tracking (.northUp / .courseUp) to switch to manual .free mode.
    nonisolated public static let trackingBreakThreshold: CGFloat = 40.0
    
    /// Touch threshold scaled for Glove Mode (aligned with Fitts's Law 66pt minimum touch target size).
    nonisolated public static let trackingBreakGloveThreshold: CGFloat = 60.0

    /// Fixed screen distance (in points) separating Pin A and Pin B upon measurement tool activation,
    /// ensuring both pins are immediately distinct and visible regardless of map zoom.
    nonisolated public static let measureInitialPinScreenDistance: CGFloat =
      CGFloat(MeasureToolGeometry.defaultInitialPinScreenDistance)

    /// Vertical screen fraction for positioning the aiming crosshair and centering contextual targets,
    /// placing it comfortably 40% (2/5) from the top of the screen above the bottom sheet dialog.
    nonisolated public static let aimingCrosshairYFraction: CGFloat = 4.0 / 10.0

    /// Vertical screen fraction for centered position picker HUDs (waypoint adjustment, anchor drop/adjust).
    nonisolated public static let positionPickerCrosshairYFraction: CGFloat = 0.5

    /// Screen-point snap radius for magnetic reticle attachment to a visible waypoint.
    nonisolated public static let waypointMagneticSnapRadius: CGFloat = 16.0

    /// Expanded magnetic snap radius in Glove Mode.
    nonisolated public static let waypointMagneticSnapGloveRadius: CGFloat = 24.0

    /// Extra screen-point margin beyond the snap radius required before detaching from
    /// a magnetically locked waypoint, preventing jitter in rough seas.
    nonisolated public static let waypointMagneticDetachHysteresis: CGFloat = 6.0
  }

  /// GeoGarage sign-in over OAuth2 authorization code + PKCE using HTTPS callback with Associated Domains.
  /// The callback URL is registered verbatim on accounts.geogarage.com and verified via
  /// the apple-app-site-association file on alcyone-sillage.com.
  ///
  /// - Warning: The `apple-app-site-association` file hosted on the production server MUST include
  ///   both the production Bundle ID (`<TEAM_ID>.com.alcyone-sillage.sillage`) and the development
  ///   Bundle ID with the `.debug` suffix (`<TEAM_ID>.com.alcyone-sillage.sillage.debug`) under the
  ///   `webcredentials` service dictionary, or authentication will fail to intercept the callback.
  public struct GeoGarage {
    nonisolated public static let accountsBaseURLString = "https://accounts.geogarage.com"
    /// Kept intentionally decoupled from `AppConstants.appURLString` because this host is a fixed
    /// external contract registered verbatim on GeoGarage, AASA, and `webcredentials` entitlements.
    nonisolated public static let oauthCallbackHost = "alcyone-sillage.com"
    nonisolated public static let oauthCallbackPath = "/oauth2/callback"
    nonisolated public static let oauthRedirectURI = "https://\(oauthCallbackHost)\(oauthCallbackPath)"
    /// "write read" order: the one the portal issues; a broader scope would ask for consent again.
    nonisolated public static let oauthScope = "write read"
  }
}


//
//  AnchorLiveActivityDeepLink.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

/// Shared deep-link contract between the host app (`Alcyone Sillage`) and `SillageWidgets`.
///
/// Debug and Release builds declare distinct custom URL schemes (`sillage-debug` vs `sillage`)
/// via the project-level `SILLAGE_URL_SCHEME` build setting so both builds can coexist on the
/// same iPhone without iOS misrouting Live Activity taps across installations.
public enum AnchorLiveActivityDeepLink {
  public static let productionScheme = "sillage"
  public static let debugScheme = "sillage-debug"
  public static let anchorHost = "anchor"
  public static let infoPlistSchemeKey = "SILLAGE_URL_SCHEME"

  /// All custom URL schemes owned by Sillage builds (Release and Debug).
  public static let supportedSchemes: Set<String> = [productionScheme, debugScheme]

  /// Resolves the custom URL scheme configured for `bundle`:
  /// 1. Explicit `SILLAGE_URL_SCHEME` Info.plist key (used by `SillageWidgets`).
  /// 2. First entry in `CFBundleURLTypes[...].CFBundleURLSchemes` (used by `Alcyone Sillage`).
  /// 3. Compile-time fallback matching the build configuration.
  public static func urlScheme(in bundle: Bundle = .main) -> String {
    if let explicit = normalizedScheme(bundle.object(forInfoDictionaryKey: infoPlistSchemeKey) as? String) {
      return explicit
    }

    if let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] {
      for urlType in urlTypes {
        if let schemes = urlType["CFBundleURLSchemes"] as? [String] {
          for candidate in schemes {
            if let normalized = normalizedScheme(candidate),
               supportedSchemes.contains(normalized) {
              return normalized
            }
          }
        }
      }
    }

    #if DEBUG
    return debugScheme
    #else
    return productionScheme
    #endif
  }

  /// Builds the anchor watch deep-link URL (`sillage://anchor` or `sillage-debug://anchor`).
  public static func anchorURL(in bundle: Bundle = .main) -> URL? {
    var components = URLComponents()
    components.scheme = urlScheme(in: bundle)
    components.host = anchorHost
    return components.url
  }

  /// Returns `true` when `url` uses one of Sillage's custom URL schemes.
  public static func isSupportedScheme(_ url: URL) -> Bool {
    guard let scheme = URLComponents(url: url, resolvingAgainstBaseURL: false)?.scheme?.lowercased() else {
      return false
    }
    return supportedSchemes.contains(scheme)
  }

  /// Returns `true` when `url` targets the anchor watch screen (`sillage://anchor` or
  /// `sillage-debug://anchor`, allowing an optional trailing `/` or query items).
  public static func isAnchorURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let scheme = components.scheme?.lowercased(),
          supportedSchemes.contains(scheme),
          components.host?.lowercased() == anchorHost else {
      return false
    }
    return components.path.isEmpty || components.path == "/"
  }

  private static func normalizedScheme(_ rawValue: String?) -> String? {
    guard let rawValue else { return nil }
    let trimmed = rawValue
      .replacingOccurrences(of: "\"", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !trimmed.isEmpty, !trimmed.hasPrefix("$(") else {
      return nil
    }
    return trimmed
  }
}

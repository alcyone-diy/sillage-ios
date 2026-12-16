//
//  SillageLiveActivityBundle.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation

extension Bundle {
  /// Exposes the package's synthesized `Bundle.module` so both `Alcyone Sillage` and
  /// `SillageWidgets` can resolve localized strings from `SillageLiveActivityShared`.
  public static var sillageLiveActivityShared: Bundle {
    .module
  }
}

//
//  PermissionDeniedView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-07-06.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI

struct PermissionDeniedView: View {
  @Environment(PermissionService.self) private var permissionService
  @Environment(\.marineTheme) private var marineTheme
  let type: PermissionGateType

  var body: some View {
    PermissionPromptLayout(
      icon: type.deniedIcon,
      iconColor: marineTheme.colors.destructive,
      title: "Permission Required",
      message: type.deniedMessage,
      actionTitle: "Open Settings",
      footnote: "Enable access in Settings, then return to \(AppConstants.appName)."
    ) {
      switch type {
      case .notification:
        permissionService.openNotificationSettings()
      case .location, .motion:
        permissionService.openSystemSettings()
      }
    }
  }
}

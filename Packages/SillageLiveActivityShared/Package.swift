// swift-tools-version: 6.0
//
//  Package.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import PackageDescription

let package = Package(
  name: "SillageLiveActivityShared",
  defaultLocalization: "en",
  platforms: [
    .iOS("18.6")
  ],
  products: [
    .library(
      name: "SillageLiveActivityShared",
      targets: ["SillageLiveActivityShared"]
    )
  ],
  targets: [
    .target(
      name: "SillageLiveActivityShared",
      resources: [
        .process("Resources")
      ],
      swiftSettings: [
        .enableUpcomingFeature("MemberImportVisibility")
      ]
    )
  ]
)

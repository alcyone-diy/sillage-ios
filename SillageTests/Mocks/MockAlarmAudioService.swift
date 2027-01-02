//
//  MockAlarmAudioService.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
@testable import Sillage

@MainActor
final class MockAlarmAudioService: AlarmAudioServiceProtocol {
  private(set) var prepareAudioSessionCallCount = 0
  private(set) var startSirenCallCount = 0
  private(set) var stopSirenCallCount = 0
  private(set) var isPlaying = false

  func prepareAudioSession() {
    prepareAudioSessionCallCount += 1
  }

  func startSiren() {
    startSirenCallCount += 1
    isPlaying = true
  }

  func stopSiren() {
    stopSirenCallCount += 1
    isPlaying = false
  }
}

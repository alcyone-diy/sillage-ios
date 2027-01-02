//
//  MockAnchorStateStore.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import Synchronization
@testable import Sillage

final class MockAnchorStateStore: AnchorStateStoreProtocol, Sendable {
  private let storage = Mutex(AnchorSessionData())

  var session: AnchorSessionData {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }

  func loadSession() -> AnchorSessionData {
    storage.withLock { $0 }
  }

  func saveSession(_ session: AnchorSessionData) {
    storage.withLock { $0 = session }
  }
}

//
//  ChartViewModelTestSupport.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2027-01-02.
//  Copyright © 2027 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Clocks
import CoreLocation
import Foundation
import Testing
@testable import Sillage

@MainActor
enum ChartViewModelTestSupport {

  @MainActor
  struct Fixture<C: Clock & Sendable> where C.Duration == Duration {
    let viewModel: ChartViewModel
    let positioningService: MockPositioningService
    let preferencesService: PreferencesServiceProtocol
    let anchorService: AnchorService
    let instrumentDampingService: InstrumentDampingService<C>
    let clock: C

    func stop() {
      viewModel.stop()
      instrumentDampingService.stop()
    }
  }

  static func makeFixture(
    preferencesService: PreferencesServiceProtocol? = nil,
    databaseManager: DatabaseManager? = nil,
    waypointService: WaypointService? = nil,
    startDamping: Bool = false
  ) -> Fixture<ContinuousClock> {
    makeFixture(
      clock: ContinuousClock(),
      preferencesService: preferencesService,
      databaseManager: databaseManager,
      waypointService: waypointService,
      startDamping: startDamping
    )
  }

  static func makeClockedFixture(
    preferencesService: PreferencesServiceProtocol? = nil,
    startDamping: Bool = true
  ) -> Fixture<TestClock<Duration>> {
    makeFixture(
      clock: TestClock<Duration>(),
      preferencesService: preferencesService,
      databaseManager: nil,
      waypointService: nil,
      startDamping: startDamping
    )
  }

  private static func makeFixture<C: Clock & Sendable>(
    clock: C,
    preferencesService: PreferencesServiceProtocol?,
    databaseManager: DatabaseManager?,
    waypointService: WaypointService?,
    startDamping: Bool
  ) -> Fixture<C> where C.Duration == Duration {
    let positioningService = MockPositioningService()
    let resolvedPreferences: PreferencesServiceProtocol
    if let preferencesService {
      resolvedPreferences = preferencesService
    } else {
      let mock = MockPreferencesService()
      mock.clearAll()
      resolvedPreferences = mock
    }
    let backgroundMonitoringService = DefaultBackgroundMonitoringService(positioningService: positioningService)
    let anchorService = AnchorService(
      positioningService: positioningService,
      preferencesService: resolvedPreferences,
      notificationService: MockNotificationService(),
      permissionService: MockPermissionService(),
      backgroundMonitoringService: backgroundMonitoringService,
      stateStore: MockAnchorStateStore()
    )
    let instrumentDampingService = InstrumentDampingService(
      positioningService: positioningService,
      clock: clock
    )
    if startDamping {
      instrumentDampingService.start()
    }

    let viewModel = ChartViewModel(
      instrumentDampingService: instrumentDampingService,
      preferencesService: resolvedPreferences,
      anchorService: anchorService,
      databaseManager: databaseManager,
      waypointService: waypointService,
      clock: clock
    )

    return Fixture(
      viewModel: viewModel,
      positioningService: positioningService,
      preferencesService: resolvedPreferences,
      anchorService: anchorService,
      instrumentDampingService: instrumentDampingService,
      clock: clock
    )
  }

  static func makeIsolatedPreferences(testName: String) throws -> (service: PreferencesService, cleanup: () -> Void) {
    let suiteName = "\(testName)_\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let preferencesService = PreferencesService(defaults: defaults)
    preferencesService.clearAll()
    return (preferencesService, { defaults.removePersistentDomain(forName: suiteName) })
  }

  static func makeFix(
    coordinate: CLLocationCoordinate2D,
    cogDegrees: Double? = nil,
    sogKnots: Double? = nil,
    accuracyMeters: Double = 5.0,
    timestamp: Date = Date()
  ) -> NavigationFix {
    NavigationFix(
      coordinate: coordinate,
      horizontalAccuracy: Measurement(value: accuracyMeters, unit: .meters),
      courseOverGround: cogDegrees.map { Measurement(value: $0, unit: .degrees) },
      courseOverGroundAccuracy: nil,
      speedOverGround: sogKnots.map { Measurement(value: $0, unit: .knots) },
      speedOverGroundAccuracy: nil,
      timestamp: timestamp
    )
  }

  static func nextCameraMoveEventTask(
    from stream: AsyncStream<CameraMoveEvent>,
    timeout: Duration = TestWait.safetyTimeout
  ) -> Task<CameraMoveEvent?, Never> {
    Task<CameraMoveEvent?, Never> {
      await withTaskGroup(of: CameraMoveEvent?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: timeout)
          return nil
        }
        let firstResult = await group.next()
        group.cancelAll()
        return firstResult.flatMap { $0 }
      }
    }
  }
}

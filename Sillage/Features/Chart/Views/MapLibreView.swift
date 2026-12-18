//
//  MapLibreView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import CoreLocation
import MapLibre
import OSLog
import SwiftUI

struct MapLibreView: UIViewRepresentable {

  @Environment(\.marineTheme) var marineTheme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(ChartCatalogService.self) private var chartCatalogService
  @Environment(TrackRecordingService.self) private var trackRecordingService
  @Environment(ChartViewModel.self) private var chartViewModel
  @Environment(ChartOverlayViewModel.self) private var overlayViewModel
  @Environment(SavedTrackDisplayViewModel.self) private var savedTrackDisplayViewModel
  @Environment(RouteService.self) private var routeService
  @Environment(OfflineSelectionViewModel.self) private var offlineSelectionViewModel
  @Environment(NetworkMonitorService.self) private var networkMonitorService
  /// Leading / bottom margins of the compass. Driven by the SwiftUI overlay so the compass stays centered
  /// above the locate button (which is elevated while an action confirmation card is shown).
  var compassMargins: CGPoint
  /// Visual scale of the native compass so it matches the FAB diameter. A `transform` scales around the center,
  /// so the margins above (computed for the 40 pt layout box) keep the compass centered.
  var compassScale: CGFloat
  /// Invoked when the user taps a dropped anchor icon on the chart.
  var onAnchorTapped: @MainActor () -> Void

  var interactionState: ChartInteractionState {
    chartViewModel.interactionState(
      isOfflineSelectionActive: offlineSelectionViewModel.isSelectionModeActive
    )
  }

  private var resolvedUserInterfaceStyle: UIUserInterfaceStyle {
    colorScheme == .dark ? .dark : .light
  }

  /// Derives a `UITraitCollection` from `baseTraits` while pinning `userInterfaceStyle` and `displayScale`
  /// to SwiftUI's current environment.
  /// Why: preserves system traits (`accessibilityContrast`, `legibilityWeight`, etc.) while preventing stale
  /// `.unspecified` or previous-mode traits when `updateUIView` or `didFinishLoading` fires before `MLNMapView`
  /// updates its own `traitCollection`.
  static func resolvedTraitCollection(
    from baseTraits: UITraitCollection,
    userInterfaceStyle: UIUserInterfaceStyle,
    displayScale: CGFloat
  ) -> UITraitCollection {
    baseTraits.modifyingTraits { mutableTraits in
      mutableTraits.userInterfaceStyle = userInterfaceStyle
      if displayScale > 0 {
        mutableTraits.displayScale = displayScale
      }
    }
  }

  private func resolvedTraitCollection(from baseTraits: UITraitCollection) -> UITraitCollection {
    Self.resolvedTraitCollection(
      from: baseTraits,
      userInterfaceStyle: resolvedUserInterfaceStyle,
      displayScale: displayScale
    )
  }

  /// Scales the compass to `scale` while preserving the rotation MapLibre applies to it.
  /// MapLibre rewrites the compass `transform` (pure rotation) on every camera change, so this must be re-applied
  /// after each of them; it is idempotent (the current scale is measured from the matrix, never accumulated).
  @MainActor
  static func applyCompassScale(_ scale: CGFloat, to mapView: MLNMapView) {
    let compassView = mapView.compassView
    let current = compassView.transform
    let currentScale = hypot(current.a, current.b)
    guard currentScale > 0 else { return }
    let factor = scale / currentScale
    guard abs(factor - 1) > 0.001 else { return }
    compassView.transform = current.scaledBy(x: factor, y: factor)
  }

  /// Pure screen-space hit-test deciding whether a single map tap at `touchPoint` hits a dropped anchor icon.
  /// Excludes `.setup` previews (anchor not yet dropped) and active tool/Focus Mode interaction states so tapping
  /// near the anchor never hijacks measurement pins or confirmation cards.
  nonisolated static func isAnchorIconHit(
    at touchPoint: CGPoint,
    anchor: AnchorVisualState?,
    interactionState: ChartInteractionState,
    hitRadius: CGFloat,
    project: (CLLocationCoordinate2D) -> CGPoint
  ) -> Bool {
    guard hitRadius >= 0 else { return false }
    switch interactionState {
    case .browsing, .callout:
      break
    case .measuring, .selectingOfflineRegion, .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
      return false
    }
    guard let anchor,
          anchor.status.isDropped,
          CLLocationCoordinate2DIsValid(anchor.pointCoordinate) else {
      return false
    }
    let anchorPoint = project(anchor.pointCoordinate)
    guard anchorPoint.x.isFinite, anchorPoint.y.isFinite else {
      return false
    }
    return hypot(touchPoint.x - anchorPoint.x, touchPoint.y - anchorPoint.y) <= hitRadius
  }

  /// Determines whether a network reconnection requires reloading the MapLibre style.
  /// Why: when navigating solely on a local `.mbtiles` chart with the online OpenSeaMap overlay disabled,
  /// coastal cellular dropouts/reconnects would otherwise trigger an unnecessary full style reload and flicker.
  nonisolated static func shouldReloadStyleOnReconnect(
    chartSource: ChartSource?,
    isOpenSeaMapOverlayEnabled: Bool
  ) -> Bool {
    if case .localMBTiles = chartSource, !isOpenSeaMapOverlayEnabled {
      return false
    }
    return true
  }

  /// Observes a network connectivity stream and triggers `onReconnect` strictly on `false -> true`
  /// transitions so MapLibre does not force a style reload on initial launch while already online.
  @MainActor
  static func observeReconnects(
    from networkMonitor: any NetworkMonitorServiceProtocol,
    onReconnect: @escaping @MainActor () -> Void
  ) -> Task<Void, Never> {
    // Subscribe synchronously on `@MainActor` before scheduling the consumer task so a
    // `false -> true` transition cannot be missed between call time and task start.
    let stream = networkMonitor.connectionStream()
    return Task { @MainActor in
      var previousConnected: Bool?
      for await isConnected in stream {
        guard !Task.isCancelled else { break }
        defer { previousConnected = isConnected }
        // Ignore the initial `true` snapshot emitted on subscription; only reload after an offline period.
        guard previousConnected == false, isConnected else { continue }
        onReconnect()
      }
    }
  }

  func makeUIView(context: Context) -> MLNMapView {
    let mapView = MarineMapView(frame: .zero)
    let coordinator = context.coordinator

    // Anchor all zoom gestures (pinch, one-finger quick zoom, double-tap, two-finger tap)
    // to the active nautical crosshair so zooming never drifts the aimed point off the reticle.
    mapView.customGestureAnchorProvider = { [weak coordinator, weak mapView] gesture in
      guard let coordinator, let mapView else { return nil }
      return MarineMapView.zoomAnchorPoint(
        for: gesture,
        in: mapView.bounds,
        crosshairYFraction: coordinator.parent.interactionState.activeCrosshair?.yFraction
      )
    }

    // Explicitly disable automatic inset adjustments to avoid conflicts with SwiftUI Safe Areas
    mapView.automaticallyAdjustsContentInset = false
    mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    mapView.maximumZoomLevel = AppConstants.Cartography.Zoom.globalMaximum
    mapView.isPitchEnabled = false
    mapView.attributionButton.isHidden = true
    mapView.logoView.isHidden = true

    // Compass stays permanently visible at bottom-left, right above the locate button (margins kept in sync in `updateUIView`).
    // Why: the top-right corner competed with the telemetry HUD; the thumb already rests near the locate button.
    mapView.compassView.compassVisibility = .visible
    mapView.compassViewPosition = .bottomLeft
    mapView.compassViewMargins = compassMargins
    Self.applyCompassScale(compassScale, to: mapView)

    coordinator.mapView = mapView
    // MapLibre rewrites the compass transform outside the delegate callbacks, so observe it to keep our scale.
    // Why: MapLibre writes on the main thread today, but nothing guarantees it. The main-thread path stays synchronous
    // (a deferred re-apply would flash the compass at its native size mid-rotation); any other thread hops to the
    // main actor instead of trapping.
    coordinator.compassTransformObservation = mapView.compassView.layer.observe(\.transform) { [weak coordinator, weak mapView] _, _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          guard let coordinator, let mapView else { return }
          MapLibreView.applyCompassScale(coordinator.parent.compassScale, to: mapView)
        }
      } else {
        Task { @MainActor [weak coordinator, weak mapView] in
          guard let coordinator, let mapView else { return }
          MapLibreView.applyCompassScale(coordinator.parent.compassScale, to: mapView)
        }
      }
    }
    mapView.delegate = coordinator

    if let blankStyleURL = createBlankStyleJSON() {
      mapView.styleURL = blankStyleURL
    }

    coordinator.cameraController.applyInitialViewportCamera(from: chartViewModel, in: mapView)
    coordinator.setupSubscriptions(for: mapView)
    installGestureRecognizers(on: mapView, coordinator: coordinator)

    chartViewModel.isCoordinateVisible = { [weak coordinator, weak mapView] coord in
      guard let coordinator, let mapView else { return false }
      return coordinator.cameraController.isCoordinateVisible(coord, in: mapView)
    }

    offlineSelectionViewModel.defaultSelectionBoundsProvider = { [weak coordinator, weak mapView, weak offlineVM = offlineSelectionViewModel] in
      guard let coordinator, let mapView, let offlineVM else { return nil }
      coordinator.cameraController.resetToNorthUpLevelIfNeeded(in: mapView)
      return coordinator.offlineSelectionController.makeDefaultBounds(
        in: mapView,
        cropBoxWidthRatio: offlineVM.cropBoxWidthRatio,
        cropBoxAspect: offlineVM.cropBoxAspect
      )
    }

    return mapView
  }

  func makeStyleSnapshot(
    using coordinator: Coordinator,
    activeTrackPoints: ArraySlice<TrackPoint>
  ) -> MapStyleSnapshot {
    let activeSelectionBounds = coordinator.offlineSelectionController.resolvedBounds(
      isSelectionModeActive: offlineSelectionViewModel.isSelectionModeActive,
      committedBounds: offlineSelectionViewModel.selectedBounds
    )
    return MapStyleSnapshot(
      chartSource: chartCatalogService.currentChartSource,
      isOpenSeaMapOverlayEnabled: chartCatalogService.isOpenSeaMapOverlayEnabled,
      marineTheme: marineTheme,
      offlineMask: offlineSelectionViewModel.offlineMaskVisualState,
      offlineHighlight: chartCatalogService.highlightedOfflineRegion,
      offlineSelectionBounds: activeSelectionBounds,
      gpsAccuracy: overlayViewModel.gpsAccuracyVisualState,
      savedTrack: savedTrackDisplayViewModel.savedTrackVisualState,
      activeTrack: ActiveTrackFingerprint(points: activeTrackPoints),
      bearingLine: overlayViewModel.bearingLineVisualState,
      measureState: chartViewModel.measureToolViewModel.state,
      measureActivePin: chartViewModel.measureToolViewModel.activePin,
      visibleWaypoints: overlayViewModel.visibleWaypointVisualStates,
      goToWaypoint: overlayViewModel.activeTargetVisualState?.visualState,
      anchor: overlayViewModel.anchorVisualState,
      headingVector: overlayViewModel.headingVectorData,
      vessel: overlayViewModel.vesselVisualState,
      isDataStale: overlayViewModel.isDataStale,
      aimingCoordinate: chartViewModel.calloutViewModel.aimingCoordinate,
      routes: RouteVisualState.makeStates(
        routes: routeService.currentRoutes,
        draftPoints: chartViewModel.routeBuilderViewModel.isActive ? chartViewModel.routeBuilderViewModel.points : [],
        activeRouteID: overlayViewModel.activeRouteID
      ),
      userInterfaceStyle: resolvedUserInterfaceStyle,
      displayScale: displayScale
    )
  }

  func updateUIView(_ uiView: MLNMapView, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self

    if uiView.compassViewMargins != compassMargins {
      uiView.compassViewMargins = compassMargins
    }
    Self.applyCompassScale(compassScale, to: uiView)

    // Unconditionally construct snapshot so SwiftUI tracks all `@Observable` dependencies
    // even if the MapLibre style hasn't finished loading yet.
    // `activeTrackPoints` is scoped locally and never stored inside `lastSnapshot` to preserve CoW refcount == 1.
    let activeTrackPoints = trackRecordingService.trackPoints
    let snapshot = makeStyleSnapshot(using: coordinator, activeTrackPoints: activeTrackPoints)
    let trackingMode = chartViewModel.trackingMode

    if let style = uiView.style {
      let hadPreviousSnapshot = coordinator.styleSynchronizer.lastSnapshot != nil
      var dirty: MapStyleDirtyDomains = []
      resolvedTraitCollection(from: uiView.traitCollection).performAsCurrent {
        dirty = coordinator.styleSynchronizer.apply(
          snapshot,
          activeTrackPoints: activeTrackPoints,
          forceAll: false,
          to: style
        )
      }

      if dirty.contains(.offlineMask) {
        // Defer projection to next MainActor turn to avoid mutating `@Observable` state during `updateUIView`.
        let offlineVM = offlineSelectionViewModel
        Task { @MainActor [weak uiView, weak offlineVM] in
          guard let uiView, let offlineVM else { return }
          offlineVM.updateOfflineRegionScreenPositions(
            projection: { uiView.convert($0, toPointTo: uiView) },
            bounds: uiView.bounds
          )
        }
      }

      if hadPreviousSnapshot && dirty.contains(.baseChart) && snapshot.chartSource != nil {
        coordinator.cameraController.syncCameraAfterChartSourceSwitch(from: chartViewModel, in: uiView)
      }
    }

    if coordinator.cameraController.consumeBoundsSizeChange(uiView.bounds) {
      coordinator.calloutController.handleViewportResize(
        in: uiView,
        calloutViewModel: chartViewModel.calloutViewModel
      )
    }

    coordinator.syncMagneticPlacementSession(in: uiView)

    coordinator.cameraController.syncOfflineSelectionRotationLock(
      isSelectionModeActive: offlineSelectionViewModel.isSelectionModeActive,
      in: uiView
    )
    coordinator.cameraController.syncTrackingModeAndContentInset(
      trackingMode: trackingMode,
      in: uiView,
      delegate: coordinator
    )
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
    // Stop observing before the map view is torn down so no callback fires mid-teardown.
    coordinator.compassTransformObservation?.invalidate()
    coordinator.compassTransformObservation = nil
    coordinator.parent.chartViewModel.isCoordinateVisible = nil
    coordinator.parent.chartViewModel.onRestoreCalloutRequested = nil
    coordinator.parent.chartViewModel.measureToolViewModel.onEnsureVisibleRequested = nil
    coordinator.parent.offlineSelectionViewModel.defaultSelectionBoundsProvider = nil
    coordinator.cancelTasks()
  }

  private func installGestureRecognizers(on mapView: MLNMapView, coordinator: Coordinator) {
    let longPressGesture = UILongPressGestureRecognizer(
      target: coordinator,
      action: #selector(Coordinator.handleLongPress(_:))
    )
    longPressGesture.minimumPressDuration = 0.5
    mapView.addGestureRecognizer(longPressGesture)

    let tapGesture = UITapGestureRecognizer(
      target: coordinator,
      action: #selector(Coordinator.handleTap(_:))
    )
    tapGesture.cancelsTouchesInView = false
    if let gestureRecognizers = mapView.gestureRecognizers {
      for recognizer in gestureRecognizers {
        if let tapRecognizer = recognizer as? UITapGestureRecognizer,
           tapRecognizer.numberOfTapsRequired == 2 {
          tapGesture.require(toFail: tapRecognizer)
        }
      }
    }
    mapView.addGestureRecognizer(tapGesture)

    let pinPanGesture = UIPanGestureRecognizer(
      target: coordinator,
      action: #selector(Coordinator.handlePinPan(_:))
    )
    pinPanGesture.delegate = coordinator
    pinPanGesture.cancelsTouchesInView = true
    mapView.addGestureRecognizer(pinPanGesture)
    coordinator.pinPanGesture = pinPanGesture
  }

  /// Loads a minimal blank JSON style so MapLibre initializes its engine and fires `mapView(_:didFinishLoading:)`.
  private func createBlankStyleJSON() -> URL? {
    guard let styleURL = Bundle.main.url(forResource: "blank-style", withExtension: "json") else {
      Logger.chart.warning("blank-style.json not found in App Bundle. MapLibre may not initialize correctly.")
      return nil
    }
    return styleURL
  }

  // MARK: - Coordinator

  @MainActor
  class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {
    var parent: MapLibreView
    let styleSynchronizer = MapStyleStateSynchronizer()
    let cameraController = MapCameraController()
    let offlineSelectionController: OfflineSelectionInteractionController
    let measureController = MeasureMapInteractionController()
    let magneticPlacementController: MagneticPlacementController
    let calloutController: CalloutAimingController

    private var networkObservationTask: TaskCancellable?
    weak var mapView: MLNMapView?
    /// Re-applies the compass scale whenever MapLibre rewrites the compass transform (it does so outside the delegate callbacks).
    var compassTransformObservation: NSKeyValueObservation?
    weak var pinPanGesture: UIPanGestureRecognizer?

    private var isUserActivelyInteractingWithTools: Bool {
      calloutController.isInteracting ||
      measureController.isInteracting(measureViewModel: parent.chartViewModel.measureToolViewModel) ||
      offlineSelectionController.isInteracting
    }

    init(_ parent: MapLibreView) {
      self.parent = parent
      self.offlineSelectionController = OfflineSelectionInteractionController(styleSynchronizer: styleSynchronizer)
      self.calloutController = CalloutAimingController(
        styleSynchronizer: styleSynchronizer,
        cameraController: cameraController
      )
      self.magneticPlacementController = MagneticPlacementController(cameraController: cameraController)
      super.init()
    }

    func cancelTasks() {
      cameraController.cancelTasks()
      networkObservationTask?.cancel()
      networkObservationTask = nil
    }

    func setupSubscriptions(for mapView: MLNMapView) {
      parent.chartViewModel.measureToolViewModel.onEnsureVisibleRequested = { [weak self, weak mapView] sheetHeight in
        guard let self, let mapView, !self.isUserActivelyInteractingWithTools else { return }
        self.measureController.requestEnsureVisibleIfNeeded(
          in: mapView,
          measureViewModel: self.parent.chartViewModel.measureToolViewModel,
          sheetHeight: sheetHeight,
          onRequestVerticalFraming: { [weak self, weak mapView] request, resolvedSheetHeight in
            guard let self, let mapView else { return }
            self.cameraController.shiftToFitVerticalRange(
              minY: request.minY,
              maxY: request.maxY,
              fallbackPoint: request.fallbackPoint,
              fallbackBottomOffset: request.fallbackBottomOffset,
              in: mapView,
              sheetHeight: resolvedSheetHeight,
              isGloveMode: self.parent.marineTheme.isGloveMode
            )
          }
        )
      }

      parent.chartViewModel.onRestoreCalloutRequested = { [weak self, weak mapView] in
        guard let self, let mapView else { return }
        self.measureController.cancelActiveInteraction(measureViewModel: self.parent.chartViewModel.measureToolViewModel)
        self.calloutController.restoreCalloutTarget(in: mapView, chartViewModel: self.parent.chartViewModel)
      }

      networkObservationTask?.cancel()
      networkObservationTask = TaskCancellable(
        MapLibreView.observeReconnects(from: parent.networkMonitorService) { [weak self, weak mapView] in
          guard let self, let mapView else { return }
          guard MapLibreView.shouldReloadStyleOnReconnect(
            chartSource: self.parent.chartCatalogService.currentChartSource,
            isOpenSeaMapOverlayEnabled: self.parent.chartCatalogService.isOpenSeaMapOverlayEnabled
          ) else {
            Logger.chart.debug("Network reconnected on local MBTiles without OpenSeaMap overlay; skipping style reload")
            return
          }
          Logger.chart.info("Network reconnected, forcing MapLibre complete style reload")
          self.cameraController.captureReloadCameraIfNeeded(from: mapView)
          mapView.reloadStyle(nil)
        }
      )

      cameraController.startCameraStreamSubscription(for: mapView, viewModel: parent.chartViewModel)
    }

    /// - Parameters:
    ///   - includeGoToTarget: `false` for placing route points so a hidden Go To waypoint target does not attract a
    ///     placement crosshair (active route points are already excluded by type in `WaypointMagneticSnap`).
    ///   - includeDisplayedRoutePoints: `true` for the callout / point information reticle and the measure tool, so
    ///     both snap magnetically to every point of displayed routes in addition to waypoints; `false` for route point
    ///     placement, which only links to saved visible waypoints.
    private func snapCandidates(
      in mapView: MLNMapView,
      includeGoToTarget: Bool = true,
      includeDisplayedRoutePoints: Bool = true
    ) -> [WaypointSnapCandidate] {
      let visibleBounds = mapView.visibleCoordinateBounds
      let activeRouteID = parent.overlayViewModel.activeRouteID
      return WaypointMagneticSnap.makeCandidates(
        visibleWaypoints: parent.overlayViewModel.visibleWaypointVisualStates,
        activeTarget: includeGoToTarget ? parent.overlayViewModel.activeTargetVisualState : nil,
        routes: includeDisplayedRoutePoints ? parent.routeService.currentRoutes : [],
        activeRouteID: includeDisplayedRoutePoints ? activeRouteID : nil,
        draftWaypointID: parent.overlayViewModel.draftWaypointID,
        southWest: visibleBounds.sw,
        northEast: visibleBounds.ne,
        project: { mapView.convert($0, toPointTo: mapView) }
      )
    }

    /// Reads `interactionState.isMagneticPlacementActive` through `updateUIView`, so SwiftUI calls it again when a
    /// placement session starts or ends.
    func syncMagneticPlacementSession(in mapView: MLNMapView) {
      magneticPlacementController.syncSession(
        in: mapView,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        snapCandidatesProvider: { @MainActor [weak self] map in
          self?.snapCandidates(in: map, includeGoToTarget: false, includeDisplayedRoutePoints: false) ?? []
        }
      )
    }

    // MARK: - Explicit Gesture Routing

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      if gestureRecognizer === pinPanGesture {
        guard !calloutController.isLongPressActive, !measureController.isLongPressingPin else {
          return false
        }
        guard let mapView else { return false }
        let touchPoint = gestureRecognizer.location(in: mapView)
        let hitRadius = parent.marineTheme.metrics.mapHandleHitRadius
        switch parent.interactionState {
        case .measuring:
          return measureController.shouldBeginPan(
            at: touchPoint,
            in: mapView,
            measureViewModel: parent.chartViewModel.measureToolViewModel,
            hitRadius: hitRadius
          )
        case .selectingOfflineRegion:
          return offlineSelectionController.shouldBeginPan(
            at: touchPoint,
            in: mapView,
            offlineViewModel: parent.offlineSelectionViewModel,
            hitRadius: hitRadius
          )
        case .browsing, .callout, .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
          return false
        }
      }
      return true
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      if gestureRecognizer == pinPanGesture || otherGestureRecognizer == pinPanGesture {
        return false
      }
      if gestureRecognizer is UILongPressGestureRecognizer || otherGestureRecognizer is UILongPressGestureRecognizer {
        return false
      }
      if isUserActivelyInteractingWithTools {
        return false
      }
      return true
    }

    @objc func handleTap(_ sender: UITapGestureRecognizer) {
      guard sender.state == .ended, let mapView = sender.view as? MLNMapView else {
        return
      }
      switch parent.interactionState {
      case .measuring:
        measureController.handleTap(
          sender,
          in: mapView,
          measureViewModel: parent.chartViewModel.measureToolViewModel,
          hitRadius: parent.marineTheme.metrics.mapHandleHitRadius,
          onUserInteraction: { [weak self] in
            self?.parent.chartViewModel.chartInteractedByUser()
          }
        )
      case .browsing, .callout:
        handleAnchorTap(sender, in: mapView)
      case .selectingOfflineRegion, .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
        break
      }
    }

    private func handleAnchorTap(_ sender: UITapGestureRecognizer, in mapView: MLNMapView) {
      guard mapView.style != nil else { return }
      let touchPoint = sender.location(in: mapView)
      // Ignore taps landing on MapLibre's native compass subview so resetting North-Up never opens
      // the anchor dialog when the anchor icon happens to sit behind the compass.
      let compassView = mapView.compassView
      if !compassView.isHidden,
         compassView.alpha > 0,
         compassView.point(inside: mapView.convert(touchPoint, to: compassView), with: nil) {
        return
      }

      if MapLibreView.isAnchorIconHit(
        at: touchPoint,
        anchor: parent.overlayViewModel.anchorVisualState,
        interactionState: parent.interactionState,
        hitRadius: parent.marineTheme.metrics.mapHandleHitRadius,
        project: { mapView.convert($0, toPointTo: mapView) }
      ) {
        Logger.anchor.info("User tapped dropped anchor icon on chart")
        parent.onAnchorTapped()
      }
    }

    @objc func handlePinPan(_ sender: UIPanGestureRecognizer) {
      guard let mapView = sender.view as? MLNMapView else { return }

      // 1. Active drag session takes strict precedence so `.changed` / `.ended` / `.cancelled`
      // always complete inside their originating controller even if tool mode flips mid-gesture.
      if measureController.isDraggingPin {
        routePanToMeasure(sender, in: mapView)
        return
      }
      if offlineSelectionController.isDraggingCorner {
        routePanToOfflineSelection(sender, in: mapView)
        return
      }

      // 2. New drag session: route exhaustively according to the active interaction state.
      switch parent.interactionState {
      case .measuring:
        routePanToMeasure(sender, in: mapView)
      case .selectingOfflineRegion:
        routePanToOfflineSelection(sender, in: mapView)
      case .browsing, .callout, .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
        break
      }
    }

    @objc func handleLongPress(_ sender: UILongPressGestureRecognizer) {
      // 1. Active long-press session takes strict precedence so `.changed` / `.ended` / `.cancelled`
      // never jump across controllers if tool state changes mid-gesture.
      if measureController.isLongPressingPin {
        guard let mapView = sender.view as? MLNMapView else {
          measureController.cancelActiveInteraction(measureViewModel: parent.chartViewModel.measureToolViewModel)
          return
        }
        routeLongPressToMeasure(sender, in: mapView)
        return
      }
      if calloutController.isLongPressActive {
        guard let mapView = sender.view as? MLNMapView else {
          calloutController.cancelLongPressSession(
            calloutViewModel: parent.chartViewModel.calloutViewModel,
            style: self.mapView?.style
          )
          return
        }
        routeLongPressToCallout(sender, in: mapView)
        return
      }

      // 2. New long-press session: route exhaustively according to the active interaction state.
      guard let mapView = sender.view as? MLNMapView else { return }
      switch parent.interactionState {
      case .measuring:
        routeLongPressToMeasure(sender, in: mapView)
      case .browsing, .callout:
        routeLongPressToCallout(sender, in: mapView)
      case .selectingOfflineRegion, .adjustingAnchor, .preparingDropAnchor, .pickingPosition, .buildingRoute:
        // Technical Design Choice: Disable contextual long-press callouts during active action confirmation cards.
        break
      }
    }

    private func routePanToMeasure(_ sender: UIPanGestureRecognizer, in mapView: MLNMapView) {
      let attachRadius = parent.marineTheme.isGloveMode
        ? AppConstants.Map.waypointMagneticSnapGloveRadius
        : AppConstants.Map.waypointMagneticSnapRadius
      measureController.handlePan(
        sender,
        in: mapView,
        measureViewModel: parent.chartViewModel.measureToolViewModel,
        hitRadius: parent.marineTheme.metrics.mapHandleHitRadius,
        attachRadius: attachRadius,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        },
        onUserInteraction: { [weak self] in
          self?.parent.chartViewModel.chartInteractedByUser()
        },
        onRequestVerticalFraming: { [weak self, weak mapView] request, sheetHeight in
          guard let self, let mapView else { return }
          self.cameraController.shiftToFitVerticalRange(
            minY: request.minY,
            maxY: request.maxY,
            fallbackPoint: request.fallbackPoint,
            fallbackBottomOffset: request.fallbackBottomOffset,
            in: mapView,
            sheetHeight: sheetHeight,
            isGloveMode: self.parent.marineTheme.isGloveMode
          )
        }
      )
    }

    private func routePanToOfflineSelection(_ sender: UIPanGestureRecognizer, in mapView: MLNMapView) {
      offlineSelectionController.handlePan(
        sender,
        in: mapView,
        offlineViewModel: parent.offlineSelectionViewModel,
        hitRadius: parent.marineTheme.metrics.mapHandleHitRadius,
        onUserInteraction: { [weak self] in
          self?.parent.chartViewModel.chartInteractedByUser()
        }
      )
    }

    private func routeLongPressToMeasure(_ sender: UILongPressGestureRecognizer, in mapView: MLNMapView) {
      let attachRadius = parent.marineTheme.isGloveMode
        ? AppConstants.Map.waypointMagneticSnapGloveRadius
        : AppConstants.Map.waypointMagneticSnapRadius
      measureController.handleLongPress(
        sender,
        in: mapView,
        measureViewModel: parent.chartViewModel.measureToolViewModel,
        attachRadius: attachRadius,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        },
        onUserInteraction: { [weak self] in
          self?.parent.chartViewModel.chartInteractedByUser()
        },
        onRequestVerticalFraming: { [weak self, weak mapView] request, sheetHeight in
          guard let self, let mapView else { return }
          self.cameraController.shiftToFitVerticalRange(
            minY: request.minY,
            maxY: request.maxY,
            fallbackPoint: request.fallbackPoint,
            fallbackBottomOffset: request.fallbackBottomOffset,
            in: mapView,
            sheetHeight: sheetHeight,
            isGloveMode: self.parent.marineTheme.isGloveMode
          )
        }
      )
    }

    private func routeLongPressToCallout(_ sender: UILongPressGestureRecognizer, in mapView: MLNMapView) {
      calloutController.handleLongPress(
        sender,
        in: mapView,
        chartViewModel: parent.chartViewModel,
        draftWaypointID: parent.overlayViewModel.draftWaypointID,
        theme: parent.marineTheme,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        }
      )
    }

    // MARK: - MLNMapViewDelegate

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
      Logger.chart.info("MapLibre successfully loaded the default style.")

      let activeTrackPoints = parent.trackRecordingService.trackPoints
      let snapshot = parent.makeStyleSnapshot(using: self, activeTrackPoints: activeTrackPoints)
      parent.resolvedTraitCollection(from: mapView.traitCollection).performAsCurrent {
        styleSynchronizer.apply(snapshot, activeTrackPoints: activeTrackPoints, forceAll: true, to: style)
      }

      #if DEBUG
      parent.chartViewModel.debugReportMapRenderState(hasBaseRaster: false, fullyRendered: false, isIdle: false)
      #endif

      cameraController.restoreCameraAfterStyleLoad(from: parent.chartViewModel, in: mapView)

      if snapshot.offlineMask != nil, mapView.bounds.width > 0, mapView.bounds.height > 0 {
        parent.offlineSelectionViewModel.updateOfflineRegionScreenPositions(
          projection: { mapView.convert($0, toPointTo: mapView) },
          bounds: mapView.bounds
        )
      }
    }

    func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      #if DEBUG
      let hasBaseRaster = mapView.style?.source(withIdentifier: MapSourceIdentifier.baseRaster.rawValue) != nil
      parent.chartViewModel.debugReportMapRenderState(hasBaseRaster: hasBaseRaster, fullyRendered: false, isIdle: false)
      #endif
      calloutController.regionWillChange(
        in: mapView,
        reason: reason,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        }
      )
      magneticPlacementController.regionWillChange(in: mapView, reason: reason, chartViewModel: parent.chartViewModel)
      cameraController.regionWillChange(in: mapView, reason: reason, viewModel: parent.chartViewModel)
    }

    func mapViewRegionIsChanging(_ mapView: MLNMapView) {
      cameraController.regionIsChanging(
        in: mapView,
        viewModel: parent.chartViewModel,
        isGloveMode: parent.marineTheme.isGloveMode
      )
      parent.offlineSelectionViewModel.updateOfflineRegionScreenPositions(
        projection: { mapView.convert($0, toPointTo: mapView) },
        bounds: mapView.bounds
      )
      calloutController.regionIsChanging(
        in: mapView,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        excludedGestureRecognizer: pinPanGesture,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        }
      )
      magneticPlacementController.regionIsChanging(
        in: mapView,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map, includeGoToTarget: false, includeDisplayedRoutePoints: false) ?? []
        }
      )
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      calloutController.regionDidChange(
        in: mapView,
        reason: reason,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map) ?? []
        }
      )
      cameraController.regionDidChange(in: mapView, reason: reason, viewModel: parent.chartViewModel)
      // Defer projection to next MainActor turn: regionDidChangeWith can fire synchronously during updateUIView.
      // Skip scheduling the Task when the offline mask is inactive so routine navigation never allocates it.
      if parent.offlineSelectionViewModel.offlineMaskVisualState?.isActive == true {
        Task { @MainActor [weak self, weak mapView] in
          guard let self, let mapView else { return }
          self.parent.offlineSelectionViewModel.updateOfflineRegionScreenPositions(
            projection: { mapView.convert($0, toPointTo: mapView) },
            bounds: mapView.bounds
          )
        }
      }
      magneticPlacementController.regionDidChange(
        in: mapView,
        chartViewModel: parent.chartViewModel,
        theme: parent.marineTheme,
        snapCandidatesProvider: { [weak self] map in
          self?.snapCandidates(in: map, includeGoToTarget: false, includeDisplayedRoutePoints: false) ?? []
        }
      )
    }

    func mapView(_ mapView: MLNMapView, didChange mode: MLNUserTrackingMode, animated: Bool) {
      cameraController.enforceDisabledNativeUserTracking(on: mapView, mode: mode)
    }

    // Hide the native MapLibre user location puck, as we draw our own custom vessel feature.
    func mapView(_ mapView: MLNMapView, viewFor annotation: MLNAnnotation) -> MLNAnnotationView? {
      if annotation is MLNUserLocation {
        let identifier = "hiddenUserLocation"
        var view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MLNUserLocationAnnotationView
        if view == nil {
          view = MLNUserLocationAnnotationView(annotation: annotation, reuseIdentifier: identifier)
        }
        view?.isHidden = true
        view?.alpha = 0
        return view
      }
      return nil
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
      Logger.chart.error("Error loading MapLibre map: \(error.localizedDescription, privacy: .public)")
    }

    #if DEBUG
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
      let hasBaseRaster = mapView.style?.source(withIdentifier: MapSourceIdentifier.baseRaster.rawValue) != nil
      parent.chartViewModel.debugReportMapRenderState(
        hasBaseRaster: hasBaseRaster,
        fullyRendered: fullyRendered,
        isIdle: false
      )
    }

    func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
      let hasBaseRaster = mapView.style?.source(withIdentifier: MapSourceIdentifier.baseRaster.rawValue) != nil
      parent.chartViewModel.debugReportMapRenderState(
        hasBaseRaster: hasBaseRaster,
        fullyRendered: true,
        isIdle: true
      )
    }
    #endif
  }
}

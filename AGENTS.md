# Agent Rules for Alcyone Sillage

## 1. Core Philosophy: The Marine Environment
This is not a standard land-based app. The UI must be usable in rough seas, with wet fingers, vibrations, and high glare.
- **Safety First:** Precision and reliability over aesthetics or optimization. Never trade safety barriers, sensor liveness, offline chart availability, or persistence durability for battery or speed.
- **Fitts's Law:** Large touch targets (Glove Mode) are mandatory for critical actions.
- **Progressive Disclosure:** Display only what is vital for the current context.

## 2. Build, Test & Project Workflow
- **Project:** `Sillage.xcodeproj`, scheme `Sillage` (targets `Alcyone Sillage` and `SillageTests`), Xcode 26+ (Swift 6.2) / iOS 18.6+.
- **Supported Layouts:** Standard iPhones are portrait-only (`INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone`); landscape iPhone is not supported, so do not design or test for it. Landscape-shaped screens come only from the iPad (all four orientations, resizable windows) and the iPhone Duo inner screen (landscape-shaped without rotation). Panel presentation per screen lives in `PanelPresentation`.
- **Synchronized Folders:** `Sillage/` and `SillageTests/` use Xcode `PBXFileSystemSynchronizedRootGroup`. Creating or moving Swift files inside these folders updates targets automatically—do not hand-edit `project.pbxproj` for normal file additions.
- **Secrets:** `Secrets.xcconfig` is local and gitignored (copied from `Secrets.sample.xcconfig`). Never commit, print, or expose real credentials.
- **Tests:** Prefer Swift Testing (`Testing`) for all new unit tests; use `XCTest` only when an API or suite requires it. Use `swift-clocks` (`TestClock`) for deterministic time-based tests, and never use `!` in tests (`#require` or `XCTUnwrap` instead). Test time-bounded caches with an advancing clock across write/read boundaries (not only a frozen timestamp).
- **Formatting & Headers:** Follow `.editorconfig` (2 spaces, UTF-8, LF, final newline, no trailing whitespace) and include the MIT file header on new Swift files (`Scripts/check_license.swift --check`).

## 3. Technical Stack & Swift 6 Standards
- **Concurrency:** Strict Swift 6 Concurrency with `SWIFT_APPROACHABLE_CONCURRENCY = YES` (`NonisolatedNonsendingByDefault`). Use `@MainActor` for all UI-related ViewModels and prefer `Task` over `Timer`. Because plain `nonisolated async` methods inherit the caller's `@MainActor`, mark disk I/O, compression, crypto, and heavy parsing `@concurrent` (or isolate them in a dedicated `actor`).
- **State Management:** Use `@Observable`. **PROHIBITED:** `Combine`, `ObservableObject`, and `@Published`.
- **Locking & Synchronization:** Use Swift 6 `actor` for isolated state. **PROHIBITED:** `DispatchQueue`, `NSLock`, and raw `os_unfair_lock`.
  - *Exceptions:* Use `OSAllocatedUnfairLock` only when a synchronous lock is strictly required in a non-isolated context (e.g., `deinit` for a resource token). `DispatchQueue` is permitted solely at Apple API boundaries that mandate one (e.g., `DispatchSource.makeFileSystemObjectSource`).
- **Memory Safety & Lifecycle (Retain Cycles):**
  - **Structured Concurrency First:** Favor SwiftUI's `.task` modifier, `async let`, or `TaskGroup` (automatic cancellation, no `[weak self]` needed).
  - **Unstructured Tasks:** EVERY unstructured `Task` or `Task.detached` created inside a reference type (Class, ViewModel, Service) MUST capture `[weak self]` if it references `self`—no exceptions for "short-lived" tasks. This guarantees deterministic `deinit` and timely resource cleanup (e.g., GPS tokens).
  - **Escaping Closures:** Every `@escaping` closure crossing boundaries (e.g., MapLibre delegates, CoreLocation handlers) must use `[weak self]`.
  - **Capture Scoping in Struct Views:** SwiftUI views are value types (`struct`). When an unstructured `Task` in a view must hold `@Observable` dependencies across an `await`, extract the action into a private helper method with local bindings (`let service = self.service`) before starting the `Task`. Never weak-capture properties directly inside nested action closures (e.g., `Button`).
- **Localization:** `Localizable.xcstrings` uses `"en"` as `sourceLanguage`. Rely on SwiftUI's `LocalizedStringKey` for view literals (`Text("Hello")`). Use `String(localized:)` only for non-view variables, ViewModels, or components that do not accept `LocalizedStringKey`. Keep logs and developer comments in English.

## 4. Error Handling & Idiomatic Swift
- **No Forced Unwrapping:** The `!` operator is banned. Use `if let` or `guard let`.
- **Nil Over Defaults:** Return `nil` for invalid data (negative radius, failed parsing, invalid SOG/coordinates). **PROHIBITED:** dummy sentinel values (`0`, `-1`, `""`). Intercept Apple API sentinels (e.g., `CLLocation` `-1.0` course/speed) at the Infrastructure boundary and map them to `nil`. Validate coordinates with `CLLocationCoordinate2DIsValid` (never just `.isFinite`) at domain/math boundaries, and normalize angles with `truncatingRemainder(dividingBy:)` (for `[0, 360)`) or `remainder(dividingBy:)` (for `[-180, 180]`) rather than unbounded `while` loops.
- **Idiomatic Error Handling:**
  - Use `nil` for passive invalid-state checks; use Swift `throw` for operational/recoverable processing failures (GPX parsing, DB writes, NMEA loss). Do not return manual `Result` types or error enums as return values.
  - Use Swift 6 Typed Throws (e.g., `throws(ParsingError)`) across internal service boundaries where compile-time error contracts matter.
- **Centralized Logging:** `print()` is banned. Exclusively use `os.Logger` via static properties in `Sillage/Core/Logger+Sillage.swift` (check existing categories before adding a new one; local `Logger` instantiation is forbidden). Explicitly annotate privacy (`\(value, privacy: .public)`) for non-PII diagnostic values so Console does not mask them with `<private>`.

## 5. Physical Units (Measurement API)
- **Strict Typing:** Never use raw `Double` or `Float` to represent physical quantities in domain logic. Always use `Foundation.Measurement` (`UnitLength`, `UnitSpeed`, `UnitAngle`, etc.).
- **No Manual Conversions:** Never write raw conversion formulas (e.g., `* .pi / 180`). Rely on `Foundation.Measurement`.
- **High-Frequency Loops:** In hot paths (e.g., `didUpdateLocations`, NMEA parsing), avoid `.converted(to:)`. Pre-compute threshold `Measurement` values in the sensor's base unit at initialization, wrap incoming sensor values once, and compare `Measurement` instances directly.
- **Boundary Rule:** Never extract `.value` to raw `Double` inside domain/UI logic; extract `.value` strictly at persistence, serialization, or external framework boundaries (e.g., GRDB records, GPX/JSON, MapLibre, SwiftUI primitives).

## 6. Design System (`MarineTheme`)
- **Primitives & Styling:** No hardcoded frames or font sizes. Use `.marineFont(_:)`, `.marineListCell()` on every `List`/`Form` row, and `MarineButtonStyle()` / `MarineFABStyle()`.
- **Glove Mode:** All actionable elements must respect `marineTheme.isGloveMode` (min 66 pt target, hit radii, gesture thresholds). Glove Mode governs motor ergonomics only and must never scale typography (readability is handled exclusively by iOS Dynamic Type).
- **Navigation Bar Actions:** Declare screen actions with `.marineScreenActions(_:)` instead of `.toolbar`, and use `MarineCloseButton` for hand-declared bars. Never give a bar button a custom shape or background (the system bar draws its own, and iOS will not move custom views into the iPhone Duo side column).
  - **Exception (nav bar buttons):** Keep system sizing (~48 pt max) in Glove Mode, including the system back button; do not relocate them to a bottom bar (larger substitutes hid too much content on half-height sheets).
  - **Exception (telemetry HUD):** `VitalTelemetryHUD` / `MarineTelemetryHUDCard` is exempt from Glove Mode (including edit mode) and keeps a 44 pt minimum target with a fixed 4-column portrait grid (~65 pt cells on a 375 pt iPhone so instruments stay in predictable positions).
  - **Exception (compact instrument & HUD typography):** The telemetry HUD (`VitalTelemetryHUD` / `MarineTelemetryHUDCard`), cockpit spotlight, and compact fixed-width instrument overlays (`.instrument*`, `.hud*`, `.spotlight*`) keep fixed `.dynamicTypeSize(.large)` so multi-column cells do not overflow or cover the chart ahead (compensated on the HUD via `accessibilityShowsLargeContentViewer`, see `docs/Telemetry-HUD-UI-UX-Plan.md`, Q2). Standard screens (`List`/`Form` rows, sheets) must use Dynamic Type semantic styles (with `.monospacedDigit()` for numeric values).

## 7. MapLibre & GIS Rules
- **Thread Safety:** All map updates (layers/sources) must run on `@MainActor`.
- **Defensive Layering:** Always check whether a source/layer exists before modifying it to prevent crashes during style reloads, and reset all renderer-side diff caches on every style reload (`didFinishLoading` / style identity change).
- **Offline-First:** Prioritize local `.mbtiles` files in the app's `Charts/` storage directory (`ChartStorageLocations.chartsFolderName`). Never skip offline tiles based on external/API metadata; any tile pre-filter must derive exact bounds from the local `.mbtiles` SQLite index and fail open on uncertainty or anti-meridian crossings.
- **Sprite Caches:** Never use `UIColor.description` as an `NSCache` key (dynamic colors embed transient heap pointers). Key sprite caches deterministically by resolved visual traits (`palette`, `userInterfaceStyle`, `displayScale`, `isGloveMode`).
- **120 Hz Map Callbacks:** Avoid per-frame allocations and full-viewport projections in `regionIsChanging`; fail open across `±180°`.

## 8. Architecture & Domain-Driven Design (DDD)
- **MVVM & Global State:**
  - Use `@Observable` ViewModels strictly for local view logic, input validation, or screen-specific formatting.
  - Avoid the Middleman Anti-pattern: views access global read-only state and managers directly via `@Environment`.
  - **PROHIBITED (Inline Allocation):** Never instantiate a ViewModel inside `body` or a routing helper (e.g., `destinationView(for:)`).
  - **Zero-Flicker Init:** ViewModel `init` must be strictly pure (no I/O, DB queries, async `Task`s, or subscriptions—defer those to `.task` or `.onAppear`). When a view owns a ViewModel with injected dependencies or payloads, initialize it in the view's `init` via `_viewModel = State(wrappedValue: MyViewModel(...))`. **PROHIBITED:** lazy `@State private var viewModel: MyViewModel?` initialized in `.onAppear` (causes 1-frame FOUC and breaks navigation transitions).
  - **Reactivity & Hot-Path Hygiene:** Guard `@Observable` mutations with `!=` in 1 Hz+ handlers (`withMutation` notifies even on equal writes). Isolate high-frequency reads (1 Hz GNSS/anchor, 10–120 Hz camera/drag/labels) into small leaf views rather than root views (`ContentView`, sheet roots, HUD wrappers), and store low-frequency flags (e.g., `isActive`) instead of computing them from 60 Hz state. For hot views or non-trivial collections, pre-project/cache derived data (`filter`/`sort`/visual states) on input change rather than inside `body` or `updateUIView`, and evaluate throttles before constructing expensive payloads (e.g., Live Activity `ContentState`).
- **Dependency Injection:** Singletons (`.shared`) are strictly forbidden. Initialize services at the app root inside `AppEnvironment` and inject via `.environment(...)` or direct `init` injection. Never default-instantiate heavy resource-loading services/actors (e.g., `MagneticDeclinationService`) inside ViewModels—inject a shared instance from `AppEnvironment`.
  - **No Fake Optionals:** Never declare custom `EnvironmentKey`/`EnvironmentValues` for `@Observable` classes—inject with `.environment(instance)` and read with `@Environment(MyService.self)` as non-optionals.
  - **Stateless Services (`struct Sendable`):** Expose directly as non-optional properties on `AppEnvironment` (accessed via `@Environment(AppEnvironment.self)`), never via custom `EnvironmentKey`.
- **Framework Isolation:** Third-party and Apple framework types (`CLLocation`, `CLHeading`, `CBPeripheral`, `AVAudioSession`, etc.) must never leak into UI or Domain streams; map them to pure Swift Domain structs (e.g., `NavigationFix`) at the Infrastructure boundary.
  - *Exception:* Importing `CoreLocation` outside `Infrastructure/` is allowed **only** for `CLLocationCoordinate2D`, `CLLocationDegrees`, and `CLLocationCoordinate2DIsValid`.
- **Layer Boundaries:**
  - **`Core/`:** Pure Swift domain entities, value objects, domain errors, formatters, stateless geodesic/math evaluators, and cross-cutting OS/hardware port protocols. Must never import `SwiftUI` or `MapLibre`, and must never depend upward on `App/`, `Features/`, `Services/`, or `Infrastructure/`.
  - **`Services/`:** Stateful `@Observable` domain coordinators, monitoring/recording workflows, and partner subsystems (`GeoGarage`). Co-locate service-scoped DI protocols and partner API/OAuth DTOs inside `Services/<Domain>/` (e.g., `Services/GeoGarage/Models/`).
  - **`Infrastructure/`:** Concrete adapters for CoreLocation, CoreMotion, AVFoundation (`Audio/`), GRDB/SQLCipher (`Persistence/Records/` for `*Record` types), URLSession/URLProtocol, and Keychain/Crypto (partner adapters isolated in `GeoGarage/` subfolders).
  - **`DesignSystem/`:** Strictly domain-agnostic visual tokens, generic controls, styles, and modifiers (`Modifiers/`). Feature HUDs belong in their owning `Features/` modules. Inside `Features/Chart/`, keep MapLibre layer/feature builders in `Renderers/`, sprite factories in `Graphics/`, and interaction/camera logic in `Controllers/`.
- **DDD & Command Navigation:**
  - Nautical domain terms (`Route`, `Router`, `Routing`, `Navigation*`, `Track`, `Waypoint`) are forbidden for **UI navigation plumbing** (e.g., `AppRoute`, `NavigationRouter`, `routePath`). Use UI terms (`CommandDestination`, `commandPath`, `Dispatch`/`Handling`). Destination cases referring to domain screens (`.tracks`, `.waypoints`, `.trackSessionDetail`, etc.) keep their Ubiquitous Language names.
  - **Homogeneous `NavigationStack`:** The Command Panel uses a single `NavigationStack(path: $commandPath)` typed to `[CommandDestination]`. Do not add local route enums or nested `.navigationDestination(for:)` in child views—register all pushable destinations in `PanelManagerViewModel.CommandDestination` and `CommandPanelView.swift`, and push via `NavigationLink(value:)`.
- **Persistence Strategy:**
  - `UserDefaults` / `@AppStorage`: lightweight user preferences only (e.g., Glove Mode, Theme). Never write `UserDefaults`, query Keychain XPC, or query ActivityKit on 1 Hz or per-tile hot paths; debounce persistence and cache read-only hot tokens in memory with atomic invalidation on write/logout.
  - **GRDB / SQLCipher** (`Infrastructure/Persistence/Records/`): structured local persistence and encrypted offline chart data. Preserve `PRAGMA synchronous = FULL` on the main database (`NORMAL` is allowed only on discardable `.tmp` download files) and native SQLCipher `sqlite3_key` handling. Avoid N+1 queries in loops and `ValueObservation` closures (batch child fetches with chunked `IN (...)` ≤ 500), and stream large tables (`track_point` via `Row.fetchCursor`) when decimating or exporting to prevent OOM on multi-week passages.
  - **FileSystem (JSON / GPX):** high-volume streaming buffers and exports (e.g., Track Recording buffer, GPX export).
  - **Cold Launch:** Never block the Main Thread or `SplashView` with disk I/O, unconditional write transactions, or unused offline pack opens; parallelize independent startup loads (`async let`).

## 9. UX & Animations
- **No Pop Glitches:** When popping views from a `NavigationStack`, use `withAnimation(..., completion:)` to clear state only after the dismiss animation finishes.

## 10. Legal & Security
- **Licenses:** Verify App Store compatibility for all dependencies (no GPL contagion). Display map/data source licenses in the UI (MIT, BSD, ODbL).
- **Remote Maps:** Gate distant map sources behind local token verification.

## 11. Location, Background Execution & Sensor Awareness
- **Dynamic Background Privileges:** Never hardcode `allowsBackgroundLocationUpdates = true`. Acquire and release background execution dynamically via the RAII `BackgroundLocationToken` only while a session (e.g., Track Recording, Anchor Watch) is active. Always set `pausesLocationUpdatesAutomatically = false` and `showsBackgroundLocationIndicator = true` while held, and enforce both explicit `invalidate()` and fallback cancellation in `deinit`.
- **Distance Filtering & GNSS Heartbeat:**
  - Direct use of `kCLDistanceFilterNone` is forbidden outside `CoreLocationPositioningService`. Consumers request filtering via `PositioningDistanceFilter` through `requestDistanceFilter(_:for:)` (finest wins; `.unfiltered` beats any distance; never encode "no filter" as `0` or `-1`). Infrastructure stays domain-agnostic and only applies the requested filter.
  - Free navigation uses a distance filter (e.g., 5–10 m) to conserve battery; cached fixes ≥ 15 s old are flagged `.stale`, while silence detection is intentionally off because a quiet stream is indistinguishable from a stationary vessel.
  - **`.unfiltered` exceptions:** Only armed anchor watch (`"AnchorWatch"`, released on disarm) and active route / Go To (`"ActiveNavigation"` via `InstrumentDampingService.setHeartbeatRequested(_:for:)`, released on end) may request `.unfiltered` so the 15 s silence watchdog can detect a frozen GNSS stream on a stationary vessel. Consumers like Track Recording rely on software filtering (`TrackFilters`). Validate observed 1 Hz standstill behavior on real hardware overnight before relying on it at sea. (See `PositioningDistanceFilter.swift` and `InstrumentDampingService.swift` for exact watchdog invariants.)
- **Background Pause Scope:** In `.background`, suspend only screen-only chart projections (`ChartOverlayViewModel`, camera auto-follow) and resync immediately on `.active`; keep `InstrumentDampingService`, `VesselKinematicsService`, and sensor watchdogs active so instruments and alarms are immediately live on wake.
- **Lazy Sensor Hydration:** When a service defers live GPS subscription while inactive (e.g., `AnchorService`), hydrate immediately from the latest fresh fix on activation so degraded-accuracy warnings still appear on a stationary vessel under a distance filter.
- **No Silent Filtering:** Services (Location, NMEA, sensors) must never silently drop degraded data (e.g., poor GPS accuracy), and UI overlays must never apply a deadband that suppresses or delays GPS accuracy polygon updates. Emit all raw/degraded states to the domain so ViewModels warn the user explicitly ("Fix Lost", "Poor Accuracy polygon").

## 12. Agent Behavior
- **Concise Responses:** In chat responses, avoid dumping long code blocks unnecessarily—focus on architectural decisions, clear specs, and concise summaries (edit files directly when implementing).
- **Intentional "Why" Comments:** When implementing a non-obvious UX, domain, or safety constraint, add a brief, factual English comment in place explaining *why* it exists so future agents or developers do not revert it. Never narrate obvious code.

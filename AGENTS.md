# Agent Rules for Alcyone Sillage

## 1. Core Philosophy: The Marine Environment
Not a land-based app: the UI must work in rough seas, with wet fingers, vibrations, and high glare.
- **Safety First:** Precision and reliability over aesthetics or optimization. Never trade safety barriers, sensor liveness, offline chart availability, or persistence durability for battery or speed. Product-level non-negotiable guarantees live in `SAFETY_INVARIANTS.md`—read the relevant sections before planning, coding, or auditing any domain.
- **Product Excellence:** Do the best possible job with the platform capabilities available whenever there is no negative trade-off (e.g., flushing state on termination hooks, surfacing clear status/countdowns, handling edge cases cleanly)—never settle for "good enough" when a more reliable experience is practically free.
- **Fitts's Law:** Large touch targets (Glove Mode) are mandatory for critical actions.
- **Progressive Disclosure:** Display only what is vital for the current context.
- **Priority:** `Safety > correctness & accuracy > architecture > battery & performance > polish & style`.
  - **Safety** means alarms fire reliably, downloaded/local charts render offline, degraded or stale sensors never masquerade as live data, and critical alerts are never blocked.
  - **Architecture** stays above battery/performance because brittle shortcuts turn into safety and correctness bugs.
  - **Battery** is still a real marine constraint (never leave unfiltered GNSS, background chart rendering, or idle polling running unnecessarily); deliberate battery trade-offs that affect behavior (e.g., the §11 free-navigation distance filter) must be approved and documented explicitly—do not "fix" them.
- **Ask, Don't Bypass:** If a rule blocks the task or seems wrong for the case, ask the user instead of working around it.

## 2. Build, Test & Project Workflow
- **Project:** `Sillage.xcodeproj`, scheme `Sillage` (targets `Alcyone Sillage`, `SillageWidgets` for the anchor Live Activity, `SillageTests`), Xcode 26+ (Swift 6.2 compiler, Swift 6 language mode) / iOS 18.6+.
- **Scope:** All rules apply to `Sillage/`, `SillageWidgets/`, and `SillageTests/`, except:
  - `SillageWidgets/`: `@Environment`/`AppEnvironment` injection and `MarineTheme` component rules do not apply (WidgetKit has its own graph).
  - Tests: oracles may compute expected values with hand-written formulas (e.g., `* .pi / 180`) to stay independent from the code under test.
- **Layouts:** Standard iPhones are portrait-only; do not design or test iPhone landscape. Landscape-shaped screens come only from the iPad (all orientations, resizable windows) and the iPhone Duo inner screen. Per-screen panel presentation lives in `PanelPresentation`.
- **Synchronized Folders:** `Sillage/`, `SillageWidgets/`, and `SillageTests/` are `PBXFileSystemSynchronizedRootGroup`s: adding or moving Swift files updates targets—do not hand-edit `project.pbxproj` for that.
- **Secrets:** `Secrets.xcconfig` is local and gitignored (from `Secrets.sample.xcconfig`). Never commit, print, or expose credentials.
- **Tests:**
  - Swift Testing for new tests; `XCTest` only when an API or suite requires it. Unwrap with `#require` / `XCTUnwrap`.
  - `swift-clocks` (`TestClock`) for time-based tests; test time-bounded caches with an advancing clock across write/read boundaries.
  - Changes to domain math, sensor handling, or alarm logic ship with tests for the relevant edges (e.g., `±180°`, poles, zero/`nil` SOG, stale or missing fixes, degraded accuracy). Alarm logic is tested on the "alarm fires" path, not only the happy path. Fix a bug by first writing a test that reproduces it; for bugs crossing layer boundaries, shared thresholds, or state machines, also add invariant/matrix tests across the real service chain (do not mask cross-layer threshold gaps with mocks).
- **Definition of Done (code changes):** the project builds, tests pass, and the license check passes:
  - `xcodebuild -project Sillage.xcodeproj -scheme Sillage -destination 'platform=iOS Simulator,name=<an available iPhone, e.g. iPhone 18 Pro>' test`
  - `swift Scripts/check_license.swift --check`
  - If behavior can only be confirmed on real hardware (GNSS standstill, background execution, audio alarms), tell the user instead of claiming it is verified.
- **Formatting:** Follow `.editorconfig` (2 spaces, UTF-8, LF, final newline, no trailing whitespace); MIT header on new Swift files.
- **Commits:** One English line, no body, no AI attribution.

## 3. Swift 6 & Concurrency
- **Concurrency:** Strict Swift 6 with `SWIFT_APPROACHABLE_CONCURRENCY = YES` (`NonisolatedNonsendingByDefault`). `@MainActor` on UI ViewModels; `Task` over `Timer`. Plain `nonisolated async` methods inherit the caller's `@MainActor`, so mark disk I/O, compression, crypto, and heavy parsing `@concurrent` (or isolate them in an `actor`).
- **State:** `@Observable`. Never `Combine`, `ObservableObject`, or `@Published`.
- **Synchronization:**
  - `actor` for state with a lifecycle, I/O, or async work.
  - `Mutex` (`Synchronization`) for small state accessed synchronously (counters, caches, flags, test mocks). Do not make APIs `async` just to fit an actor: actors re-enter across `await`, which adds interleaving bugs.
  - Never `DispatchQueue`, `NSLock`, or `os_unfair_lock`. `OSAllocatedUnfairLock` is replaced by `Mutex` in new code; migrate existing uses when you touch them. *Exception:* `DispatchQueue` only where an Apple API mandates one (e.g., `DispatchSource.makeFileSystemObjectSource`).
- **Task Lifecycle** (goal: deterministic `deinit` and timely release of resources such as GPS tokens):
  - Prefer structured concurrency: `.task`, `async let`, `TaskGroup`.
  - **Long-lived unstructured tasks** (`for await`, polling/sleep loops, stream observers) in a reference type are stored and cancelled in `stop()`/`invalidate()` and in `deinit`. Re-acquire `self` weakly on each loop iteration—never `guard let self` once at the top of the task, which retains `self` for the task's lifetime.
  - **Cancelling in `deinit`:** `@MainActor` classes use `isolated deinit` (no `nonisolated(unsafe)` task handles). Non-isolated types keep task handles in a `Mutex`.
  - **Short tasks** may capture `self` strongly only if bounded and brief (no network waits or slow I/O) and the owner holds no critical resource; otherwise treat them as long-lived.
  - **Escaping closures** stored by another object (MapLibre delegates, CoreLocation handlers, observers) use `[weak self]`.
  - **Struct views:** when a `Task` in a view holds `@Observable` dependencies across an `await`, move the action into a private method with local bindings (`let service = self.service`) before starting the `Task`.
- **Localization:** `Localizable.xcstrings` source language is `"en"`. Use `LocalizedStringKey` for view literals; `String(localized:)` only outside views or for components that do not take `LocalizedStringKey`. Logs and comments in English.

## 4. Errors & Idiomatic Swift
- **No forced unwraps or casts:** no postfix `!`, `try!`, `as!`, or `T!`. Use `if let`, `guard let`, `as?`, or `throw` (`!flag` and `!=` are fine).
- **Nil over sentinels:** return `nil` for invalid data (negative radius, failed parsing, invalid SOG/coordinates); never `0`, `-1`, `""`. Map Apple sentinels (e.g., `CLLocation` `-1.0` course/speed) to `nil` at the Infrastructure boundary. Validate coordinates with `CLLocationCoordinate2DIsValid`, never just `.isFinite`.
- **Angles:** no unbounded `while` loops. For `[0, 360)`: `truncatingRemainder(dividingBy: 360)`, add `360` if negative, then map a result `>= 360` (float rounding of tiny negatives) to `0`. For `[-180, 180]`: `remainder(dividingBy: 360)`. Do this inside the bearing/heading types (§5), not at call sites.
- **`nil` or `throw`:** `nil` when the caller can only do one thing with a failure (skip, show "unavailable"); `throw` when the caller must react to the cause or surface it (GPX parsing, DB writes, NMEA loss). No `Result` or error-enum return values.
- **Typed throws** (`throws(E)`) only when errors come from one domain and callers handle each case (e.g., a parser); untyped `throws` across layers that aggregate errors.
- **Logging:** never `print()`. Use only the static `os.Logger`s in `Sillage/Core/Logger+Sillage.swift` (reuse categories; no local `Logger`). Mark non-PII values `privacy: .public` so Console does not show `<private>`.

## 5. Physical Units & Nautical Semantics
- **Measurement:** never raw `Double`/`Float` for physical quantities in domain logic; use `Foundation.Measurement`. No hand-written conversions (`* .pi / 180`).
- **Semantic types:** `Measurement` catches unit mix-ups, not meaning mix-ups. In new APIs and in signatures you are already changing (do not refactor unrelated code for this), the types must distinguish **true vs magnetic** bearings/headings, **COG vs HDG**, and **SOG vs STW**. Use `Core/` value types (may wrap `Measurement`, own normalization) so a magnetic heading passed as a true bearing fails to compile; convert through one explicit declination-aware function. Before creating one, check `Core/` for an existing type. (Why: true/magnetic confusion is a classic navigation safety error.)
- **Hot paths** (`didUpdateLocations`, NMEA parsing): avoid `.converted(to:)`. Pre-compute thresholds in the sensor's base unit at init, wrap incoming values once, compare `Measurement`s directly.
- **Boundary:** domain, ViewModels, and formatters work with `Measurement`/semantic types. Extract `.value` only where an API needs a raw number: persistence, serialization, external frameworks (GRDB, GPX/JSON, MapLibre), trig functions, SwiftUI initializers taking a `Double` (e.g., `Angle.degrees(_:)`, `Gauge`).

## 6. Design System (`MarineTheme`)
- **Primitives:** no hardcoded frames or font sizes—use `MarineTheme` tokens (add one if missing), `.marineFont(_:)`, `.marineListCell()` on every `List`/`Form` row, `MarineButtonStyle()` / `MarineFABStyle()`.
- **Glove Mode:** actionable elements respect `marineTheme.isGloveMode` (min 66 pt target, hit radii, gesture thresholds). It governs motor ergonomics only and never scales typography (Dynamic Type does).
- **Navigation bar:** declare actions with `.marineScreenActions(_:)`, not `.toolbar`; use `MarineCloseButton` for hand-declared bars. No custom shape/background on bar buttons (the system bar draws its own, and iOS will not move custom views into the iPhone Duo side column). Bar buttons keep system sizing (~48 pt) in Glove Mode, back button included; do not move them to a bottom bar (larger substitutes hid content on half-height sheets).
- **Exception (HUD targets):** `VitalTelemetryHUD` / `MarineTelemetryHUDCard` is exempt from Glove Mode (edit mode included): 44 pt minimum targets, fixed 4-column portrait grid (~65 pt cells on a 375 pt iPhone) so instruments stay in predictable positions.
- **Exception (compact typography):** the HUD, cockpit spotlight, and compact instrument overlays (`.instrument*`, `.hud*`, `.spotlight*`) keep `.dynamicTypeSize(.large)` so cells do not overflow or cover the chart (HUD compensates with `accessibilityShowsLargeContentViewer`).
- **Accessibility:**
  - **VoiceOver:** not supported (the chart is purely visual). Only give icon-only buttons an `.accessibilityLabel` (serves Voice Control, Large Content Viewer, UI tests). No other VoiceOver-specific work.
  - **Dynamic Type:** standard screens (`List`/`Form` rows, sheets) use semantic styles (`.monospacedDigit()` for numbers). If a dense layout breaks at very large sizes, cap it with `.dynamicTypeSize(...DynamicTypeSize.accessibility2)` rather than redesigning.

## 7. MapLibre & GIS
- **Threading:** all layer/source updates on `@MainActor`.
- **Defensive layering:** check a source/layer exists before modifying it; reset all renderer diff caches on every style reload (`didFinishLoading` / style identity change).
- **Offline-first:** prioritize local `.mbtiles` in `Charts/` (`ChartStorageLocations.chartsFolderName`). Never skip offline tiles based on external/API metadata; tile pre-filters derive exact bounds from the local `.mbtiles` index and fail open on uncertainty or anti-meridian crossings.
- **Symbol scale:** icon and label sizes in `Renderers/` and `Graphics/` go through one chart-symbol scale factor defined once in `Features/Chart/` (not `DesignSystem/`, which is domain-agnostic); never hardcode them. (Why: a chart-symbol size setting, independent of Dynamic Type and Glove Mode, is planned.)
- **Sprite caches:** never key an `NSCache` with `UIColor.description` (dynamic colors embed heap pointers). Key by resolved traits: `palette`, `userInterfaceStyle`, `displayScale`, `isGloveMode`, symbol scale.
- **120 Hz callbacks:** no per-frame allocations or full-viewport projections in `regionIsChanging`; fail open across `±180°`.

## 8. Architecture & DDD
- **MVVM:**
  - `@Observable` ViewModels only for local view logic, input validation, or screen formatting. Views read global state and managers directly via `@Environment` (no middleman ViewModel).
  - Never instantiate a ViewModel in `body` or a routing helper (e.g., `destinationView(for:)`).
  - **Zero-flicker init:** ViewModel `init` is pure (no I/O, queries, `Task`s, subscriptions—use `.task`/`.onAppear`). A view owning a ViewModel with dependencies or payloads initializes it in its `init` via `_viewModel = State(wrappedValue: …)`, never a lazy optional set in `.onAppear` (1-frame FOUC, broken transitions). SwiftUI keeps only the first instance: later view inits allocate and discard one (hence pure init), and a changed payload does not reach it—add `.id(payloadIdentity)` or forward with `.onChange(of:)`.
  - **Hot paths:** guard `@Observable` writes with `!=` in 1 Hz+ handlers (`withMutation` notifies on equal writes). Read high-frequency state (1 Hz GNSS/anchor, 10–120 Hz camera/drag/labels) in small leaf views, not roots (`ContentView`, sheet roots, HUD wrappers); store low-frequency flags (`isActive`) rather than deriving them from 60 Hz state. Pre-compute derived collections (`filter`/`sort`/visual states) on input change, not in `body`/`updateUIView`; check throttles before building expensive payloads (e.g., Live Activity `ContentState`).
- **Dependency injection:**
  - No singletons of our own (`static let shared`). Apple singletons (`URLSession.shared`, `AlarmManager.shared`, …) only inside `Infrastructure/` adapters behind a protocol.
  - `AppEnvironment` builds services at the app root and injects each via `.environment(...)` or `init`. Views and ViewModels depend on the services they use, not on `AppEnvironment` as a whole (except stateless services below).
  - Never default-instantiate heavy services/actors (e.g., `MagneticDeclinationService`) inside ViewModels—inject the shared instance.
  - No custom `EnvironmentKey` for `@Observable` classes: `.environment(instance)` + non-optional `@Environment(MyService.self)`.
  - Stateless `struct Sendable` services are non-optional properties of `AppEnvironment` (read via `@Environment(AppEnvironment.self)`).
- **Framework isolation:** framework types (`CLLocation`, `CLHeading`, `CBPeripheral`, `AVAudioSession`, …) never leak into UI or domain streams; map them to domain structs (e.g., `NavigationFix`) in Infrastructure. Outside `Infrastructure/`, `CoreLocation` may be imported only for `CLLocationCoordinate2D`, `CLLocationDegrees`, `CLLocationCoordinate2DIsValid`.
- **Layers:**
  - **`Core/`:** pure domain entities, value objects, errors, formatters, stateless geodesic/math, OS/hardware port protocols. Never imports `SwiftUI`/`MapLibre` or depends on `App/`, `Features/`, `Services/`, `Infrastructure/`.
  - **`Services/`:** stateful `@Observable` coordinators, monitoring/recording workflows, partner subsystems (`GeoGarage`); service DI protocols and partner DTOs live in `Services/<Domain>/` (e.g., `Services/GeoGarage/Models/`).
  - **`Infrastructure/`:** adapters for CoreLocation, CoreMotion, AVFoundation (`Audio/`), GRDB/SQLCipher (`Persistence/Records/` for `*Record`), URLSession/URLProtocol, Keychain/Crypto (partner adapters in `GeoGarage/` subfolders).
  - **`DesignSystem/`:** domain-agnostic tokens, controls, styles, modifiers (`Modifiers/`). Feature HUDs live in their `Features/` module. In `Features/Chart/`: layer builders in `Renderers/`, sprite factories in `Graphics/`, interaction/camera in `Controllers/`.
- **Cohesion over file size:** Choose file and type boundaries strictly by domain responsibility, never by line count—do not extract artificial files or widen `private` state to `internal` to keep a file short. Treat ~1,000 lines in production files (by resulting size) as a signal to check for mixed responsibilities: make small edits in place, and before a large addition in or pushing a file past ~1,000 lines, ask the user whether to refactor first or grow it in place. For test files past ~1,200 lines, add new topics in a dedicated `<Subject><Topic>Tests.swift` file (without asking first), extracting shared mocks/factories into `<Subject>TestSupport.swift` when needed.
- **Command navigation:**
  - Nautical terms (`Route`, `Router`, `Routing`, `Navigation*`, `Track`, `Waypoint`) are forbidden for UI navigation plumbing (`AppRoute`, `routePath`…); use `CommandDestination`, `commandPath`, `Dispatch`/`Handling`. Destination cases for domain screens (`.tracks`, `.waypoints`, `.trackSessionDetail`) keep domain names.
  - The Command Panel has one `NavigationStack(path: $commandPath)` typed `[CommandDestination]`. No local route enums or nested `.navigationDestination(for:)`: register destinations in `PanelManagerViewModel.CommandDestination` and `CommandPanelView.swift`, push with `NavigationLink(value:)`.
- **Persistence:**
  - **`UserDefaults`/`@AppStorage`:** lightweight preferences only. Never write `UserDefaults`, query Keychain, or query ActivityKit on 1 Hz or per-tile paths; debounce writes, cache hot read-only tokens in memory with atomic invalidation on write/logout.
  - **GRDB/SQLCipher** (`Infrastructure/Persistence/Records/`): keep `PRAGMA synchronous = FULL` on the main database (`NORMAL` only on discardable `.tmp` downloads) and native SQLCipher `sqlite3_key`. No N+1 queries in loops or `ValueObservation` (batch with chunked `IN (...)` ≤ 500). Stream large tables (`track_point` via `Row.fetchCursor`) when decimating/exporting (multi-week passages would OOM).
  - **Files (JSON/GPX):** high-volume streaming buffers and exports (Track Recording buffer, GPX export).
  - **Cold launch:** never block the main thread or `SplashView` with disk I/O, unconditional write transactions, or unused offline pack opens; parallelize independent loads (`async let`).

## 9. UX & Animations
- When popping from a `NavigationStack`, clear state in `withAnimation(..., completion:)` after the dismiss animation finishes.

## 10. Legal & Security
- **Licenses:** dependencies must be App Store compatible (no GPL). Show map/data licenses in the UI (MIT, BSD, ODbL).
- **Remote maps:** gate remote map sources behind local token verification.

## 11. Location, Background & Sensors
- **Background privileges:** never hardcode `allowsBackgroundLocationUpdates = true`. Hold the RAII `BackgroundLocationToken` only while a session (Track Recording, Anchor Watch) is active; while held, `pausesLocationUpdatesAutomatically = false` and `showsBackgroundLocationIndicator = true`. Release via explicit `invalidate()` plus fallback in `deinit`.
- **Distance filter & heartbeat:**
  - `kCLDistanceFilterNone` only inside `CoreLocationPositioningService`. Consumers call `requestDistanceFilter(_:for:)` with `PositioningDistanceFilter` (finest wins; `.unfiltered` beats any distance; never encode "no filter" as `0`/`-1`). Infrastructure only applies the request.
  - Free navigation keeps a 5–10 m filter for battery. This respects Safety First: fixes ≥ 15 s old are flagged `.stale`, and silence detection is off because a quiet stream is indistinguishable from a stationary vessel.
  - Only armed anchor watch (`"AnchorWatch"`, released on disarm), active route/Go To (`"ActiveNavigation"` via `InstrumentDampingService.setHeartbeatRequested(_:for:)`, released on end), and track recording while awaiting its first fix (`"TrackRecording"` during `.waitingForFix`, relaxed on the first fix) may request `.unfiltered`, so the silence watchdog can detect a frozen GNSS stream or recover a stationary vessel. Track Recording otherwise uses software filtering (`TrackFilters`). Watchdog invariants: `PositioningDistanceFilter.swift`, `InstrumentDampingService.swift`.
- **Background pause:** in `.background`, suspend only screen-only projections (`ChartOverlayViewModel`, camera auto-follow) and resync on `.active`; keep `InstrumentDampingService` and watchdogs running so instruments and alarms are live on wake.
- **Lazy hydration:** a service that defers GPS subscription while inactive (e.g., `AnchorService`) hydrates from the latest fresh fix on activation, so degraded-accuracy warnings appear on a stationary vessel.
- **No silent filtering:** sensors (location, NMEA) never drop degraded data, and overlays never deadband GPS accuracy polygon updates. Emit degraded states so ViewModels warn explicitly ("Fix Lost", poor-accuracy polygon).

## 12. Agent Behavior & Verification Workflow
- **Concise responses:** no unnecessary long code dumps in chat; focus on decisions, specs, and summaries (edit files directly).
- **"Why" comments:** for non-obvious UX, domain, or safety constraints, add a brief factual English comment explaining why, so it is not reverted. Never narrate obvious code.
- **Failure-mode questions first:** when clarifying requirements with the Product Owner before planning or coding, explicitly ask about degraded/failure scenarios in plain language (GPS loss/return, degraded accuracy, offline/expired auth, muted alarms, background/kill, iPhone vs iPad)—not only happy-path behavior.
- **Invariant + sibling-path rule (no band-aid fixes):** when fixing a behavioral bug or changing state transitions, thresholds, or safety/persistence guards, (1) state the violated or affected invariant in one sentence from `SAFETY_INVARIANTS.md` (or state "none" if none applies, and propose adding one to the Product Owner if a new safety/data guarantee was uncovered), (2) audit *every* sibling path and upstream/downstream layer that constructs, mutates, or displays that state (even outside the immediate diff)—if you uncover a **pre-existing violation outside your current task scope**, report it explicitly to the Product Owner instead of silently expanding your diff or silently ignoring it, and (3) prefer explicit state enums and a single source of truth for thresholds over scattered booleans or duplicated layer checks.
- **Audits & Coder–Auditor disputes:**
  - Never limit an audit to the `git diff`: check sibling paths, callers, cross-layer seams, and `SAFETY_INVARIANTS.md`. On multi-phase work, run a final cross-phase domain integration audit after the last phase.
  - A **critical finding** means a `SAFETY_INVARIANTS.md` violation, crash, background-privilege leak, silent data loss/corruption, or concurrency race (not style or architecture preference).
  - Never withdraw a critical finding on prose pushback alone: settle technical disagreements with an executable test on the real chain (for simulator-impossible hardware paths such as AlarmKit, real GNSS, or OS background wakeups, document real-device verification per §2 instead of blocking on a simulator test), and escalate product behavior disagreements to the Product Owner as a concrete step-by-step marine scenario (Option A vs Option B).

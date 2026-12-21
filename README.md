# Alcyone Sillage

**Alcyone Sillage** is an open-source, offline-first marine chart plotter for iPad and iPhone, built natively with Swift 6 and SwiftUI.

Designed for real conditions at sea — wet fingers, motion, glare, and zero connectivity — Sillage prioritizes reliability, legibility, and safety over visual clutter.

> [!CAUTION]
> **Navigation Safety Disclaimer**
> Alcyone Sillage is a navigation aid and is **not** a certified Electronic Chart Display and Information System (ECDIS). Never rely on it as your sole means of navigation. Always maintain a proper lookout and cross-check with official up-to-date nautical charts and instruments.

---

## Features

### Charts & Cartography
- **MapLibre GL Native** rendering engine with defensive layer management.
- **Offline-first local charts**: drop `.mbtiles` files into the app's `Charts/` directory for automatic discovery.
- **OpenSeaMap** overlay and **GeoGarage** raster chart streaming & encrypted offline packages (OAuth2 PKCE + SQLCipher).
- **Chart tools**: interactive bearing/distance measurement tool, point inspection callout, vessel symbol with COG vector projection, GPS horizontal accuracy polygon, and **WMM-2025** magnetic declination.

### Navigation & Routing
- **Waypoints**: crosshair placement, manual coordinate input, and magnetic snapping.
- **Multi-point Routes**: draft on-chart with large gloved controls, reorder/insert/reverse/duplicate points, and manage linked waypoints safely.
- **Unified Active Navigation (`Go To` & Routes)**: great-circle `BRG`, `RNG`, `XTE`, `VMG`, and `TTG` calculations, arrival-radius auto-advance, and crash-resilient state persistence.

### Watchkeeping & Safety
- **Anchor Watch**: drop and adjust anchor position and swing radius, background GNSS heartbeat watchdog, and audible/local drag alarms.
- **Barometer**: live atmospheric pressure, historical pressure chart, and pressure-drop alerts.
- **Checklists**: reusable templates and active watch/pre-departure checklist sessions.
- **Track Recording**: crash-resilient background GPS recording with software filtering and native GPX export.

### Marine Ergonomics & Telemetry
- **Customizable Telemetry HUD**: 4-column vital instrument bar + swipeable spotlight view, damped sensor readings, astronomical twilight/sunrise/sunset, and device status.
- **Glove Mode (`MarineTheme`)**: dynamically scales interactive touch targets to 66 pt for rough-sea ergonomics, paired with adaptive iPhone bottom sheets and iPad trailing drawers.
- **No silent degradation**: poor or stale GNSS fixes are explicitly surfaced in the UI rather than silently dropped.

---

## Tech Stack & Architecture

- **Platform**: iOS 18.6+ (iPad & iPhone)
- **Language & Concurrency**: Swift 6 strict concurrency (`@MainActor`, `actor`, `Task`), `@Observable` state management (no `Combine`)
- **Physical Units**: strict `Foundation.Measurement` typing across all domain logic (no raw `Double` quantities)
- **Persistence**: GRDB (local SQLite storage with iOS file protection) and SQLCipher (decryption of encrypted GeoGarage offline chart packages)
- **Mapping**: MapLibre GL Native (`6.31.0`)

### Project Structure

```text
Sillage/
├── App/            # Entry point, AppEnvironment DI container, lifecycle bootstrap
├── Core/           # Pure Swift domain models, geodesic math, formatters, hardware/OS ports
├── Services/       # Stateful @Observable domain coordinators & GeoGarage subsystem
├── Infrastructure/ # CoreLocation, CoreMotion, AVFoundation, GRDB/SQLCipher, Keychain, Network
├── DesignSystem/   # Domain-agnostic MarineTheme, typography, button/toggle styles, modifiers
├── Features/       # SwiftUI views & ViewModels (Chart, Navigation, Anchor, Barometer, Tracking, Telemetry, Checklist, Offline, Settings)
└── Resources/      # WMM-2025 coefficients, chart styles, alarm sounds, third-party licenses
```

Architectural conventions and safety invariants are documented in [`AGENTS.md`](AGENTS.md).

---

## Getting Started

Requires **Xcode 26.1+** (Swift 6.2, iOS 26.1 SDK) and targets **iOS 18.6+**.

Copy [`Secrets.sample.xcconfig`](Secrets.sample.xcconfig) to `Secrets.xcconfig` before building:
```bash
cp Secrets.sample.xcconfig Secrets.xcconfig
```
Leave `GEOGARAGE_CLIENT_ID` empty to use local `.mbtiles` charts and OpenSeaMap, or set a GeoGarage OAuth2 client ID to enable GeoGarage sign-in and streaming. Then open `Sillage.xcodeproj` and build the `Sillage` scheme.

---

## Roadmap

- XTE alarms & GPX route import/export (`<rte>` / `<rtept>`)
- Day / Night display mode
- Vector ENC charts (S-57 / MVT)
- NMEA over Wi-Fi & AIS
- Offline weather (GRIB) & tide calculations

---

## Credits & Third-Party Licenses

Full license texts for shipped dependencies and data sources are included in [`Sillage/Resources/Licenses/`](Sillage/Resources/Licenses/):
- [MapLibre Native](https://maplibre.org/) (BSD-2-Clause)
- [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT)
- [SQLCipher](https://www.zetetic.net/sqlcipher/) (BSD-3-Clause)
- [OpenSeaMap](https://www.openseamap.org/) (ODbL)
- [World Magnetic Model (WMM-2025)](https://www.ncei.noaa.gov/products/world-magnetic-model) (Public Domain)
- [swift-clocks](https://github.com/pointfreeco/swift-clocks) (MIT, tests only)

---

## License

Released under the [MIT License](LICENSE). Copyright © 2026 Alcyone.

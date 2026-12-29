# Product Safety Invariants — Alcyone Sillage

**Version:** 2

This document defines Alcyone Sillage's **non-negotiable, platform-agnostic product guarantees** in plain nautical and product language (no OS or implementation details).
Engineering priorities and agent workflow rules live in each repository's `AGENTS.md`.

> **Admission criterion:** only guarantees that affect **safety at sea**, **alarm / sensor / offline-chart reliability**, **skipper trust in critical states**, or **silent data loss or corruption** belong here—never routine UI/UX bugs.
> **Golden rule:** if a change, optimization, or fix violates any guarantee below—even in an edge case—the code is wrong. Only the Product Owner may relax or amend an invariant (bumping `Version`); agents must never weaken one to make a test pass. When unsure about expected behavior at sea, ask the Product Owner using a concrete marine scenario.

---

## 0. Cockpit Reliability & Skipper Trust

- **Screen never auto-sleeps:** while Sillage is open in the foreground, the device screen must never automatically dim or lock.
- **Always tell the skipper what is happening and what happens next:** on safety-critical monitoring states (anchor watch, weather alarms, GPS loss or degradation, or active alarm countdowns such as awaiting a fix before alarming in 60 s), the UI must clearly explain the current state and upcoming action—never leave the skipper guessing whether protection is still active.

---

## 1. Anchor Watch & Critical Alarms

*(Terminology: **anchor alarm** = any active watch alarm — drag, poor GPS accuracy, or lost GPS; **drag alarm** = vessel physically outside the guard circle.)*

- **No silent dead zone & no silent visible drag:** while anchor watch is armed, Sillage must never display the vessel outside the guard circle without an active (or user-silenced) anchor alarm. A **drag alarm** must trigger within **seconds** (never minutes); an **accuracy alarm** or **GPS-loss alarm** must cover every accuracy/signal regime where position cannot be trusted, with no silent gap between layers.
- **Bounded signal-silence watchdog:** if the GPS stops delivering fresh fixes without reporting an error ("GPS silence"), the UI must show a clear awaiting-fix status/countdown and trigger a GPS-loss anchor alarm within **≤ 60 s**.
- **Real dragging always overrides a muted GPS alarm:** if the skipper silences a "poor GPS accuracy" or "GPS signal lost" anchor alarm, and GPS later recovers while the vessel is outside the circle, a **drag alarm** must immediately trigger (siren unmuted + alert screen presented).
- **No hidden pre-mute:** silencing from the Lock Screen or a notification after an alarm has already auto-resolved or been re-armed must never arm a hidden mute that silences the next real anchor alarm.
- **No false auto-resolution:** an active anchor alarm must never auto-resolve on degraded GPS data or a single noisy fix inside the circle—only on sustained, accurate fixes back inside the circle.
- **Safe pending anchor drop:** dropping anchor without a fresh, accurate fix must wait for a live, accurate fix—never silently anchoring the circle at a stale or inaccurate position.
- **No false sense of security at arming:** arming an anchor watch with missing or degraded permissions or system settings (continuous background or precise location, disabled device location services, notifications, full-screen critical alarms, battery/background execution restrictions, muted alarm volume, or Do Not Disturb modes that block alarms) must warn the skipper explicitly.
- **Survival across app termination & device reboot:** an armed anchor watch—and any active, unmuted anchor alarm—must survive UI dismissal, app-switcher swipe, or OS process termination and resume monitoring/alerting automatically on background restart or app relaunch; if a device reboot interrupts an armed watch, the skipper must be alerted audibly as early as the operating system permits (immediately upon boot—even before PIN unlock—where supported by the OS, or immediately upon first unlock/relaunch) so protection is never dropped silently.
- **Critical alert screen always wins:** when an anchor alarm triggers, the full-screen red alert must always appear—never blocked by an open sheet, a side/floating panel (across phone, tablet, or foldable layouts), an adjustment HUD, or a notification deep-link.
- **No stale reassuring distance:** when GPS signal is lost during anchor watch, the UI must never show the last known distance to the anchor as if the vessel had not moved.
- **Reliable silencing & background fallback:** silencing an active anchor alarm from the Lock Screen (even after OS process termination, before any UI mounts) must reliably silence the siren and update the Lock Screen watch display with no phantom re-trigger on relaunch. Conversely, if background alarm audio or full-screen system alarm presentation fails or is unauthorized, a high-priority system notification must still be delivered at the highest authorized interruption level—without ever playing overlapping double sirens across audio and notification channels.
- **Disarming is always reachable:** even if Location permission is revoked while an anchor watch is active, the skipper must still be able to open the Anchor Watch screen to disarm or silence the alarm.
- **Background liveness & clean release:** while anchor watch is armed (or a track is recording), GPS monitoring must stay alive in the background without OS auto-pause or idle/power-saving policies suspending it; once disarmed/stopped, all background monitoring and wake privileges must be released immediately to preserve battery.

---

## 2. Instruments, Telemetry & GPS Accuracy

- **Never invent or freeze COG:** whenever the OS/sensor provides no valid course (for any reason—GPS lost, stale fix, vessel stopped, or course missing past the short damping window), the HUD and Spotlight must display `---` (never an old heading in active color), and Course-Up mode must never rotate the chart to a stale heading.
- **No stale live navigation telemetry:** whenever GPS is lost or stale (including GPS silence), GPS-derived telemetry—SOG, COG, and active-route metrics (BTW, RNG/DTW, XTE, TTG/ETA)—must never remain displayed as live values; every invalidating path must clear them uniformly and display layers must verify GPS/movement validity before rendering.
- **Truthful GPS accuracy circle:** the GPS accuracy circle on the chart must always reflect real accuracy changes, even while the vessel is stationary at anchor or in port (no movement deadband may freeze it).
- **Zero True / Magnetic confusion:** true bearing/heading, magnetic bearing/heading, COG, and HDG must never be mixed or converted without explicit magnetic declination.

---

## 3. Offline Charts (MBTiles & GeoGarage)

- **Downloaded & local charts stay available offline with pixelated overzoom:** as long as the user has not explicitly removed their account from the device, all downloaded GeoGarage charts and imported local `.mbtiles` charts must remain available without internet access or a valid OAuth token. Zooming past a downloaded chart's native zoom level must keep rendering a local digital (pixelated) overzoom from the nearest cached ancestor tile—never blank/empty tiles. *(Online-only charts that were not downloaded are not expected to load offline.)*
- **Explicit confirmation & clean removal on logout:** removing/signing out of a GeoGarage account requires explicit user confirmation that they accept losing access to their downloaded charts; once confirmed, all active and queued downloads must be cancelled and downloaded GeoGarage charts (never user-imported local charts) deleted automatically, with no unreadable remnants written afterward.
- **Reliable local chart persistence:** imported local charts must survive app restarts and OS storage pressure on real device storage (including case-sensitive filesystems) regardless of filename case (e.g. `.mbtiles`, `.MBTiles`, `.MBTILES`) or valid special characters, with no silent fallback to an online chart.
- **Safe imports and updates:** a corrupted or invalid file must not break chart selection or become undeletable, and a failed import or update must never destroy an already valid local chart.
- **Resilient download queue:** transient network drops, background execution timeouts, or OAuth token expiration must never permanently freeze the download queue, silently discard a pending server package, or silently download the wrong chart layer.

---

## 4. Navigation, Routes, Waypoints & Chart

- **North-Up always means North at the top (`0°`):** switching to North-Up from Course-Up or Free mode must immediately reset chart rotation to `0°`, even without an active GPS fix.
- **Manual route commands respect skipper intent:** starting a route, going to the previous waypoint, reversing a route, or starting a Direct To must never immediately auto-advance past the chosen waypoint or cancel the route simply because the vessel is already inside the arrival radius.
- **Active navigation target & route lock:** while a Go To is active on a waypoint, that waypoint must never be deleted, moved, or hidden on the chart; likewise, while a route is actively being navigated, that route must never be deleted, hidden, or have its geometry modified (including moving any waypoint linked to it)—the skipper must stop active navigation first so live guidance and cross-track reference are never dropped or shifted by accident.
- **Route integrity on waypoint edits and deletion:** deleting a waypoint linked to a saved or active route must never break or shorten the route (the route point keeps its coordinates as a standalone point); moving or editing a linked waypoint must always preserve route validity.
- **Anti-meridian (`±180°`) continuity:** across the date line, camera framing, offline zone selection, routes, tracks, COG vector, ruler, and circles must cross `±180°` cleanly without drawing lines backward around the globe or flipping hemispheres.
- **Crosshair picker accuracy:** confirming a position via crosshair (anchor, waypoint, route builder) must save the exact coordinate visible under the crosshair at confirmation time, not a lagging throttled value.

---

## 5. Barometer & Weather Alarms

- **Sensitivity lowers the trigger threshold; it never caps severity:** a severe pressure drop (Gale / Storm) must always escalate to its true severity level, regardless of the chosen sensitivity setting.
- **Immediate settings response & clean gap recovery:** toggling weather alarms or changing sensitivity must update the displayed alert immediately, and gaps in sensor readings must reset prior notification state so the next severe drop is never silently suppressed.
- **Calibration never creates a fake storm:** adjusting the barometric sensor offset must never inject a false pressure drop into history or trigger false weather alarms.
- **Always accessible when sensor or permissions are unavailable:** even if sensor/motion or notification permissions are denied, on devices without a barometric sensor, or after a sensor stream failure, the skipper must still be able to open the Barometer screen to silence/disable an active alarm or inspect stored history.

---

## 6. Tracks, Checklists & Data Integrity

- **Complete track exports & bounded background flush:** active tracks must flush buffered points on backgrounding, app dismissal or graceful termination (best-effort when the OS invokes lifecycle/termination hooks), and before GPX export; during active background recording, points must be persisted periodically at **≤ 2 min** intervals so an unexpected OS memory or power-management kill never loses more than 2 minutes of track.
- **Fast stop-and-restart never breaks recording:** stopping a track and immediately starting a new one must never create a "ghost" recording that appears active while writing nothing to disk.
- **Active checklists stay accessible:** any in-progress checklist (e.g., departure or emergency checklist) must remain openable and persisted until completed or explicitly dismissed, regardless of total checklist history or passage duration.
- **No silent draft loss across panels:** creating, repositioning, or confirming a waypoint must persist reliably across all form factors and screen layouts (phone, tablet, or foldable), even when a floating panel or bottom sheet is open.

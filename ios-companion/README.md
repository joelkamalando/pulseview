# PulseView Companion (iOS)

Personal iPhone app that reads Apple Health (Apple Watch data) and
pushes snapshots to PulseView's `POST /api/apple-health`, so the
glasses show Watch readings instead of waiting on Fitbit sync.

- `PulseViewCompanion/HealthManager.swift` — HealthKit authorization,
  observer queries + background delivery, payload collection
  (HR, steps, active energy, sleep + stages, HRV SDNN + 7-day
  baseline, resting HR, workouts today/this week).
- `PulseViewCompanion/SyncService.swift` — payload schema (must match
  `server.py`'s whitelist), settings, HTTP push with
  `X-PulseView-Key` header.
- `PulseViewCompanion/ContentView.swift` — status (HR, last sync),
  Sync now, Health access, server/key settings.
- `PulseViewCompanion/PulseViewCompanionApp.swift` — app entry,
  BGAppRefreshTask registration, foreground 5-min timer.
- `project.yml` — XcodeGen spec; CI generates the `.xcodeproj`.
- `ExportOptions.plist` — TestFlight export (team ID injected by CI).

Build/sign/upload: `.github/workflows/ios-testflight.yml` in the repo
root. Full setup: `../APPLE_WATCH_SETUP.md`.

Written 2026-12-12, never compiled (no Mac available) — first CI run
is the first compile.

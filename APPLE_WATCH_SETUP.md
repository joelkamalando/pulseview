# Apple Watch → PulseView: setup guide

Goal: your Apple Watch readings (heart rate, steps, active energy,
sleep, HRV, resting HR, workouts) show in PulseView on your glasses,
near-live, instead of waiting on Fitbit sync.

How it works: a small personal iPhone app ("PulseView Companion")
reads Apple Health and pushes a snapshot to
`POST https://pulseview.onrender.com/api/apple-health`. The server
merges it over the Fitbit data — Apple wins while pushes are fresh
(30 min), heart rate always goes to the newer reading, Fitbit stays
the fallback. The app is **personal only — it never goes on the App
Store**. TestFlight is just the delivery mechanism to your own phone.

Status as of 2026-12-12: server endpoint + merge built and tested
locally; iOS app code written but **never compiled** (no Mac here);
nothing pushed to GitHub or deployed to Render yet.

---

## What you (Joel) need to do

### 1. Enroll in the Apple Developer Program ($99/yr)
- Go to https://developer.apple.com/programs/enroll/ and enroll with
  your Apple ID as an **individual**. Approval is usually same-day,
  sometimes up to 48h.
- After approval, note your **Team ID** (10 characters):
  https://developer.apple.com/account → Membership details.

### 2. Create an App Store Connect API key
This lets GitHub Actions sign and upload builds for you — no Mac, no
certificates to babysit.
- Go to https://appstoreconnect.apple.com → **Users and Access** →
  **Integrations** tab → **App Store Connect API**.
- Click **+**, name it `PulseView CI`, role **App Manager**
  (Admin also works; App Manager is enough for TestFlight uploads).
- Download the `.p8` file — **you only get one download**. Note the
  **Key ID** (next to the key) and the **Issuer ID** (top of page).
- Hand the `.p8`, Key ID, Issuer ID, and Team ID to Muse through the
  secure vault when asked — never paste the `.p8` contents in chat.

### 3. Create the app record (one-time, 2 minutes)
TestFlight needs an app entry even though it never ships publicly.
- App Store Connect → **Apps** → **+** → New App.
- Platform: iOS. Name: `PulseView Companion` (if taken, add a suffix —
  the name is only for your TestFlight). Primary language: English.
- Bundle ID: choose/register `com.joelkamalando.pulseviewcompanion`.
  If it's not in the dropdown, register it first at
  https://developer.apple.com/account/resources/identifiers — and
  tick the **HealthKit** capability on it.
- SKU: anything, e.g. `pulseview-companion`. Full access.

### 4. Install via TestFlight (after the first CI build)
- Install **TestFlight** from the App Store on your iPhone.
- In App Store Connect → your app → **TestFlight** tab → add yourself
  as an **internal tester** (your Apple ID email). Internal builds
  need no Apple review and appear within minutes of upload.
- Open the TestFlight invite email/app → Install PulseView Companion.
- Open the app → **Allow Health access** → turn on all categories →
  enter the **access key** (same key as in your glasses URL after
  `?k=`) → Save settings → **Sync now**.
- Check the glasses: footer should read "Updated … · Apple Watch".

Builds expire after 90 days in TestFlight; re-running the GitHub
workflow (one click) refreshes it. The $99/yr membership must stay
active for builds to keep working.

---

## What Muse does (after your go-ahead)

1. Push `ios-companion/` + `.github/workflows/ios-testflight.yml` to
   github.com/joelkamalando/pulseview, and add the four secrets
   (Settings → Secrets and variables → Actions):
   `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_BASE64`
   (base64 of the `.p8`), `APPLE_TEAM_ID`.
2. Deploy the updated `server.py`/`app.html` to Render. No new env
   vars needed — the endpoint reuses `PULSEVIEW_KEY`. Optional:
   `PULSEVIEW_APPLE_FRESH_MINUTES` (default 30).
3. Run the workflow, fix first-build issues, confirm the TestFlight
   build lands, walk through install + first sync with you.

### GitHub Actions workflow (already written, not yet run)
`.github/workflows/ios-testflight.yml`, on a `macos-15` runner:
checkout → `brew install xcodegen` → generate the Xcode project from
`ios-companion/project.yml` → write the API key from secrets →
`xcodebuild archive` with automatic signing
(`-allowProvisioningUpdates` + API-key auth, team injected,
build number = run number) → export IPA
(`ios-companion/ExportOptions.plist`, method `app-store-connect`) →
`xcrun altool --upload-app` to TestFlight. Triggers: manual dispatch,
or pushes to `main` touching `ios-companion/**`.

---

## Honest limitations

- **"Near-live" heart rate has a ceiling.** iOS throttles HealthKit
  background delivery; outside an active workout, heart-rate pushes
  in the background may arrive every few minutes to ~hourly, not
  per-second. Foreground app + during-workout readings are much
  fresher. Still a big improvement over Fitbit cloud sync, but the
  glasses won't show a true live ECG-style ticker.
- **Render disk is ephemeral.** The last pushed payload is kept in
  memory + a JSON file; after a Render restart/redeploy it's gone
  until the phone's next push (≤30 min, usually sooner). Fitbit data
  covers the gap.
- **HRV metric differs.** Apple reports SDNN, Fitbit a different
  average — PulseView never mixes them; the baseline switches with
  the source.
- **Calories:** Apple pushes *active* energy only; the Today screen
  shows Fitbit total calories when available, else active energy.

## Unverified until the first real build

- Swift code has never been compiled (no Xcode on this machine) —
  expect possible small compile fixes on run #1.
- XcodeGen project generation, automatic signing with the API key,
  HealthKit entitlement provisioning, and `altool` upload behaviour
  on current macOS runners.
- Actual background-delivery frequency on your iPhone/Watch, and
  sleep-stage aggregation against your real Health data.
- Whether the app icon-less build (no asset catalog yet) passes
  TestFlight processing — if Apple complains, we add an icon.

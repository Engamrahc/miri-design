# MIRI-VIS-01 — package visibility (2026-09-22)

One file. `android/app/src/main/AndroidManifest.xml`, one `<queries>` block.

## What was wrong

Android 11 (API 30) hides other installed apps from an app that targets API 30+.
MIRI targets 35 (`dumpsys` confirms `targetSdk=35`) and the OPPO is on **Android 12**,
so filtering applies. The manifest declared **no `<queries>` element and no
`QUERY_ALL_PACKAGES`**.

Consequence chain, all confirmed from your logs:

1. `MainActivity.isLaunchable(pkg)` (line 500) cannot resolve a launcher intent for any
   package → returns **false for every app**.
2. `AppInventoryService.loadCandidates()` drops every entry where `isLaunchable` is false
   (`app_inventory_service.dart:211`) → returns an empty list.
3. `app_inventory_screen.dart:112` renders **"Nothing to sort yet"** — the `data:` branch
   with an empty list, not the `error:` branch, which is why Usage Access looked fine.
4. `AppInventoryService.saveAssignments()` therefore never runs, so `whitelisted_apps`
   is never written. `findstr /i appinventory` returning nothing is that, exactly.
5. `MLService._buildRawFeatures` finds an empty whitelist, so
   **`whitelisted_app_duration` (feature index 1) was 0.0 in every single inference
   MIRI has ever run on this phone.**

Which is what your log shows — 25 minutes, many apps, `raw=[314.847, 0.0, …]` every time.

**This is the important part: with feature 1 structurally pinned at zero, the model can
never output Deep Work on a real device.** Every window collapses to Distracted or
At-Risk regardless of what the student is doing. A pilot run on the pre-fix build would
have produced a week of Distracted for every participant, and the thesis would have had
no way to tell that from a real result.

Usage *minutes* were correct throughout because `PACKAGE_USAGE_STATS` is not subject to
visibility filtering. Only launcher resolution and app labels were. That split is why
this hid so well.

## The fix

```xml
<queries>
    <intent>
        <action android:name="android.intent.action.MAIN" />
        <category android:name="android.intent.category.LAUNCHER" />
    </intent>
</queries>
```

A direct child of `<manifest>`, sibling to `<application>` — **not** inside
`<application>`, which is the usual way this gets broken. Verified: the patched file
parses, and `<queries>` has `manifest` as its parent.

It declares visibility of apps that carry a launcher icon — the documented pattern, and
exactly the set the categorisation screen exists to show the student.
**`QUERY_ALL_PACKAGES` is deliberately not used:** it is broader than needed and
Play-restricted.

## Apply

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_pkg_visibility_20260922.zip -SkipBuild
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

**This install will NOT wipe your data.** Same package, same signing key, same
versionCode (2001) — `adb install -r` updates in place. Permissions, the schedule and
Firestore all survive. (Only an `uninstall`, or `flutter run`'s downgrade-and-uninstall,
wipes it.)

## Checks

**`flutter analyze` and `flutter test` cannot see a manifest change.** They will pass
whether or not this worked. The real checks are on the phone:

- **V-1 · The screen populates.** Settings → re-run app inventory. It must list real apps
  with 7-day minutes instead of "Nothing to sort yet". Mark your study apps as **Study**
  and save. Then:
  `adb logcat -d -s flutter | findstr /i appinventory`
  You want `saved N assignments (M whitelisted as Study)` with **M above zero**.
- **V-2 · Feature 1 comes alive.** *This is the one that matters.* Use a Study-marked app
  for 5 minutes, then:
  `adb logcat -d -s flutter | findstr MLService`
  In `raw=[…]`, **index 1 must be greater than 0 and climbing**. It has been 0.0 in every
  reading you have ever logged. If it is still 0.0 here, the fix did not take and nothing
  below matters.
- **V-3 · Deep Work becomes reachable.** Keep working in that app. The class should move
  off Distracted toward Shallow Work and Deep Work. If index 1 climbs but the class never
  leaves Distracted, that is a *separate* finding — tell me, don't assume.
- **V-4 · Real app names.** The inventory list and the Reflect usage chart should show
  "YouTube", "Chrome", "WPS Office" rather than humanised package guesses. Label
  resolution was broken by the same filtering, so this is the second symptom clearing.
- **V-5 · No regression.** Audits still write every 3 min, nudges still fire, Firestore
  still syncs. Nothing in this patch touches Dart.

## Flagged

1. **The consent form should mention this.** MIRI now enumerates the apps on the phone
   that have a launcher icon, in order to show the student their own list to categorise.
   That is narrower than it sounds and it is what the categorisation step always implied,
   but the form does not currently say it. One sentence.
2. **The session whitelist cannot cover YouTube.** `session_start_screen.dart:116`
   (`_kCommonApps`) is a hardcoded list of ten packages — Docs, Chrome, Notion, Adobe
   Reader, Spotify, Canva, Figma, Discord, Teams, Telegram. YouTube is not among them, and
   the list is not derived from what is installed. With this patch the *standing* whitelist
   can finally be populated from real apps, so YouTube can be marked Study permanently —
   but the per-session mitigation described in Addendum F4, the consent form and the Day-0
   sheet still cannot reach it. Those three need a wording correction, and `_kCommonApps`
   arguably should be built from the inventory instead of hardcoded. Not changed here.
3. **Re-check the archetype self-test after this.** `[ModelStatusCard] archetype … wins=true`
   passed for all four classes on synthetic vectors, so the model was always able to
   express Deep Work. Only the live path could not reach it. Worth saying that way round in
   the defense: the classifier was fine, the input pipeline was not.

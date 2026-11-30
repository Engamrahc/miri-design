# INV-04 — "Private, don't count this" (2026-09-24)

Two files: `lib/services/usage_service.dart`, `lib/services/app_inventory_service.dart`.
No screen change is needed — the choice list is `for (final cls in MiriAppClass.values)`,
so a fourth value renders itself.

**This one touches the window builder that feeds the seven features.** That is the code
MIRI-VIS-01 repaired two days ago, which is why it was held back until you had proved
feature index 1 working. Check **P-3** before anything else.

## Apply

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_private_apps_20260924.zip -SkipBuild
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

## Why a fourth category, and why a category override could not do it

`non_whitelisted_app_duration` is computed as `total - whitelisted`. So marking Flo
"utilities", or giving it any other category, changes nothing: as long as its seconds are
in the window they count as distraction. An app only stops counting when it stops being in
the window at all.

So INV-04 adds a second exclusion set beside the existing const one:

```dart
final Set<String> _userExcludedPackages = <String>{};
void registerExcludedPackages(Set<String> packages);
bool isExcludedFromWindow(String pkg);   // const set ∪ student's private set
```

and the three places that consulted `_kExcludedFromWindow` now consult
`isExcludedFromWindow` instead — `isUserFacingApp` (line 105), the plugin fallback window
(720), and the real event window (968).

**Nothing new is persisted.** The private set is derived from the assignments JSON that
already exists, and `hydrateRegistry()` re-registers it at every launch, exactly as it
already does for category overrides. One store, one migration path. `private` is appended
**last** in the enum and serialisation is by name, so an assignments JSON written before
today parses unchanged.

The student sees a fourth button: 🔒 **Private** — *"Don't count this at all."* The copy
deliberately says nothing about what such an app might be for. A student does not owe MIRI
a reason and the wording must not imply one is expected.

## Where a private app disappears from, and where it does not

| Surface | Private app |
|---|---|
| The 7-feature vector | **Gone.** Cannot raise or lower a focus verdict |
| The audit's screen minutes and category breakdown | **Gone.** Same window builder |
| Reflect usage chart, analytics tab | **Gone** (via `isUserFacingApp`) |
| The app-categorisation list | **Still there** — deliberately |

That last row is the important one. `isUserFacingApp` now returns false for private apps,
which is what hides them from Reflect — but `loadCandidates` overrides that single case, or
the choice would be one-way: mark Flo private and you could never find it again to change
your mind.

## Flagged — a real side effect, not a defect

**Private minutes leave `totalForegroundSeconds`, so windows get thinner.** The OOD guard
declines to classify any window under about 157 s of foreground time. A student who marks
several frequently-used apps Private will sit below that floor more often, and MIRI will
say **Observing** more often than it used to.

That is the correct trade — MIRI genuinely has less evidence — but it is a behaviour change
and it belongs in the pilot notes. If a participant's log shows an unusual amount of
`live → Observing (guard)`, check their private set before concluding anything about the
model.

The audit path is affected the same way: private minutes are gone from `totalScreenMinutes`
too, so a heavily-private phone produces lower screen-time numbers in Firestore. Nothing is
wrong with that, but Chapter 4 should not compare a private-heavy participant's minutes
against a participant who marked nothing private.

## Checks

`flutter analyze` and `flutter test` verify neither the exclusion nor the persistence.

- **P-1 · It saves.** Settings → *Re-categorize your apps*. Mark Flo and Sleep Cycle
  **Private**, finish. Then
  `adb logcat -d -s flutter | findstr /i appinventory`
  You want `saved N assignments (… , 2 private)`.
- **P-2 · It survives a restart.** *This is the one that silently fails.* The exclusion set
  is plain memory; if `hydrateRegistry` misses it, private apps start counting as
  distraction again on the next launch and nothing tells you.
  `adb shell am force-stop ph.edu.uc.miri`, relaunch, then
  `adb logcat -d -s flutter | findstr /i "appinventory UsageService"`
  You want both `hydrated resolver with N user overrides (2 private)` **and**
  `private packages excluded from the window: 2`.
- **P-3 · It actually leaves the feature vector.** Background MIRI, use a Private app for
  3 minutes, then `adb logcat -d -s flutter | findstr MLService`. In `raw=[…]`, **index 2
  (non-whitelisted seconds) must not grow while you are in that app.** Before this patch it
  would have climbed the whole time. If it still climbs, the exclusion is not reaching the
  window builder and nothing else in this patch matters.
- **P-4 · It leaves Reflect.** Reflect tab → usage chart. The private app is not in the
  donut and not in the app list.
- **P-5 · It is reversible.** Settings → *Re-categorize* → the private app is **still
  listed**. Change it back to Entertainment, save, and confirm it reappears in Reflect. A
  one-way door here would be worse than the problem.

## Still not done

1. **`MiriAppClass` now has four values and the ESP32 mapping has six emotions** — unrelated
   enums, no contract between them, nothing to reconcile. Noting it only so nobody goes
   looking.
2. **Private is not offered during onboarding's first run for apps the student has not seen
   yet** — there is no such state; every app in the list has real usage behind it.
3. **The consent form should mention it**, positively: MIRI lets you mark any app private
   and it is then excluded from everything MIRI measures. That is a selling point at recruitment,
   not a disclaimer.

# GRAY-01 — the Flexible app class

**Patch:** `MIRI_gray_list_20260925.zip` — 5 files, whole-file replacement.
**Built on top of** MIRI-CTX-11 (I re-staged `content_models.dart` from disk so your applied patch is preserved).

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_gray_list_20260925.zip
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

---

## What it does

A fifth app class, **Flexible** 🔀 ("Study sometimes, fun sometimes"). A Flexible app's foreground seconds are attributed to `whitelisted_app_duration` or `non_whitelisted_app_duration` **per window, from the live content verdict** — not from a saved category.

Same seven features. Same scaler. Same model file. **No retraining, so macro-F1 0.931 ± 0.028 is untouched.** All that changes is which column YouTube's 47 seconds land in.

This is reattribution *before* the vector is built, which is the thing the CTX-11 override could not do. The override runs after inference and is capped at Shallow Work by design; GRAY-01 lets a Flexible app used for study reach **Deep Work** legitimately, because the model sees real whitelisted time.

## How to use it

Re-run app categorisation and mark **YouTube and Chrome as Flexible**. The button appears automatically — `app_inventory_screen.dart:395` renders one per `MiriAppClass.values`, and `flexible` is appended last so your three original buttons stay where they were. Persistence is automatic too (`storageKey => name`, `fromStorageKey` loops values), so nothing needs migrating.

Then: calculus lecture on YouTube during a study block → content says `academic` → those seconds count as study → **Deep Work from the model itself.** Music video → `entertainment` → same seconds count as distraction → drift, honestly.

## Precedence — `ml_service.dart`, `isStudyApp()`

```dart
if (session.isActive && session.sessionPicks.contains(pkg)) return true;   // 1
if (session.flexible.contains(pkg)) return contentSaysOnTask(pkg);         // 2
if (session.isActive) return session.whitelist.contains(pkg);              // 3
if (session.whitelist.contains(pkg)) return true;
return _usageService.categoryFor(pkg) == UsageCategory.productive;
```

1. **An explicit per-session pick wins.** You chose that app for *this* session — a direct declaration of intent. This is deliberately above content resolution so you keep a manual override for when the content signal can't read the app at all (no Accessibility grant, feed surface, unrecognised host). It's the escape hatch.
2. **Flexible resolves from screen.** Checked *before* the standing whitelist and the category fallback — otherwise a Flexible app whose heuristic category happens to be `productive` (Chrome, on some devices) would count as study with no content evidence at all.
3. Everything below is exactly as it was.

I originally wrote this as `whitelist.difference(flexible)` in `_SessionContext.load()` and then took it out: because `whitelist` is `standing ∪ sessionPicks`, subtracting would have silently deleted your explicit session pick too. Precedence belongs in one place, not split between a set operation and a branch.

## It fails closed

Every path in `contentSaysOnTask()` that cannot *positively* establish on-task content returns `false`:

- no verdict held
- verdict older than 60 s (a backstop for a dead stream, deliberately longer than the provider's own 45 s hold so there aren't two competing TTLs)
- verdict's `packageName` is a different app
- confidence under `kMinConfidence` (0.60)
- category not `academic`/`reference`

So a Flexible app with no readable content gets exactly the answer you get today from marking it Hobby. **GRAY-01 can only improve on the status quo — it can never invent study time out of silence.** That's the sentence to use if a panelist asks whether this inflates your numbers.

Each branch also writes a plain-English reason to `MLService.lastFlexibleResolution`, e.g. *"on-screen content judged 'academic' (85%, localLexicon) — counted as study"* or *"held verdict describes com.android.chrome, not com.google.android.youtube — counted as distraction."*

## Files changed

| File | Change |
|---|---|
| `app_inventory_service.dart` | `flexible` appended to the enum; label/emoji/description/`toUsageCategory` cases; `isFlexible`; new `flexible_apps` prefs key written by `saveAssignments`; excluded from `_toCategoryOverrides` like `private` |
| `content_models.dart` | `ContentVerdict.packageName` (defaulted `''`, so both factories and `ContentFallback.classify` are unchanged) + `withPackage()` |
| `content_evaluator.dart` | stamps `signal.packageName` onto the verdict in `evaluate()` before caching |
| `ml_service.dart` | `setContentVerdict()` seam, 60 s TTL, `lastFlexibleResolution`, `_SessionContext.flexible` + `.sessionPicks`, the `isStudyApp` hook |
| `focus_synthesis_providers.dart` | `ref.listen` pushes `contentVerdictProvider` into MLService — `listen`, not `watch`, or every title change would rebuild the provider and reset the hysteresis EMA |

## Verification

**Did:** all 20 edit anchors matched exactly once against files re-staged from your disk; no line-ending regressions (`ml_service.dart` is CRLF, the other four LF); brace/paren/bracket balance clean on all five; confirmed `ContentVerdict verdict;` at `content_evaluator.dart:193` is non-final so `withPackage` reassignment compiles; confirmed only two files in the repo reference `MiriAppClass` and the onboarding screen has **no** switch on it (it loops `.values`), so the new enum member breaks no exhaustive switch.

**Did not:** compile — no Dart toolchain here. MIRI-Apply's analyze+test is the first real compile.

**Runtime check:** mark YouTube Flexible, start a session inside a study block, play the calculus review in the **expanded** player with Screen Context on. You should see Deep Work or Shallow Work — *not* Distracted. Then a music video → drift. If it stays Distracted on the lecture, the content verdict isn't arriving and the problem is upstream in Screen Context, not here — the Screen Context card's `ContentHealth` will name which gate.

## Known limits — say these before the panel finds them

1. **One verdict slot, not one per app.** MLService holds a single latest verdict. If a window contains seconds from two Flexible apps, only the one matching `packageName` can resolve on-task; the other falls to distraction. Correct but coarse.
2. **Attribution is per-window, not per-second.** A 5-minute window where you watched a lecture for 3 minutes then a music video for 2 gets bucketed wholly by the *latest* verdict. This is the sharpest edge in the patch, and the honest framing is that content attribution has window granularity, matching the classifier's own cadence.
3. **`lastFlexibleResolution` is not on screen yet.** It's exposed and populated but I did not wire it into the AI Decision Trail card. That's the piece that stops "counted as distraction" from looking like a bug to a participant. Small job — say the word.
4. **The invariant you're giving up.** Reattribution means the keyword lexicon now feeds the ANN's *input*. A wrong match doesn't just mislabel a state, it manufactures Deep Work. Your previous design deliberately prevented that ("content alone never claims Deep Work"). Two things blunt it — fail-closed, and `kMinConfidence` at 0.60 — but the trade is real and a sharp panelist may ask. The answer I'd give: *the content signal cannot create study time from nothing; it can only redirect time the student actually spent in an app they themselves declared ambiguous.*
5. **Still Chrome-only for browsers.** `isBrowser` is hardcoded to `com.android.chrome`, so marking Edge or Brave Flexible gives you the fail-closed path forever.

## Revert

`.miri_backups\<timestamp>\undo.ps1` restores all five. Nothing else needed — no data migration, and apps already marked Study/Hobby/Entertainment/Private are unaffected.

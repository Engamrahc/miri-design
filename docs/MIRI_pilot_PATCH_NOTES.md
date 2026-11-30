# MIRI pilot patch: apply notes

Every file in this folder is a **full replacement**, at the same relative path as in your project root (`ecm/`). Nothing in your project has been overwritten. Copy these files over the originals yourself.

- The Dart, XML, and ProGuard files were built from the files currently on your PC (staged 2026-09-19).
- The two Kotlin files could **not** be staged: they sit 9 folders deep and the tool limit is 7. They were rebuilt from `code_dump.txt`, which was generated the same evening. Before replacing them, diff them against your originals (`git diff --no-index`). The only differences should be:
  - the `PILOT-` blocks;
  - LF line endings;
  - the `═══` banner comments, which the dump had mangled into `â•â•`.

Change tags: `PILOT-01`…`PILOT-06` and `PILOT-A1/A3/A5`. Search for `PILOT` to find every edit.

## Apply and verify

1. Copy the files in.
2. Run `flutter analyze`. It catches compile and import errors in the Dart files only; it does not compile Kotlin.
3. Run `flutter test`, which includes the new `test/derive_status_productive_share_test.dart`. This is the right check for PILOT-01, because `deriveStatus` is a pure function.
4. Run `flutter build apk --release`. This compiles the Kotlin and applies the ProGuard rules.
5. Run the per-file runtime checks below on a phone.

## Per file

| File | Change | Precedent copied | Inferred lines | Runtime check |
|---|---|---|---|---|
| `lib/main.dart` | **P1**: deleted `_startContentDebugHarness`, its call, and the `content_evaluator.dart` import. **PILOT-04**: forces Screen Context and the probe off at every launch. **PILOT-06**: loads counters and sets `MiriNudge.provenance` before both `onFaceTick` calls | `SystemBridge.instance.setContentProbeEnabled(false)` before `runApp` (the old harness); `import … show` (focus_synthesis_providers.dart) | none | Debug or release: `adb logcat -s flutter` shows **no** `[CTX] verdict` lines. The Buddy card shows "Screen context is off in this version." |
| `lib/services/usage_service.dart` | **P3**: adds `com.sec.android.app.launcher` to `_kExcludedFromWindow` (`com.oppo.launcher` was already there) | the existing const set | none | **R-4**: stay in one study app for 5 min, pressing Home twice. The release log line `[MLService] live → … raw=[…]` must show `app_count` (4th value) = 1.0, and `non_whitelisted` (3rd) near 0. On each phone, also run `adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME`: the output must be one of the listed packages. **The CPH2037 value is not yet confirmed by me**; the code only shows it was already listed |
| `lib/models/alignment_record.dart` | **PILOT-01**: adds the `UsageStats.productiveShare` getter and `_heavyUseStatus`. Both heavy-use `misaligned` returns now go through it | existing `categoryBreakdownSeconds` map and `fold` pattern | none | `flutter test test/derive_status_productive_share_test.dart`. On a phone: **R-3** (below) |
| `lib/core/widgets/content_context_card.dart` | **PILOT-04**: `const kScreenContextUserToggle = false`. The switch is hidden and relabelled (P4) for when it's turned back on. **PILOT-06**: nudge counters added to the "AI decision trail" rows | `if (…) … else …` in a children list and `...` spread (both already in this file) | none | Buddy tab → "What MIRI is reading": no switch. Expand "AI decision trail": the last rows read "Nudges none yet", or `Nudges change/model 1` after a nudge |
| `lib/services/miri_state_engine.dart` | **P5**: the content-aware headline changes from "this looks off-plan" to "this looks like study material" | — | none | Not reachable while Screen Context is off. `flutter analyze` is enough |
| `lib/services/miri_nudge.dart` | **P6**: `provenance`, `stats`, `loadStats()`, `_recordShown()`, `statsRows()`. It counts only nudges actually shown, keyed `YYYY-MM-DD\|reason/provenance`, stored locally, never synced | `prefs.getString` / `jsonDecode` / `prefs.setString(jsonEncode(...))` (app_inventory_service.dart); map `for` literal (same file) | the `for … if` combined inside a map literal has no precedent in your code. It's standard Dart 2.3+; check it first if analyze complains | Trigger one nudge (R-2). The log shows `[NudgeStats] 2026-09-2x\|change/model=1`. Force-stop and reopen MIRI: the counter survives in the diagnostics rows |
| `…/MiriContentExtractor.kt` | **A1**: the Chrome `url_bar` is accepted only if the text has no space and contains a `.` | `?: continue` and `String.contains` already used in this function | none | Only testable with Screen Context on, i.e. a dev build with `kScreenContextUserToggle = true`. Type `philippine history quiz answers` in Chrome's bar without pressing Enter: the card must **not** show it |
| `…/MiriForegroundService.kt` | **A3**: `startForeground` wrapped in `try/catch (e: Exception)`, then `stopSelf()` and `START_NOT_STICKY` | fully qualified `android.util.Log.w` (MiriLogging.kt) | none | **R-7**: on the Samsung, open MIRI, press Home, run `adb shell am crash ph.edu.uc.miri`, wait 60 s, then `adb logcat -b crash -d`. There must be no `ForegroundServiceStartNotAllowedException`. If the restart is refused, `adb logcat -s MiriFGS` shows `startForeground refused` instead of a crash dialog |
| `android/app/src/main/res/values/strings.xml` | **A2**: wording for "screen reading off in this version" | — | — | Settings → Accessibility → MIRI: the description matches the consent form word for word |
| `android/app/proguard-rules.pro` | **A5**: `be.tramckrijte` → `dev.fluttercommunity.workmanager` | — | — | Release build, signed in, MIRI in the background 35 min on Wi-Fi: Firestore `focusRecords` gets docs roughly every 15 min while MIRI is not on screen |

## PILOT-01 rule: before and after

It applies only when a window crosses a heavy-use threshold: high-cognitive block with more than 30 min, or any other work-type block with 25 min or more.

- productive share ≥ 0.80 → `aligned`
- productive share > 0.50 → `partiallyAligned`
- otherwise → `misaligned`, which is the only one of the three that nudges

`distracted` (high-cognitive block, more than 20 min, dominant category social or entertainment) is checked first and is **unchanged**. Productive share is productive seconds divided by **all** measured seconds, so uncategorised apps count against it.

| Last hour, in a `study` block | Before | After | Audit nudge |
|---|---|---|---|
| 35 min Google Docs | `misaligned` ("You've been off {block} for a while.") | `aligned` (share 1.00) | before: yes. After: **no** |
| 20 min Docs + 15 min TikTok | `misaligned` | `partiallyAligned` (0.57) | yes → **no** |
| 10 min Docs + 25 min TikTok | `distracted` | `distracted` | yes → yes |
| 12 min Docs + 23 min uncategorised app | `misaligned` | `misaligned` (0.34) | yes → yes |
| 27 min Docs (high-cognitive, 25–30 min rung) | `misaligned` | `aligned` | yes → **no** |

**R-3:** schedule a 60-min `study` block and use Google Docs for 35 min with MIRI in the background. Before the patch, `[Nudge] shown [audit]` appears. After it, there is no audit nudge, and the `focusRecords` doc has `status: aligned`.

## Flagged, not fixed

1. **Audit nudges fire for any work-type block, not just study blocks.** `AlignmentService._maybeNudge` only checks `block == null`, and the `deriveStatus` ladder returns `misaligned` for `meal`, `commute`, `routine`, `buffer`, `transition`, `meeting`, `custom`, and `shallowWork` blocks. So 30 min of TikTok during a "Commute" block produces "You've been off Commute for a while." PILOT-01 only removes the productive-use false positives. Decide whether `_maybeNudge` should require `block.type.isHighCognitive`.
2. **`isDistracted` uses a single dominant category.** For example, 11 min social + 10 min entertainment + 14 min Docs is not `distracted`, because productive is the largest single category. With PILOT-01 it becomes `misaligned` (share 0.40), so it still nudges, just under a different label.
3. **The WorkManager isolate never calls `hydrateRegistry()`.** Background audits therefore ignore the student's own app categorisation, so study apps the student categorised themselves count as uncategorised there. That lowers `productiveShare`, so background `focusRecords` can say `misaligned` where the foreground audit would say `aligned`. Background nudges never show anyway, but Reflect reads these records.
4. **`app_inventory_screen.dart` still shows per-app "readable titles" switches** (the `Switch` near line 378 → `setContentPackages`). They do nothing while Screen Context is off, but they suggest to students that title reading exists. Hide them in the next build or explain them at Day-0.
5. **The comment at the top of `miri_nudge.dart` says "a CHANGE obeys only hardFloor".** In the code, a change also waits `changeCooldown` (90 s since the last change nudge).
6. **Firestore rules and `miriMLSamples`.** The live app never writes this collection. The `background_worker.dart` header says that pipeline moved to a separate "MIRI Data Logger APK" for pilot participants. If that APK is installed during this pilot, the consent form must cover it (raw feature rows with your user ID). If it isn't, lock the collection. The rule comments also claim samples are immutable, but `allow update` is granted.
7. **Duplicate BLE write on every emotion change** (`main.dart` and `dashboard_screen.dart` both send). It's harmless and left as is.
8. **`ContentEvaluator` and `firebase_ai` are still compiled in.** `cloudEnabled` can no longer become `true`. Remove the dependency after the pilot if you want the APK to match the thesis exactly.

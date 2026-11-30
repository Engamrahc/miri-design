# MIRI-CTX-11 — Chrome content awareness: bug fix + downgrade direction

**Patch:** `MIRI_content_chrome_20260925.zip` — 5 files, whole-file replacement.
**Built against:** files staged live from `C:\Users\Charmagne\ecm` on 2026-09-25, not the older code dump.

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_content_chrome_20260925.zip
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

---

## READ THIS FIRST — consent

This patch sets `kScreenContextUserToggle = true`, which makes the Screen Context opt-in switch visible so a student can enable window-title reading. You asked for that, so it is in here. But:

**`PILOT-04` in your own code says: "Flip to true only in a build whose consent form discloses title reading."** `MIRI_Pilot_Consent_Form.docx` was written for a build where Screen Context was off.

Titles never leave the phone in a release build — `ContentEvaluator.cloudEnabled` is only ever assigned inside `_startContentDebugHarness()`, which your PILOT-P1 change deleted, so the on-device lexicon in `content_fallback.dart` is the only evaluator that can run. **Nothing is transmitted.** But reading the foreground window's title *at all* is screen-content access, and that belongs in the consent form.

Two clean options:

1. **Demo build for you only.** Apply as-is, install on your phone, demo it to the panel. Give participants a build with `kScreenContextUserToggle = false` — that one line disables the entire content path, nothing else needs touching.
2. **Participants get it too.** Then the consent form needs a disclosure sentence first. Say the word and I'll write it.

I'd take option 1 today. It gets your prof exactly what he asked to see without changing what participants consented to.

---

## The actual finding: this was a bug, not a missing feature

You already built the whole content-awareness pipeline. `kContentAwareOverridesEnabled = true`. `MIRI-RT-03` already pushes new titles in as real-time evidence. Chrome was already a seeded readable package. It had never once worked, for one reason:

**`lib/models/content_signal.dart:329` — `toContentSignal()`**

```dart
surface: models.YtSurface.parse(surface),
```

The conversion from `MiriContentSignal` (live, UI-facing) to `ContentSignal` (what the evaluator takes) threw away native's `evaluableSurface` bool **and** the `isBrowser` special case, and re-derived evaluability from the surface string through `YtSurface` — an enum with members `watchExpanded, watchMinimised, shorts, feed, ad, unknown` and **no Chrome member**. Chrome landed on `unknown`.

Then `content_evaluator.dart:165`:

```dart
if (!signal.isWorthEvaluating) return ContentVerdict.none();
```

…where `ContentSignal.isWorthEvaluating` required `surface.isEvaluable`, i.e. `watchExpanded || shorts`.

So: the outer gate in `contentVerdictProvider` admitted Chrome via `isBrowser`, and this inner gate rejected it. **Every Chrome title returned `ContentVerdict.none()` on the first line of `evaluate()`.** The Chrome-specific branch at `content_evaluator.dart:183` (`ContentFallback.sanitiseIfUrl`) was unreachable code that had never executed.

Root cause is structural: two signal classes and a lossy conversion between them.

---

## What changed, file by file

### 1. `lib/services/content_models.dart`
Added `final bool? surfaceEvaluable` to `ContentSignal` (optional, so the two existing constructors in that file are untouched) and changed:

```dart
bool get isWorthEvaluating =>
    enabled && hasTitle && isFresh && (surfaceEvaluable ?? surface.isEvaluable);
```

`null` falls back to the old behaviour, so nothing that doesn't pass it changes.

### 2. `lib/models/content_signal.dart`
`toContentSignal()` now carries the capturing layer's own verdict across:

```dart
surfaceEvaluable: evaluableSurface || isBrowser,
```

That one line is the fix. Everything else in this patch is built on top of it.

### 3. `lib/services/miri_state_engine.dart`
- New enum member `HeuristicOverride.contentAwareDrift` + its label.
- **The downgrade branch** in `contentAwareOverride()`. Mirrors your existing lift, with the same conservatism: actionable verdict only (≥0.60), content NOT related AND categorised `entertainment`/`social`, only from a **positive** class, and it steps down exactly **one** level to At-Risk — never straight to Distracted.
- The lift path is behaviourally byte-identical. I restructured the guards (the old `!verdict.related` early-return had to move) but every input that lifted before still lifts, and only that.
- New headline case in `_headlineFor()`: *"Content check — this does not look like the plan."* This was also a **compile requirement** — `switch (override.kind)` is a second switch on that enum and a new member without a case would have failed analysis.

### 4. `lib/core/widgets/content_context_card.dart`
`kScreenContextUserToggle` → `true`, and the doc comment above it rewritten (it claimed main() enforces the flag — it now genuinely does, see below).

### 5. `lib/services/content_fallback.dart` — the part that makes it actually work
Fixing the plumbing alone would **not** have produced a working Chrome demo, and this is the subtle bit:

For Chrome, `sanitiseIfUrl()` reduces the omnibox to a **bare hostname** before the classifier runs. So the evaluator sees `poki.com`, not a page title. But `_lexicon` is built from *page words* — `gameplay`, `walkthrough`, `speedrun`. A hostname matches none of them, `scores` comes back empty, and `classify()` returns `ContentVerdict.none()`.

So I added `_hostLexicon` — a separate table of hostnames — plus `looksLikeHost()`, and `classify()` now picks **exactly one** table:

```dart
final isHost = looksLikeHost(lower);
final table = isHost ? _hostLexicon : _lexicon;
final weight = isHost ? 3 : 2;
```

Page titles keep the old path byte-for-byte. Two deliberate decisions in there:

- **`youtube.com`, `google.com`, `drive`, `docs`, `github` are deliberately absent.** A hostname is finer granularity than a package name but it is *still not content*. Listing `youtube.com` as entertainment would recreate, at domain level, the exact false negative this whole change exists to remove. Only hosts that are unambiguously one thing are in the table. **This is a good defence answer, not a gap** — see below.
- **`'x.com'` is deliberately not in the social list.** Matching is by substring and `netflix.com` contains `x.com`. That split one host's score across two categories and dropped confidence to 0.43, under `kMinConfidence` — silencing the verdict entirely. I caught this by simulating your classifier before shipping.

---

## Verification — what I did and did not do

**Did:** every one of the 14 edit anchors matched exactly once against the live files (the builder asserts and fails otherwise); no line-ending regressions (`content_fallback.dart` and `content_signal.dart` are CRLF, the other three LF — each inserted line inherits its anchor's ending); brace/paren/bracket balance checked per file; and I ported `classify()` to Python and ran it against the patched tables.

Simulation results, goal = `"Calculus review"`:

| input | category | conf | related | acts |
|---|---|---|---|---|
| `roblox.com` | entertainment | 0.850 | false | **DOWN** |
| `poki.com` | entertainment | 0.850 | false | **DOWN** |
| `crazygames.com` | entertainment | 0.850 | false | **DOWN** |
| `netflix.com` | entertainment | 0.850 | false | **DOWN** |
| `reddit.com` | social | 0.850 | false | **DOWN** |
| `khanacademy.org` | academic | 0.850 | true | LIFT |
| `wikipedia.org` | academic | 0.850 | true | LIFT |
| `desmos.com` | academic | 0.850 | true | LIFT |
| `youtube.com` | — | — | — | no verdict *(by design)* |
| `Calculus review - integration by parts lecture` | academic | 0.850 | true | LIFT |
| `Mobile Legends gameplay highlights` | entertainment | 0.850 | false | **DOWN** |

**Did not:** compile it. There is no Dart toolchain in my environment, so `flutter analyze` / `flutter test` via MIRI-Apply is the first real compile. The two things most likely to bite are the new enum member's exhaustiveness (I found and handled both switches) and the `surfaceEvaluable` named param (only 3 construction sites, all inside `content_models.dart`, all checked).

I also could **not** read `MiriContentExtractor.kt` or `MiriAccessibilityService.kt` — they sit 9 folders below your connected folder and the file bridge caps at 7. So everything above about native behaviour is inferred from the Dart contract, not read from the Kotlin. Specifically **inferred, verify on the phone**: that native emits a surface string for Chrome which is not `WATCH_EXPANDED`/`SHORTS`. If native happened to emit one of those for Chrome, Chrome would already have worked and my diagnosis is wrong — the runtime check below settles it either way.

---

## Runtime verification on the phone

`flutter analyze` cannot tell you whether this works; only the device can. Do this before you demo.

1. Install the release arm64 APK. Open MIRI → the Screen Context card should now show a **switch** (it was hidden before).
2. Turn it on. Grant MIRI the Accessibility permission when Android asks.
3. **You must be inside a scheduled high-cognitive block** (deepWork / study / creative) with a goal label — e.g. `"Calculus review"`. The downgrade returns `HeuristicVerdict.none` outside one, by design. Set a block for now if you haven't.
4. Start a focus session and **whitelist Chrome for the session**.
5. Chrome → `khanacademy.org`. Within ~5 s (`contentVerdictProvider` polls every 5 s) the AI Decision Trail should show a verdict line like `on-plan: matched academic lexicon (academic, 85%, 0ms, localLexicon)`.
   - **If it says `no signal` here, my diagnosis is wrong** — the inner gate is still rejecting Chrome. Send me the trail line and the `[CTX]` logcat line.
6. Chrome → `poki.com`. The class should step down to At-Risk and the headline should read *"Content check — this does not look like the plan."*
7. **Expect a delay of up to 45 s at step 6.** See the flag below — this is the one thing most likely to make your demo look broken.

---

## Things I found and did NOT change

Flagging, not fixing — none of these are in the patch.

1. **Stale verdict can survive a content switch (this will affect your demo).** `focus_synthesis_providers.dart:77` documents "there is NO title-hash check" in the hold path, with a 45 s `holdTtl`. Meanwhile `ContentVerdict.titleHash` exists specifically with the comment *"so a stale verdict is never reapplied to different content."* The guard field exists and the hold path doesn't use it. Go lecture → game and the old `academic` verdict can persist for up to 45 s. Fix is roughly three lines in `publishHeldOrNull()`; say the word.
2. **`isBrowser` is hardcoded to `com.android.chrome`.** Edge, Brave, Firefox, Samsung Internet, Opera get no content awareness at all. Any participant not on Chrome is unaffected by this entire feature — worth knowing before you generalise a pilot finding.
3. **`'edit'` in the content `_lexicon` entertainment list is a substring hazard.** It matches `credit`, `edition`, `editor`. My simulation: `"How to edit photos - credit where due"` → entertainment, 0.85, downgrade. Pre-existing, unrelated to Chrome, and now *reachable from the downgrade branch* — so it can produce a false At-Risk on a title. Low frequency, but it's the same class of bug as the `x.com` one I removed from my own table.
4. **`content_models.dart`'s `ContentSignal` is a near-dead duplicate.** Only `ContentVerdict`, `VerdictSource` and `YtSurface` from that file are live; `MiriContentSignal` superseded the signal class. The lossy conversion between them is what caused this whole bug, and it will cause another one. Worth a consolidation pass after the defence — not now.
5. **Your own doc comment is now inaccurate.** `miri_state_engine.dart` around the `resolveOverride` rules says *"this layer can only lower a verdict, so it cannot inflate the reported accuracy of the system."* That was already untrue — `contentAwareOverride` **lifts** drift → Shallow Work. My downgrade lowers, so it's consistent with the claim; the lift isn't. A panelist reading the code could catch that. Reword it to something like *"the idle rules only lower; the content rules move in both directions and only inside a declared block."*

---

## Revert

`MIRI-Apply.ps1` writes `.miri_backups\<timestamp>\undo.ps1`, which restores all five files and deletes nothing else. For a participant build you don't need the undo — just set `kScreenContextUserToggle = false` in `content_context_card.dart` and rebuild. That single line disables the whole content path.

---

## For the defence — how to frame this

Do not present this as "we fixed a bug." Present it as the boundary:

> App identity is not intent. Chrome marked as a study app made every Chrome second count as on-task, so browser games read as Deep Work — and the mirror case, a recorded lecture on a distraction-marked app, read as Distracted. Both are the same single cause: app-level observation cannot see inside an app. So we added a second, finer signal — the foreground window's title, read on-device, evaluated by a local lexicon, never transmitted — and wired it into the decision layer in **both** directions. The neural network still classifies behaviour; the content signal corrects the cases where the app's identity and its actual use come apart.

Then volunteer the ceiling, because it's the strongest thing you can say:

> A hostname is finer than a package name but it is still not content. We deliberately left `youtube.com` and `google.com` out of the host table, because classifying a container domain would recreate the same false negative one level down. That's the limit of what title-level observation can do, and it's why the Chapter 5 direction is on-device content embeddings rather than a bigger keyword list.

That answer shows you know where your own system stops. It's worth more than the fix.

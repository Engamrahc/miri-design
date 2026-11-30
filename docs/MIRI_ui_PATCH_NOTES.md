# MIRI UI patch — the ANN, made visible (2026-09-21)

Change tag: **MIRI-AI-02**. Four replaced files, no new files, no new providers, no new
state on any notifier or service, no analytics, no network, no model change.

Apply it with:

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_ui_ann_visible_20260921.zip -SkipBuild
```

`-SkipBuild` because the script's build step is `flutter build apk --release` (fat APK)
and you have switched to split ABIs. After it reports *Analyze + tests passed*, build
the one you install:

```
flutter build apk --release --split-per-abi
```

The APK is then `build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`.
(If you want `-SplitPerAbi` added to MIRI-Apply.ps1 so the whole run is one command,
say so — it is a four-line change to the build and `-Install` steps. I have **not**
touched the script.)

MIRI-Apply skips this notes file because it sits at the zip root.

All four files were rebuilt from the copies staged from your PC on 2026-09-20, and
three of them are byte-identical to those copies apart from the marked edits
(`buddy_tab.dart` and `content_context_card.dart` were patched in place by anchor;
`home_dashboard_tab.dart` and `live_model_card.dart` were rewritten whole).
Encoding preserved: **LF, UTF-8, no BOM** for all four.

**No Dart SDK exists in the environment I build these in, so I cannot run
`flutter analyze` here.** The first real check is your run of MIRI-Apply.

---

## What changed, file by file

| File | Change | Precedent copied | Inferred |
|---|---|---|---|
| `lib/screens/tabs/home_dashboard_tab.dart` | **(1a)** New `_whyExpanded` bool in the existing `ConsumerState`; a one-line "Why?" link under the Now headline; new private `_WhyPanel extends ConsumerWidget` below `_HomeDashboardTabState`. **`LiveModelCard` and its import are removed from Home** (it moves to the Buddy tab, item 1b). Everything else — greeting, session banner, avatar, tips, agenda, `_refreshDashboard`, `_mapBuddyEmotionToMood` — is untouched | the card's own `_expanded` + `InkWell` disclosure from `live_model_card.dart`; `GlassCard(variant: GlassCardVariant.subtle, …)` from `_EmptyAgenda` in this same file; `ref.watch(todayRecordsProvider).value ?? const []` from `providers.dart` | none |
| `lib/screens/tabs/buddy_tab.dart` | **(1b)** `LiveModelCard()` inserted as a sliver between `_StateCard` and `AiDecisionTrailCard`, plus its import. Two comment blocks updated. Nothing else in the 644-line file changed | the surrounding `const SliverToBoxAdapter(child: Padding(…))` pattern already used for the other three cards | none |
| `lib/core/widgets/live_model_card.dart` | **(1b)** Model name line (`miri_model.tflite · ethoscore-v2 (1.0.0-tflite)`) now visible without expanding; the pill says `OBSERVING` instead of `WARMING UP`; `_observing()` takes the guard reason; the footer's `on this device` becomes its own line, **"Runs on this phone — no internet needed."** Bars, confidence, ms, and the expandable feature trail are unchanged | its own existing `_header`/`_footer`/`_bar`; `ref.watch(miriSynthesisProvider)` from `ai_decision_trail_card.dart` | none |
| `lib/core/widgets/content_context_card.dart` | **(1c)** `ContentContextCard.build` early-returns a new `_privacyCard()` whenever `kScreenContextUserToggle == false` (the whole pilot). Exact heading and body below. The legacy card is left **intact** behind the flag, and `ContentContextRow` is untouched | the file's own `Card` + `_Pill` + `_Diagnostics` + `InkWell` disclosure | none |

### 1c — the fixed wording

Heading: `Screen context — off`

Body: `MIRI is not reading anything on your screen. It only sees which app is open and when
you last tapped. Not available in this version.`

Those two strings are the same words as the consent form and the Day-0 sheet. There is a
comment in the file saying so. If one changes, all three change together.

The PILOT-06 nudge counters are still reachable, now under **Technical details** rather
than under a disclosure labelled "AI decision trail" on a card about screen reading.

### 1d — collapsed by default

- The Why panel starts closed and the link is one line of text, so the buddy avatar does
  not move.
- The Buddy tab's live model card keeps its "How MIRI decided this" trail closed, exactly
  as it did on Home.
- **Home does change in one way, by subtraction:** the always-on model card is gone from
  it. A student who never taps now sees *less* than before, not more, and "MIRI'S
  SUGGESTIONS" sits about one card higher. If you would rather the card stayed on Home as
  well as appearing on Buddy, put back the import and the sliver at the old line 105 — it
  is the same widget, so it costs nothing but duplication.

---

## What the "Why?" panel reads (all pre-existing providers)

| Line on screen | Source |
|---|---|
| minutes in study apps / everything else, apps opened, switches a minute | `liveFocusSnapshotProvider.featureVector` indices 1, 2, 3, 4 — raw, unscaled, straight off the vector the interpreter ran on |
| last screen tap | `ambientSignalProvider` — **only when `hasIdleEvidence`**, because `idleMs` is negative when accessibility has seen nothing and `AmbientSignal.idle` clamps that to zero |
| class + "% sure" | `classProbabilities[modelFocusClass]`, falling back to `confidence` |
| who had the last word | `MiriSynthesis.isHeuristicOverride`, `.heuristicOverride.label`, `.overrideReason`, and `.modelFocusClass` vs `.focusClass` |
| held-verdict line | `.isHeldVerdict` + `.heldAgeLabel` |
| the separate audit line | `todayRecordsProvider`, last record by timestamp, `.status.humanLabel` |
| the ms figure | `MLService.lastInferenceMicros` |

`session_duration` (index 0) is deliberately **not** shown: it is pinned to the training
median by `_buildRawFeatures`, so it is not a measurement of the student and printing it
as one would be the single dishonest number on the panel.

When the verdict is **held**, the panel reads `heldFocusSnapshotProvider` instead of the
live one, so it cannot print "no inference yet" underneath a live-looking headline.

---

## Phone checks (one per item)

`flutter analyze` and `flutter test` catch nothing about layout or copy. These are the
real checks. Run them on the OPPO after installing the arm64 APK.

- **A-1 (1a, collapsed).** Fresh launch, Home. Under the headline there is one small
  green "Why?" and nothing else new. The buddy avatar is in the same place. No probability
  bars anywhere on Home.
- **A-2 (1a, the numbers are real).** Use a whitelisted study app for 4–5 minutes, open
  MIRI, tap **Why?**. Then `adb logcat -d -s flutter | findstr "MLService"`. The
  `raw=[…]` line's index 1 ÷ 60 must equal the "minutes in your study apps" figure
  (±1 min, it rounds), index 2 ÷ 60 the "everything else" figure, index 3 the app count,
  index 4 the switch rate to one decimal. **If they disagree, stop — the panel is reading
  a different snapshot than the one that was classified.**
- **A-3 (1a, a heuristic outranks the model).** Open a whitelisted study app, put the
  phone down untouched for 3+ minutes (past the idle warn threshold), then open MIRI and
  tap Why?. It must say *"A rule outranked the model: Idle (heuristic)"*, name the class
  the model itself picked, and print the override reason. Expect a matching
  `[MiriStateEngine]`/override line in logcat.
- **A-4 (1a, held verdict).** Get a clear read first, then stay **inside MIRI** for about
  two minutes — MIRI excludes itself from the observation window, so the live snapshot
  empties. The headline gains `· as of N min ago`; the panel must say *"held over from an
  earlier window"* and must **not** say the model has no reading.
- **A-5 (1a, the audit line).** After the app has run through a scheduled block for 25+
  minutes, the last muted line names a rule-based status and a clock time. It must match
  the newest `focusRecords` doc for today in the Firestore console. It must read as a
  *separate* check — it never produced the face.
- **B-1 (1b).** Buddy tab. Directly under the state card: `ON-DEVICE NEURAL NETWORK`,
  the pill, `miri_model.tflite · ethoscore-v2 (1.0.0-tflite)`, four bars whose percentages
  sum to ~100.0%, a millisecond figure, and **"Runs on this phone — no internet needed."**
- **B-2 (1b, the guard).** Reboot the phone, open MIRI immediately. The pill reads
  `OBSERVING` and the body gives a reason — the ~3-minute floor, or the held-read line if
  a read survives. Cross-check `[MLService] live → Observing (guard)` in logcat.
- **B-3 (1b, the demo that settles it).** Airplane mode on. Use a study app for 4 minutes.
  Open the Buddy tab: the bars still move and the ms figure still updates. Nothing else in
  the app needs to work for this to prove the point.
- **C-1 (1c).** Same tab, scroll down. Heading reads exactly `Screen context — off`; body
  reads exactly the three sentences above; the pill says `OFF`; there is **no switch** and
  no LIVE/HELD/WATCHING state.
- **C-2 (1c).** Tap **Technical details**: the PILOT-06 per-day nudge counters are still
  listed, along with accessibility status.
- **D-1 (1d).** Fresh install: nothing is expanded anywhere. Tap Why?, leave the tab, come
  back — it is closed again (deliberate: the state is per-build, not persisted, so a
  student never finds the diagnostics open by surprise).

---

## Flagged, not fixed

1. **The Buddy tab now shows the softmax twice.** `LiveModelCard`'s four bars and
   `AiDecisionTrailCard`'s "2. ANN SOFTMAX" section are the same distribution in two
   styles, one screen apart. I did not remove or collapse either, because you asked for
   the trail card to stay. If you want it tidied for the defense, the smallest change is
   to wrap the `AiDecisionTrailCard()` sliver in a disclosure — one private widget, no
   logic touched.
2. **`AiDecisionTrailCard` still contradicts a held verdict.** It watches
   `liveFocusSnapshotProvider` directly, so while the headline shows a held class the card
   underneath prints *"Warming up — not enough foreground signal yet"* and *"No inference
   yet."* The new Why panel does not have this bug; the old card still does. The fix is
   three lines (watch `heldFocusSnapshotProvider` when `synthesis.isHeldVerdict`), and I
   have not made it.
3. **`FocusSnapshot` still carries no guard reason.** `getCurrentFocusState()` returns a
   bare `FocusSnapshot.empty()` from three paths — model not loaded (`ml_service.dart:569`),
   window under the raw foreground minimum (`:590`), and `_isLowSignalOrOod` (`:606`,
   itself either the ~157 s floor or `|z| > 4` on features 0–4). The UI cannot tell a thin
   window from an out-of-range feature. Both new surfaces say only what existing state can
   prove. Adding `final String? guardReason;` and setting it at the three return sites is
   ~6 lines; your call, and it is a change to an ML model class, so not one I make silently
   before a pilot.
4. **The audit layer is not a layer of the Now verdict.** `AlignmentService` runs on its
   own ~3-minute timer and never feeds `miriSynthesisProvider`. Both surfaces present it as
   a separate check, which is what it is. Wiring it into the synthesis would change
   behaviour, not just display.
5. **Two vocabularies for the same idea.** Students now pick blocks called **Study** and
   **Light tasks** (UX-SCHED-01), while the model's own classes are still **Deep Work** and
   **Shallow Work** — and both appear on screen, two taps apart. Nothing is wrong, but a
   panel member will ask. One sentence in the defense handles it: the block names are what
   the student *plans*; the class names are what the classifier was *trained on*, and
   renaming them would break train/serve parity with the thesis figures.
6. **Home still shows `prescriptiveInsightsProvider` tips** — a second advice source that
   can disagree with Reflect's "Try this". Unchanged from the last patch; still flagged.

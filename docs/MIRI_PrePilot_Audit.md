# MIRI Pre-Pilot Audit

Audited on 2026-09-19. Scope: the live tree in `code_dump.txt` (FILE 78–181), the Colab pipeline v2.1.0, `assets/scaler_params.json` as it appears in the dump, and Chapters 1–4 (SUPER-FINAL A7–A10). Backup files are cited only to explain history.

Labels: **Confirmed** means I read it in the executable code. **Suspected** means it is inferred and needs a runtime check or a file I don't have.

---

## 1. Executive summary

- **The ANN picks the focus class. Rules decide whether MIRI says anything and what it says.** In the live synthesis path, the displayed class is the TFLite argmax (EMA-smoothed), except when one of two heuristic overrides fires. Everything after the class is hand-written: the emotion shown on the buddy, whether a nudge fires, the nudge text, the cooldowns, and the BLE byte. (Confirmed)
- **A second nudge source ignores the ANN completely.** `AlignmentService` runs every 3 min. It derives a status from hard-coded thresholds on the last hour of usage and can show its own nudge. It also writes the only history that goes to Firestore, and that history feeds Reflect, the insights, and the "you tend to drift at…" forecast. The ANN's output is never stored. (Confirmed)
- **In a release build, Gemini is never called.** `ContentEvaluator.cloudEnabled` defaults to `false`. The only assignment to `true` is inside a `kDebugMode`-only harness in `main.dart`. The "Cloud AI Context" switch in the app does not touch that flag; it turns on-device title reading on and off. In a debug build, Gemini receives raw YouTube/TikTok titles or Chrome hostnames, plus a hard-coded study goal, every 15 s. (Confirmed)
- **Content-aware overrides can only suppress nudges.** They upgrade At-Risk or Distracted to Shallow Work. The cloud path therefore never creates a nudge. Your nudges work without Gemini. (Confirmed)
- **One of the 7 features is not measured.** `session_duration` is held at the scaler median (314.847 s), so at runtime the model gets 6 live inputs and 1 constant. This also breaks the training identity whitelisted + non-whitelisted ≈ session_duration. (Confirmed)
- **Firestore contradicts the thesis's "nothing leaves the phone" wording.** Every 3 minutes, a behavioral summary goes to Firestore (status, screen minutes, per-category seconds, schedule IDs), along with schedules, focus sessions, questionnaire answers, and email. Chapter 4 p.137 says the repository "does not transmit stored behavioral information … to external cloud services." (Confirmed)
- **The training-pipeline claims need correcting.** The model has **13,892** parameters, not about 21,000. "3× above the 3×IQR fence" is arithmetically impossible for row 149. The 93.3% is float-Keras CV, not the INT8 model you ship. Chapter 4 never reports the macro-F1 that Objective 3 promises (it's 0.9308 ± 0.0279 in the JSON). (Confirmed)
- **The biggest pilot risks are operational, not ML.** The Dart engine (and with it inference and nudges) dies when a student swipes MIRI out of Recents or the OEM kills it. Only the OPPO launcher is excluded from the usage window, which biases features on Samsung, Xiaomi, vivo, and similar phones. There is no BLE auto-reconnect. The consent form must describe Firestore and Accessibility. (Mostly Confirmed; the impacts are Suspected)

**Three things to do before the pilot:**

1. **Install a release APK on every pilot phone, and delete `_startContentDebugHarness`.** That makes the cloud path unreachable, matching the thesis on inference.
2. **Rewrite the consent form and the thesis privacy sentences** (drafts in Task 3). Name Firestore sync, Accessibility title reading (opt-in), and overlay nudges. The current wording is false because of Firestore alone.
3. **Decide whether the rule-based audit nudges stay on**, and instrument nudge provenance so the pilot measures the ANN-vs-rules share instead of guessing it. Patches P2 and P6 are below.

---

## Addendum F — defense and thesis text (2026-09-21)

Written from the code, not from the comments. Every factual claim below names the file it
came from so you can open it on the spot if a panel member asks.

### F1 — "Why the Smart Buddy, if the phone already nudges?"

*(Three paragraphs. Use them as spoken answers, or drop them into Chapter 3 under the
hardware rationale.)*

The two channels do not carry the same message. The buddy carries all six emotional
states the engine produces — proud, focused, neutral, concerned, alert, idle — because the
root listener in `main.dart` sends `next.buddyCommand` over BLE on **every** change of
`buddyEmotion`, with no filter. The phone's overlay nudge carries two. `MiriNudge.onFaceTick`
returns early unless the face has `repeatsWhileUnchanged`, and that flag is set only for
Distracted and At-Risk. So Deep Work and Shallow Work are, by construction, unsayable on
the phone: the only positive acknowledgement a student can receive from MIRI is the buddy's
face. A system that speaks exclusively to tell you that you are failing is a system students
learn to silence.

They also cover opposite situations. The first line of `MiriNudge.blockedReason` is
`if (appInForeground) return 'MIRI is open'` — while MIRI itself is the app on screen, the
overlay says nothing at all, by design, because an overlay over its own UI is noise. The
buddy has no such gate: it is not on the phone, so it keeps showing state while the student
is inside MIRI, while the student is in another app, and while the phone is face-down on
the desk. The overlay covers exactly the window the buddy is least useful in — the student's
eyes are on the screen, in some other app — and the buddy covers the rest. The nudge is also
rate-limited (a 45 s hard floor over everything, then 90 s for a face change and 3 min for a
repetition or an audit finding); the buddy's state is continuous and has no cooldown at all.

The third difference is the one Chapter 3 argues for directly: modality. The overlay is an
*interruption* — it appears over whatever the student is doing, holds attention for six
seconds, and demands to be read. The buddy is *ambient* — it sits in peripheral vision and
is glanced at, or not, at the student's discretion; it costs nothing to ignore and nothing
to check. Chapter 3's calm-technology framing is the reason the project has hardware at
all: a persistent, low-cost, non-interruptive display of state is not something a
notification can be.

> **State plainly, in the defense and in the thesis: this pilot does not measure whether the
> buddy is more effective than the phone nudge.** Nothing in the study design compares a
> buddy-plus-phone condition against a phone-only one, and with a single one-week cohort
> there is no arm to compare against. What the argument above establishes is that the two
> channels carry **different content in different situations** — a design rationale, not an
> effectiveness result. Any sentence of the form "the buddy is more effective" is
> unsupported by this study and should not appear.

### F2 — "Where is the AI?" (panel answer, ~150 words)

> The AI is a four-class artificial neural network that runs entirely on the phone. Every
> five minutes MIRI builds seven features from Android usage events — session duration, time
> in whitelisted study apps, time in everything else, the number of distinct apps, the app
> switch rate, and the time of day as a sine–cosine pair — scales them with the same
> RobustScaler fitted during training, and runs them through a TensorFlow Lite model
> embedded in the APK. The model is 13,892 parameters, 22.1 KB after INT8 quantization, and
> classifies in under two milliseconds. Its cross-validated macro-F1 is 0.931 ± 0.028.
> Nothing is sent anywhere: there is no inference server.
>
> MIRI is deliberately hybrid. The network decides *what state the student is in*. A
> hand-written rule layer decides *what MIRI does about it* — which face the buddy wears,
> whether a nudge is allowed to fire, and what it says. Two documented heuristics can also
> override the network when a signal exists that the seven features cannot carry: a student
> idle inside a study app looks identical to a student deep in a document.

*(Word count of the quoted answer: about 200. If you need it nearer 150, cut the second
sentence of the last paragraph — the two-heuristic detail — and keep the honesty sentence.)*

### F3 — Chapter 5, future work: an on-device embedding model in place of the cloud relevance check

> The current build performs no content relevance checking. An earlier development branch
> sent the foreground window's title to a cloud language model to judge whether the material
> on screen matched the student's scheduled activity; that path is disabled in the pilot
> build and the screen-context feature is off, because sending window titles off-device is
> not defensible under this study's consent terms. The capability it was reaching for is
> nevertheless the single largest gap in the present classifier: MIRI can see *which* app is
> open, but not *what* the student is doing in it, so an hour of lecture video and an hour
> of entertainment video in the same app are indistinguishable.
>
> A defensible replacement is a small sentence-embedding model quantized to TensorFlow Lite
> and shipped in the APK alongside the existing classifier. The window title and the
> student's own scheduled block label would each be embedded on the phone, and their cosine
> similarity used as a relevance score; the title would never leave the handset, and no
> network permission would be involved. The engineering cost is modest — such models are
> commonly in the 15–25 MB range after quantization, against MIRI's current 22 KB, which is
> the real trade-off to report.
>
> Building it requires data the present study does not collect. Specifically: (a) a labelled
> corpus of window titles paired with the study activity they belong to, gathered with
> explicit consent from students in the same population, since Philippine university titles
> mix English, Filipino, and course-code shorthand that a general-purpose embedding model
> will not have seen; (b) per-title relevance judgements from the students themselves rather
> than from the researchers, because relevance is defined by the student's own goal for that
> block; and (c) a held-out set of *adversarial* titles — entertainment content with
> academic-sounding names, and legitimate study material with informal names — since those
> are precisely the cases the current app-category heuristic gets wrong. A pilot of this kind
> would need its own consent instrument, because collecting titles is materially more
> intrusive than collecting package names, and that distinction should be stated to
> participants in exactly those terms.

### F4 — Chapter 5, limitation: study material inside non-whitelisted apps

> MIRI's feature set distinguishes time in whitelisted study apps from time in everything
> else, and the whitelist is a list of installed applications. With screen-context reading
> disabled in this build, MIRI has no way to tell what a student is doing inside an app —
> only which app is open. A student who studies from lecture recordings on YouTube, or from
> a course site in Chrome, therefore accumulates *non-whitelisted* app duration while
> genuinely studying. Depending on how much of the five-minute window that time occupies,
> the classifier can return Distracted or At-Risk, and inside a scheduled high-cognitive
> block that verdict is allowed to raise a nudge. The student is interrupted for working.
>
> This is a limitation of the feature representation, not a defect in the trained model:
> the information needed to separate the two cases is not present in any of the seven
> inputs, and no amount of retraining on the same features would recover it.
>
> The build mitigates it rather than solving it. When a student starts a focus session they
> may add apps to a **per-session whitelist**, which MIRI merges with the standing whitelist
> for the life of that session and then discards, so YouTube counts as study time for the
> lecture they are actually watching without permanently being classified as a study app.
> This mitigation depends on the student remembering to use it, which is itself a finding
> worth reporting: the pilot should record how often the session whitelist was used, and
> whether nudges during self-reported study sessions cluster in students who did not use it.
> The durable fix is content awareness on the device, described in the preceding section.

---

## Addendum H — package visibility: the whitelist could never be populated (2026-09-22)

**Severity: this was a pilot blocker.** Found on the OPPO CPH2037 (Android 12) during
Day-0 setup, after the app-categorisation screen showed "Nothing to sort yet".

**The chain, confirmed end to end from device logs and source:**

1. MIRI targets API 35 (`dumpsys package ph.edu.uc.miri` → `targetSdk=35`) and the phone
   runs Android 12, so Android's package-visibility filtering applies. The manifest
   declared **no `<queries>` element and no `QUERY_ALL_PACKAGES`**.
2. `MainActivity.isLaunchable(pkg)` therefore could not resolve a launcher intent for any
   package and returned **false for every app**.
3. `AppInventoryService.loadCandidates()` drops every entry whose `isLaunchable` is false,
   so it returned an empty list.
4. `app_inventory_screen.dart:112` rendered "Nothing to sort yet" — the `data:` branch with
   an empty list, **not** the `error:` branch, which is why Usage Access appeared healthy.
5. `saveAssignments()` never ran, so the `whitelisted_apps` SharedPreferences key was never
   written. It is the only writer of that key in the whole tree.
6. `MLService._buildRawFeatures` found an empty whitelist, so
   **`whitelisted_app_duration` (feature index 1) was 0.0 in every live inference.**

Device evidence, 25 minutes, several different foreground apps, every line:
`raw=[314.847, 0.0, …]`.

**Why it matters more than it looks.** With feature 1 structurally pinned at zero, the
deployed model cannot output Deep Work on a real handset — every window collapses to
Distracted or At-Risk no matter what the student does. A pilot run on the pre-fix build
would have returned a week of Distracted for every participant, and nothing in the data
would have distinguished that from a genuine finding. The archetype self-test
(`[ModelStatusCard] archetype … wins=true`, p=0.996 for all four classes) passed
throughout, because it feeds synthetic vectors directly to the interpreter and bypasses
the whitelist entirely. **The classifier was never the problem; the input pipeline was.**
That is the honest way to state it in the defense.

Usage *minutes* were correct all along, because `PACKAGE_USAGE_STATS` is not subject to
visibility filtering — only launcher resolution and app labels are. That split is what
made this hide for so long: the audit path looked healthy while the ML path was starved.

**Fix (MIRI-VIS-01, `docs\MIRI_pkg_visibility_20260922.zip`).** A `<queries>` block
declaring visibility of apps carrying a launcher icon, as a direct child of `<manifest>`.
`QUERY_ALL_PACKAGES` was deliberately not used — broader than needed and Play-restricted.
`flutter analyze` and `flutter test` cannot verify a manifest change; verification is
runtime check **V-2** (feature index 1 greater than zero in `[MLService] live →`).

**Consequences to carry into the written work:**

- The consent form must state that MIRI lists the apps installed on the phone that have a
  launcher icon, so the student can categorise their own apps.
- Addendum F4's per-session mitigation is **partly wrong as written**:
  `session_start_screen.dart:116` offers a hardcoded ten-package list that does not include
  YouTube and is not derived from the device. With the standing whitelist working, YouTube
  can be marked Study permanently, but the *per-session* route cannot reach it. F4, the
  consent form and the Day-0 sheet all need that correction.
- The go/no-go checklist gains a line: **feature index 1 observed above zero on every pilot
  phone before handover.** No phone ships without it.

### Verified on device, 2026-09-24 (CPH2037, Android 12)

Patch applied, release arm64 APK installed over the top (no data loss). All four runtime
checks pass.

**V-1 · Inventory populates.** Ten apps listed with platform labels and 7-day minutes,
where the screen previously said "Nothing to sort yet":
`hydrated resolver with 9 user overrides`.

**V-4 · Labels resolve.** "Facebook", "Messenger", "JW Library", "Keep notes" — real
platform labels, not `_humanisePackageId` guesses. The second symptom of the same bug.

**V-2 · Feature index 1 is alive.** Whitelisted seconds climbing on live device data:

| Time | `whitelisted_app_duration` | Class | p |
|---|---|---|---|
| 16:35:20 | 19.0 | Distracted | 0.95 |
| 16:36:06 | 64.0 | Distracted | 0.60 |
| 16:36:20 | 73.0 | **Deep Work** | 0.50 |
| 16:36:40 | 93.0 | **Deep Work** | 0.50 |

`session=false` throughout — this is the *standing* whitelist, with no focus session
running. Before the patch this column read 0.0 in every logged inference without
exception.

**V-3 · Deep Work is reachable, and the whole chain fires.**
`[MIRI] dispatch proud (class=Deep Work, source=model)`.

That one line carries four separate confirmations: the ANN reached Deep Work on **live
device data** rather than a synthetic archetype; `source=model` means **no heuristic
override was needed**, so the network's own answer stood; the emotion is `proud` rather
than `focused`, which only occurs for Deep Work **inside a high-cognitive block**, so the
schedule gating is correct; and the command reached the BLE dispatch.

Before this run, the only evidence the deployed model could express Deep Work was the
archetype self-test, which feeds synthetic vectors straight to the interpreter and bypasses
the whitelist. This is the first live positive verdict MIRI has produced on a real handset.
**Cite this run in Chapter 4, not the archetype test** — it is the one that demonstrates
the system rather than the model.

Note for the write-up: Deep Work won at `p = 0.50`, a thin margin over the runner-up.
Worth re-observing at a saturated window (whitelisted seconds near 300) before quoting any
confidence figure.

---

## Addendum G — post-pilot Colab work (plan only, 2026-09-21)

Nothing here is to be run before the pilot; the shipped model and the shipped scaler must
stay byte-identical to the ones the pilot ran on, or the pilot measures a build that does
not exist. Each item states what to run, what to record, and what result would change the
thesis.

### G1 — Report INT8 accuracy and macro-F1 on held-out folds

**Why.** Chapter 4's 0.934 accuracy and 0.931 ± 0.028 macro-F1 are float-Keras
cross-validation numbers. The APK ships an INT8-quantized TFLite model. No number in the
thesis describes the artefact that actually ran on the students' phones, and a panel is
entitled to ask for one.

**What to run.** Re-use the existing stratified CV split, unchanged and with the same seed.
For each fold: train as before, quantize that fold's model with the identical converter
settings used for the shipped model (same representative dataset function, same
`target_spec`), then run the **quantized** model over that fold's held-out rows through the
TFLite interpreter — not through Keras, and not on training rows.

**What to record.** Per-fold accuracy and macro-F1 for the INT8 model, their mean and
standard deviation, and the per-fold *delta* against the float numbers already in the table.
Also record the confusion matrix of the INT8 model summed over folds, because quantization
damage is rarely spread evenly across four classes.

**What would change the thesis.** If the INT8 macro-F1 is within roughly one standard
deviation of the float figure, add one row to the Chapter 4 table and one sentence saying
quantization cost is within CV variance. If it is materially lower — and the likeliest place
for that is Shallow Work, the class with the least separation — then the headline number in
Chapters 1 and 4 must become the INT8 one, because that is the model that was deployed.

### G2 — Calibrate the quantizer on shuffled rows

**Why.** The representative dataset for post-training quantization is currently drawn from
the first 200 rows of the training frame. If the collection log is ordered — by participant,
by session, or simply by time — those 200 rows are not a sample of the feature distribution;
they are a sample of whoever was logged first. The activation ranges the quantizer picks
from them then mis-scale everything the model sees in the field.

**What to run.** Shuffle with a fixed seed before taking the calibration slice, and take a
larger slice while you are there (500 rows costs seconds). Then compare the two quantized
models — the first-200 one and the shuffled one — on the same held-out data from G1.

**What to record.** Macro-F1 for both, and the per-class probability distributions side by
side on a fixed batch of inputs. A useful quick check: feed both models the scaler's own
median vector and compare the softmax outputs.

**What would change the thesis.** If the shuffled-calibration model is measurably better,
say so and ship it in the post-pilot build — and note in Chapter 5 that the pilot ran on the
first-200 version, because the pilot results belong to that artefact. If the two are
indistinguishable, that is also worth one sentence: it demonstrates the result is not an
artefact of calibration-set choice.

### G3 — Six-feature ablation without `session_duration`

**Why.** `session_duration` is pinned to the training median at runtime
(`MLService._buildRawFeatures`, feature index 0), so the deployed model receives six live
inputs and one constant. Training on seven features while serving six-plus-a-constant is a
train/serve mismatch that Chapter 4 currently does not discuss.

**What to run.** Retrain the identical architecture on six features, dropping
`session_duration` entirely, using the same CV split, the same seed, and the same
hyperparameters. Refit the RobustScaler on the six remaining columns — do not reuse the
seven-column one.

**What to record.** Macro-F1 and per-class F1 for six features against seven, the new
parameter count and INT8 size, and the new scaler center/scale so the app's
`scaler_params.json` contract can be updated in one step if you adopt it. Also record
whether the identity `whitelisted + non_whitelisted ≈ session_duration` that held in
training is now simply gone, which is the cleaner story.

**What would change the thesis.** If the six-feature model matches the seven-feature one,
adopt it: the pinned-median workaround disappears, `live_model_card.dart` already handles a
six-long vector (`_namesFor`), and Chapter 4 gains a paragraph that turns a known defect into
a deliberate design decision. If it is worse, the pin stays and Chapter 5 must document it
explicitly as a limitation rather than leaving it in a code comment.

### G4 — The sweep corner: 12 apps at 8 switches/min reading as Deep Work

**Why.** Your debug sweep produced Deep Work with confidence up to 0.996 at `app_count = 12`
and `app_switch_rate = 8`, whenever any of the window was whitelisted. That combination is
the behavioural signature of frantic task-switching, and it is being read as the most
focused class available. The OOD guard does not catch it: at the shipped scaler values,
`app_count = 12` sits at z ≈ 2.67 and `asr = 8` at z ≈ 3.23, both inside the `|z| > 4`
bound. The bound cannot be tightened to catch this without also rejecting the ≥ 6-app
At-Risk case (z ≈ 0.67), which is well inside any defensible fence — so this is a training
problem, not a guard problem, and that is why the guard was left alone before the pilot.

**What to run.** First, establish whether it is extrapolation or a genuine learned response:
count the training rows with `app_count ≥ 10` **and** `app_switch_rate ≥ 6`, broken down by
label. If that cell is empty or nearly empty, the model has never seen this behaviour and
the 0.996 is extrapolation into a region the data does not cover.

Then, in order of preference:

1. **Report the hole.** Produce a 2-D decision-surface plot over `app_count` ×
   `app_switch_rate`, holding the other features at their medians and the whitelisted share
   at a few fixed levels. This figure belongs in Chapter 4 or the appendix whatever else you
   do — it is the most honest possible answer to "how do you know it generalises?"
2. **Fill the hole with data**, if any post-pilot collection happens: rows at high app count
   and high switch rate, labelled by the student, in both whitelisted and non-whitelisted
   conditions.
3. **Only if 1 and 2 are not enough:** add a documented rule-layer guard on the same footing
   as the existing idle override — high switch rate plus high app count cannot be presented
   as Deep Work — and describe it in Chapter 3 alongside the other two heuristics. Do **not**
   fix this by widening or narrowing the OOD bound; the bound is a distance test on single
   features and cannot express a joint condition.

**What to record.** The training-cell counts, the decision-surface figure, and — if you add
a guard — the same before/after sweep so the fix is shown to work and shown not to disturb
the ordinary cases.

---

## Addendum E — UX patch did not land (2026-09-20, 21:20 run)

- **Symptom.** `docs\logs\miri_20260920_212022.log` lists every file as `NEW 2\lib\…`. MIRI-Apply copied the patch into `ecm\2\`, not into `lib\`.
  - Analyze, test, and build therefore ran on **unchanged** code. The APK sha256 prefix `77E0539E95FB` is identical to the 20:36 build, and `lib\models\schedule_model.dart` still has its old mtime.
- **Cause.**
  - `$env:TEMP` is an 8.3 short path (`CHARMA~1`, one character shorter than `Charmagne`).
  - `Get-ChildItem` returns long paths, so `Substring($tmp.Length)` started one character early and kept the last digit of the timestamp ("2").
  - The same off-by-one produced the harmless leading `\` in the 2026-09-19 `apply_pilot_patch.ps1` output. That patch did land (Join-Path tolerated it).
- **Fixed in `docs\MIRI-Apply.ps1`** (original kept as `docs\MIRI-Apply.ps1.bak_20260920`):
  - It now unzips under `%LOCALAPPDATA%` and re-reads the folder's long FullName.
  - Unusual paths are now a **hard stop** unless `-AllowUnusual` is passed.
- **Cleanup and re-apply.**
  - Delete `ecm\2\`.
  - Re-run with `-Force`: the ledger already holds this zip's hash from the failed run.

---

## Addendum D — build result, UX patch, OOD question (2026-09-20)

- **Release build: OK.** `docs\logs\miri_20260920_203652.log` shows analyze with 2 infos, **59/59 tests passed**, and `Built build\app\outputs\flutter-apk\app-release.apk (77.6MB)`. The APK is large because it bundles every ABI. `flutter build apk --release --split-per-abi` would give a smaller arm64 APK for sideloading (optional).
- **UX patch** (`docs\MIRI_ux_patch_20260920.zip` + `docs\MIRI_ux_PATCH_NOTES.md`):
  - **UX-SCHED-01:** deepWork is hidden from the picker and reads "Study"; shallowWork reads "Light tasks". The enum and gating are unchanged. The notes list every place a block type is read.
  - **REFLECT-02:** three cards (Your pattern / What's likely next, gated on 3 days / Try this), each with a source line. There are no new analytics.
- **The debug sweep log was not attached.** `docs\logs` held only the build log. The analysis below uses the values quoted in chat plus `scaler_params.json`.
- **OOD guard vs. the sweep (computed from the scaler, Confirmed):**
  - app_count 12 → z = (12−4)/3 = **2.67**.
  - asr 8 → z = (8−1.588)/1.987 = **3.23**.
  - The guard fires only above |z| = 4, i.e. app_count ≥ 17 or asr > 9.54.
  - 6 apps → z = **0.67**, which is fully in-distribution. **No OOD bound can catch the "≥6 apps → At-Risk" behaviour.**
- **What each behaviour does in the pilot:**
  - **Deep Work at 12 apps / asr 8** is a missed nudge plus a wrong "proud" face. It is not spam.
  - Tightening the guard (e.g. |z| > 2.5 on f3/f4) would turn it into "Observing", then a held verdict, then idle. **That still produces no nudge.** The only gain is the face.
  - The cost is unknown: if the training data's Distracted/At-Risk rows sit at asr 6.6–9.5 or 12–16 apps, a tighter guard would silence **true** detections. That can't be checked without the CSV (`df.groupby("label")[["app_count","app_switch_rate"]].describe()`).
  - **At-Risk at ≥6 apps with 100% study apps** is a **false-positive nudge** inside study blocks. Multitasking across Docs, Chrome, Drive, a PDF reader, and similar apps will trigger "At-Risk — notice a little focus drift."
- **Recommendation: don't change the guard before the pilot; document both.**
  - Document both as limitations of a model trained on scripted archetypes.
  - Measure the second one in the pilot: P6 `change/model` counts, plus a daily check-in question ("Did a reminder fire while you were using only study apps?").
  - A rule-based fix, such as "don't escalate when the study-app share is ≥ X%", would be a third heuristic override. It would need disclosure, and a decision from you.

---

## Addendum C — patch applied (2026-09-20)

- **Applied** with `docs\apply_pilot_patch.ps1`. `flutter test`: 59/59 passed, including `derive_status_productive_share_test`. `flutter analyze` on `lib\`: 2 infos only (`live_model_card.dart` prefer_const; `main.dart` deprecated `androidProvider`). The other 145 came from an unzipped copy under `ecm\Claude outputs\`, which the user has moved out.
- **Release build: result not yet recorded.** The pasted log ends mid-build. The Gradle 8.9, AGP 8.7, and Kotlin 2.1 notices are deprecation warnings only; don't upgrade before the pilot.
- **The script ran twice. Backups:**
  - `.miri_backup_20260920_201811` holds the **true originals**. It is the only valid undo source.
  - `.miri_backup_20260920_201822` holds already-patched copies. Don't restore from it.
- **Kotlin diff (user-verified).** The only code changes are PILOT-A1 and PILOT-A3.
  - `MiriContentExtractor.kt`: the 13 `// ══ … ══` banner comments were mis-encoded when the file was rebuilt from the dump (the `═` byte 0x90 has no cp1252 mapping).
  - **I checked every non-comment line with a non-ASCII character. There are three:**
    - the noise regex `Regex("""·\s*[\d.]+[KMB]?\s*views?""")`;
    - two `Log.i` messages containing `→` and `—`.
  - All three decoded correctly (every byte of `·`, `→`, `—` maps in cp1252), and none appears in the whitespace-ignoring diff, so they are byte-identical to the originals. **No string literal or regex was corrupted.** The headers are cosmetic. The optional `docs\restore_extractor_headers.ps1` restores the original file from `…201811` (keeping its BOM and CRLF) and re-applies only PILOT-A1.
  - `MiriForegroundService.kt` lost its UTF-8 BOM. That's harmless; Kotlin accepts either.
- **`androidProvider` → `providerAndroid`: leave it until after the pilot.** It's an info-level deprecation. App Check isn't enforced, and Gemini isn't called in release, so switching changes nothing the pilot relies on. The replacement API has no precedent in this codebase, so it would be an inferred edit to a startup path.
- **Output hygiene (user rule, 2026-09-20).** Never place unzipped source trees where they can land inside `ecm\`. Deliver only `.zip`, `.md`, or single documents to `ecm\docs\`. Suggested, not applied: add `analyzer: exclude: ["Claude outputs/**", ".miri_backup_*/**"]` to `analysis_options.yaml`, so stray copies can't pollute `flutter analyze` again.

---

## Addendum B — pilot decisions and Firestore rules (2026-09-19, third pass)

**Decisions recorded**

1. **Audit nudges stay ON.** `deriveStatus` gets PILOT-01, the productive-share rule. See `pilot_patch/PATCH_NOTES.md` for the rule and the before/after table: 35 min Google Docs in a study block goes from `misaligned` + nudge to `aligned`, no nudge.
2. **Screen Context is OFF.** The switch is hidden (`kScreenContextUserToggle = false`), awareness is forced off at launch, and the A1 `url_bar` fix is applied for later builds. `strings.xml` uses the "not in this version" wording.
3. **The Firestore sync stays, and is disclosed** using the Task 3 option-B sentences. Reflect depends on it.
4. **Applied:** P1, P3 (Samsung launcher added; `com.oppo.launcher` was already present), P4, P5, P6, A3, A5. P2 is **not** applied.

**Your console rules (pasted 2026-09-19): review**

- `match /users/{userId}/{document=**}` is correct. Under `rules_version = '2'`, `{document=**}` matches zero or more segments, so it covers the user document **and** every subcollection. There is no test-mode expiry. The trailing default-deny block is correct. **OK for the pilot. (Confirmed by reading the rules.)**
- `miriMLSamples` is **not written by the live app**. `background_worker.dart`'s header says that pipeline moved to a separate "MIRI Data Logger APK". If that APK is not part of this pilot, replace the block with `allow read, write: if false;`. If it is, the consent form must add it. The rule comments say samples are "immutable", but `allow update` is granted, so the comments and the rules disagree (flagged, not changed).
- `firestore.rules` doesn't exist locally, so `firebase deploy --only firestore:rules` (the rule file's own instruction) would fail or deploy nothing. Save the console text as `firestore.rules` in the project root so the repo and the console match.
- **Rules Playground checks:**
  - `get /users/A/focusRecords/x` as `A` → allow.
  - The same path as `B` → deny.
  - Unauthenticated → deny.
  - `get /users/A` as `A` → allow. This confirms the `**` covers the parent doc.

---

## Addendum A — config files (2026-09-19, second pass)

New inputs: `AndroidManifest.xml`, `build.gradle.kts`, `proguard-rules.pro`, `accessibility_service_config.xml`, `strings.xml`, `firebase.json`. Also your file timestamps for Q4. Code citations are to the live tree in the dump.

### A1. New finding: in Chrome, MIRI can capture what the student types (Confirmed)

This one matters for consent. With content awareness on, `MiriContentExtractor.kt` · `pickChromeTitle` takes the text of `com.android.chrome:id/url_bar` and passes it through `sanitiseIfUrl`:

```kotlin
if (!s.startsWith("http") && !s.contains("/") && !s.contains(".")) return s
```

While a student is typing a search into Chrome's address bar (say `philippine history quiz answers`), that text has no `/` or `.`, so it comes back unchanged. It becomes the captured "title": it is shown in the Buddy tab's "What MIRI is reading" card, and in debug builds it is sent to Gemini. The fallback `chrome-heading` picks the shallowest text node on the page, which can also be text the student typed into a web form. **`strings.xml`'s claim that it "never reads what you type" is false for Chrome while Awareness is on.**

**Fix.** Accept the URL bar only when its text looks like a URL. This uses only `String` methods already used in this file, so there is nothing to infer:

```kotlin
// MiriContentExtractor.kt · pickChromeTitle, inside the url_bar branch
val raw = r.text ?: continue
if (raw.contains(' ') || !raw.contains('.')) continue   // a typed query, not a URL
val host = sanitiseIfUrl(raw)
```

Optional, stronger version: skip editable nodes when building `NodeRec` (the two `NodeRec(text = n.text?.toString(), …)` sites) with `if (n.isEditable) …`. `AccessibilityNodeInfo.isEditable` has **no precedent in your code; this line is inferred.** `flutter analyze` does not compile Kotlin, so verify with `flutter build apk --debug`.

**Runtime repro (debug build, since Kotlin logs are silent in release per `MiriLogging`):** turn Awareness on and open Chrome. Tap the address bar and type `philippine history quiz answers` without pressing Enter. Wait 3 s, then open MIRI → Buddy tab → "What MIRI is reading".
- Before the fix, the card shows the typed text.
- After the fix, it shows the previous hostname or "not evaluated".

The simplest pilot alternative is to leave Awareness off and hide the switch (it's already off by default).

### A2. `typeViewTextChanged` is used only as a timestamp (Confirmed)

In `MiriAccessibilityService.kt` · `onAccessibilityEvent`, the only handling of `TYPE_VIEW_TEXT_CHANGED` is:

```kotlin
AccessibilityEvent.TYPE_VIEW_CLICKED,
AccessibilityEvent.TYPE_VIEW_SCROLLED,
AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> {
    val at = System.currentTimeMillis()
    lastInteractionMap[pkgName] = at
```

`event.text`, `event.source`, and `event.beforeText` are never read. `TYPE_WINDOW_STATE_CHANGED` records the package name for every app, and logs `className` only in debuggable builds. Node traversal happens only in `MiriContentExtractor.onWindowSignal`, which returns early unless `contentAwarenessEnabled || probeEnabled` **and** `packageName in contentPackages`. Both flags default to `false`. `onServiceConnected` re-applies `info.packageNames = null` at runtime, so the missing XML filter is deliberate: foreground and idle tracking need every app.

Two honesty points still apply.
1. Android itself delivers the typed characters to MIRI inside those events. MIRI discards them, but it does receive them.
2. Removing `typeViewTextChanged` would make the idle rule fire on students who are typing notes. Keep it, and word the disclosure accurately.

**Replacement `accessibility_service_description` (fits the code once A1 is fixed):**
> MIRI uses Accessibility to notice which app is open and when you last tapped, scrolled or typed, so your companion can tell focused work from drifting. It records only the time of these actions, never the words you type, your messages or your passwords. If you turn on Screen Context, MIRI also reads the title of the video or page open in YouTube, TikTok or Chrome to check it against your study block; the title is not saved.

Use the same sentences in the consent form.

### A3. Q6: manifest and `MiriForegroundService` on Android 12 (OPPO CPH2037) and Android 16 (Samsung SM-A1560)

- **Manifest (Confirmed OK):** `foregroundServiceType="specialUse"`, `FOREGROUND_SERVICE_SPECIAL_USE`, and `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` are all present. `targetSdk = 35`, so Android 16's behavior changes for apps targeting 36 do not apply.
- **The `startForeground(1001, notification, FOREGROUND_SERVICE_TYPE_SPECIAL_USE)` branch runs for every API level ≥ Q.** On API 29–33, the constant is compiled in from `compileSdk 36` and matches the manifest value, so the subset check passes. That fits your note that it runs on the Android 12 OPPO. (Low risk, confirmed by your field report.)
- **The first start is safe on both phones.** `startForegroundService` is called from `MainActivity` while MIRI is on screen (auth listener → `_initAmbientAgent`).
- **Restart after the process dies is the real risk (Suspected).** `onStartCommand` returns `START_STICKY` and calls `startForeground` with no `try`. When Android restarts the service in the background:
  - **Android 12:** MIRI holds `SYSTEM_ALERT_WINDOW`, which is an allowed exemption, so the restart should succeed.
  - **Android 15+ (targetSdk 35, so the Samsung A15 5G on Android 16):** the exemption only applies while an overlay window is visible. The call can then throw `ForegroundServiceStartNotAllowedException`, giving a "MIRI keeps stopping" dialog after OEM kills.
  - **Fix:** wrap it. `try { startForeground(…) } catch (e: Exception) { stopSelf(); return START_NOT_STICKY }`. Catching generic `Exception` avoids an API-31 class reference; the `try/catch` pattern already exists in `MainActivity.kt`.
  - **Repro on the Samsung:** open MIRI, go Home, run `adb shell am crash ph.edu.uc.miri`, wait about 1 min, then run `adb logcat -b crash`. Expected with the fix: no `ForegroundServiceStartNotAllowedException`.
- **Android 13+ restricted settings (new, practical, Confirmed Android behavior for sideloaded APKs):** on the Samsung (Android 16), the Accessibility toggle for a sideloaded MIRI is greyed out until the student opens **Settings → Apps → MIRI → ⋮ → Allow restricted settings**. The OPPO on Android 12 is not affected. Put this in the onboarding sheet, or Accessibility-dependent features (idle rule, app-switch push, Screen Context) silently won't run on newer phones.
- **POST_NOTIFICATIONS (Android 13+):** if it is denied, the service still runs but the "MIRI Agent Active" notification is hidden. That isn't a crash, but students won't see that MIRI is running.

### A4. Q7: release signing and App Check

- **ProGuard for TFLite and Firebase:** OK (keep plus `-dontwarn` for `GpuDelegateFactory$Options`).
- **The debug SHA-256 is necessary but probably not sufficient (Suspected).** Firebase App Check's **Play Integrity** provider expects the app to be linked in Play Console. A sideloaded APK signed with a debug key usually gets an "unrecognized app" verdict, so App Check tokens will fail even with the SHA registered. That doesn't break the release build, because Gemini isn't called in release. **It breaks Firestore/Auth only if enforcement is on,** so keep App Check **Unenforced** for Firestore and Authentication during the pilot. That's check R-1b; the Firebase console → App Check metrics will show "Unverified" requests, which is expected.
- **The debug keystore is per machine** (`~/.android/debug.keystore`). Build every pilot APK on the same PC. A student phone that has a build from another machine needs an uninstall first, which also wipes local prefs and whitelist.
- **Comment/code discrepancy (flagged):** `MiriLogging.kt` says "Dart is already safe (debugPrint compiles out in release)". `debugPrint` is **not** compiled out. Release builds print every unconditional `debugPrint` to logcat. That's convenient for the R-checks. I didn't find an unconditional Dart print that includes package names or titles; the `apps=[…]` window dump and `signal.debugLine` are `kDebugMode`-gated. The exception is `notification_service.dart:131`, which prints a notification title and has no live caller.

### A5. ProGuard: stale workmanager rule (Confirmed stale, harmless)

`GeneratedPluginRegistrant.java` registers `new dev.fluttercommunity.workmanager.WorkmanagerPlugin()`, so `-keep class be.tramckrijte.workmanager.** { *; }` matches nothing. It doesn't matter:
- The plugin is referenced directly from `GeneratedPluginRegistrant`, so R8 keeps it.
- androidx.work ships consumer rules that keep `ListenableWorker` subclasses.
- The Dart side is protected by `@pragma('vm:entry-point')` on `callbackDispatcher` (Confirmed in `background_worker.dart`).

Replace the rule with `-keep class dev.fluttercommunity.workmanager.** { *; }` for tidiness. **Runtime check:** install the release build, sign in, background MIRI, leave it on Wi-Fi 35 min. In Firestore, `focusRecords` should show docs whose `recordedAt` times fall while MIRI was backgrounded, roughly every 15 min. `adb logcat -s flutter | findstr BgWorker` shows `[BgWorker] … alignment audit complete`.

### A6. Q1: Firestore rules for the pilot

Every collection in the live code is under `users/{uid}`, and there is no `collectionGroup` query. Paste this in the console, then **Publish**:

```
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {
    match /users/{uid} {
      allow read, write: if request.auth != null && request.auth.uid == uid;
      match /{sub=**} {
        allow read, write: if request.auth != null && request.auth.uid == uid;
      }
    }
    match /{document=**} {
      allow read, write: if false;
    }
  }
}
```

- **Delete any `request.time < timestamp.date(…)` line.** That's the test-mode expiry.
- **Check it in the Rules Playground:**
  - `get /users/UID_A/focusRecords/x` authenticated as `UID_A` → allowed.
  - The same path as `UID_B` → denied.
  - Unauthenticated → denied.
- **Pilot data export:** use the console or the Admin SDK. Both bypass rules, so the researchers' own access is unaffected.

### A7. Q4 closed: Chapter 4 numbers

The shipped model and JSON come from the same run (your timestamps: 18:21:02 and 18:21:48 PHT; `generated_at` 10:17 UTC = 18:17 PHT). **Use macro-F1 0.931 ± 0.028, accuracy 0.934 ± 0.028, and model size 22.1 KB (22,640 bytes).** The 13,892-parameter count stands. Don't put the 4,560-byte or 0.9642 figures in Chapter 4; they come from other runs.

---

## Task 1 — Decision provenance

### 1a. Stage table (one nudge, end to end)

Legend for "decided by": **(a)** ANN argmax, **(b)** Gemini, **(c)** local lexicon, **(d)** hand-written rules or thresholds, **(e)** fixed copy text.

| # | Stage (file · function) | What it does (from code) | Decided by | Runs | Leaves phone? |
|---|---|---|---|---|---|
| 1 | `MainActivity.kt` · `getUsageEvents` | `usm.queryEvents(...)`, keeps only `MOVE_TO_FOREGROUND` / `MOVE_TO_BACKGROUND` | — (raw data) | device | no |
| 1b | `MiriAccessibilityService.kt` | per-package last-interaction time (idle), app-switch push events | — (raw data) | device | no |
| 1c | `MiriContentExtractor.kt` | reads on-screen title for YouTube / Chrome / TikTok when `contentAwarenessEnabled` (default `false`) | — (raw data) | device | no (logged to logcat only if the probe flag is on) |
| 2 | `usage_service.dart` · `fetchEventWindow` | 5-min window. Drops `_kExcludedFromWindow` = {MIRI, systemui, **com.oppo.launcher**, com.android.launcher, Google app}. Counts a "switch" only when `lastFgPkg != e.pkg` | (d) | device | no |
| 3 | `ml_service.dart` · `_buildRawFeatures` | builds the 7-vector. **f0 = `_scaler!.center[0]` (constant)**. Whitelist = session picks if a session is active, otherwise standing whitelist ∪ `categoryFor==productive` | (d) | device | no |
| 4 | `ml_service.dart` · `getCurrentFocusState` / `_isLowSignalOrOod` | `< 30 s` foreground → empty. `< center0*0.5` (157.4 s) → empty. Any `abs(scaled[0..4]) > 4.0` → empty ("Observing") | (d) | device | no |
| 5 | `ml_service.dart` · `classifyRaw` | `(x-center)/scale`, then `_interpreter!.run`, then argmax, then class via JSON `label_map` | **(a)** | device | no |
| 6 | `focus_synthesis_providers.dart` · `LiveFocusNotifier._stabilize` | EMA α=0.45 over ANN probabilities. Switch needs lead ≥0.09 and dwell 25 s (recovery) or ≥0.04 and 10 s (escalation). **`_resetHysteresis()` on every app-switch push** | (d) over (a) | device | no |
| 7 | `focus_synthesis_providers.dart` · `miriSynthesisProvider` | if the live snapshot is empty, reuse the last class for ≤5 min (`isHeldVerdict`) | (d) | device | no |
| 8a | `miri_state_engine.dart` · `contentAwareOverride` | in a high-cognitive block, with verdict `academic`/`reference`, `related`, conf ≥0.60, and model = At-Risk/Distracted → **Shallow Work** | (b) in debug / (c) in release, plus (d) | device (release) / **network** (debug) | debug: title + goal to Gemini |
| 8b | `miri_state_engine.dart` · `resolveOverride` (idle) | whitelisted app in foreground and idle ≥3 min → At-Risk. Idle ≥8 min → Distracted | (d) | device | no |
| 9 | `miri_state_engine.dart` · `_deriveEmotion` | outside a high-cognitive block, Shallow/At-Risk/Distracted all become `neutral`. Inside a block: Deep→proud, Shallow→focused, At-Risk→concerned, Distracted→alert | (d) | device | no |
| 10 | `miri_state_engine.dart` · `_headlineFor` | picks one of about 12 fixed strings. The forecast string uses rule-derived `AlignmentRecord` history plus a chronotype prior | (e) chosen by (d) | device | no |
| 11 | `main.dart` · `_nudgeTicker` (30 s) + `ref.listen(miriSynthesisProvider)` → `MiriNudge.onFaceTick` | only `concerned`/`alert` repeat. Suppressed while MIRI is in the foreground. Hard floor 45 s. Cooldowns 90 s (change) and 3 min (sustained) | (d) | device | no |
| 12 | `miri_nudge.dart` · `show` → `MainActivity` `showNudge` → `MiriOverlayService` | overlay bubble. Text = the headline from stage 10. This is **not** a system notification (`NotificationService._show` has no live caller) | (e) | device | no |
| 13 | `main.dart` + `dashboard_screen.dart` · `sendCommand(next.buddyCommand)` | on emotion change, `[0x01, esp32Index]` with proud0 / focused1 / neutral2 / concerned3 / alert4 / idle5. **Sent twice per change** (both listeners) | (d) | device → BLE | 2 bytes to the buddy only |
| P | `alignment_service.dart` · `_runAuditSteps` / `runImmediateAudit` → `AlignmentRecord.deriveStatus` → `_maybeNudge` | **parallel path, no ANN.** Every 3 min (foreground `Timer`) and every ~15 min (WorkManager) | (d) + (e) | device | **Firestore write** |
| — | `intervention_orchestrator.dart` | not in the nudge path. Only `previewIntervention()` is called, from the pairing screen, and it only sets a provider value | — | — | — |

### 1b. Text diagram

```
UsageStats events ──► fetchEventWindow(5 min) ──► _buildRawFeatures ──► OOD/low-signal guard ──► RobustScaler ──► TFLite ──► argmax
  (device)              (d) exclusions/switch rule   (d) f0 = CONSTANT       (d) → "Observing"       (a)          (a)
                                                                                                                  │
                                                        LiveFocusNotifier EMA + dwell (d)  ◄───────────────────────┘
                                                        (reset on every app switch)
                                                                   │
            ContentEvaluator ─(debug: Gemini b / release: lexicon c)─► contentAwareOverride (d) ─┐ upgrade only
            Accessibility idle ───────────────────────────────────────► idle override (d) ───────┤ downgrade
                                                                                                 ▼
                                                 MiriStateEngine: class → _deriveEmotion (d, schedule-gated) → _headlineFor (e)
                                                                                  │                              │
                                                             BLE [0x01, emotionIdx] (d)          MiriNudge (d cooldowns) → overlay text (e)
                                                                                                                 ▲
AlignmentService (every 3 min / WorkManager) ─ deriveStatus (d) ─► Firestore focusRecords ─► _maybeNudge (e) ──┘  (NO ANN)
                                                                        └──► Reflect / insights / drift forecast (d)
```

### 1c. How much is the ANN? (direct answer)

I can't give a single percentage from static code, and I won't invent one. What the code does fix is this:

- **Class shown in the app:** the ANN argmax (EMA-smoothed) **every time a live window passes the guards**, except in these two cases:
  1. **Idle override**. Needs all of: Accessibility on, `ambient.hasIdleEvidence`, the foreground app in the whitelist, idle ≥3 min, and the model not already saying Distracted. The result is At-Risk. At idle ≥8 min it becomes Distracted (`resolveOverride`). This one **can create** a nudge. The headline becomes "Still there? — N min without a tap."
  2. **Content-aware override**. Needs all of: `kContentAwareOverridesEnabled` (`true`), a high-cognitive block, `verdict.isActionable` (source ≠ none and conf ≥0.60), `related`, category `academic`/`reference`, and the model saying At-Risk/Distracted. The result is Shallow Work. This one **can only remove** a nudge.
- **Whether a nudge fires:** 100% rules. It requires a high-cognitive block (`deepWork`/`study`/`creative`), because outside one `_deriveEmotion` maps every non-Deep class to `neutral`. It also requires MIRI to be backgrounded but alive, the overlay permission, and the cooldowns to have passed.
- **Nudge text and BLE byte:** 100% fixed copy and fixed maps, selected by the class.
- **Audit nudges (path P):** 0% ANN. `deriveStatus` returns `distracted` when `isHighCog && totalScreenMinutes > 20 && category ∈ {social, entertainment}`, and `misaligned` when `isHighCog && screenMins > 30`, **regardless of which apps**. So 35 minutes of Google Docs in a "study" block produces "You've been off {block} for a while." (Confirmed, `alignment_record.dart` · `deriveStatus`, `UsageStats.isDistracted`)
- **History, Reflect, forecast:** 0% ANN. Only `AlignmentRecord.status` is stored.

**Q8: which path produces the nudge? (code-derived, 2026-09-19; the P6 counters confirm it in the pilot)**

Your trace is mostly right. Four corrections came out of `deriveStatus` and `_maybeNudge`.

- **Audit path.** It scores the **last 60 min** (`fetchRawEventWindow(UsageWindow.lastHour)`) against the **dominant block of that hour** (`dominantBlockInWindow`), not the current block. `_maybeNudge` fires on `distracted` or `misaligned`, and **it does not check the block type**.
  - `distracted` = high-cognitive block **and** `totalScreenMinutes > 20` **and** dominant category social/entertainment.
  - `misaligned` (before PILOT-01) = high-cognitive block with more than 30 min, **or the work-block ladder at 25 min or more**. That ladder covers high-cognitive blocks at 25–30 min and every other work-type block (`shallowWork`, `meeting`, `custom`, `meal`, `commute`, …).
- **Short TikTok drift.** On its own, a short drift can't reach either audit condition. **But combined with earlier phone time in the same hour it can:** 22 min Docs + 5 min TikTok = 27 min crosses the 25-min rung, which was `misaligned` before PILOT-01. After PILOT-01 that window has share 0.81 and is scored `aligned`.
- **ANN path.**
  - The first refresh after the switch to TikTok still scores the previous 5-min window. Hysteresis is reset and the result is committed immediately.
  - Polls then run every 20 s. Escalation needs an EMA lead of ≥0.04 and 10 s dwell.
  - If the phone was idle before, nothing is classified until the window holds ≥157 s of foreground time.
  - When Distracted or At-Risk commits inside a high-cognitive **current** block with MIRI in the background, a `[change]` nudge follows, subject to the 45 s floor and the 90 s change cooldown.
  - **When the window tips over is model behaviour, not code.** "Within ~90 s" is therefore *Suspected*. Measure onset → `[Nudge] shown [change]` with R-2 or R-5.
  - That a pure non-whitelisted window classifies as Distracted rather than At-Risk is also model behaviour. Both produce a nudge.
- **After 20+ min of drift, both paths fire.** They are separated by the 45 s hard floor, with independent 3-min cooldowns for `sustained` and `audit`.

In words: **the ANN supplies the "what state are you in" signal for the live face. Everything that turns that into an intervention, plus a whole second intervention channel and all stored history, is rules.** To get the real split for Chapter 5, log provenance during the pilot (patch P6). Existing unconditional logs already help: `[MIRI] dispatch … source=heuristic|model` in `main.dart`, and `[Nudge] shown [audit|change|sustained]` in `miri_nudge.dart`.

**Evidence**
- `ml_service.dart` · `_buildRawFeatures`: `final double sessionDuration = (_scaler?.center.isNotEmpty ?? false) ? _scaler!.center[0] : 314.847;`
- `ml_service.dart` · `_isLowSignalOrOod`: `if (window.totalForegroundSeconds < center0 * _kMinSessionFraction) return true;` and `if (scaled[i].abs() > _kOodBoundIqr) return true;`
- `focus_synthesis_providers.dart` · `_onForegroundAppChanged`: `refresh(resetStability: true); // leading edge - immediate`
- `miri_state_engine.dart` · `resolveOverride`, `contentAwareOverride`, `_deriveEmotion` (`MiriFocusClass.distracted => BuddyEmotion.neutral` when `!inCognitiveBlock`)
- `main.dart` · `_MiriAppState.initState` (`Timer.periodic(const Duration(seconds: 30)` → `MiriNudge.onFaceTick`) and `build` (`sendCommand(next.buddyCommand)`)
- `dashboard_screen.dart` · `build`: a second `ref.listen(miriSynthesisProvider … sendCommand` (duplicate BLE write, Confirmed, harmless)
- `alignment_service.dart` · `_runAuditSteps`: `if (status == AlignmentStatus.distracted || status == AlignmentStatus.misaligned) { await _maybeNudge(record, block);`
- `miri_face.dart` · `repeatsWhileUnchanged => this == MiriFace.distracted || this == MiriFace.atRisk;`

---

## Task 2 — Cloud and data-egress inventory

| Destination | What is sent or stored (fields from `toMap`) | On by default? | Toggle | Works offline? |
|---|---|---|---|---|
| **Firebase Auth** (`auth_service.dart`) | email + password (email/password auth), UID | yes, required | none | sign-up/in needs network. Session persists offline |
| **Firestore `users/{uid}`** (`user_repository.dart`, `UserModel.toMap`) | `displayName, email, avatarUrl, createdAt, auditResults{q1…q10, completedAt}, onboardingCompleted, preferenceNotificationsEnabled, preferenceDataCollection, timezone, lastActiveAt` | yes | none | cached, syncs later |
| **Firestore `users/{uid}/focusRecords`** (`AlignmentRecord.toMap`, `UsageStats.toMap`) | `id` (= `uid_YYYYMMDD_HH_bucket`), `userId, recordedAt, hour, status, actualUsage{timestamp, totalScreenMinutes, topApps: [] , category, unlockCount, notificationCount, alignmentScore, categoryBreakdownSeconds}, intendedBlockId, intendedBlockType, scheduleId, reflectionNote, manualOverride, usageSource`. Written every 3 min while the app is alive and every ~15 min from WorkManager | yes | **none** (`preferenceDataCollection` is stored but never read; Confirmed by grep) | foreground writes cache offline. WorkManager needs `NetworkType.connected` |
| **Firestore `schedules`** | block labels (user-typed), times, types, `isDefault` | yes | none | cached |
| **Firestore `focusSessions`** (`FocusSessionSummary.toMap`) | `taskLabel, activityId, startedAt, endedAt, planned/actualDurationMinutes, completed` | yes | none | cached |
| **App Check** (`main.dart`) | attestation token exchange (debug provider in debug, Play Integrity in release) | yes, at startup | none | fails silently offline |
| **Gemini** (`content_evaluator.dart` · `_evaluateWithGemini`) | prompt: `Study goal: "$blockGoal"` plus `On-screen title or site: "$title"`, with App Check / Firebase headers | **debug builds only** | `cloudEnabled` (see below). The UI switch does not control it | no. Falls back to the lexicon, 60 s backoff |
| Remote Config | nothing. The package is in `pubspec.yaml` but not imported anywhere in `lib/`, and `applyRemoteModelName` has no caller | — | — | — |
| Analytics / Crashlytics | none (not in `pubspec.yaml`) | — | — | — |
| BLE | `[0x01, 0–5]` emotion commands | when paired | pairing | yes (local radio) |

**`ContentEvaluator.cloudEnabled` (Confirmed)**
- Default: `bool cloudEnabled = false;` in `content_evaluator.dart`.
- The only assignment in the live tree is `main.dart` · `_startContentDebugHarness`: `ContentEvaluator.instance.cloudEnabled = true;`, preceded by `if (!kDebugMode) return;`.
- **The comment directly above it contradicts it:** "Forcing it true here overrides the user's Settings toggle… flip it from the card instead." There is no Settings toggle for this flag. The only `Switch` (`content_context_card.dart`) calls `contentAwarenessProvider.notifier.set(v)` → `ContentChannel.setAwareness`, i.e., native title extraction. Its label, "Cloud AI Context — on", is therefore **wrong in release builds** (no cloud) and only coincidentally right in debug builds.
- The debug harness also calls `evaluate()` every 15 s with the hard-coded goal `'Philippine History review'`, **whether or not a block is scheduled**, while `contentVerdictProvider` calls it every 5 s with the real block label.

**Debug vs release (Confirmed): install a release APK.** A profile build also has `kDebugMode == false`, but release is the representative build. In release, the harness returns immediately, `cloudEnabled` stays `false`, and `evaluate()` always takes `_localVerdict`. Debug builds also run `_runSelfTest` and print raw feature vectors.

**Can titles reach Gemini or Firestore?**
- **Gemini:** yes, in debug, when Awareness is on (default off) and the surface is a YouTube watch/Shorts page, TikTok, or Chrome. YouTube and TikTok titles are sent **raw**. Chrome titles go through `sanitiseIfUrl`, which reduces URLs to hostnames. (Confirmed)
- **Firestore:** no. No `toMap` in the live tree contains a title field. `ContentVerdict` carries only `titleHash`, and `evaluate()` clears the local `title` in `finally`. (Confirmed)
- **So "title never persisted, only a hash" holds for storage. It does not hold for transmission in debug builds.** The raw title also lives in memory and is shown on screen in the Buddy tab's `ContentContextCard` (`Text(signal.title …)`). That's fine, but the consent form should say so.

**Unrequested issues (flagged, not fixed)**
- **Gemini quota burn (debug only).** `_lastVerdict` caches only actionable verdicts, and `'unclear'` returns `ContentVerdict.none()`. An ambiguous title is therefore re-sent every 5 s (provider) plus every 15 s (harness), about 16 calls/min. At that rate `kDailyCallCap = 200` is gone in about 12–13 min. The harness goal and the real block goal also differ, so `_lastGoal == blockGoal` misses on every alternation. The cap counter is in memory and resets on restart. (Confirmed)
- **`purgeTopAppsForUser` has no caller.** Records written before `topApps` was stripped may still hold package names in Firestore. (Confirmed that there is no caller. Whether old docs exist is Suspected; check the console.)
- **No in-app data deletion.** `deleteUser` has no caller and deletes only the parent doc. Firestore doesn't cascade, so subcollections survive. (Confirmed)

**Evidence**
- `content_evaluator.dart` · `ContentEvaluator` (`cloudEnabled`, `kDailyCallCap = 200`, `kTimeout = 6000 ms`, `kFailureBackoff = 60 s`, `evaluate`, `_evaluateWithGemini` prompt)
- `main.dart` · `_startContentDebugHarness`, `main` (App Check `activate`)
- `content_context_card.dart` · `_ContentContextCardState.build` (Switch → `contentAwarenessProvider`)
- `MiriContentExtractor.kt` · `var contentAwarenessEnabled: Boolean = false`, `contentPackages` (YouTube, Chrome, two TikTok IDs)
- `alignment_record.dart` · `AlignmentRecord.toMap`, `UsageStats.toMap`
- `user_model.dart` · `UserModel.toMap`
- `alignment_service.dart` · `_persistRecord`, `_auditDocId`
- `background_worker.dart` · `registerAuditTask` (`frequency: 15 min`, `networkType: NetworkType.connected`)
- `pubspec.yaml` (firebase_ai, firebase_app_check, firebase_remote_config. No analytics or crashlytics)

---

## Task 3 — Thesis vs implementation

| # | Thesis claim | Status | A: change code | B: change thesis (exact sentence) |
|---|---|---|---|---|
| 1 | "allowing all behavioral analysis and machine learning inference to be executed locally without transmitting sensitive user information to external cloud servers" (Ch3 p.85). Also Ch1 p.19, Ch2 pp.50–51, Ch4 p.105, p.150 | **Partly supported.** Inference is local in release. Behavioral summaries sync to Firestore. Debug builds call Gemini | Ship release only and delete the harness (P1). Firestore can't be removed this week | "All productivity-state inference runs locally on the smartphone through TensorFlow Lite. Aggregated behavioral summaries (per-interval screen time by app category, alignment status, and schedule references), the user's schedule, and account profile are synchronized to the user's own Firebase Cloud Firestore account for persistence; no raw app-usage events, feature vectors, model inputs, or on-screen content are transmitted." |
| 2 | Local Repository "retains it within the Android device… does not transmit stored behavioral information to the Smart Buddy or to external cloud services" (Ch4 p.137). Also Data Layer "for storage on the smartphone" (p.131) | **Contradicted** | — | "The Local Repository Component uses Cloud Firestore with on-device offline persistence: records are written locally first and synchronized to the user's Firestore account when a connection is available. It does not transmit stored records to the Smart Buddy." |
| 3 | "excludes cloud-based behavioral analytics … and continuous Internet-dependent services" (Ch3 pp.86–87) | **Partly supported.** No cloud analytics. Classification and nudges work offline. Account creation needs internet, and background audits need a connection | — | "The study excludes cloud-based behavioral analytics: all classification and insight generation are computed on the device. An Internet connection is required only for account sign-in and for background synchronization of records; the classifier, Smart Buddy feedback, and nudges operate offline." |
| 4 | "Instead of collecting personal content such as messages, files, or browsing history, MIRI relies on behavioral metadata" (Ch4 p.103) | **Contradicted when Awareness is on.** The Accessibility service reads YouTube/TikTok titles and Chrome page titles or hostnames | Remove or hide the Awareness switch for pilot and defense (default is already off) | "By default MIRI relies only on behavioral metadata. An optional, off-by-default Screen Context feature uses Android's Accessibility service to read the title of the video or page currently open in YouTube, TikTok, or Chrome; the title is used on-device to check relevance to the current study block and is never stored." |
| 5 | "Rather than relying on rule-based decision making, the ANN enables MIRI to recognize complex behavioral patterns" (Ch4 pp.112–113). The ANN's prediction "is forwarded simultaneously to the Productivity State Manager … and to the BLE Communication Manager" (p.125) | **Contradicted.** Two heuristic overrides, schedule-gated emotion mapping, hysteresis, and a fully rule-based audit channel (Task 1) | Disable audit nudges (P2). The overrides can stay if they are disclosed | "MIRI uses a hybrid decision layer. The ANN classifies the current five-minute usage window into one of four productivity states; a deterministic policy layer then smooths the prediction over time, applies two documented overrides (prolonged inactivity in a study app; study-relevant on-screen content), and maps the resulting state and the user's current schedule block to Smart Buddy expressions and nudges. Stored history and reflections are computed from rule-based alignment audits of hourly usage." |
| 6 | Seven behavioral features feed the model at inference (Ch4 pp.103–104, p.114, p.136. Table 21 p.155: "Seven behavioral features were used as model inputs") | **Partly supported.** Seven inputs exist, but `session_duration` is fixed at the training median | Retrain a 6-feature model after the pilot (see Task 5) | "The model accepts seven inputs; during deployment, session duration is held at the training-set median because the live system evaluates fixed five-minute windows, so predictions are driven by the remaining six measured features." |
| 7 | "mean cross-validated accuracy of 93.3%" (Ch4 p.117, pp.154–155). Objective 3 promises F1 evaluation (Ch1 p.27) | **Number matches** `cv_performance.mean_accuracy: 0.9335`. **F1 is never reported.** p.118 still contains the draft note "the exact precision, recall, and macro F1-score values should be inserted only from the recorded outputs" | — | "Under stratified five-fold cross-validation the float32 model achieved macro-F1 = 0.931 ± 0.028 (accuracy 0.934 ± 0.028; macro precision 0.937 ± 0.025; macro recall 0.931 ± 0.026). These estimates are for the unquantized model on windows drawn from the same participants and collection protocol; performance of the deployed INT8 model under free-living use is evaluated in the pilot." |
| 8 | "post-warm-up inference latency below 2 milliseconds" (Ch4 p.155, Table 21 p.156) | **Unverified.** The code measures `lastInferenceMicros`, but `docs/TEST-001` TC-N01 is unfilled (target "≤ 50 ms") | Measure it (runtime check R-9) | Keep only once measured: "Mean on-device inference time over N = 30 live inferences on a [phone model] was X ms (p95 Y ms)." |
| 9 | Refinement cycles at about 80% and about 90% (Ch4 p.117) | **No artifact** in the attachments supports these | — | Remove them, or cite the saved runs |
| 10 | BLE "reconnection handling" (p.131), "reconnection management" (p.138) | **Not implemented.** On a drop the state becomes `BleDisconnected('…re-pair.')` | A reconnect loop (not this week) | "On an unexpected disconnection the application reports the lost link and the user re-pairs the Smart Buddy; on reconnection the current state is re-sent." |
| 11 | "transmitting only the classified productivity state to the Smart Buddy" (Ch4 p.110, p.122, p.126) | **Partly supported.** It sends an emotion index derived from class + schedule. Outside a block, Distracted is shown as Neutral | — | "…transmits only a one-byte expression command, derived from the classified state and the current schedule block, to the Smart Buddy." |
| 12 | "Rather than interrupting users through repetitive smartphone notifications…" (Ch3 pp.85–86) | **Contradicted in part.** Overlay nudge bubbles repeat (hard floor 45 s, cooldowns 90 s / 3 min) | Lengthen cooldowns | "In addition to the Smart Buddy's ambient cues, MIRI shows brief on-screen nudge bubbles during scheduled study blocks, rate-limited to at most one every 90 seconds." (Use the value you actually ship.) |
| 13 | Dataset: "approximately 400 controlled behavioral samples" (Ch4 p.112) vs "volunteer participants" (Ch3 pp.90–91) | **Inconsistent wording**, and label provenance is undocumented | — | State how many participants, how labels were assigned, and whether sessions were scripted |
| 14 | Model and 23 KB file "for ESP32-S3" (notebook comments) | Thesis correctly places inference on the phone. Only the notebook comments are wrong | Fix the comments | — |

**Recommendation.** For the pilot: **A on Gemini** (release build + P1; zero cost, since it's already dead in release) and **A on audit nudges** (P2), unless your logs show you rely on them. **B for everything else.** Firestore, hysteresis, and the overrides are legitimate engineering; the problem is only that the thesis denies them. For the defense: **B throughout**, plus the Task 5 ablations. A panel forgives a documented hybrid far more easily than a claim they can falsify by opening `main.dart`.

**If a panelist asks, "So is the AI yours or Google's?"**
> "The classifier is ours. We collected the dataset, trained the ANN, and it runs as a TensorFlow Lite model on the student's phone. Every focus-state prediction is made on the device, with no network needed. Around it is a rule layer we wrote ourselves, which smooths predictions and decides when the buddy reacts or nudges. We use Google's Firebase only to store account data and summarized records. We prototyped a Gemini relevance check, but it is disabled in the build we piloted and defend, and it could only soften a nudge, never trigger one."

(Keep the last sentence only after P1 is applied and a release build is verified.)

**Evidence:** Ch1 p.19, p.27. Ch2 pp.50–51. Ch3 pp.85–87, pp.90–91, p.102. Ch4 p.103, p.105, p.110, pp.112–113, pp.117–118, p.122, pp.125–126, p.131, p.137, p.138, p.150, pp.154–156. Code as cited in Tasks 1–2, plus `ble_provider.dart` · `BleNotifier._onTelemetry`.

---

## Task 4 — Training ↔ app contract

| Item | Training (pipeline / JSON) | App (code) | Verdict |
|---|---|---|---|
| f0 `session_duration` | seconds per session. Median 314.85, IQR 38.70 → training windows cluster tightly around ~5 min | constant `_scaler!.center[0]`. Scaled value is always 0 | **Mismatch (Confirmed).** A feature is removed at inference. The debug `_runSelfTest` "feature0 sweep" exists because class flips with f0 alone (Suspected protocol artifact; see Task 5) |
| f1 + f2 identity | medians 177.28 + 139.56 = 316.8 ≈ f0 median → likely wl + nwl ≈ session_duration | wl + nwl = `totalForegroundSeconds` (157–300 s after guards), while f0 = 314.85 | **Joint-distribution mismatch (Suspected; check CSV C-2)** |
| f1/f2 units | seconds | seconds (`foregroundSecondsByPackage`) | OK |
| Whitelist definition | "approved study apps" (collector code not provided) | in a session: `session.whitelist.contains(pkg)` only. Otherwise standing whitelist **or** `categoryFor == productive` | **Definition changes with session state (Confirmed).** Whether it matches the collector is unknown |
| Excluded packages | unknown | only `com.oppo.launcher` and `com.android.launcher` among launchers | **Samsung, Xiaomi, vivo, OnePlus, Transsion launchers are counted as non-whitelisted apps and as switches (Confirmed code; impact Suspected)** |
| f3 `app_count` | distinct apps per session | `window.distinctApps.length` (>0 s in window) | OK-ish |
| f4 `app_switch_rate` | row 149: 22 events / (116.3 s / 60) = 11.35. The pipeline's 11.348 matches, so **per minute of session, counting foreground events** | `switchCount / (300/60)`, counting only **distinct-package transitions**, clamped to [0, 10] | **Counting rule likely differs (Suspected).** Repeated FOREGROUND events for the same app count in training but not in the app. Units match |
| f5/f6 `tod_sin/cos` | comment says `sin(2π·hour/24)` (possibly integer hour), timezone unknown | `(h*3600+m*60+s)/86400`, device local time (Asia/Manila) | **Possible 8-hour shift (Suspected).** Training medians sin 0.044 / cos 0.721 put the median angle about 0.2 h past midnight **on whatever clock the collector used**. If the collector stored UTC, that is ~08:00 PHT and every live ToD is shifted. Run check C-3 |
| Scaling | `(x − center_)/scale_`, order = `feature_columns` | `_RobustScaler.transform`, same index order, `scale==0 → 1.0` | OK. Dart checks feature **count** only, not names |
| Label map | `LabelEncoder` alphabetical → At-Risk 0, Deep Work 1, Distracted 2, Shallow Work 3 (JSON `label_map`) | `MiriFocusClass` atRisk 0, deepWork 1, distracted 2, shallowWork 3. Runtime uses the JSON `label_map` by label string | **Consistent (Confirmed).** `test/scaler_contract_test.dart` checks the bijection |
| Pipeline smoke test | `CLASS_NAMES[np.argmax(out)]` | — | **Bug (Confirmed, cosmetic).** It indexes an alphabetical output with the non-alphabetical list, so the printed smoke-test label is wrong |
| BLE byte | — | emotion index (proud0…idle5), not class index | Firmware mapping not in the attachments (open question Q5) |
| Overlay face | — | `MiriFace.fromLabel('focused') → deepWork`, but `BuddyEmotion.focused` means **Shallow Work** in a block | **Mismatch (Confirmed, cosmetic).** The Shallow Work bubble shows the Deep Work face |
| OOD guard | — | features 0–4 with abs(z) > 4. In practice only **asr ≥ 9.54/min** or **app_count ≥ 17** can trigger (f1/f2 can't exceed about z = 0.4 in a 300 s window) | **The most frantic switching makes MIRI go silent ("Observing") (Confirmed)** |

**Evidence:** `ml_service.dart` · `_RobustScaler.fromJson`, `transform`, `_buildRawFeatures`, `_isLowSignalOrOod`, `MiriFocusClass`. `usage_service.dart` · `_kExcludedFromWindow`, `fetchEventWindow`. `assets/scaler_params.json` (`center_`, `scale_`, `label_map`). `miri_face.dart` · `fromLabel`. Pipeline `representative_data_gen`, smoke test.

---

## Task 5 — ML pipeline scrutiny

**Parameter count (computed from `build_tuned_model(BEST_ARCH)`):**
- Dense: 7·32+32 = 256, 32·128+128 = 4,224, 128·64+64 = 8,256, 64·4+4 = 260 → 12,996
- BatchNorm: 4 × (32+128+64) = 896 (448 trainable γ/β, 448 non-trainable moving stats)
- **Total 13,892; trainable 13,444.** "~21,000" is wrong (Confirmed). After BN folding, the TFLite graph holds about 13 k INT8 weights plus int32 biases plus flatbuffer overhead. The shipped file is 22,640 bytes (22.1 KB), from the same run as `scaler_params.json` (Addendum A7).

| Issue | Finding | Defensible as-is? | Action |
|---|---|---|---|
| Tuner leakage / selection bias | `run_bayesian_tuning` uses `scaler_global` (fit on all rows), selects on one 80/20 split whose rows also appear in CV validation folds, and optimizes `val_accuracy`, not macro-F1. The call is **commented out** and `BEST_ARCH` is hard-coded, so this notebook cannot reproduce the search (Confirmed) | With a caveat | Caveat: "hyperparameters were selected on the same data; CV estimates are optimistic." Better: nested CV, or re-run the tuner and save its log |
| Early stopping on the scored fold | CV `EarlyStopping(monitor="val_loss", restore_best_weights=True)` and `ReduceLROnPlateau` use the same fold that is then scored (Confirmed) | With a caveat | Small optimistic bias. Mention it |
| Final model | `EarlyStopping(monitor="loss")` on training loss, up to 120 epochs, no validation. The shipped model was never evaluated (Confirmed) | Common practice, with a caveat | Better: train for a fixed epoch count = median best epoch across folds |
| INT8 calibration | `for i in range(min(200, len(X_final)))`: the first 200 rows in CSV order. If the CSV is grouped by class or participant, calibration ranges miss part of the data. The INT8 model's accuracy is never measured (Confirmed) | **No**, for claims about the deployed model | **Re-run before the defense:** calibrate on shuffled or all rows, and report INT8 accuracy/F1 on the held-out folds |
| `app_switch_rate > 10` rule | Dropped exactly 1 row (JSON: raw 408, dropped 1). The "3× above the 3×IQR upper fence" claim is **impossible**: Q3 ≥ median 1.588, so fence ≥ 1.588 + 3·1.987 = 7.55, and 3× fence ≥ 22.6 > 11.35. The same notebook's RobustScaler justification calls asr "up to ~11" legitimate extreme behavior (Confirmed) | Dropping one row is fine | Rewrite: "one record (asr = 11.35) exceeded the 3×IQR fence and was attributed to a launcher event loop." Remove "3×" and the self-contradiction |
| n, labels, balance | n = 407. Class counts are not verifiable without the CSV. Label source is undocumented. Ch4 calls the samples "controlled" | Needs disclosure | State who labeled, how, and the per-class counts from the CSV |
| Same participants across folds | `StratifiedKFold` on windows, no participant grouping, so CV measures within-protocol separability, not generalization to new students (Confirmed in code; impact Suspected) | With a caveat | If the CSV has a participant ID, re-run with `StratifiedGroupKFold`. Report both |
| f0 dependence | The app pins f0 because predictions swing with it (the debug sweep exists). This suggests classes were recorded with systematically different session lengths (Suspected) | **Risky at defense** | Run check C-1. Run a **6-feature ablation** (drop `session_duration`) and report it |

**Before the pilot:** nothing needs retraining; the pilot tests the shipped model. **Before the defense:** INT8 evaluation, the 6-feature ablation, grouped CV if possible, and corrected text.

**CSV checks** (pandas; run in Colab after the notebook's `df` exists):

```python
# C-1: does session_duration alone separate classes?
print(df.groupby("label")["session_duration"].describe())
# C-2: identity wl + nwl ≈ session_duration ?
print(((df.whitelisted_app_duration + df.non_whitelisted_app_duration) - df.session_duration).describe())
# C-3: what clock was tod computed on?
import numpy as np
h = (np.degrees(np.arctan2(df.tod_sin, df.tod_cos)) % 360) / 15
print(h.round().value_counts().sort_index())   # compare with the hours the sessions were actually recorded (PHT)
```

**Evidence:** pipeline `build_tuned_model`, `run_bayesian_tuning`, the CV loop, the final `fit`, `representative_data_gen`, drop rule 2. `scaler_params.json` `dataset_info`, `cv_performance`.

---

## Task 6 — Pilot risk register (1-week, real students)

L × I on 1–5 scales. "R-n" are the runtime checks.

| # | Risk | L | I | Score | Mitigation this week | Runtime check |
|---|---|---|---|---|---|---|
| 1 | Debug build handed out: Gemini egress without consent, App Check debug tokens, slow JIT | 3 | 5 | 15 | `flutter build apk --release`. Apply P1 | **R-1:** `adb logcat -s flutter` at launch shows `[AppCheck] activated, provider=playIntegrity`. Turn Awareness on, play a YouTube video in a study block for 2 min: **no** `[CTX]` lines and no `[ContentEvaluator] Gemini failure`. The trail line shows `localLexicon` |
| 2 | Consent doesn't cover Firestore sync, Accessibility title reading, overlay | 4 | 5 | 20 | Rewrite consent (use the Task 3 sentences). List fields, retention, how to request deletion (manual, since the app can't delete; see Task 2) | Read the consent form against Task 2 line by line |
| 3 | Dart engine dies (swipe from Recents or OEM kill). Inference, audit timer, and nudges stop while the foreground notification stays up | 4 | 4 | 16 | Onboarding script: lock MIRI in Recents, battery "Unrestricted"/no optimization, allow Autostart (OPPO/realme/Xiaomi/vivo). Tell students not to swipe it away | **R-2:** background MIRI, swipe it from Recents, open TikTok in a study block for 3 min. Expected: no nudge (confirms the risk). Then relaunch, lock it in Recents, repeat: nudge within about 90 s. Watch `[MLService] live →` lines stop and resume |
| 4 | Rule-based audit nudges fire on legitimate phone study (>30 min screen in a study block → `misaligned`) | 4 | 3 | 12 | P2 (flag off), or disclose it in consent and Chapter 5 | **R-3:** schedule a 60-min "study" block, use Google Docs 35 min. With the flag on, expect `[Nudge] shown [audit]`. With it off, none |
| 5 | Non-OPPO launcher counted as an app and as switches → biased toward At-Risk/Distracted | 4 | 3 | 12 | P3. Collect each phone's launcher: `adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME` | **R-4:** on a Samsung/Xiaomi phone, use one study app for 5 min, pressing Home twice. In the debug window dump, the launcher package must not appear |
| 6 | Hysteresis reset on every app switch → flapping and "change" nudges every ≥90 s | 3 | 3 | 9 | Accept for the pilot, but log it. Test log docs say "90 s dwell", code has 25 s / 10 s (fix TEST-001) | **R-5:** alternate TikTok and Docs every 60 s for 6 min in a block while backgrounded. Count `[Nudge] shown` lines (at most one per 45 s by design) |
| 7 | ToD computed on a different clock than training | 2 | 4 | 8 | Run C-3 first. If training used UTC, convert in `_buildRawFeatures` (a DateTime `toUtc()` change; verify before editing) | Compare the C-3 histogram with the actual collection hours |
| 8 | High-switching student (≥9.5 switches/min) → "Observing", so no nudge | 3 | 3 | 9 | Note it as a limitation, or exclude f4 from the OOD loop after the pilot | **R-6:** switch apps every 5 s for 2 min: expect the `Observing (guard)` debug line (debug) or no `live →` line (release) |
| 9 | Manifest is OK (A3). **Sticky restart on Android 15+/16 can throw `ForegroundServiceStartNotAllowedException`** (Suspected). **Android 13+ restricted settings block Accessibility for sideloaded APKs** | 3 | 4 | 12 | Wrap `startForeground` in `try` (A3). Add "Allow restricted settings" to onboarding | **R-7:** `adb shell am crash ph.edu.uc.miri` on the Samsung, then `adb logcat -b crash` shows no FGS exception. On the Samsung, Accessibility can be enabled after the restricted-settings step |
| 10 | BLE drop → buddy frozen until manual re-pair | 4 | 2 | 8 | Pairing card in the kit. BLE-04 re-sync on connect already exists | **R-8:** power-cycle the buddy: app shows "Lost connection…". Re-pair: face syncs within 2 s (`[Dashboard] BLE-04` line) |
| 11 | Permission revoked (Usage Access, Accessibility disabled after an OEM update, overlay) → silent degradation | 3 | 3 | 9 | Daily check-in question: "Does the Buddy tab show LIVE?" | Revoke Usage Access: `[UsageService] fetchEventWindow channel error` or empty windows; UI shows Observing |
| 12 | App Check enforcement enabled on Firestore/Auth + sideloaded release APK → Play Integrity likely fails even with the SHA-256 registered (A4) → all Firestore writes fail | 3 | 4 | 12 | Firebase console → App Check → Firestore must be **Unenforced** for the pilot | **R-1b:** after install, `[AlignmentService] write synced (server)` appears within 3–4 min on Wi-Fi |
| 13 | Firestore rules live only in the console; a test-mode expiry would deny every read and write mid-pilot, or open rules would allow cross-user reads | 3 | 5 | 15 | Publish the A6 rules | Rules Playground checks in A6 |
| 17 | Chrome address-bar typing captured as the "title" when Awareness is on (A1) | 3 | 4 | 12 | A1 fix, or keep Awareness off and hide the switch | A1 repro |
| 14 | No crash telemetry | 4 | 2 | 8 | A daily 1-minute check-in form. Pull `adb bugreport` at the end of the week | — |
| 15 | Offline | 2 | 2 | 4 | Fine. The ANN, overrides, and nudges are offline. WorkManager pauses offline, which only affects records | **R-10:** airplane mode, study block, TikTok 3 min → nudge still fires. `write will retry on reconnect` logged |
| 16 | Background WorkManager nudges never show (`MiriNudge.appInForeground` defaults to `true` in the new isolate) | 5 | 1 | 5 | No action needed (it's harmless), but don't claim background nudges | Confirmed in code (`static bool appInForeground = true;`) |

**R-9 (latency, needed for Table 21):** in a release build, read `[MLService] live → … (X ms)` over 30 lines and report mean and p95.

---

## Proposed patches (not applied; your call)

Each one names the precedent it copies.

**P1: remove the debug harness** (`main.dart`). Delete `_ctxDebugTimer`, `_startContentDebugHarness()`, and the block `try { await _startContentDebugHarness(); } catch …` in `main()`. Pure deletion. `flutter analyze` will flag leftover unused imports (`system_bridge_content.dart`, `content_evaluator.dart`), so remove those if they're reported.

**P2: gate audit nudges.** Precedent: `static const bool kContentAwareOverridesEnabled = true;` in `MiriStateEngine`.
```dart
// alignment_service.dart, inside class AlignmentService
static const bool kAuditNudgesEnabled = false;
// in both runImmediateAudit and _runAuditSteps:
if (kAuditNudgesEnabled &&
    (status == AlignmentStatus.distracted ||
     status == AlignmentStatus.misaligned)) {
```
Records are still written. Verify with R-3.

**P3: exclude common launchers.** Precedent: the existing `const Set<String> _kExcludedFromWindow`. Add only the packages you confirm on pilot phones with the `resolve-activity` command (for example `com.sec.android.app.launcher`, `com.miui.home`, `com.bbk.launcher2`; **verify each one; I have not confirmed these IDs on your devices**). This set also feeds the user-facing app filter at `usage_service.dart:107`, so those launchers will disappear from app lists, which is desirable.

**P4: fix the toggle label** (`content_context_card.dart`). `'Cloud AI Context — on'` → `'Screen context (on-device) — on'`, and `'Cloud AI Context (Experimental)'` → `'Screen context (on-device, optional)'`.

**P5: fix the contradictory headline** (`miri_state_engine.dart` · `_headlineFor`). The content-aware case returns `'Content check — this looks off-plan.'` while the override just upgraded the state to Shallow Work. Change it to something like `'Content check — looks on-plan.'`.

**P6: nudge provenance counters.** Precedent: `SharedPreferences.getInstance()` + `prefs.setInt` in `session_start_screen.dart`.
```dart
// miri_nudge.dart
import 'package:shared_preferences/shared_preferences.dart';
static String provenance = 'model';           // set by caller before onFaceTick
// in show(), right after '[Nudge] shown' debugPrint:
final prefs = await SharedPreferences.getInstance();
final key = 'nudge_${reason}_${reason == reasonAudit ? 'rules' : provenance}';
await prefs.setInt(key, (prefs.getInt(key) ?? 0) + 1);
// main.dart, before each MiriNudge.onFaceTick(...):
MiriNudge.provenance = s.isHeuristicOverride ? s.heuristicOverride.name : 'model';
```
Showing the counts on screen needs a small widget. There is no `FutureBuilder` in your codebase, so any display code would be **inferred**; check it first when `analyze` fails.

Run `flutter analyze` after P1–P6 (it catches compile and unused-import issues). Behavior is verified only by the R-checks.

---

## Pilot go/no-go checklist

- [ ] Release APK built and installed on every phone → R-1 passes (`provider=playIntegrity`, no `[CTX]` lines)
- [ ] P1 applied → `grep -rn "cloudEnabled = true" lib` returns nothing
- [ ] Decision made on audit nudges (P2) → R-3 matches the decision
- [ ] Launcher package collected per phone and added (P3) → R-4 shows no launcher in the window
- [ ] Firestore/Auth App Check unenforced, A6 rules published with no test-mode expiry → R-1b `write synced (server)` + Playground checks
- [ ] A1 fix applied **or** Awareness hidden/off; `accessibility_service_description` and consent form replaced with the A2 wording
- [ ] `startForeground` wrapped (A3) → R-7 on the Samsung; onboarding sheet includes "Allow restricted settings"
- [ ] Every pilot APK built on the same PC (same debug keystore)
- [ ] Consent form lists Firestore fields, the Accessibility opt-in, overlay nudges, and the deletion contact → signed copies collected
- [ ] OEM battery/autostart settings applied and MIRI locked in Recents → R-2 second half passes
- [ ] Oldest Android version in the cohort starts the foreground service → R-7 has no fatal errors
- [ ] Buddy pairs and re-syncs → R-8
- [ ] Offline nudge still fires → R-10
- [ ] Latency measured on at least one pilot phone → R-9 numbers recorded in TEST-001 TC-N01
- [ ] P6 counters (or a logcat-pull plan) in place, so Chapter 5 can report the ANN-vs-rules nudge share
- [ ] **Feature index 1 (`whitelisted_app_duration`) observed above zero on THIS phone** after the
      student has sorted their apps — `[MLService] live → … raw=[…, N, …]` with N > 0. Without it
      the model cannot reach Deep Work and the phone's week of data is meaningless (Addendum H)

**No-go if:** R-1, R-7, or R-1b fail, the consent form is unchanged, **or feature index 1 stays at 0.0 on any phone**.

---

## Open questions

| # | Question | What settles it |
|---|---|---|
| Q1 | **Answered in A6.** The rules live only in the console. Publish the A6 rules and remove any test-mode expiry | — |
| Q2 | How labels were assigned, participant count, per-class counts, participant IDs in the CSV | `miri_data_raw.csv` plus the data-collector app source |
| Q3 | Collector's definition of `app_switch_rate` (events vs distinct switches), whitelist, launcher handling, timezone for `tod` | collector source, plus checks C-1 to C-3 |
| Q4 | **Closed (A7):** same run, 22.1 KB, macro-F1 0.931 | — |
| Q5 | ESP32 firmware mapping of emotion index 0–5, and its behavior for `0x02/0x03/0x04` commands | firmware source |
| Q6 | **Answered in A3.** The manifest is OK. Remaining risks: sticky restart on Android 15+, restricted settings | — |
| Q7 | **Answered in A4/A5.** Release build config is OK. Keep App Check unenforced. The workmanager keep rule is stale but harmless | — |
| Q8 | **Closed by code trace (see 1c).** Short drift → ANN path; 20+ min → both paths. The P6 counters confirm it in the pilot | — |
| Q9 | Do old Firestore docs still contain `topApps` package names? | Firestore console: a `focusRecords` doc dated before the strip |

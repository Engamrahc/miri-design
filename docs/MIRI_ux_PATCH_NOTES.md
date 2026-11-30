# MIRI UX patch: schedule types and Reflect cards (2026-09-21, v2)

**v2 fixes the two analyzer findings from the 21:35 run on 2026-09-20** (the run that stopped before building):
- `analytics_tab.dart:568` `unnecessary_null_comparison`: `detail` in the Your pattern card is assigned in every branch, so it is now declared `String` and rendered unconditionally.
- `analytics_tab.dart:742` `prefer_const_constructors`: that `_SourceNote` interpolates only `static const int`s, so it is now `const`.

Nothing else changed. v1's three replaced files are already on disk, so applying v2 replaces them again (the script backs them up first).


Apply it with:

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_ux_patch_v2_20260921.zip
```

MIRI-Apply skips this notes file because it sits at the zip root.

All three replacement files were built from the copies staged from your PC on 2026-09-20. Their encoding is preserved:
- `schedule_model.dart`: CRLF, ASCII.
- the two tab files: LF, UTF-8, no BOM.

Change tags are **UX-SCHED-01** and **REFLECT-02**.

| File | Change | Precedent copied | Inferred |
|---|---|---|---|
| `lib/models/schedule_model.dart` | Labels: `deepWork` → "Study", `shallowWork` → "Light tasks". New `isPickable` getter. New top-level `kPickableBlockTypes` (Study, Light tasks, then the rest; `deepWork` excluded). Enum values, `isHighCognitive`, `isRecovery`, `isPhysical`, `isDiscretionary`, `color`, `toMap`, and `fromMap` are unchanged | the existing `const {…}.contains(this)` getters; the spread `...` in list literals (already used in widgets) | none |
| `lib/screens/tabs/schedule_tab.dart` | The picker uses `kPickableBlockTypes`. The default type is `study`: it must be in the item list, or `DropdownButtonFormField` asserts. The "Heavy focus" template creates `study` instead of `deepWork`. `_blockColor` gives `deepWork` the Study colour | the existing dropdown and switch | none |
| `lib/screens/tabs/analytics_tab.dart` | Reflect is now three cards (below). `_HeroInsightCard`, `_WhyCard`, `_PrescriptiveCard`, and `_WeekSnapshotCard` were removed, and the `PredictiveWindowsCard` slot and import are gone. The Today row and the usage donut stay below the cards | `ConsumerStatefulWidget` (former Why card); `final (start, end) = …` (predictive_windows_card.dart); `ref.watch(analysisWindowProvider)` / `.days` (providers.dart); `Icons.insights_outlined` (already used) | none |
| `test/block_type_picker_test.dart` (new) | Checks the picker order, the labels, the unchanged high-cognitive set, and that a stored `"deepWork"` still parses. It also **documents** that Light tasks can still trigger an audit nudge (flag 1) | `_block()` helper from `miri_state_engine_test.dart` | none |

`flutter analyze` and `flutter test` are the right checks for the Dart side. `test/block_type_picker_test.dart` covers the model logic. The UI changes need the phone checks below.

## 1. Block types: every place a type is read

Nudge gating reads only `isHighCognitive`, and that set is unchanged: `deepWork`, `study`, `creative`.

| Where | Reads | Affected? |
|---|---|---|
| `schedule_model.dart` · `ScheduleBlock.toMap` / `fromMap` | `type.name`; unknown names fall back to `custom` | No. `"deepWork"` is stored and parsed as before |
| `schedule_model.dart` · `label`, `displayLabel` (`label ?? type.label`) | label text | **Yes, text only**: deepWork shows "Study", shallowWork shows "Light tasks" |
| `schedule_model.dart` · `isHighCognitive`, `isRecovery`, `isPhysical`, `isDiscretionary` | the gating sets | No |
| `schedule_model.dart` · `color` | deepWork/study/creative share one colour already | No |
| `schedule_model.dart` · `iconName` | no caller in `lib/` | No |
| `schedule_model.dart` · `intendedActivityAt`, `highCognitiveBlocks`, `highCognitiveHours` | type / `isHighCognitive`. No caller in `lib/` for the last two | No |
| `alignment_record.dart` · `deriveStatus` | `isHighCognitive`, `isDiscretionary`, `isRecovery`, `isPhysical` | No |
| `alignment_record.dart` · `intendedBlockType` in `toMap` / `fromMap` | `name` | No |
| `alignment_service.dart` · `_runAuditSteps`, `runImmediateAudit` | stores `block?.type`; logs `type.name` | No |
| `alignment_service.dart` · `_maybeNudge` | `block.displayLabel` in the nudge text | **Text only**: an unlabelled old deepWork block now says "…you scheduled **Study** right now." |
| `miri_state_engine.dart` · `synthesize`, `_headlineFor` | `currentBlock?.type.isHighCognitive` | No |
| `focus_synthesis_providers.dart` · `contentVerdictProvider` | `displayLabel` as the goal | Inert (Screen Context is off) |
| `schedule_tab.dart` · picker, templates, `_blockColor`, tile text | see table above | Yes, as intended |
| `now_block_strip.dart`, `home_dashboard_tab.dart` | `type.color`, `displayLabel` | Text only |
| `test/miri_state_engine_test.dart` | `ScheduleBlockType.deepWork` is high-cognitive | No (still true) |

**Existing data: nudge gating is unchanged (confirmed).** No stored value changes, and no gating set changes. An existing deepWork block still produces concerned/alert and ANN nudges, and still takes the high-cognitive audit rules. An existing shallowWork block behaves exactly as before; only its name changed.

## 2. Reflect: three cards

| Card | Content (existing logic, no new analytics) | Source line shown on the card |
|---|---|---|
| **Your pattern** | `_ReflectAnalytics` band contrast (former Why card) plus the on-plan count (former week card). Evidence line: `N check-ins on D days (last W days)`, where `D` counts distinct calendar days of scored records (the only new computation, and it's just counting) | "MIRI's rule-based check-ins, which compare your app time by category with your schedule. Not the on-device AI focus model." |
| **What's likely next** | **Hidden until D ≥ 3.** Until then it shows "Still learning… So far: D of 3." After that it shows the former Best-times logic (`PatternsSummary`) | Observed hours: "your check-ins (N scored, at least 2 at each hour named). Rule-based…". Gold hour: "your setup answers (chronotype prior), not your check-ins yet…" |
| **Try this** | Former Do-this-next rules, unchanged: (1) a band contrast → move the block; (2) a non-study app at 20+ min today → keep it closed during the next study block; (3) otherwise "Keep going". The wording is lightly reworded | (1) the rule-based check-ins line; (2) "today's app usage on this phone (Android usage access). Read on the phone, not uploaded."; (3) none |

The new copy contains no medical wording.

## Phone checks

- **S-1 Picker.** Schedule tab, then Add block, then Activity Type: the first entry is "Study" and is the default, and the second is "Light tasks". No "Deep Work" or "Shallow Work" appears.
- **S-2 Old data.** A deepWork block created before the patch shows `STUDY` in the Study blue on the Schedule tab, and "Study" on Home and in the now/next strip. In the Firestore console its `type` is still `deepWork`.
- **S-3 Gating.** Inside an old deepWork ("Study") block, with MIRI in the background, open TikTok for up to 5 min. `[Nudge] shown [change]` should appear as before. Inside a new "Light tasks" block, do the same: the buddy stays neutral and there's no `[change]` nudge. Watch for `[Nudge] shown [audit]` after 25+ min; that's flag 1.
- **S-4 Template.** Apply "Heavy focus" to a day: it creates two "Study" blocks, and Firestore shows `type: study`.
- **RF-1 Cold start.** New account: Your pattern says "Still learning your week.", Likely next says "Still learning… So far: 0 of 3", and Try this says "Keep going…".
- **RF-2 Gate.** With check-ins during scheduled blocks on 1–2 days, card 2 stays gated ("So far: 2 of 3"). On the third day it shows hours, with the right source line.
- **RF-3 Evidence.** The evidence line's N equals the number of `focusRecords` docs in the last 7 days whose `status` is not `unscheduled`, `skipped`, or `lowSignal`. D equals their distinct dates.

## Flagged, not fixed

1. **"Light tasks" is quiet on the ANN path only.** `AlignmentService._maybeNudge` still nudges on `misaligned` in **any** work-type block. So 25+ min of mostly non-productive phone use in a Light tasks, Meeting, Meal, or Commute block produces "You've been off {block} for a while." The new test locks in that `deriveStatus` returns `misaligned` there. If Light tasks should be fully quiet, the fix is a single condition in `_maybeNudge`: require `block.type.isHighCognitive`. That's your decision; I haven't made the change.
2. **Add-block helper text is wrong for this build** (`schedule_tab.dart`): "MIRI checks what is on your screen against this." Screen Context is off, and this sentence contradicts the consent form.
3. **Home still shows `prescriptiveInsightsProvider` tips** (`home_dashboard_tab.dart`) from `generatePrescriptiveInsights()`. That's a second advice source that can disagree with "Try this". One tip still says "Adding deep-work or study blocks", and another uses an emoji title ("Great momentum! 🎯").
4. **Two different "drift hour" sources.** Home's live headline "Heads up, you tend to drift around X" comes from `MiriStateEngine.forecastDriftRisk` (a blend of history and chronotype). Card 2 uses `PatternsSummary`. They can name different hours.
5. **"Check-ins" are dense.** One audit record is written every ~3 min over a 60-min window, so one studied hour can yield about 20 records. The `≥4 per band`, `≥2 per hour`, and `≥8 total` gates are therefore weaker than they sound. The 3-day gate and the new "on D days" evidence line are the robust part. Don't call records "sessions" in the thesis.
6. `MiriFace.nudgeMessage` falls back to the literal "Deep Work" when no block title is passed (`miri_face.dart`). That's reachable only if a headline is empty.

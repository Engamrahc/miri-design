# UX-COPY-02 — one vocabulary (2026-09-25)

One file: `lib/services/miri_state_engine.dart`. Headline strings and one import.
No logic, no colours, no firmware. **Apply before the 2 PM session.**

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_copy_fix_20260925.zip -SkipBuild
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

## What was wrong — my error

`lib/core/ui/focus_copy.dart` is a student-facing rename layer I had not read. Its header:
*"Never show the raw class name in the UI."*

| Model class | `.displayLabel` |
|---|---|
| deepWork | Locked in |
| shallowWork | Ticking along |
| atRisk | Starting to drift |
| distracted | **Off plan** |

`_StateCard` uses `displayLabel` for its title. `_headlineFor` has always used the raw
`.label` instead — a pre-existing inconsistency that stayed invisible while the
out-of-block headline hid the class entirely. **UX-COPY-01 exposed it.** The card became:

```
● MIRI IS STAYING QUIET
Off plan                                    ← displayLabel
Distracted — free time, so no plan to drift from.   ← my raw-label headline
```

Two names for one state, and a title claiming a plan directly above a line saying there
isn't one. That is worse than what it replaced, and it is on me for writing display copy
without checking whether a display layer already existed.

## Now

| Class | In a scheduled block | Outside one |
|---|---|---|
| deepWork | Locked in — nice one. | Locked in — even with nothing scheduled. |
| shallowWork | Ticking along — steady progress. | *(same)* |
| atRisk | Starting to drift — worth a look. | Starting to drift — but nothing is scheduled, so it's your call. |
| distracted | Off plan — for a while now. | Off plan — but this is free time, so there is nothing to drift from. |

Every line opens with the same words the title uses, so the Buddy card reads as one
sentence, and Home — which shows the headline with no title above it — still names the
state. The no-nag intent survives: out of a block it explains rather than scolds.

## Check

- **X-1.** Outside any block, distracting app 5 min. Buddy card:
  `MIRI IS STAYING QUIET` / `Off plan` / `Off plan — but this is free time, so there is
  nothing to drift from.` One name, no contradiction. Home shows the same sentence.
- **X-2.** Inside a Study block, study 5 min: `MIRI IS PLEASED` / `Locked in` /
  `Locked in — nice one.`
- **X-3.** Nothing anywhere should now read "Deep Work", "Shallow Work", "At-Risk" or
  "Distracted" in student-facing copy. Those names stay in the Buddy tab's model panel and
  the decision trail, which is correct — that section is explicitly about the model.

## The colour — your call, not changed

You are right that cyan means Shallow Work: `_emotionColor` gives **`focused`** (Shallow
Work inside a block) and **`neutral`** the same `AppColors.cyan`. So one colour covers two
different situations, which is why it keeps reading wrong to you.

This morning you chose the posture wording over recolouring, so I have not touched it. If
you want them separated before 2 PM it is one line in each of two files — give `neutral`
its own muted slate (`#64748B`), leaving cyan to mean Shallow Work and grey to mean no
reading. Say the word and it is a two-minute patch.

The deeper cause is unchanged and still Chapter 5: `BuddyEmotion.neutral` covers both
"Shallow Work" and "any drift outside a block". A fifth emotion fixes it and costs an
ESP32 index.

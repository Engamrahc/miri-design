# UX-CARD-01 — the buddy card says what MIRI is doing (2026-09-24)

One file: `lib/screens/tabs/buddy_tab.dart`. Two strings and one new helper. No logic, no
colours, no firmware, no ESP32 indices.

## Apply

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_card_copy_20260924.zip -SkipBuild
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

## What was wrong

The state card read `FEELING NEUTRAL` in cyan, directly above the word `Distracted`.

Both were right. `buddyEmotion` is MIRI's **reaction**; `focusClass` is the student's
**state**; and during free time `_deriveEmotion` deliberately returns neutral for a drift
class, which is the no-nag rule from Chapter 3. Nothing on the card said that, so it read
as the app arguing with itself.

This got *more* visible after UX-COPY-01, not less. While the headline still said "Free
time — no plan to drift from", the card was bland but consistent. Making the headline name
the class honestly is what exposed the mismatch underneath. That is the right direction —
the fix is to explain the second voice, not to silence the first again.

## What changed

**1. The label is now MIRI's posture, not the student's feeling.**

| Emotion | Was | Now |
|---|---|---|
| proud | FEELING PROUD | **MIRI IS PLEASED** |
| focused | FEELING FOCUSED | **MIRI IS LEAVING YOU TO IT** |
| neutral | FEELING NEUTRAL | **MIRI IS STAYING QUIET** |
| concerned | FEELING CONCERNED | **MIRI IS CONCERNED** |
| alert | FEELING ALERT | **MIRI IS SPEAKING UP** |
| idle | FEELING IDLE | **MIRI HAS NO READING YET** |

The card now reads, top to bottom:

```
● MIRI IS STAYING QUIET
Distracted
Distracted — free time, so no plan to drift from.
```

Cyan stops looking like a claim about the student, because the words beside it are about
MIRI. "Watching" is deliberately not used anywhere — this build reads package names and tap
times, and the copy should not suggest otherwise.

The strings live in a new top-level `_emotionPosture()` switch, **not** in `_EmotionSpec`.
That list carries the `esp32Index` wire contract asserted by
`contracts_and_patterns_test.dart` TC-U31, and a copy change has no business touching it.

**2. One blurb, beyond what you picked — and here is why.**

The line under the avatar for neutral was **"Hanging out, no pressure."** Same defect,
larger type, and I'd have left you looking at it. neutral covers a Distracted verdict
during free time, so that sentence could sit under the word "Distracted" and tell a
doom-scrolling student they were hanging out. It now reads **"No pressure right now."** —
true for Shallow Work and for free-time drift, and it asserts nothing about the student.

The other five blurbs were already about MIRI or about the plan, and are unchanged.

## Checks

- **C-1.** Outside any scheduled block, use a distracting app for 5 min, then open the Buddy
  tab. Card reads `MIRI IS STAYING QUIET` / `Distracted` / `Distracted — free time, so no
  plan to drift from.` The blurb under the avatar says "No pressure right now."
- **C-2.** Inside a Study block, same thing. Card should read `MIRI IS SPEAKING UP` /
  `Distracted`, the face goes red, and a nudge fires. The two situations should now be
  obviously different on screen, which was the whole point.
- **C-3.** Study for 5 min inside a block: `MIRI IS PLEASED` / `Deep Work`.
- **C-4.** Force-stop and relaunch, look before the first inference: `MIRI HAS NO READING
  YET`, grey closed-eye face.
- **C-5.** Debug builds only — the Test Reactions buttons still show the short names
  (Proud, Focused, Neutral…). They read `_EmotionSpec.label`, which is untouched. If those
  changed, something went wrong.

## Still not fixed

The root cause is unchanged: **`BuddyEmotion.neutral` does two jobs** — Shallow Work, and
any drift class outside a cognitive block. This patch makes the card honest about that
rather than removing it. A fifth emotion would fix it properly and would add an ESP32 index,
which is a wire contract with the firmware. Chapter 5, not this week.

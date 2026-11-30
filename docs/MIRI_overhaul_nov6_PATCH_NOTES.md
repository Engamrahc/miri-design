# MIRI overhaul - Nov 6 2026 patch notes

Applied by `miri_overhaul_nov6.ps1`. Backups of every touched file are in
`.miri_backups\<timestamp>\`.

Checked before shipping: `flutter analyze` clean, 220 of 221 tests pass (the
one failure is the voice-WAV test, only because the audio files were not in
the code dump), no layout overflow on Home / Schedule / Buddy / Add task /
Demo sheet at 320, 360 and 412 dp, normal and 1.3x text.

---

## 0. "I can't end a timer session when I'm offline"

**Cause.** Starting a session only writes SharedPreferences (local). Ending
one did `await saveFocusSession(...)`, a Firestore `set()`. Firestore applies
that write to its local cache at once, but the Future it returns only
completes when the SERVER acknowledges it. Offline that never happens, so:

1. `endSession()` never got past the `await`, so the session keys were never
   cleared and the card stayed on screen.
2. `_ending` stayed `true`, so every later tap on End returned immediately
   and did nothing.

**Fix (OFFLINE-END-01).** The summary write is fire-and-forget (`unawaited`
plus `catchError`), the same pattern the Schedule tab already uses (PERF-01).
Firestore still queues the summary and syncs it when the phone reconnects,
and End now finishes instantly online or offline. The Schedule tab's one-time
template read also got a 4 s timeout, so a cold cache offline cannot stall
the first edit.

Regression test: `test/miri_overhaul_test.dart` > OFFLINE-END-01 simulates a
server that never acknowledges. It times out on the old code and passes on
the new code.

---

## 1. Home tab

**Ghost block ("Deep Work - on plan: Philippine History Review").**
Not the real engine. Booth Demo Mode was ON, and its "Use demo study block"
switch defaulted to ON, so with an empty schedule the demo engine invented a
study block with a realistic name and reported Deep Work against it.

Fix (MIRI-SYNC-02):
* `_forceStudyBlock` now defaults to OFF. With no real block, the demo engine
  reports Neutral: "No active block planned, so MIRI is resting."
* The fallback name is now "Demo study block", so it can never pass for a
  real subject.
* Home has a "Now" pill that reads `currentScheduleBlockProvider` directly:
  "Now: <your block> until 10:00 AM" or "No active block planned". A "Demo
  mode" badge appears next to it whenever the booth script is driving MIRI.

**Pet MIRI / Say hi placement (MIRI-TOUCH-01).**
* Home = daily check-in. Tap the face to **say hi** (wave + hello sound +
  Buddy waves). Caption under the face: "Tap MIRI to say hi".
* Buddy tab = the pet / hardware surface. Tap the big face to **pet** MIRI,
  and two pill buttons under it ("Pet MIRI", "Say hi") make both touches
  discoverable and double as a Buddy test.
* Home now uses the same animated face as the Buddy tab (one palette, one set
  of reactions). The floating reaction toast is hidden on Home and Buddy
  because both faces play the reaction themselves.

## 2. Schedule tab

**Visual refresh (MIRI-SCHED-02).**
* Soft accent wash behind the header.
* Day strip: rounded pills, today ringed, a dot under days that have a plan.
* Day summary: "3 tasks - 4h 30m planned - 2h focus" with template chips.
* Timeline: time rail, connector line with a node per task, tinted cards with
  the task's own icon and colour, "Now" tag + glow + progress bar on the live
  task, past tasks dimmed, "45 min free" gaps between tasks, a "MIRI guards
  this" tag on focus tasks.
* New empty state with "Add a task" and "Use a template".
* The "Study removed / Undo" snackbar now closes itself after 4 s. Newer
  Flutter keeps snackbars with an action open until dismissed, which is why
  it followed you across every tab.

**Custom task sheet ("Add task").**
* Free-text title (40 chars) with a live preview card.
* Presets (Study, Homework, Coding, Light tasks, Gym, Meal, Nap, Break) fill
  everything in one tap but nothing is locked to them.
* "How should MIRI treat it?": Focus (MIRI guards it, maps to `study`),
  Light (`shallowWork`), Break (`leisure`), Personal (`custom`). This is what
  decides MIRI's behaviour; icon and colour are only the look.
* 20 icons, 10 colours, start time picker, duration chips (15 min to 2 h)
  plus Custom (pick an end time). Blocks past midnight are refused.
* Overlap handling (use free time / replace / change time) is unchanged.

Data: `ScheduleBlock` gained optional `iconKey` and `colorValue`, plus
`displayIcon` / `displayColor` getters. Old Firestore documents without them
still parse and fall back to the type's icon and colour.

## 3. Buddy tab

The "How MIRI decided" block (inference ms, TFLite signature, softmax bars,
feature counts) is replaced by an animated **How MIRI works** diagram:

```
[ Your screen ]  -->  [ Privacy shield ]  -->  [ MIRI mood + Buddy ]
 app type only        AI on this phone         live face + BLE link
```

* Packets travel along the arrows while data is flowing; nodes breathe.
* Badges are live, not decorative: accessibility health (Connected / No
  access, tap to fix), classifier (Warming / Live / Demo), Buddy (Linked /
  No Buddy), plus the current state name and a mini MIRI face.
* One plain-language line: MIRI sees the kind of app, never what you type;
  the AI runs on the phone; nothing goes to the cloud.

The old model cards were NOT deleted. They sit in a collapsed "Technical
details" section at the bottom, for the panel if they ask to see the model.

New order: face, Pet/Say hi, state card, How MIRI works, Buddy connection,
Demo mode, Technical details.

## 4. Five states + Demo mode

**MIRI-5STATE-01.** `BuddyEmotion` has exactly five values:

| # | State | Face | Colour | BLE byte |
|---|-------|------|--------|----------|
| 1 | Deep Work | Proud | Green 0x16A34A | 0 |
| 2 | Shallow Work | Focused | Cyan 0x0891B2 | 1 |
| 3 | At-Risk | Concerned | Amber 0xD97706 | 3 |
| 4 | Distracted | Alert | Red 0xDC2626 | 4 |
| 5 | Neutral | Sleeping | Gray 0x94A3B8 | 2 |

`idle` is gone. Everything that used to be idle (no reading yet, warming up)
or neutral (free time, drift outside a block) is now one gray sleeping
Neutral. Bytes 0-4 are unchanged, so the wire contract only loses byte 5.
Yawn / wake sounds and animations now trigger on entering / leaving Neutral.

**Demo sheet (MIRI-BOOTH-02).**
* No BLE byte codes anywhere on screen.
* Live preview card: face, state name, Live/Preview, headline, countdown.
* Five colour-coded state chips (Neutral full width), plus Pet MIRI and
  Say hi. "Back to live" appears while a preview is pinned.
* Booth script kept: 1 Start a demo study block (or uses your real block),
  2 Open a distracting app, 3 Skip ahead to Distracted, 4 Back to study.
* If Demo mode is off, the sheet offers "Turn on" right there.

## 5. Firmware (t3.ino) - do this before the hardware demo

`t3.ino` was not in the code dump, so this is a guide to adapt to your
emotion table, not a drop-in patch. The app never sends byte 5 any more.

```cpp
// MIRI-5STATE-01: five states. Byte 5 (old IDLE) is retired.
uint8_t normalizeEmotion(uint8_t b) {
  if (b > 4) return 2;   // old IDLE (5) or anything unknown -> NEUTRAL
  return b;
}
// Call it where the BLE emotion byte is received, before the switch:
//   uint8_t e = normalizeEmotion(value[0]);

// NEUTRAL (2) is now the gray sleeping MIRI (copy your old IDLE look here):
//   face:      closed-eye arcs, small "z"
//   ring:      gray 0x94A3B8, slow breathing, ~15% brightness
//   servos:    hold still
//   vibration: off
```

## 6. Files touched

New: `lib/core/widgets/miri_flow_diagram.dart`,
`test/miri_overhaul_test.dart`, this file.

Rewritten: `lib/screens/tabs/schedule_tab.dart`,
`lib/screens/tabs/buddy_tab.dart`, `lib/screens/tabs/booth_demo_sheet.dart`.

Edited: `active_session_provider.dart`, `miri_state_engine.dart`,
`focus_synthesis_providers.dart`, `miri_voice.dart`,
`demo_focus_engine.dart`, `reaction_toast.dart`, `miri_expressive_face.dart`,
`home_dashboard_tab.dart`, `schedule_model.dart`, and the tests that
referenced `BuddyEmotion.idle` or the old demo sheet.

## 7. Undo

```powershell
Copy-Item -Recurse -Force ".miri_backups\<timestamp>\*" .
Remove-Item lib\core\widgets\miri_flow_diagram.dart, test\miri_overhaul_test.dart
```

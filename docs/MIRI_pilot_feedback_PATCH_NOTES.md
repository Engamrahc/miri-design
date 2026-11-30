# MIRI pilot feedback patch (software items, Tier 1 + Tier 2)

Search the code for `PILOT-` to find every change. Backups of every touched
file are in `.miri_backups/<timestamp>/`.

| Tag | What |
|---|---|
| PILOT-UI-01 | Text colours darkened to pass WCAG AA (4.5:1). Face colours unchanged (MiriFacePalette). |
| PILOT-UI-02 | `InfoButton` (i). Long explanations moved behind it on Home, Reflect, Buddy (live model), Session start. |
| PILOT-UI-05 | `MiriLogo` (vector) in the header of every tab and on the loading screen. |
| PILOT-CONN-01 | Buddy link pill on every tab header (on / connecting / off / lost). Tap opens the Buddy tab. |
| PILOT-CONN-02 | Unsolicited BLE drop: notification + "Buddy lost" reaction. Manual disconnect stays silent. |
| PILOT-TMR-01..04 | Timer modes (Timer, Stopwatch, Pomodoro), minimum 2 min, "needs ~3 min" hint, bigger timer ring. Expiry contract unchanged. |
| PILOT-TMR-02 | Pomodoro break = outside a cognitive block (existing no-nag rule) + MiriNudge refuses during breaks. |
| PILOT-FACE-10 | Expressive face: blink, look-around, sleepy z, grin (Deep Work 20 min), worried (At-Risk 5 min), crying (Distracted 10 min). Nudge bubble cries too. |
| PILOT-FX-01 | 2-4 s reactions: session start/complete/early stop, break/back to work, buddy on/lost. Robot flashes FOCUSED/PROUD/NEUTRAL only. |
| PILOT-SCR-01 | Buddy hero rotates face / timer / status every 8 s; tap to advance. |

Verify: `flutter analyze`, `flutter test` (includes `test/pilot_timer_test.dart`),
then `flutter build apk` (compiles the two Kotlin edits).

## Later fixes (same pilot round)

| Tag | What |
|---|---|
| PILOT-HW-01/02 | Robot timer view (opcode 0x05) and robot reactions (0x06), firmware 2.9. |
| PILOT-FIX-01 | Header respects the status bar and camera cutout on every tab. |
| PILOT-FIX-02 | Info sheets scroll; shorter info text. |
| PILOT-FIX-03 | Accessibility: 'off' vs 'on but not running' (ColorOS). |
| PILOT-FIX-04 | Nudge cooldown tolerance (3 min cadence no longer slips to 3.5). |
| PILOT-TEST-01 | kPilotFastTest bench switch in lib/core/session_timer.dart. Keep false. |
| PILOT-FX-03 | Reaction pill on every tab, not only Buddy. |

## Team test round (30 Sept)

| Tag | What |
|---|---|
| PILOT-FIX-05 | Header (logo + buddy pill) on Reflect too; pill sits in the same place on every tab. |
| PILOT-UI-06 | Tap the MIRI logo: "Hi, I'm MIRI!" intro sheet with a voice on/off switch. |
| PILOT-FX-04 | Reactions: face floats with a speech bubble (no pill), on every tab. Yawn when falling asleep, wake-up hop, waving "Welcome back!" after 10+ min away. |
| PILOT-VOICE-01 | MIRI's voice: 17 original synthesized babble clips (assets/voice). Only while MIRI is on screen, respects silent mode, mixes with other audio. |

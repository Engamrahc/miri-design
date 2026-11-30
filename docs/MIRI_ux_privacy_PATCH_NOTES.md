# MIRI UX + privacy patch (2026-09-24)

Seven files. **No logic, no ML path, no firmware, no Firestore.** Copy, one colour, one
enum mapping, one list entry, and one `if`. Change tags: **UX-PRIV-01/02/03**,
**UX-COPY-01**, **UX-FACE-05**, **UX-SESS-01**.

Every one of these came from something you noticed on the phone, not from me reading code.

## Apply

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_ux_privacy_20260924.zip -SkipBuild
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

Data survives — same key, same versionCode.

**I checked the test suite before touching the copy.** No test in `test/` asserts a
headline string, `buddyMoodColor`, `_kCommonApps`, `MiriAppClass` or
`kScreenContextUserToggle`. `miri_state_engine_test.dart:126` asserts the *emotion* for
"Distracted during free time", not the sentence, so the headline rewrite cannot break it.
All 67 should still pass.

Encodings preserved: `session_start_screen.dart` is CRLF, the other six are LF, all UTF-8
no BOM.

---

## What changed

| # | File | Change |
|---|---|---|
| 1 | `core/widgets/content_context_card.dart` | **UX-PRIV-01** — the card is now "What MIRI sees", stating what MIRI uses instead of naming a capability in order to deny it. The OFF pill is gone |
| 2 | `screens/onboarding/app_inventory_screen.dart` | **UX-PRIV-02** — the "Let MIRI read titles" switch is wrapped in `if (kScreenContextUserToggle)`, so it disappears in this build |
| 3 | `screens/tabs/schedule_tab.dart` | **UX-PRIV-03** — the add-block helper no longer claims MIRI checks your screen against the label |
| 4 | `services/miri_state_engine.dart` | **UX-COPY-01** — out-of-block headlines name the class instead of hiding it |
| 5 | `core/widgets/buddy_avatar.dart` | **UX-FACE-05** — neutral is cyan on Home, matching the Buddy tab |
| 6 | `screens/tabs/home_dashboard_tab.dart` | **UX-FACE-05** — idle maps to `BuddyMood.sleepy`, so grey means one thing |
| 7 | `ui/session_start_screen.dart` | **UX-SESS-01** — YouTube, Gmail and Keep added to the session whitelist list |

### 1–3 · The three surfaces that disagreed

You were right that it looked suspicious, and you were right about *why*. Three screens
in one build:

- Buddy tab: "MIRI is not reading anything on your screen."
- Sorting screen: a switch saying **"Let MIRI read titles."**
- Add-block sheet: "MIRI checks what is on your screen against this."

All three were technically defensible and together they were not. The new card reads:

> **What MIRI sees**
> Which app is open, and when you last tapped. That's all.
> MIRI does not read the words on your screen.

No "off", no pill, no disclaimer shape. The switch and the schedule sentence are gone from
this build and return intact the moment `kScreenContextUserToggle` flips.

### 4 · The headline that argued with the bars

`miri_state_engine.dart:715` returned "Free time — no plan to drift from" for a
**Distracted** verdict outside a scheduled block. Your log had `Distracted p=0.91` at the
same moment. Open the Buddy tab in that state and a 91% Distracted bar sat directly above
a headline that mentioned no drift at all.

Now:

| Class, outside a block | Was | Now |
|---|---|---|
| At-Risk | "Nothing scheduled right now — your call how you spend it." | "At-Risk — nothing scheduled, so it's your call." |
| Distracted | "Free time — no plan to drift from." | "Distracted — free time, so no plan to drift from." |

The no-nag intent from the original comment is preserved — it still doesn't tell the
student off — but it stops contradicting the model two cards below.

### 5–6 · The colour

Your instinct ("neutral should be grey") matched Home. The Buddy tab had already moved
neutral to **cyan** under MIRI-FACE-04, with sound reasoning in the file: neutral **is** a
verdict — Shallow Work, or drift outside a block — and grey read as "no signal" beside it.
That fix never reached `buddy_avatar.dart`.

So Home was the one that was wrong, and worse than inconsistent: neutral and idle were
**both grey**, so a student could not tell "MIRI read Shallow Work" from "MIRI has no
reading yet."

Now: neutral is cyan on both screens, and idle uses `BuddyMood.sleepy` — grey, closed eyes,
the same face the Buddy tab already paints. **Grey means "no reading" and nothing else.**

This **reverses UX-05**, which deliberately gave idle the neutral face. That was defensible
while neutral was also grey; it isn't now. One-line revert is in the comment.

### 7 · YouTube in the session whitelist

`_kCommonApps` is hardcoded and YouTube was not in it, which is why the per-session
mitigation for "I study from lecture videos" was unreachable — the exact case you hit.

Added: **YouTube (lectures)**, **Gmail**, **Keep Notes**. All three package ids are
confirmed from your own 2026-09-24 inventory dump, not guessed. A wrong package id renders
a toggle that silently does nothing, so nothing else was added on a hunch.

---

## Phone checks

`flutter analyze` and `flutter test` cannot verify copy or colour. These are the checks.

- **U-1 · Privacy card.** Buddy tab, scroll down. Heading reads **"What MIRI sees"**, two
  sentences below it, no OFF pill. Tap **Technical details** — the PILOT-06 nudge counters
  are still there.
- **U-2 · The switch is gone.** Settings → *Re-categorize your apps* → open any app's card.
  There must be **no** "Let MIRI read titles" row anywhere in that flow.
- **U-3 · Schedule sheet.** Schedule → Add block. The helper under the label field talks
  about naming the block, not about reading your screen.
- **U-4 · YouTube is session-whitelistable.** Start a focus session → step 2. First entry is
  "YouTube (lectures)". Tick it, start the session, watch a lecture 5 min, then
  `adb logcat -d -s flutter | findstr MLService`. You want **`session=true`** and index 1
  climbing.
- **U-5 · Colours agree.** Get into a neutral state, then compare Home and the Buddy tab —
  both cyan. Then force-stop and relaunch MIRI and look at Home *before the first
  inference*: the face should be **grey with closed eyes**, not cyan. That's the idle/neutral
  distinction that did not exist before.
- **U-6 · Headline matches the bars.** Outside any scheduled block, use a distracting app
  for 5 min. Home should read "Distracted — free time, so no plan to drift from", the Buddy
  tab should show a high Distracted bar, and **no nudge should fire** — outside a cognitive
  block the emotion is still neutral, so the quiet behaviour is unchanged.

---

## Not done, and why

1. **The "Private, don't count this" class for Flo and Sleep Cycle.** I want to build it,
   but not in this patch. To actually exclude an app the package has to leave
   `window.foregroundSecondsByPackage`, and the only exclusion list —
   `usage_service.dart:22 _kExcludedFromWindow` — is a `const Set<String>` with no runtime
   hook. Making it extensible changes the window builder that feeds the seven features:
   `totalForegroundSeconds` itself moves. That is the exact code path MIRI-VIS-01 repaired
   two days ago and that you have only just proven works. **It gets its own patch, after
   this one is verified.**
2. **Splitting `BuddyEmotion.neutral`.** The root cause of your colour and copy questions is
   that one emotion covers both "Shallow Work" and "any drift outside a block". The clean
   fix is a fifth emotion — but that adds an ESP32 index, and the mapping in `buddy_tab.dart`
   is a wire contract with the firmware. Not this week.
3. **The two clocks.** "Off plan" from the audit can still lag the face by up to three
   minutes, because the ANN path refreshes every ~20 s and the audit every 3. That is the
   architecture, not a defect, and it is already written up in the audit report.
4. **`_kCommonApps` should be built from the inventory**, not hardcoded. Now that the
   inventory works, that is a real option — and it would have made #7 unnecessary.
5. **`'com.google.android.apps.docs'` is Google Drive, not Docs.** The label in
   `_kCommonApps` has always been wrong. Left alone deliberately: correcting it would move
   an app between buckets for anyone who already picked it. Your call.

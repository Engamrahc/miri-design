# GRAY-02 — the dead "It depends" button

**Patch:** `MIRI_it_depends_fix_20260925.zip` — 2 files.

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_it_depends_fix_20260925.zip
flutter build apk --release --split-per-abi
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
```

---

## Both of your complaints have one cause

`app_inventory_screen.dart:423` had a **hardcoded "It depends" button** sitting below the `MiriAppClass.values` loop:

```dart
// B18 FIX - Fourth choice: "It depends" for dual-use apps
...
onTap: () => onChoose(null),
```

subtitle: *"Sometimes for study, sometimes not — let each focus session decide."*

And `onChoose(null)` routes to `_assignAndAdvance(apps, null)` → `_assignments.remove(entry.packageName)`.

**It assigns nothing.** No override, no whitelist, no flexible flag. The app falls through to its heuristic category — for YouTube that's `entertainment`, which is not whitelisted, which is **Distracted.** The subtitle promised the session would decide; nothing in the code makes that happen.

It is also byte-identical in behaviour to the **"Skip app"** footer button at line 260, which calls the same `_assignAndAdvance(apps, null)`. So it was a duplicate of Skip wearing misleading copy.

**Why you saw two choices:** GRAY-01 added `flexible` to the enum, and the screen renders one button per `MiriAppClass.values` — so my "Flexible" button appeared *above* the old hardcoded "It depends" one. Two controls, same apparent meaning, one of them dead. That was my miss: when I added the enum member I checked that the loop existed and that no exhaustive switch would break, but I did not read what came *after* the loop.

**Why YouTube is still Distracted:** you almost certainly tapped "It depends", because it is the option that literally describes your situation. It did nothing.

## The fix

- **Deleted** the hardcoded block. "Skip app" is untouched, so nothing is lost.
- **Gave its wording to the class that works:** `MiriAppClass.flexible` is now labelled **"It depends"** 🤷, subtitle *"Sometimes study, sometimes not — judged as you go"*. Same phrase students recognise, now wired to the GRAY-01 reattribution.

One control. It does what it says.

## Read this before you decide what to tag YouTube

Flexible only produces study time when a **content verdict** exists. It fails closed — no verdict, stale verdict, wrong app, low confidence → counted as distraction. That needs Screen Context on, Accessibility granted, an active high-cognitive block with a goal label, and YouTube in the **expanded** player.

If any link in that chain is down, **Flexible is worse for you than Study**, because it silently falls back to distraction.

So for today I'd tag YouTube and Chrome **Study**, not "It depends":

- Study needs nothing but the categorisation. Calculus lecture → real Deep Work from the model.
- The music-video case is already covered by the CTX-11 downgrade you installed this morning.
- Flexible is the better design, but it depends on a signal chain that has not yet been confirmed working on your phone.

Switch to "It depends" once you've seen a content verdict appear on the Screen Context card at least once.

## One command that settles whether Flexible is even being saved

`debugPrint` is not stripped in release builds, and `saveAssignments` logs its counts. After re-running categorisation:

```
adb logcat -d | findstr /C:"[AppInventoryService]"
```

You want a line like:

```
[AppInventoryService] saved 23 assignments (4 whitelisted as Study, 1 private, 2 flexible)
```

If `flexible` is `0`, the tag never persisted and no amount of Screen Context will help. If it's `2` and YouTube is still Distracted, the problem is the content verdict, not the gray list — and the Screen Context card's status line will name which gate (`serviceOff`, `disabled`, `outOfScope`, `searching`, `live`, `stale`).

That one line splits the problem in half. It's the thing I should have asked you for two rounds ago instead of guessing.

## Verification

All 5 anchors matched once against files re-staged from disk; brace/paren/bracket balance clean on both; the deletion is guarded (it only fires if the terminator line is followed by the loop's closing `],`, so a partial match deletes nothing); screen went 22,933 → 21,660 bytes, which is the 47-line block; no line-ending changes. Not compiled — MIRI-Apply's analyze is the first real compile.

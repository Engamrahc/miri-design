# MIRI UI patch v2 — one-line fix (2026-09-21)

**v2 fixes the three errors from the 20:16 run.** One file, one change.

`lib/screens/tabs/home_dashboard_tab.dart:538` used `AlignmentRecord.timestamp`.
That getter does not exist. `timestamp` is a field on **`UsageStats`**, which is declared
in the same file (`alignment_record.dart:37`) — I read the field list of the wrong class
and did not check it against `class AlignmentRecord`. `AlignmentRecord`'s own clock is
**`recordedAt`**. Both the sort and the clock read now use it, and there is a comment in
the file saying why, so the next person to touch that method does not repeat it.

Nothing else changed. The other three files from v1 are already on disk and are correct —
`flutter analyze` found nothing in them.

Apply it with:

```
powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\MIRI_ui_ann_visible_v2_20260921.zip -SkipBuild
```

Then:

```
flutter build apk --release --split-per-abi
```

## On the two infos

Both are pre-existing and neither is from this patch:

- `live_model_card.dart:223 prefer_const_constructors` — that is the `Row(…)` inside
  `_reading()`, unchanged from the file that was already on disk; only its line number moved.
- `main.dart:88 deprecated_member_use` — `androidProvider`. Still the same advice as before:
  leave it until after the pilot. It is a rename, but it sits in App Check initialisation and
  that is the last thing worth disturbing the week you start installing on students' phones.

`--no-fatal-infos` means neither blocks the run.

## Phone checks

Unchanged — see `MIRI_ui_PATCH_NOTES.md`. **A-5** is the one this fix touches: after the app
has run through a scheduled block for 25+ minutes, the last muted line in the Why panel
should name a rule-based status and a clock time matching the newest `focusRecords` doc
for today. If the line never appears, check `todayRecordsProvider` has records at all before
suspecting the panel.

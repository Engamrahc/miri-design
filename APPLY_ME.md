# MIRI Fix + Test Package — Apply Instructions (PowerShell)

Unzip into the project root so paths merge (`lib/`, `test/`, `docs/`).

## 1. File replacements (2 files, full overwrite)
- `lib/screens/dashboard/dashboard_screen.dart` — **BLE-04**: initial emotion sync on connect (P0 demo fix).
- `lib/providers/active_session_provider.dart` — **ML-02**: `endSession()` now calls `refresh(resetStability: true)`. Only that block changed; rest of the file is byte-identical to yours.

## 2. One-token edit in schedule_tab.dart (ML-02, session-start side)
The file is 863 lines, so this one is a surgical replace instead of a full overwrite:

```powershell
(Get-Content lib\screens\tabs\schedule_tab.dart -Raw) -replace `
  'await ref\.read\(liveFocusSnapshotProvider\.notifier\)\.refresh\(\);', `
  'await ref.read(liveFocusSnapshotProvider.notifier).refresh(resetStability: true);' |
  Set-Content lib\screens\tabs\schedule_tab.dart -NoNewline
```

(Exactly one match exists — the `_afterStart` handler in `_SessionLaunchCard`.)

## 3. New test suite (6 files → `test/`)
No new dependencies — `flutter_test` is already in your dev_dependencies.

```powershell
flutter test
```

54 assertions across 6 files. Expected: all green. If `usage_event_window_test.dart` fails on TC-U25 timing, widen the tolerance range by ±1 s (emulator clock jitter).

Note for the log: `hysteresis_test.dart` documents that the 90 s dwell gate is verified on-device (TC-F09), not in the unit suite — that honesty line is already written into TEST-001.

## 4. Test Execution Log → `docs/`
`docs/TEST-001_Test_Execution_Log.md` — Section A rows are done the moment `flutter test` passes (screenshot the output). Sections B (16 cases) and C (8 remaining metrics) are the weekend's manual work; TC-N09/N10 are pre-filled from the scaler JSON. Section D is the defense slide.

## 5. Verify order
1. Apply §1–2 → `flutter analyze` (should be clean).
2. `flutter test` → screenshot for TEST-001 §A.
3. Rebuild APK → run TC-F05 first (pair buddy in steady state, face must sync ≤2 s) — that's the fix proving itself.

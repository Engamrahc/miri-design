# MIRI-TEST-001 — Test Execution Log
**Project:** MIRI — Privacy-First Ambient Productivity Companion · CpEDesign 2, University of the Cordilleras
**Version:** 1.0 · **App build:** 1.0.0+2 · **Firmware:** MIRI_Phase_C_Vibration_Fixed_1.ino
**Testers:** C.J. Rimando (SW/ML) · J.L. Rosana (HW) · S.C. Madriaga (Docs/QA)
**Test devices:** _[phone model, Android version, ColorOS version]_ · MIRI Buddy unit #_[n]_

> Rubric mapping: this log is the primary evidence artifact for **CLO 2** (Test Case Design & Methodology, Test Execution, Evaluation Against Specifications). Section A = automated unit suite; B = functional integration; C = non-functional; D = spec-vs-measured summary.

---

## A. Automated Unit Suite (`flutter test`)

Run and paste the terminal output (screenshot in appendix). One row per file.

| ID | File | Cases | What it proves | Result | Date | Tester |
|---|---|---|---|---|---|---|
| TC-U01–U10 | `test/miri_state_engine_test.dart` | 15 | Emotion matrix (4 classes × block context), never-nag rule, forecast cold-start + shrinkage blend | ☐ Pass ☐ Fail | | |
| TC-U11–U15 | `test/active_session_test.dart` | 9 | Session clock math + expiry parity with the classifier's `_SessionContext` | ☐ | | |
| TC-U16–U19 | `test/scaler_contract_test.dart` | 8 | Bundled model/scaler asset contract (7 features, 4 classes, label-map bijection, CV metadata) | ☐ | | |
| TC-U20–U26 | `test/usage_event_window_test.dart` | 7 | Feature-extraction correctness: fg/bg pairing, COR-03 edge-clamp switch exclusion, self-exclusion, graceful degradation | ☐ | | |
| TC-U27–U30 | `test/hysteresis_test.dart` | 4 | ML-01 publish-layer debounce: immediate first commit, sub-margin hold, Observing pass-through, resetStability | ☐ | | |
| TC-U31–U36 | `test/contracts_and_patterns_test.dart` | 11 | Frozen ESP32 emotion-index contract, model label-map indices, 4→3 state projection, Patterns math | ☐ | | |

**Known limitation (documented, not hidden):** the 90 s hysteresis *dwell* gate reads the wall clock and is verified on-device (TC-F09) rather than in the unit suite; clock injection into `LiveFocusNotifier` is listed as future refactor work.

---

## B. Functional Integration Tests (manual, on-device)

| ID | Test case | Steps | Expected | Actual | Result | Date |
|---|---|---|---|---|---|---|
| TC-F01 | Onboarding permission flow | Fresh install → welcome → usage access → grant in Settings → return | Screen auto-verifies on resume and advances; no crash | | ☐ | |
| TC-F02 | Permission denial path | Decline usage access, return to app | App remains stable; classifier reports Observing; re-prompt available | | ☐ | |
| TC-F03 | App Inventory (C4) | Categorize 3 apps, restart app | Overrides survive restart (hydrateRegistry) and affect window categories | | ☐ | |
| TC-F04 | BLE scan + pair | Power buddy → Buddy tab → scan → connect | Device found by NUS UUID/name; Connected state + battery % shown | | ☐ | |
| TC-F05 | Initial emotion sync (BLE-04) | With app in steady state, pair buddy | Physical face matches on-screen avatar within ~2 s of pairing, without waiting for an emotion change | | ☐ | |
| TC-F06 | Emotion dispatch end-to-end | Trigger each of the 6 Test Reactions | ESP32 face/LED/servo respond per emotion; log shows `[0x01, idx]` write ✓ | | ☐ | |
| TC-F07 | Session lifecycle | Start session (wizard) → ActiveSession card → Finish | Card appears with countdown; Finish writes FocusSessionSummary; card clears | | ☐ | |
| TC-F08 | Session expiry (unattended) | Start 1-min session, background app, wait 7 min | Session auto-ends via expiry timer; summary logged as completed | | ☐ | |
| TC-F09 | Hysteresis dwell + reset (ML-01/02) | Force boundary wobble; then end session | Class holds ≥90 s under wobble (logcat HOLD lines); ends-session verdict updates promptly (reset) | | ☐ | |
| TC-F10 | Distraction nudge | During a scheduled deepWork block, use TikTok/YouTube 4–5 min | Buddy → Concerned/Alert; "Intention Gap Detected" notification fires | | ☐ | |
| TC-F11 | Never-nag rule | Same distraction with NO scheduled block | Buddy stays Neutral; no notification | | ☐ | |
| TC-F12 | Unsolicited BLE drop (BLE-01) | Power off buddy mid-connection | App transitions to Disconnected with banner; no dead "Connected" state; writes suppressed cleanly | | ☐ | |
| TC-F13 | Offline resilience | Airplane mode → run session + audits → reconnect | Writes cached locally, "will retry on reconnect" logged, records appear in Firestore after reconnect | | ☐ | |
| TC-F14 | Midnight rollover (ST-01/02) | Set clock 23:58 → cross midnight in-app | Today's schedule/records streams re-anchor; no stale-day data | | ☐ | |
| TC-F15 | Background audit | Sign in, background app 45+ min | ≥2 focusRecords written by WorkManager isolate (check Firestore timestamps) | | ☐ | |
| TC-F16 | Sign-out teardown | Sign out during active loops | Audit task cancelled, engine stopped, no writes after sign-out | | ☐ | |

---

## C. Non-Functional Tests

| ID | Metric | Method | Target (spec) | Measured | Result | Date |
|---|---|---|---|---|---|---|
| TC-N01 | Inference latency | `MLService.lastInferenceMicros` over 30 live inferences; report mean / p95 | ≤ 50 ms | | ☐ | |
| TC-N02 | End-to-end reaction latency | Stopwatch: distraction onset → buddy face change, n = 5 | ≤ 4 min (45 s poll + 90 s dwell, by design) | | ☐ | |
| TC-N03 | BLE effective range | Walk-away test, open room, until linkDropped banner | ≥ 8 m | | ☐ | |
| TC-N04 | BLE command latency | Test Reaction tap → visible buddy response, n = 10 | ≤ 500 ms | | ☐ | |
| TC-N05 | Buddy battery runtime | Full charge → continuous connected idle w/ hourly emotion changes | ≥ 4 h (one study session) | | ☐ | |
| TC-N06 | Phone battery impact | %/hr with MIRI loops on vs off, same usage script, 2 h each | ≤ +3 %/hr overhead | | ☐ | |
| TC-N07 | Cold-start time | App icon tap → dashboard interactive, n = 5 | ≤ 3 s | | ☐ | |
| TC-N08 | Background write cadence | 4-hr backgrounded run; count focusRecords | ≥ 12 records (15-min floor ± Doze) | | ☐ | |
| TC-N09 | Model quality (training) | 5-fold stratified CV (from training pipeline, scaler JSON) | Acc ≥ 90 % | 93.35 % ± 2.78 | ☑ Pass | 2026-05-30 |
| TC-N10 | Per-class quality | CV macro precision/recall/F1 | Macro-F1 ≥ 0.90 | P 93.71 % · R 93.09 % · F1 93.08 % | ☑ Pass | 2026-05-30 |

> Fill Target cells from the Chapter 3 specifications table if they differ; if a target was never formally stated, state it here now and cite this log as the specification addendum — "Evaluation Against Specifications" requires the comparison to exist.

---

## D. Spec-vs-Measured Summary (defense slide source)

| Specification | Target | Measured | Verdict |
|---|---|---|---|
| Classifier accuracy (5-fold CV) | ≥ 90 % | 93.35 % ± 2.78 | ✅ |
| On-device inference latency | ≤ 50 ms | _TC-N01_ | |
| Distraction → intervention latency | ≤ 4 min | _TC-N02_ | |
| BLE range | ≥ 8 m | _TC-N03_ | |
| Buddy runtime | ≥ 4 h | _TC-N05_ | |
| Privacy: raw app identities off-device | 0 records w/ topApps | _Firestore console audit_ | |
| Never-nag outside cognitive blocks | 0 false nudges in TC-F11 | _TC-F11_ | |

**Sign-off:** __________________ (SW/ML) · __________________ (HW) · __________________ (QA) · Adviser: __________________

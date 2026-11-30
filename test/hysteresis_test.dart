// test/hysteresis_test.dart
//
// TC-U27..U30 — LiveFocusNotifier publish-layer hysteresis (ML-01).
//
// Drives the notifier with a scripted MLService and asserts the debounce
// contract: first verdict commits immediately; a challenger below the 0.12
// EMA margin holds; Observing snapshots pass through without disturbing the
// committed class; resetStability clears the memory.
//
// NOTE (honest limitation, cite in TEST-001): the 90 s dwell gate reads
// DateTime.now() internally, so "switch after dwell" is exercised in the
// instrumented on-device run (TC-F rows), not here. Injecting a clock into
// LiveFocusNotifier is the P2 refactor that would close this gap.

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/services/ml_service.dart';
import 'package:ecm/services/usage_service.dart';

import 'package:ecm/models/alignment_record.dart';

class _ScriptedMlService extends MLService {
  _ScriptedMlService() : super(usageService: UsageService());

  final List<FocusSnapshot> script = [];
  int _i = 0;

  @override
  Future<FocusSnapshot> getCurrentFocusState({
    DevicePosture posture = DevicePosture.unknown,
  }) async {
    if (script.isEmpty) return FocusSnapshot.empty();
    final snap = script[_i.clamp(0, script.length - 1)];
    _i++;
    return snap;
  }
}

FocusSnapshot _snap(MiriFocusClass cls, double p) => FocusSnapshot(
  state: cls.asFocusState,
  confidence: p,
  timestamp: DateTime.now(),
  usageStats: UsageStats(
    timestamp: DateTime.now(),
    totalScreenMinutes: 5,
    topApps: const [],
    category: UsageCategory.productive,
  ),
  focusClass: cls,
  classProbabilities: {
    for (final c in MiriFocusClass.values) c: c == cls ? p : (1 - p) / 3,
  },
);

/// StateNotifier's `state` getter is @protected; tests observe the
/// published stream through addListener instead (fires immediately with the
/// current value, then on every emission).
FocusSnapshot? _observe(LiveFocusNotifier n) {
  FocusSnapshot? last;
  final remove = n.addListener((s) => last = s);
  remove();
  return last;
}

void main() {
  test('TC-U27 — first verdict commits immediately', () async {
    final ml = _ScriptedMlService()
      ..script.add(_snap(MiriFocusClass.deepWork, 0.9));
    final n = LiveFocusNotifier(ml: ml);

    await n.refresh();
    expect(_observe(n)?.focusClass, MiriFocusClass.deepWork);
    n.dispose();
  });

  test('TC-U28 — a single boundary flip below the EMA margin HOLDS the '
      'committed class (the flip-flop fix)', () async {
    final ml = _ScriptedMlService()
      ..script.addAll([
        _snap(MiriFocusClass.deepWork, 0.60), // commit Deep Work
        _snap(MiriFocusClass.shallowWork, 0.55), // boundary wobble
      ]);
    final n = LiveFocusNotifier(ml: ml);

    await n.refresh();
    await n.refresh();
    // EMA(shallow) − EMA(deep) after one wobble ≈ 0.45·0.55 − 0.55·0.60 −
    // 0.45·(0.4/3)... < 0.12 margin → hold. Published class stays Deep Work
    // while the raw softmax remains visible in classProbabilities.
    expect(
      _observe(n)?.focusClass,
      MiriFocusClass.deepWork,
      reason: 'sub-margin challenger must not flip the published class',
    );
    expect(
      _observe(n)?.classProbabilities[MiriFocusClass.shallowWork],
      closeTo(0.55, 1e-9),
      reason: 'raw softmax must pass through unmodified',
    );
    n.dispose();
  });

  test(
    'TC-U29 — Observing passes through and does NOT disturb the EMA',
    () async {
      final ml = _ScriptedMlService()
        ..script.addAll([
          _snap(MiriFocusClass.deepWork, 0.9),
          FocusSnapshot.empty(), // guard-tripped window
          _snap(MiriFocusClass.deepWork, 0.9),
        ]);
      final n = LiveFocusNotifier(ml: ml);

      await n.refresh();
      await n.refresh();
      expect(
        _observe(n)?.focusClass,
        isNull,
        reason: 'Observing must be published honestly, not masked',
      );
      expect(_observe(n)?.state, FocusState.insufficient);

      await n.refresh();
      expect(
        _observe(n)?.focusClass,
        MiriFocusClass.deepWork,
        reason: 'no-signal windows are not evidence of a switch',
      );
      n.dispose();
    },
  );

  test('TC-U30 — resetStability clears the committed class and EMA', () async {
    final ml = _ScriptedMlService()
      ..script.addAll([
        _snap(MiriFocusClass.distracted, 0.95), // strong prior commitment
        _snap(MiriFocusClass.deepWork, 0.60), // post-context-change verdict
      ]);
    final n = LiveFocusNotifier(ml: ml);

    await n.refresh();
    expect(_observe(n)?.focusClass, MiriFocusClass.distracted);

    // Context change (session start/end) → reset. The very next verdict must
    // commit fresh instead of fighting a stale 0.95 EMA through the dwell.
    await n.refresh(resetStability: true);
    expect(
      _observe(n)?.focusClass,
      MiriFocusClass.deepWork,
      reason: 'ML-02: mode switches must not lag behind a stale EMA',
    );
    n.dispose();
  });
}

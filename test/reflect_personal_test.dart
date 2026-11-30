// test/reflect_personal_test.dart
//
// MIRI-UX-11 - Reflect names the student's own apps, and falls back on the
// chronotype Gold Hours (labelled as such) before it has time-of-day data.

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/services/focus_analytics.dart';
import 'package:ecm/services/focus_state_log.dart';
import 'package:ecm/services/ml_service.dart';

FocusStateEvent _e(DateTime t, MiriFocusClass c, String app) => FocusStateEvent(
  at: t,
  shown: c,
  model: c,
  confidence: 0.9,
  source: 'model',
  inBlock: true,
  category: c == MiriFocusClass.deepWork ? 'productive' : 'social',
  app: app,
);

void main() {
  final t0 = DateTime(2026, 11, 28, 14);

  List<FocusStateEvent> log() {
    final out = <FocusStateEvent>[];
    var t = t0;
    for (final drift in [
      'com.facebook.katana',
      'com.facebook.katana',
      'com.zhiliaoapp.musically',
    ]) {
      for (var m = 0; m < 10; m += 2) {
        out.add(
          _e(
            t.add(Duration(minutes: m)),
            MiriFocusClass.deepWork,
            'com.android.chrome',
          ),
        );
      }
      t = t.add(const Duration(minutes: 10));
      out.add(_e(t, MiriFocusClass.atRisk, drift));
      t = t.add(const Duration(minutes: 3));
    }
    return out;
  }

  test('diagnostic and prescription name the app drifts start in', () {
    final a = FocusAnalytics.compute(
      log(),
      now: t0.add(const Duration(hours: 1)),
    );
    expect(a.diagnostic.topDriftApp, 'Facebook');
    expect(a.diagnostic.topDriftAppCount, 2);
    expect(a.prescriptive.any((p) => p.action.contains('Facebook')), isTrue);
    expect(a.descriptive.topDeepApp, 'Chrome');
  });

  test('live labels win over the built-in names', () {
    final a = FocusAnalytics.compute(
      log(),
      now: t0.add(const Duration(hours: 1)),
      appLabel: (p) => p == 'com.facebook.katana' ? 'FB' : defaultAppLabel(p),
    );
    expect(a.diagnostic.topDriftApp, 'FB');
  });

  test('MIRI itself and launchers are never "the app you drifted to"', () {
    expect(isCountableApp('ph.edu.uc.miri'), isFalse);
    expect(isCountableApp('com.oppo.launcher'), isFalse);
    expect(isCountableApp(''), isFalse);
    expect(isCountableApp('com.facebook.katana'), isTrue);
  });

  test('cold start: Gold Hours prescription, labelled as setup answers', () {
    final a = FocusAnalytics.compute(
      log(),
      now: t0.add(const Duration(hours: 1)),
      goldHour: (18, 21),
    );
    final gold = a.prescriptive.where((p) => p.action.contains('Gold Hours'));
    expect(gold, isNotEmpty);
    expect(gold.first.action, contains('6 PM to 9 PM'));
    expect(gold.first.because, contains('setup answers'));
  });

  test('glance counts only the current block, not a deleted earlier one', () {
    final day = DateTime(2026, 11, 30);
    final ev = [
      // earlier block 6:00-6:30, all drifting
      _e(
        day.add(const Duration(hours: 6)),
        MiriFocusClass.distracted,
        'com.facebook.katana',
      ),
      _e(
        day.add(const Duration(hours: 6, minutes: 10)),
        MiriFocusClass.distracted,
        'com.facebook.katana',
      ),
      // current block from 7:00, deep work
      _e(
        day.add(const Duration(hours: 7)),
        MiriFocusClass.deepWork,
        'com.android.chrome',
      ),
      _e(
        day.add(const Duration(hours: 7, minutes: 6)),
        MiriFocusClass.deepWork,
        'com.android.chrome',
      ),
    ];
    final m = minutesByStateBetween(
      ev,
      day.add(const Duration(hours: 7)),
      day.add(const Duration(hours: 7, minutes: 10)),
    );
    expect(m[MiriFocusClass.distracted] ?? 0, 0);
    expect(m[MiriFocusClass.deepWork], closeTo(10, 0.01));
  });
}

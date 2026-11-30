// test/pilot_timer_test.dart
//
// PILOT-TMR - timer modes and the Pomodoro clock (pilot feedback, Sept 2026).

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/core/session_timer.dart';
import 'package:ecm/core/widgets/miri_expressive_face.dart';
import 'package:ecm/services/miri_state_engine.dart';

void main() {
  group('PILOT-TMR-01 - timer mode prefs round-trip', () {
    test('every mode survives prefValue -> fromPref', () {
      for (final m in SessionTimerMode.values) {
        expect(SessionTimerMode.fromPref(m.prefValue), m);
      }
    });
    test('absent or unknown value means countdown (pre-patch sessions)', () {
      expect(SessionTimerMode.fromPref(null), SessionTimerMode.countdown);
      expect(SessionTimerMode.fromPref('x'), SessionTimerMode.countdown);
    });
    test('minimum session is 2 minutes', () {
      expect(kMinSessionMinutes, 2);
    });
  });

  group('PILOT-TMR-02 - Pomodoro phases', () {
    const plan = PomodoroPlan.standard;

    test('total planned length is 4 x 25 + 3 x 5 = 115 min', () {
      expect(plan.totalMinutes, 115);
    });

    test('phase boundaries', () {
      final start = plan.phaseAt(Duration.zero);
      expect(start.round, 1);
      expect(start.isBreak, isFalse);
      expect(start.remaining, const Duration(minutes: 25));

      final firstBreak = plan.phaseAt(const Duration(minutes: 25));
      expect(firstBreak.isBreak, isTrue);
      expect(firstBreak.round, 1);

      final round2 = plan.phaseAt(const Duration(minutes: 30));
      expect(round2.isBreak, isFalse);
      expect(round2.round, 2);

      final lastFocus = plan.phaseAt(const Duration(minutes: 114));
      expect(lastFocus.isBreak, isFalse);
      expect(lastFocus.round, 4);
    });

    test('equality ignores the countdown (providers only fire on change)', () {
      expect(
        plan.phaseAt(const Duration(minutes: 1)),
        plan.phaseAt(const Duration(minutes: 20)),
      );
      expect(
        plan.phaseAt(const Duration(minutes: 1)) ==
            plan.phaseAt(const Duration(minutes: 26)),
        isFalse,
      );
    });
  });

  group('PILOT-FACE-10 - expression intensity stays inside the classes', () {
    test('crying only after sustained alert (Distracted in a block)', () {
      expect(
        faceIntensityFor(BuddyEmotion.alert, const Duration(minutes: 9)),
        FaceIntensity.normal,
      );
      expect(
        faceIntensityFor(BuddyEmotion.alert, kCryAfter),
        FaceIntensity.strong,
      );
    });
    test('neutral never escalates', () {
      expect(
        faceIntensityFor(BuddyEmotion.neutral, const Duration(hours: 2)),
        FaceIntensity.normal,
      );
    });
  });
}

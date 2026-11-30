// test/active_session_test.dart
//
// TC-U11..U15 — ActiveSession clock math.
//
// The EXPIRY PARITY contract: ActiveSession.expiry must mirror
// MLService._SessionContext.load() exactly (planned + 5 min grace, or 60 min
// when no duration was stored), or the card the student sees and the
// whitelist the classifier uses disagree about whether a session is live.
// These tests freeze that contract.

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/providers/active_session_provider.dart';

void main() {
  final start = DateTime(2026, 7, 1, 9, 0, 0);

  ActiveSession session(int minutes) => ActiveSession(
    activityId: 'studying',
    taskLabel: 'CpED2 revisions',
    startTime: start,
    plannedDurationMinutes: minutes,
  );

  group('TC-U11 — expiry parity with MLService._SessionContext', () {
    test('planned 25 min → expiry at start + 30 min (planned + 5 grace)', () {
      expect(session(25).expiry, start.add(const Duration(minutes: 30)));
    });

    test('planned 0 min (no duration stored) → 60-min fallback expiry', () {
      expect(session(0).expiry, start.add(const Duration(minutes: 60)));
    });
  });

  group('TC-U12 — remaining / overtime', () {
    test('remaining counts down on the planned clock', () {
      final s = session(25);
      expect(
        s.remaining(start.add(const Duration(minutes: 10))),
        const Duration(minutes: 15),
      );
    });

    test('remaining clamps to zero in overtime (never negative)', () {
      final s = session(25);
      expect(
        s.remaining(start.add(const Duration(minutes: 40))),
        Duration.zero,
      );
    });

    test('isOvertime flips exactly at plannedEnd (inclusive)', () {
      final s = session(25);
      expect(s.isOvertime(start.add(const Duration(minutes: 24))), isFalse);
      expect(s.isOvertime(start.add(const Duration(minutes: 25))), isTrue);
    });
  });

  group('TC-U13 — progress', () {
    test('progress is elapsed/planned, clamped to [0,1]', () {
      final s = session(50);
      expect(s.progress(start), 0.0);
      expect(s.progress(start.add(const Duration(minutes: 25))), closeTo(0.5, 1e-9));
      expect(s.progress(start.add(const Duration(minutes: 90))), 1.0);
    });

    test('zero planned duration reports 0 progress (no division blow-up)', () {
      expect(session(0).progress(start.add(const Duration(minutes: 30))), 0.0);
    });
  });

  group('TC-U14 — elapsed', () {
    test('elapsed is a plain wall-clock difference', () {
      expect(
        session(25).elapsed(start.add(const Duration(minutes: 7, seconds: 30))),
        const Duration(minutes: 7, seconds: 30),
      );
    });
  });

  group('TC-U15 — activity label fallback map', () {
    test('all wizard activity ids have display labels', () {
      for (final id in ['studying', 'coding', 'writing', 'creative', 'reading']) {
        expect(kActivityLabels[id], isNotNull, reason: 'missing label for $id');
      }
    });
  });
}

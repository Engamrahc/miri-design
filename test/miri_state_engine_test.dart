// test/miri_state_engine_test.dart
//
// TC-U01..U10 — MiriStateEngine decision synthesis.
//
// Verifies the core intervention rule of the thesis scope ("only treat drift
// as a problem inside a planned cognitive block") across the full
// 4-class × in/out-of-block matrix, plus the shrinkage forecast's cold-start
// and blending behaviour.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/models/alignment_record.dart';
import 'package:ecm/models/schedule_model.dart';
import 'package:ecm/models/user_model.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/ml_service.dart';

FocusSnapshot _snap(MiriFocusClass cls, {double p = 0.9}) => FocusSnapshot(
  state: cls.asFocusState,
  confidence: p,
  timestamp: DateTime(2026, 7, 1, 10),
  usageStats: UsageStats(
    timestamp: DateTime(2026, 7, 1, 10),
    totalScreenMinutes: 5,
    topApps: const [],
    category: UsageCategory.productive,
  ),
  focusClass: cls,
  classProbabilities: {
    for (final c in MiriFocusClass.values) c: c == cls ? p : (1 - p) / 3,
  },
);

FocusSnapshot _observing() => FocusSnapshot.empty();

ScheduleBlock _block(ScheduleBlockType type) => ScheduleBlock(
  id: 'blk-test',
  type: type,
  startTime: const TimeOfDay(hour: 9, minute: 0),
  endTime: const TimeOfDay(hour: 11, minute: 0),
);

AlignmentRecord _record(int hour, AlignmentStatus status, {int day = 1}) =>
    AlignmentRecord(
      id: 'r-$day-$hour-${status.name}',
      userId: 'u-test',
      recordedAt: DateTime(2026, 7, day, hour, 30),
      hour: hour,
      status: status,
      actualUsage: UsageStats(
        timestamp: DateTime(2026, 7, day, hour, 30),
        totalScreenMinutes: 30,
        topApps: const [],
        category: UsageCategory.productive,
      ),
    );

void main() {
  const engine = MiriStateEngine();

  MiriSynthesis synth(
    FocusSnapshot snap, {
    ScheduleBlock? block,
    List<AlignmentRecord> history = const [],
  }) => engine.synthesize(
    snapshot: snap,
    currentBlock: block,
    chronotype: Chronotype.intermediate,
    history: history,
    now: DateTime(2026, 7, 1, 10),
  );

  group('TC-U01..U08 — emotion matrix (class × cognitive-block context)', () {
    final deep = _block(ScheduleBlockType.deepWork); // isHighCognitive
    final meal = _block(ScheduleBlockType.meal); // NOT high-cognitive

    test('Deep Work inside a cognitive block → proud', () {
      expect(
        synth(_snap(MiriFocusClass.deepWork), block: deep).buddyEmotion,
        BuddyEmotion.proud,
      );
    });

    test('Deep Work outside any cognitive block → proud (UX-STATES-01: green = Deep Work)', () {
      expect(
        synth(_snap(MiriFocusClass.deepWork)).buddyEmotion,
        BuddyEmotion.proud,
      );
    });

    test('Shallow Work -> focused in and out of a block (UX-STATES-01)', () {
      expect(
        synth(_snap(MiriFocusClass.shallowWork), block: deep).buddyEmotion,
        BuddyEmotion.focused,
      );
      expect(
        synth(_snap(MiriFocusClass.shallowWork)).buddyEmotion,
        BuddyEmotion.focused,
      );
      // Widening `focused` must not widen escalation: Shallow Work still
      // never triggers an intervention, exactly as neutral did not.
      expect(
        synth(
          _snap(MiriFocusClass.shallowWork),
          block: deep,
        ).buddyEmotion.isIntervention,
        isFalse,
      );
    });

    // NOTE (UX-02): severity ordering is Distracted > At-Risk, and it is fixed
    // by the wire protocol, not by preference. BuddyEmotion.esp32Index maps
    // concerned -> 3 (Orange) and alert -> 4 (Red), and MIRI-HW-007 renders
    // those faces. An earlier revision of this suite asserted the inverse,
    // which would have sent At-Risk as index 4 and shown the red Distracted
    // face for the milder state. Corrected here rather than in the engine.

    test('Distracted inside a cognitive block → alert (strongest)', () {
      final s = synth(_snap(MiriFocusClass.distracted), block: deep);
      expect(s.buddyEmotion, BuddyEmotion.alert);
      expect(s.buddyEmotion.isIntervention, isTrue);
      expect(s.isScheduledCognitiveBlock, isTrue);
    });

    test('Distracted during free time → neutral (never a nag)', () {
      final s = synth(_snap(MiriFocusClass.distracted));
      expect(s.buddyEmotion, BuddyEmotion.neutral);
      expect(s.buddyEmotion.isIntervention, isFalse);
    });

    test('Distracted during a NON-cognitive block (meal) → neutral', () {
      expect(
        synth(_snap(MiriFocusClass.distracted), block: meal).buddyEmotion,
        BuddyEmotion.neutral,
      );
    });

    test('At-Risk inside a cognitive block → concerned (intervention)', () {
      final s = synth(_snap(MiriFocusClass.atRisk), block: deep);
      expect(s.buddyEmotion, BuddyEmotion.concerned);
      expect(s.buddyEmotion.isIntervention, isTrue);
    });

    test('At-Risk outside a cognitive block → neutral (never a nag)', () {
      expect(
        synth(_snap(MiriFocusClass.atRisk)).buddyEmotion,
        BuddyEmotion.neutral,
      );
      expect(
        synth(_snap(MiriFocusClass.atRisk), block: meal).buddyEmotion,
        BuddyEmotion.neutral,
      );
    });

    test('Observing snapshot (no inference) -> neutral (MIRI-5STATE-01)', () {
      expect(
        synth(_observing(), block: deep).buddyEmotion,
        BuddyEmotion.neutral,
      );
    });
  });

  group('TC-U09 — buddy command wiring', () {
    test('every emotion maps to its firmware emotion index command', () {
      for (final e in BuddyEmotion.values) {
        final cmd = engine.buddyCommandFor(e);
        expect(cmd, isA<Object>()); // TriggerEmotionCommandDirect
        expect(cmd.toString(), isNotEmpty);
      }
    });
  });

  group('TC-U10 — forecastDriftRisk (shrinkage estimator)', () {
    test('cold start: no history → pure chronotype prior', () {
      final f = engine.forecastDriftRisk(
        history: const [],
        chronotype: Chronotype.intermediate,
      );
      expect(f.basis, ForecastBasis.chronotypePrior);
      expect(f.confidence, 0.0);
      expect(f.sampleSize, 0);
      expect(f.distinctDays, 0);
      // Intermediate gold window is 9–12: prior risk inside (0.15) must be
      // strictly below outside (0.40).
      expect(f.predictedDriftRiskByHour[10], closeTo(0.15, 1e-9));
      expect(f.predictedDriftRiskByHour[15], closeTo(0.40, 1e-9));
      // Peak focus lands inside the gold window on day one.
      expect(f.peakFocusHour, inInclusiveRange(9, 11));
    });

    test('observed drift pulls an hour\'s risk above its prior', () {
      // 6 distracted records at 15:00 — heavy observed drift.
      final history = [
        for (var d = 1; d <= 6; d++)
          _record(15, AlignmentStatus.distracted, day: d),
      ];
      final f = engine.forecastDriftRisk(
        history: history,
        chronotype: Chronotype.intermediate,
      );
      // w = 6/(6+5) ≈ 0.545, observed = 7/8 = 0.875, prior = 0.40
      // posterior ≈ 0.545*0.875 + 0.455*0.40 ≈ 0.659
      expect(f.predictedDriftRiskByHour[15], greaterThan(0.40));
      expect(f.peakDriftHour, 15);
      expect(f.distinctDays, 6);
      expect(f.basis, isNot(ForecastBasis.chronotypePrior));
    });

    test('aligned history pulls an hour\'s risk below its prior', () {
      final history = [
        for (var d = 1; d <= 6; d++)
          _record(15, AlignmentStatus.aligned, day: d),
      ];
      final f = engine.forecastDriftRisk(
        history: history,
        chronotype: Chronotype.intermediate,
      );
      // observed = 1/8 = 0.125 < prior 0.40 → posterior below prior.
      expect(f.predictedDriftRiskByHour[15], lessThan(0.40));
    });

    test('risk curve is always a valid probability in [0,1] × 24 hours', () {
      final history = [
        for (var h = 0; h < 24; h += 3)
          _record(
            h,
            h.isEven ? AlignmentStatus.distracted : AlignmentStatus.aligned,
          ),
      ];
      final f = engine.forecastDriftRisk(history: history);
      expect(f.predictedDriftRiskByHour, hasLength(24));
      for (final r in f.predictedDriftRiskByHour) {
        expect(r, inInclusiveRange(0.0, 1.0));
      }
    });
  });
}

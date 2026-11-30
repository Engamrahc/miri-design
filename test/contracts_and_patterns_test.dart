// test/contracts_and_patterns_test.dart
//
// TC-U31..U36 — cross-boundary contract freezes + Patterns math.
//
// The emotion→index table is the ONLY agreement between the Flutter app and
// the frozen ESP32 firmware (MIRI_Phase_C_Vibration_Fixed_1.ino). Nobody can
// renumber it — on either side — without this file going red.

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/models/alignment_record.dart';
import 'package:ecm/providers/patterns_providers.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/ml_service.dart';

void main() {
  group('TC-U31 — ESP32 emotion index contract (C5, frozen firmware)', () {
    test('emotion → wire index matches the firmware enum order exactly', () {
      expect(BuddyEmotion.proud.esp32Index, 0);
      expect(BuddyEmotion.focused.esp32Index, 1);
      expect(BuddyEmotion.neutral.esp32Index, 2);
      expect(BuddyEmotion.concerned.esp32Index, 3);
      expect(BuddyEmotion.alert.esp32Index, 4);
      // MIRI-5STATE-01: byte 5 (old IDLE) is retired.
      expect(BuddyEmotion.values.length, 5);
    });

    test('indices are a bijection onto 0..4 (no duplicates, no gaps)', () {
      expect(
        BuddyEmotion.values.map((e) => e.esp32Index).toSet(),
        {0, 1, 2, 3, 4},
      );
    });

    test('only concerned/alert are interventions (never nag otherwise)', () {
      final interveners =
          BuddyEmotion.values.where((e) => e.isIntervention).toSet();
      expect(interveners, {BuddyEmotion.concerned, BuddyEmotion.alert});
    });
  });

  group('TC-U32 — model output index contract (scaler label_map)', () {
    test('MiriFocusClass output indices mirror the trained label_map', () {
      expect(MiriFocusClass.atRisk.outputIndex, 0);
      expect(MiriFocusClass.deepWork.outputIndex, 1);
      expect(MiriFocusClass.distracted.outputIndex, 2);
      expect(MiriFocusClass.shallowWork.outputIndex, 3);
    });

    test('fromIndex round-trips every class and falls back safely', () {
      for (final c in MiriFocusClass.values) {
        expect(MiriFocusClass.fromIndex(c.outputIndex), c);
      }
      expect(MiriFocusClass.fromIndex(99), MiriFocusClass.shallowWork);
    });
  });

  group('TC-U33 — 4-class → legacy 3-state projection', () {
    test('projection used by all nudge logic is stable', () {
      expect(MiriFocusClass.deepWork.asFocusState, FocusState.attentive);
      expect(MiriFocusClass.shallowWork.asFocusState, FocusState.drifting);
      expect(MiriFocusClass.distracted.asFocusState, FocusState.offTrack);
      expect(MiriFocusClass.atRisk.asFocusState, FocusState.offTrack);
    });

    test('the honest no-verdict label is "Observing"', () {
      expect(FocusState.insufficient.label, 'Observing');
    });
  });

  group('TC-U34 — AlignmentStatus semantics', () {
    test('exactly aligned + partiallyAligned count as positive', () {
      final positives =
          AlignmentStatus.values.where((s) => s.isPositive).toSet();
      expect(positives, {
        AlignmentStatus.aligned,
        AlignmentStatus.partiallyAligned,
      });
    });
  });

  group('TC-U35 — HourPattern ratios', () {
    test('ratios divide by scored count and guard the empty hour', () {
      const empty = HourPattern(
        hour: 3,
        scoredCount: 0,
        positiveCount: 0,
        distractedCount: 0,
      );
      expect(empty.hasData, isFalse);
      expect(empty.positiveRatio, 0);
      expect(empty.distractedRatio, 0);

      const h = HourPattern(
        hour: 15,
        scoredCount: 4,
        positiveCount: 3,
        distractedCount: 1,
      );
      expect(h.positiveRatio, closeTo(0.75, 1e-9));
      expect(h.distractedRatio, closeTo(0.25, 1e-9));
    });
  });

  group('TC-U36 — PatternsSummary strongest/weakest & gold hour', () {
    PatternsSummary summary({(int, int)? gold}) {
      final hours = List<HourPattern>.generate(
        24,
        (h) => HourPattern(
          hour: h,
          scoredCount: h == 9 || h == 15 ? 4 : 0,
          positiveCount: h == 9 ? 4 : 0, // 9 AM: 100% positive
          distractedCount: h == 15 ? 3 : 0, // 3 PM: 75% distracted
        ),
      );
      return PatternsSummary(hours: hours, goldHour: gold, totalScored: 8);
    }

    test('strongestHour / weakestHour pick the right hours', () {
      final s = summary();
      expect(s.strongestHour?.hour, 9);
      expect(s.weakestHour?.hour, 15);
    });

    test('minScoredForPattern gate (8) controls hasEnoughData', () {
      expect(summary().hasEnoughData, isTrue); // exactly at threshold
      final under = PatternsSummary(
        hours: summary().hours,
        goldHour: null,
        totalScored: 7,
      );
      expect(under.hasEnoughData, isFalse);
    });

    test('isGoldHour: inclusive start, exclusive end, null-safe', () {
      final s = summary(gold: (9, 12));
      expect(s.isGoldHour(9), isTrue);
      expect(s.isGoldHour(11), isTrue);
      expect(s.isGoldHour(12), isFalse);
      expect(summary().isGoldHour(9), isFalse); // no calibration yet
    });
  });
}

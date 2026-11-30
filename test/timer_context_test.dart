// test/timer_context_test.dart
//
// MIRI-DEFENSE-T1 / T2 (on-device demo run, Nov 30).
//
// T1 - a focus timer is a study context. Before, a timer outside any block
//      was free time: drift showed the grey neutral face, never At-Risk or
//      Distracted, and titles were never judged.
// T2 - a content verdict only speaks for the app it was read in. A YouTube
//      lecture's "academic" verdict must not lift a Distracted reading while
//      the student is in Facebook.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/models/alignment_record.dart';
import 'package:ecm/models/schedule_model.dart';
import 'package:ecm/providers/active_session_provider.dart';
import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/services/content_models.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/ml_service.dart';

const _engine = MiriStateEngine();

FocusSnapshot _snap(MiriFocusClass cls) => FocusSnapshot(
  state: cls.asFocusState,
  confidence: 0.95,
  timestamp: DateTime(2026, 11, 30, 8),
  usageStats: UsageStats(
    timestamp: DateTime(2026, 11, 30, 8),
    totalScreenMinutes: 5,
    topApps: const [],
    category: UsageCategory.productive,
  ),
  focusClass: cls,
  classProbabilities: {
    for (final c in MiriFocusClass.values) c: c == cls ? 0.95 : 0.05 / 3,
  },
);

ActiveSession _timer({String task = 'Calculus'}) => ActiveSession(
  activityId: 'abc',
  taskLabel: task,
  startTime: DateTime(2026, 11, 30, 8),
  plannedDurationMinutes: 30,
);

const _ytAcademic = ContentVerdict(
  related: true,
  category: 'academic',
  confidence: 0.85,
  reason: 'lexicon',
  source: VerdictSource.localLexicon,
  latencyMs: 1,
  titleHash: 42,
  packageName: 'com.google.android.youtube',
);

AmbientSignal _fg(String pkg) => AmbientSignal(
  foregroundPackage: pkg,
  idleMs: 0,
  isWhitelistedApp: false,
  capturedAt: DateTime(2026, 11, 30, 8),
);

int _byte(MiriSynthesis s) =>
    (s.buddyCommand as TriggerEmotionCommandDirect).esp32EmotionIndex;

void main() {
  group('T1 focus timer as a study block', () {
    test('timer becomes a high-cognitive block named after its task', () {
      final b = miriTimerAsBlock(_timer());
      expect(b.type.isHighCognitive, isTrue);
      expect(b.displayLabel, 'Calculus');
      expect(b.startTime, const TimeOfDay(hour: 8, minute: 0));
      expect(b.endTime, const TimeOfDay(hour: 8, minute: 30));
    });

    test('a timer with no task name still gives a usable goal', () {
      final b = miriTimerAsBlock(_timer(task: '  '));
      expect(b.displayLabel.isNotEmpty, isTrue);
    });

    test('Distracted during a timer is red ALERT, not the grey free-time face',
        () {
      final s = _engine.synthesize(
        snapshot: _snap(MiriFocusClass.distracted),
        currentBlock: miriTimerAsBlock(_timer()),
        history: const [],
      );
      expect(s.isScheduledCognitiveBlock, isTrue);
      expect(s.buddyEmotion, BuddyEmotion.alert);
      expect(_byte(s), 4);
    });

    test('without a timer or block, drift still stays neutral (no-nag rule)',
        () {
      final s = _engine.synthesize(
        snapshot: _snap(MiriFocusClass.distracted),
        history: const [],
      );
      expect(s.buddyEmotion, BuddyEmotion.neutral);
    });
  });

  group('T2 verdict belongs to its own app', () {
    test('YouTube verdict does not lift Distracted while Facebook is open', () {
      final s = _engine.synthesize(
        snapshot: _snap(MiriFocusClass.distracted),
        currentBlock: miriTimerAsBlock(_timer()),
        history: const [],
        ambient: _fg('com.facebook.katana'),
        contentVerdict: _ytAcademic,
      );
      expect(s.focusClass, MiriFocusClass.distracted);
      expect(s.heuristicOverride, HeuristicOverride.none);
    });

    test('the same verdict still lifts while YouTube itself is open', () {
      final s = _engine.synthesize(
        snapshot: _snap(MiriFocusClass.distracted),
        currentBlock: miriTimerAsBlock(_timer()),
        history: const [],
        ambient: _fg('com.google.android.youtube'),
        contentVerdict: _ytAcademic,
      );
      expect(s.focusClass, MiriFocusClass.shallowWork);
      expect(s.heuristicOverride, HeuristicOverride.contentAware);
    });
  });
}

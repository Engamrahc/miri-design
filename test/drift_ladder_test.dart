// test/drift_ladder_test.dart
//
// MIRI-LADDER-01 - live Intention-Action Gap timing:
//   model Distracted in a study block -> At-Risk (byte 3) for the first 60 s
//   still Distracted at 60 s          -> Distracted (byte 4)
//   back to Deep Work / Shallow Work  -> climb one rung per 20 s
//                                        (MIRI-DEFENSE-A2, see
//                                        recovery_ladder_test.dart)
//   outside a study block             -> ladder never touches the verdict
//   model At-Risk sustained           -> stays At-Risk (ladder never hardens)

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/ml_service.dart';

const _engine = MiriStateEngine();

final _forecast = FocusForecast(
  predictedDriftRiskByHour: List<double>.filled(24, 0.0),
  peakDriftHour: null,
  peakFocusHour: null,
  basis: ForecastBasis.chronotypePrior,
  confidence: 0,
  sampleSize: 0,
  distinctDays: 0,
);

BuddyEmotion _emotion(MiriFocusClass c, bool inBlock) => !inBlock
    ? (c == MiriFocusClass.deepWork
          ? BuddyEmotion.focused
          : BuddyEmotion.neutral)
    : switch (c) {
        MiriFocusClass.deepWork => BuddyEmotion.proud,
        MiriFocusClass.shallowWork => BuddyEmotion.focused,
        MiriFocusClass.atRisk => BuddyEmotion.concerned,
        MiriFocusClass.distracted => BuddyEmotion.alert,
      };

MiriSynthesis _s(MiriFocusClass c, {bool inBlock = true}) {
  final e = _emotion(c, inBlock);
  return MiriSynthesis(
    focusClass: c,
    focusState: c.asFocusState,
    confidence: 0.99,
    buddyEmotion: e,
    buddyCommand: _engine.buddyCommandFor(e),
    headline: 'engine headline',
    isScheduledCognitiveBlock: inBlock,
    forecast: _forecast,
    generatedAt: DateTime.now(),
    modelFocusClass: c,
  );
}

int _byte(MiriSynthesis? s) =>
    (s!.buddyCommand as TriggerEmotionCommandDirect).esp32EmotionIndex;

void main() {
  late DateTime now;
  late DriftLadderNotifier ladder;

  setUp(() {
    now = DateTime(2026, 11, 6, 9);
    ladder = DriftLadderNotifier(_engine, clock: () => now);
  });
  tearDown(() => ladder.dispose());

  test('Deep Work -> Distracted: At-Risk first, Distracted after 60 s', () {
    ladder.offer(_s(MiriFocusClass.deepWork));
    expect(_byte(ladder.state), 0);

    ladder.offer(_s(MiriFocusClass.distracted));
    expect(_byte(ladder.state), 3);
    expect(ladder.state!.headline, kHeadlineAtRisk);
    expect(ladder.state!.heuristicOverride, HeuristicOverride.driftGrace);
    expect(ladder.state!.modelFocusClass, MiriFocusClass.distracted);

    now = now.add(const Duration(seconds: 59));
    ladder.reevaluate();
    expect(_byte(ladder.state), 3);

    now = now.add(const Duration(seconds: 1));
    ladder.reevaluate();
    expect(_byte(ladder.state), 4);
    expect(ladder.state!.headline, kHeadlineDistracted);

    // MIRI-DEFENSE-A2: recovery is EARNED, one rung per kRecoveryStep.
    ladder.offer(_s(MiriFocusClass.deepWork));
    expect(_byte(ladder.state), 4); // Distracted held: rung just entered
    expect(ladder.state!.heuristicOverride, HeuristicOverride.recoveryRamp);
    expect(ladder.state!.modelFocusClass, MiriFocusClass.deepWork);
  });

  test('Shallow Work -> Distracted gets the same ladder', () {
    ladder.offer(_s(MiriFocusClass.shallowWork));
    expect(_byte(ladder.state), 1);
    ladder.offer(_s(MiriFocusClass.distracted));
    expect(_byte(ladder.state), 3);
    now = now.add(const Duration(seconds: 60));
    ladder.reevaluate();
    expect(_byte(ladder.state), 4);
  });

  test('At-Risk then Distracted: the minute counts from the first drift', () {
    ladder.offer(_s(MiriFocusClass.atRisk));
    expect(_byte(ladder.state), 3);
    now = now.add(const Duration(seconds: 40));
    ladder.offer(_s(MiriFocusClass.distracted));
    expect(_byte(ladder.state), 3);
    now = now.add(const Duration(seconds: 20));
    ladder.reevaluate();
    expect(_byte(ladder.state), 4);
  });

  test('model At-Risk sustained stays At-Risk (ladder never hardens)', () {
    ladder.offer(_s(MiriFocusClass.atRisk));
    now = now.add(const Duration(minutes: 5));
    ladder.reevaluate();
    expect(_byte(ladder.state), 3);
  });

  test('outside a study block the verdict passes through untouched', () {
    final s = _s(MiriFocusClass.distracted, inBlock: false);
    ladder.offer(s);
    expect(identical(ladder.state, s), isTrue);
    expect(_byte(ladder.state), 2);
  });

  test('a drift that recovers restarts the minute next time', () {
    ladder.offer(_s(MiriFocusClass.distracted));
    now = now.add(const Duration(seconds: 50));
    ladder.offer(_s(MiriFocusClass.deepWork));
    now = now.add(const Duration(seconds: 5));
    ladder.offer(_s(MiriFocusClass.distracted));
    now = now.add(const Duration(seconds: 30));
    ladder.reevaluate();
    expect(_byte(ladder.state), 3);
  });
}


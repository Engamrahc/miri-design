// test/recovery_ladder_test.dart
//
// MIRI-DEFENSE-A2 - the 4-tier hierarchy is enforced in both directions:
//   DOWN fast:  Deep/Shallow -> At-Risk at once -> Distracted after 60 s
//   UP earned:  Distracted -> At-Risk -> Shallow Work -> Deep Work,
//               one rung per kRecoveryStep (20 s production, 4 s at 5x)
//
// Bytes (ESP32 contract): Deep 0, Shallow 1, Neutral 2, At-Risk 3, Distracted 4.

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/miri_time_scale.dart';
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

BuddyEmotion _emotion(MiriFocusClass c) => switch (c) {
  MiriFocusClass.deepWork => BuddyEmotion.proud,
  MiriFocusClass.shallowWork => BuddyEmotion.focused,
  MiriFocusClass.atRisk => BuddyEmotion.concerned,
  MiriFocusClass.distracted => BuddyEmotion.alert,
};

MiriSynthesis _s(MiriFocusClass? c, {bool inBlock = true}) {
  final e = c == null ? BuddyEmotion.neutral : _emotion(c);
  return MiriSynthesis(
    focusClass: c,
    focusState: c?.asFocusState ?? FocusState.insufficient,
    confidence: 0.9,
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
    MiriTimeScale.debugSetFactor(1.0);
    now = DateTime(2026, 12, 1, 11);
    ladder = DriftLadderNotifier(_engine, clock: () => now);
  });
  tearDown(() {
    ladder.dispose();
    MiriTimeScale.debugSetFactor(1.0);
  });

  void advance(int seconds) {
    now = now.add(Duration(seconds: seconds));
    ladder.reevaluate();
  }

  /// Drive the ladder to a sustained Distracted.
  void toDistracted() {
    ladder.offer(_s(MiriFocusClass.deepWork));
    ladder.offer(_s(MiriFocusClass.distracted));
    advance(60);
    expect(_byte(ladder.state), 4);
  }

  test('Distracted -> Deep Work climbs every rung, 20 s each', () {
    toDistracted();
    ladder.offer(_s(MiriFocusClass.deepWork)); // model is back to Deep Work
    expect(_byte(ladder.state), 4);
    advance(19);
    expect(_byte(ladder.state), 4, reason: 'not yet 20 s on Distracted');
    advance(1);
    expect(_byte(ladder.state), 3); // At-Risk
    expect(ladder.state!.headline, kHeadlineRecoverToAtRisk);
    advance(20);
    expect(_byte(ladder.state), 1); // Shallow Work
    expect(ladder.state!.headline, kHeadlineRecoverToShallow);
    expect(ladder.driftSince, isNull, reason: 'working rung ends the episode');
    advance(20);
    expect(_byte(ladder.state), 0); // Deep Work
    expect(ladder.state!.heuristicOverride, HeuristicOverride.none);
  });

  test('model Shallow Work after Distracted stops at Shallow Work', () {
    toDistracted();
    ladder.offer(_s(MiriFocusClass.shallowWork));
    advance(20);
    advance(20);
    expect(_byte(ladder.state), 1);
    advance(60);
    expect(_byte(ladder.state), 1, reason: 'never climbs above the model');
  });

  test('a regression during the climb drops straight back to Distracted', () {
    toDistracted();
    ladder.offer(_s(MiriFocusClass.deepWork));
    advance(20);
    expect(_byte(ladder.state), 3);
    ladder.offer(_s(MiriFocusClass.distracted)); // episode is > 60 s old
    expect(_byte(ladder.state), 4);
  });

  test('Deep Work -> Shallow Work is immediate (down is fast)', () {
    ladder.offer(_s(MiriFocusClass.deepWork));
    ladder.offer(_s(MiriFocusClass.shallowWork));
    expect(_byte(ladder.state), 1);
  });

  test('Shallow Work -> Deep Work must hold for one step', () {
    ladder.offer(_s(MiriFocusClass.shallowWork));
    now = now.add(const Duration(seconds: 5));
    ladder.offer(_s(MiriFocusClass.deepWork));
    expect(_byte(ladder.state), 1);
    advance(15);
    expect(_byte(ladder.state), 0);
  });

  test('an Observing gap cannot let Distracted jump to Deep Work', () {
    toDistracted();
    ladder.offer(_s(null)); // window starved for a moment
    now = now.add(const Duration(seconds: 3));
    ladder.offer(_s(MiriFocusClass.deepWork));
    expect(_byte(ladder.state), 4);
  });

  test('outside a study block the ladder is off and forgets', () {
    toDistracted();
    final free = _s(MiriFocusClass.deepWork, inBlock: false);
    ladder.offer(free);
    expect(identical(ladder.state, free), isTrue);
    ladder.offer(_s(MiriFocusClass.deepWork)); // new block, fresh ladder
    expect(_byte(ladder.state), 0);
  });

  test('Accelerated 5x: 12 s escalation, 6 s per rung (Buddy floor)', () {
    MiriTimeScale.debugSetFactor(5.0);
    expect(kDriftEscalateAfter, const Duration(seconds: 12));
    expect(kRecoveryStep, kBuddyReactionFloor);
    ladder.offer(_s(MiriFocusClass.deepWork));
    ladder.offer(_s(MiriFocusClass.distracted));
    expect(_byte(ladder.state), 3);
    advance(12);
    expect(_byte(ladder.state), 4);
    ladder.offer(_s(MiriFocusClass.deepWork));
    advance(5);
    expect(_byte(ladder.state), 4, reason: 'Buddy still finishing ALERT');
    advance(1);
    expect(_byte(ladder.state), 3);
    advance(6);
    expect(_byte(ladder.state), 1);
    advance(6);
    expect(_byte(ladder.state), 0);
  });
}

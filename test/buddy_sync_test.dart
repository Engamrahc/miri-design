// test/buddy_sync_test.dart
//
// MIRI-SYNC-01 - the app and the physical Buddy act as one:
//   * a head touch reported in telemetry (byte 1) reaches the app
//   * during a drift the app follows the Buddy to FOCUSED for 60 s
//   * outside a drift the touch changes nothing in the app's verdict
//   * robot reaction ids 0-7 never move (firmware contract)

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/providers/miri_reaction_provider.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/miri_voice.dart';
import 'package:ecm/services/ml_service.dart';

class _FakeTransport implements MiriBleTransport {
  final tel = StreamController<BuddyTelemetry>.broadcast();
  @override
  Stream<List<BuddyDevice>> startScan({Duration timeout = Duration.zero}) =>
      const Stream.empty();
  @override
  Future<void> stopScan() async {}
  @override
  Future<void> connect(BuddyDevice device) async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> sendCommand(BuddyCommand command) async {}
  @override
  Stream<BuddyTelemetry> get telemetryStream => tel.stream;
}

const _engine = MiriStateEngine();

MiriSynthesis _s(BuddyEmotion e, MiriFocusClass c) => MiriSynthesis(
  focusClass: c,
  focusState: c.asFocusState,
  confidence: 0.9,
  buddyEmotion: e,
  buddyCommand: _engine.buddyCommandFor(e),
  headline: 'engine',
  isScheduledCognitiveBlock: true,
  forecast: FocusForecast(
    predictedDriftRiskByHour: List<double>.filled(24, 0.0),
    peakDriftHour: null,
    peakFocusHour: null,
    basis: ForecastBasis.chronotypePrior,
    confidence: 0,
    sampleSize: 0,
    distinctDays: 0,
  ),
  generatedAt: DateTime.now(),
);

ProviderContainer _container(MiriSynthesis live) => ProviderContainer(
  overrides: [
    driftLadderProvider.overrideWith(
      (ref) => DriftLadderNotifier(_engine)..offer(live),
    ),
  ],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('telemetry head-touch flag reaches BleNotifier.touchEvents', () async {
    final t = _FakeTransport();
    final n = BleNotifier(t);
    final got = <DateTime>[];
    final sub = n.touchEvents.listen(got.add);
    t.tel.add(const BuddyTelemetry(batteryPercent: 100));
    t.tel.add(const BuddyTelemetry(batteryPercent: 100, petEvent: true));
    await Future<void>.delayed(Duration.zero);
    expect(got, hasLength(1));
    await sub.cancel();
    n.dispose();
  });

  test('touch during Distracted: app follows the Buddy to FOCUSED', () {
    final c = _container(_s(BuddyEmotion.alert, MiriFocusClass.distracted));
    addTearDown(c.dispose);
    // Fresh drift: the 60 s ladder shows At-Risk first - still a drift.
    expect(c.read(miriSynthesisProvider)!.buddyEmotion.isIntervention, isTrue);

    c.read(buddyAckProvider.notifier).acknowledge();
    final s = c.read(miriSynthesisProvider)!;
    expect(s.buddyEmotion, BuddyEmotion.focused);
    expect(
      (s.buddyCommand as TriggerEmotionCommandDirect).esp32EmotionIndex,
      1,
    );
    expect(s.heuristicOverride, HeuristicOverride.buddyAck);
  });

  test('touch while already on plan changes nothing', () {
    final c = _container(_s(BuddyEmotion.proud, MiriFocusClass.deepWork));
    addTearDown(c.dispose);
    c.read(buddyAckProvider.notifier).acknowledge();
    expect(c.read(miriSynthesisProvider)!.buddyEmotion, BuddyEmotion.proud);
  });

  test('a test reaction still wins over everything', () {
    final c = _container(_s(BuddyEmotion.alert, MiriFocusClass.distracted));
    addTearDown(c.dispose);
    c.read(testEmotionOverrideProvider.notifier).state = BuddyEmotion.proud;
    expect(c.read(miriSynthesisProvider)!.buddyEmotion, BuddyEmotion.proud);
  });

  test('robot reaction ids 0-7 unchanged; new reactions have sounds', () {
    expect(MiriReaction.welcomeBack.index, 7);
    expect(MiriVoice.forReaction(MiriReaction.petted), MiriSound.giggle);
    expect(MiriVoice.forReaction(MiriReaction.appHello), MiriSound.hello);
    expect(
      MiriVoice.forReaction(MiriReaction.buddyDisconnected),
      MiriSound.byebye,
    );
  });
}

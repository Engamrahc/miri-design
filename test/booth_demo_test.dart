// test/booth_demo_test.dart
//
// MIRI-BOOTH-01 - the booth script, end to end at the provider level:
//   MIRI on screen            -> PROUD     byte 0
//   simulated app switch      -> CONCERNED byte 3 (instant)
//   past the escalation mark  -> ALERT     byte 4
//   recover                   -> PROUD     byte 0
//   real switch to Facebook   -> CONCERNED byte 3 (instant)
//   back into MIRI            -> PROUD     byte 0

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/providers/providers.dart';
import 'package:ecm/services/demo_focus_engine.dart';
import 'package:ecm/services/miri_state_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('booth loop drives bytes 0 -> 3 -> 4 -> 0', (tester) async {
    SharedPreferences.setMockInitialValues({kPrefDemoModeEnabled: true});
    var foreground = 'com.google.android.apps.docs';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.example.ecm/accessibility'),
      (call) async => <String, Object?>{
        'packageName': foreground,
        'idleMs': 0,
        'capturedAt': DateTime.now().millisecondsSinceEpoch,
      },
    );

    final c = ProviderContainer(
      overrides: [currentScheduleBlockProvider.overrideWithValue(null)],
    );
    addTearDown(c.dispose);

    await c.read(demoModeEnabledProvider.notifier).set(true);
    expect(DemoExhibitMode.isActive, isTrue);

    int byte() =>
        (c.read(miriSynthesisProvider)!.buddyCommand
                as TriggerEmotionCommandDirect)
            .esp32EmotionIndex;
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    c.listen(miriSynthesisProvider, (_, _) {});
    final engine = c.read(demoSynthesisProvider.notifier);
    await settle();

    // MIRI-SYNC-02 - no real block and the demo block is opt-in, so the
    // booth starts NEUTRAL (gray, byte 2) and never names a ghost block.
    expect(c.read(miriSynthesisProvider)!.buddyEmotion, BuddyEmotion.neutral);
    expect(byte(), 2);
    expect(
      c.read(miriSynthesisProvider)!.headline,
      isNot(contains('Philippine')),
    );
    engine.setForceStudyBlock(true);
    await settle();

    // Step 1 - MIRI on screen, forced demo block -> PROUD.
    expect(c.read(miriSynthesisProvider)!.buddyEmotion, BuddyEmotion.proud);
    expect(byte(), 0);

    // Step 2 - simulated switch -> CONCERNED at once.
    engine.simulateDistraction();
    await settle();
    expect(byte(), 3);
    expect(
      c.read(miriSynthesisProvider)!.headline,
      'At-Risk \u2014 notice a little focus drift.',
    );

    // Step 3 - past the mark -> ALERT.
    engine.forceDistractedNow();
    await settle();
    expect(byte(), 4);
    expect(
      c.read(miriSynthesisProvider)!.headline,
      'Distracted \u2014 off-plan for a while.',
    );

    // Step 4 - back to study -> PROUD.
    engine.recover();
    await settle();
    expect(byte(), 0);

    // Real flow: MIRI leaves the screen, Facebook in front -> CONCERNED.
    foreground = 'com.facebook.katana';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(kDemoBackgroundSettle);
    await settle();
    expect(byte(), 3);

    // A study app in front -> PROUD again, timer reset.
    foreground = 'cn.wps.moffice_eng';
    engine.kick();
    await settle();
    expect(byte(), 0);

    // Back into MIRI from Facebook -> PROUD even though native is stale.
    foreground = 'com.facebook.katana';
    engine.kick();
    await settle();
    expect(byte(), 3);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(byte(), 0);

    // Clean up periodic timers.
    await c.read(demoModeEnabledProvider.notifier).set(false);
    c.dispose();
    await tester.pump(const Duration(seconds: 5));
  });
}

// test/qa/behaviour_test.dart
//
// MIRI-QA-01 - behaviour scenarios a booth visitor or panelist would hit.
// Run:  flutter test test/qa/behaviour_test.dart

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/core/widgets/miri_expressive_face.dart';
import 'package:ecm/providers/ble_provider.dart';
import 'package:ecm/providers/focus_synthesis_providers.dart';
import 'package:ecm/screens/tabs/buddy_tab.dart';
import 'package:ecm/services/demo_focus_engine.dart';
import 'package:ecm/services/miri_state_engine.dart';

import 'qa_harness.dart';

const _titles = {
  BuddyEmotion.proud: 'Deep Work',
  BuddyEmotion.focused: 'Shallow Work',
  BuddyEmotion.neutral: 'Neutral',
  BuddyEmotion.concerned: 'At-Risk',
  BuddyEmotion.alert: 'Distracted',
};

void main() {
  setUpAll(qaLoadFonts);
  setUp(qaMockChannels);

  group('One state = one colour = one name', () {
    test('every state has its own face colour; blue only = Shallow Work', () {
      final colours = {
        for (final e in BuddyEmotion.values) e: MiriFacePalette.forEmotion(e),
      };
      expect(colours.values.toSet().length, BuddyEmotion.values.length);
      final blue = colours.entries
          .where((e) => e.value == MiriFacePalette.cyan)
          .map((e) => e.key);
      expect(blue, [BuddyEmotion.focused]);
      expect(colours[BuddyEmotion.proud], MiriFacePalette.green);
      expect(colours[BuddyEmotion.concerned], MiriFacePalette.amber);
      expect(colours[BuddyEmotion.alert], MiriFacePalette.red);
    });

    test('state names match the Buddy tab and the status page', () {
      for (final e in BuddyEmotion.values) {
        expect(miriStateTitle(e), _titles[e], reason: '$e');
      }
    });

    test('Buddy wire byte = firmware emotion table', () {
      const expected = {
        BuddyEmotion.proud: 0,
        BuddyEmotion.focused: 1,
        BuddyEmotion.neutral: 2,
        BuddyEmotion.concerned: 3,
        BuddyEmotion.alert: 4,
      };
      for (final e in BuddyEmotion.values) {
        final cmd = const MiriStateEngine().buddyCommandFor(e);
        expect(
          (cmd as TriggerEmotionCommandDirect).esp32EmotionIndex,
          expected[e],
        );
      }
    });
  });

  group('Buddy tab shows the right words for every state', () {
    for (final e in BuddyEmotion.values) {
      testWidgets('state card: ${_titles[e]}', (tester) async {
        final overrides = await qaSeed();
        late WidgetRef capturedRef;
        final r = await qaPump(
          tester,
          name: 'buddy_${e.name}',
          overrides: overrides,
          height: 2600,
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const BuddyTab();
            },
          ),
          interact: (t) async {
            capturedRef.read(testEmotionOverrideProvider.notifier).state = e;
            for (var i = 0; i < 8; i++) {
              await t.pump(const Duration(milliseconds: 100));
            }
            expect(find.text(_titles[e]!), findsWidgets);
            expect(find.text('Off plan'), findsNothing);
            expect(find.text('Locked in'), findsNothing);
            // Long-press flips to the status page: same name there.
            await t.longPress(find.byType(MiriExpressiveFace).first);
            for (var i = 0; i < 8; i++) {
              await t.pump(const Duration(milliseconds: 100));
            }
            expect(find.text(_titles[e]!), findsWidgets);
            expect(find.text('Off plan'), findsNothing);
          },
        );
        expect(r.errors, isEmpty);
        expect(r.overflows, isEmpty);
      });
    }
  });

  // MIRI-UX-05 - Exhibit Demo Mode is retired after the exhibit: no switch
  // in the UI, and a stored ON from the exhibit is cleared at start-up.
  group('Demo mode (retired)', () {
    testWidgets('Buddy tab no longer offers Demo mode', (tester) async {
      final r = await qaPump(
        tester,
        name: 'buddy_no_demo',
        overrides: await qaSeed(),
        height: 2800,
        child: const BuddyTab(),
        interact: (t) async {
          expect(find.text('Demo mode'), findsNothing);
          expect(
            find.text('Technical details', skipOffstage: false),
            findsOneWidget,
          );
        },
      );
      expect(r.errors, isEmpty);
    });

    test('a stored ON from the exhibit is cleared on restart', () async {
      SharedPreferences.setMockInitialValues({kPrefDemoModeEnabled: true});
      final b = ProviderContainer();
      b.read(demoModeEnabledProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(b.read(demoModeEnabledProvider), isFalse);
      expect(DemoExhibitMode.isActive, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kPrefDemoModeEnabled), isNull);
      b.dispose();
    });
  });
}


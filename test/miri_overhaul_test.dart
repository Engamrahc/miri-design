// test/miri_overhaul_test.dart
//
// MIRI-SCHED-02 / MIRI-BOOTH-02 / MIRI-SYNC-02 / OFFLINE-END-01 regression
// tests for the Nov 2026 overhaul.

import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/models/focus_session_summary.dart';
import 'package:ecm/providers/active_session_provider.dart';
import 'package:ecm/providers/providers.dart';
import 'package:ecm/repositories/user_repository.dart';
import 'package:ecm/ui/session_start_screen.dart'
    show kPrefSessionStartTime, kPrefSessionDurationMin;

import 'package:ecm/models/schedule_model.dart';
import 'package:ecm/screens/tabs/booth_demo_sheet.dart';
import 'package:ecm/screens/tabs/schedule_tab.dart';
import 'package:ecm/services/demo_focus_engine.dart';
import 'package:ecm/services/miri_state_engine.dart';

import 'qa/qa_harness.dart';

void main() {
  setUpAll(qaLoadFonts);
  setUp(qaMockChannels);

  group('MIRI-5STATE-01', () {
    test('exactly five states, gray neutral on byte 2', () {
      expect(BuddyEmotion.values.length, 5);
      expect(BuddyEmotion.neutral.esp32Index, 2);
      expect(kFiveStates.toSet(), BuddyEmotion.values.toSet());
    });
  });

  group('MIRI-SYNC-02 ghost block', () {
    test('demo fallback title is not a real subject', () {
      expect(kDemoBlockTitle.toLowerCase(), contains('demo'));
      expect(kDemoBlockTitle, isNot(contains('Philippine')));
    });
  });

  group('MIRI-SCHED-02 custom task', () {
    test('custom icon and colour round-trip through Firestore maps', () {
      const b = ScheduleBlock(
        id: 'x',
        type: ScheduleBlockType.study,
        startTime: TimeOfDay(hour: 9, minute: 0),
        endTime: TimeOfDay(hour: 10, minute: 0),
        label: 'Calculus',
        iconKey: 'calc',
        colorValue: 0xFFDB2777,
      );
      final back = ScheduleBlock.fromMap(b.toMap());
      expect(back.iconKey, 'calc');
      expect(back.colorValue, 0xFFDB2777);
      expect(back.displayColor, const Color(0xFFDB2777));
      expect(back.displayIcon, Icons.calculate_rounded);
    });

    test('old documents without the new fields still parse', () {
      final legacy = {
        'id': 'y',
        'type': 'gym',
        'startHour': 7,
        'startMinute': 0,
        'endHour': 8,
        'endMinute': 0,
      };
      final b = ScheduleBlock.fromMap(legacy);
      expect(b.iconKey, isNull);
      expect(b.displayColor, ScheduleBlockType.gym.color);
    });

    for (final width in [320.0, 360.0]) {
      for (final scale in [1.0, 1.3]) {
        final tag = 'add_task_${width.toInt()}${scale > 1 ? '_large' : ''}';
        testWidgets('sheet renders clean: $tag', (tester) async {
          final r = await qaPump(
            tester,
            name: tag,
            overrides: await qaSeed(),
            width: width,
            height: 1500,
            textScale: scale,
            child: AddTaskSheet(dayName: 'Friday', onSave: (_) {}),
            screenshot: 'build/qa/$tag.png',
          );
          expect(r.overflows, isEmpty);
          expect(r.errors, isEmpty);
        });
      }
    }

    testWidgets('title, preset look, mode and time reach onSave', (
      tester,
    ) async {
      NewTask? saved;
      final r = await qaPump(
        tester,
        name: 'add_task_save',
        overrides: await qaSeed(),
        height: 1500,
        child: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute(
            builder: (_) => AddTaskSheet(
              dayName: 'Friday',
              onSave: (t) => saved = t,
            ),
          ),
        ),
        interact: (t) async {
          await t.tap(find.text('Homework'));
          await t.pump();
          await t.enterText(
            find.byKey(const ValueKey('task-title')),
            'Chapter 3 draft',
          );
          await t.tap(find.text('Light'));
          await t.pump();
          await t.ensureVisible(find.byKey(const ValueKey('task-add')));
          await t.tap(find.byKey(const ValueKey('task-add')));
          await t.pump(const Duration(milliseconds: 300));
        },
      );
      expect(r.errors, isEmpty);
      expect(saved, isNotNull);
      expect(saved!.label, 'Chapter 3 draft');
      expect(saved!.iconKey, 'write');
      // The mode decides behaviour, so "Light" overrides the preset's type.
      expect(saved!.type, ScheduleBlockType.shallowWork);
      expect(saved!.colorValue, isNotNull);
      final minutes =
          (saved!.end.hour * 60 + saved!.end.minute) -
          (saved!.start.hour * 60 + saved!.start.minute);
      expect(minutes, 45); // the Homework preset duration
    });
  });

  group('MIRI-BOOTH-02 demo sheet', () {
    for (final width in [320.0, 360.0]) {
      testWidgets('renders clean with five chips at $width', (tester) async {
        final tag = 'demo_sheet_${width.toInt()}';
        final r = await qaPump(
          tester,
          name: tag,
          overrides: await qaSeed(),
          width: width,
          height: 1400,
          child: const BoothDemoSheet(),
          screenshot: 'build/qa/$tag.png',
          interact: (t) async {
            for (final e in BuddyEmotion.values) {
              expect(
                find.byKey(ValueKey('state-chip-${e.name}')),
                findsOneWidget,
              );
            }
            expect(find.textContaining('byte'), findsNothing);
            expect(find.textContaining('0x0'), findsNothing);
          },
        );
        expect(r.overflows, isEmpty);
        expect(r.errors, isEmpty);
      });
    }
  });

  group('OFFLINE-END-01', () {
    testWidgets('End finishes even when Firestore never acknowledges', (
      tester,
    ) async {
      final overrides = await qaSeed();
      SharedPreferences.setMockInitialValues({
        kPrefSessionStartTime: DateTime.now()
            .subtract(const Duration(minutes: 10))
            .millisecondsSinceEpoch,
        kPrefSessionDurationMin: 25,
      });
      final hanging = _OfflineRepo();
      final c = ProviderContainer(
        overrides: [
          ...overrides,
          userRepositoryProvider.overrideWithValue(hanging),
        ],
      );

      final notifier = c.read(activeSessionProvider.notifier);
      await tester.runAsync(notifier.reload);
      expect(c.read(activeSessionProvider), isNotNull);

      // Before the fix this await never returned while offline.
      await tester.runAsync(
        () => notifier.endSession().timeout(const Duration(seconds: 3)),
      );
      expect(c.read(activeSessionProvider), isNull);
      expect(hanging.calls, 1); // the summary was still queued
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(kPrefSessionStartTime), isNull);

      c.dispose();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 30));
      }
    });
  });
}

/// Simulates Firestore offline: the write is accepted locally, but the
/// server acknowledgement (the returned Future) never arrives.
class _OfflineRepo extends UserRepository {
  _OfflineRepo() : super(firestore: FakeFirebaseFirestore());
  int calls = 0;

  @override
  Future<void> saveFocusSession(FocusSessionSummary summary) {
    calls++;
    return Completer<void>().future;
  }
}

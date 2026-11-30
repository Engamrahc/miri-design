// test/focus_analytics_test.dart
//
// MIRI-DEFENSE-C2 - the four analytics layers are computed from the AI log,
// not mocked. Hand-built logs with known answers.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/core/widgets/four_analytics_card.dart';

import 'package:ecm/services/content_fallback.dart';
import 'package:ecm/services/content_models.dart';
import 'package:ecm/services/focus_analytics.dart';
import 'package:ecm/services/focus_state_log.dart';
import 'package:ecm/services/ml_service.dart';

FocusStateEvent _e(
  DateTime t,
  MiriFocusClass c, {
  List<double> f = const <double>[],
  String cat = '',
}) => FocusStateEvent(
  at: t,
  shown: c,
  model: c,
  confidence: 0.9,
  source: 'model',
  inBlock: true,
  features: f,
  category: cat,
);

const _deepF = <double>[315, 290, 10, 2, 0.4, 0, 1];
const _driftF = <double>[315, 60, 240, 6, 3.2, 0, 1];

void main() {
  final t0 = DateTime(2026, 11, 28, 9); // morning

  // Three cycles: Deep 20 min -> At-Risk 2 -> Distracted 5 -> Shallow 3.
  List<FocusStateEvent> log() {
    final out = <FocusStateEvent>[];
    var t = t0;
    for (var i = 0; i < 3; i++) {
      // A held state is re-logged every 2 min (FocusStateLog.kHeartbeat).
      for (var m = 0; m < 20; m += 2) {
        out.add(
          _e(
            t.add(Duration(minutes: m)),
            MiriFocusClass.deepWork,
            f: _deepF,
            cat: 'productive',
          ),
        );
      }
      t = t.add(const Duration(minutes: 20));
      out.add(_e(t, MiriFocusClass.atRisk, f: _driftF, cat: 'social'));
      t = t.add(const Duration(minutes: 2));
      out.add(_e(t, MiriFocusClass.distracted, f: _driftF, cat: 'social'));
      t = t.add(const Duration(minutes: 5));
      out.add(_e(t, MiriFocusClass.shallowWork, f: _deepF, cat: 'productive'));
      t = t.add(const Duration(minutes: 3));
    }
    out.add(_e(t, MiriFocusClass.deepWork, f: _deepF, cat: 'productive'));
    return out;
  }

  final now = t0.add(const Duration(minutes: 95)); // 5 min into last Deep run

  test('DESCRIPTIVE: minutes per state and drift episodes', () {
    final a = FocusAnalytics.compute(log(), now: now);
    expect(a.descriptive.minutesByState[MiriFocusClass.deepWork], 65);
    expect(a.descriptive.minutesByState[MiriFocusClass.atRisk], 6);
    expect(a.descriptive.minutesByState[MiriFocusClass.distracted], 15);
    expect(a.descriptive.minutesByState[MiriFocusClass.shallowWork], 9);
    expect(a.descriptive.driftEpisodes, 3);
    expect(a.descriptive.longestDeepRunMin, 20);
  });

  test('DIAGNOSTIC: feature contrast and drift trigger category', () {
    final a = FocusAnalytics.compute(log(), now: now);
    final c = a.diagnostic.contrast!;
    expect(c.driftSwitchRate, closeTo(3.2, 1e-9));
    expect(c.deepSwitchRate, closeTo(0.4, 1e-9));
    expect(a.diagnostic.topDriftCategory, 'social');
    expect(a.diagnostic.topDriftCategoryCount, 3);
  });

  test('PREDICTIVE: Markov transitions and Deep Work hazard', () {
    final a = FocusAnalytics.compute(log(), now: now);
    final p = a.predictive;
    expect(p.p(MiriFocusClass.deepWork, MiriFocusClass.atRisk), 1.0);
    expect(p.p(MiriFocusClass.atRisk, MiriFocusClass.distracted), 1.0);
    expect(p.currentState, MiriFocusClass.deepWork);
    expect(p.likelyNext, MiriFocusClass.atRisk);
    expect(p.deepRunMedianMin, 20);
    // Current run is 5 min old; all 3 past runs lasted 20 min, so none ended
    // within the next 10 minutes (5-15 min).
    expect(p.deepEndsSoonP, 0.0);
  });

  test('PRESCRIPTIVE: actions quote their evidence', () {
    final a = FocusAnalytics.compute(log(), now: now);
    expect(a.prescriptive, isNotEmpty);
    expect(a.prescriptive.first.action, contains('20-minute Pomodoro'));
    expect(
      a.prescriptive.any((r) => r.action.contains('social')),
      isTrue,
    );
  });

  test('honesty gate: an empty log claims nothing', () {
    final a = FocusAnalytics.compute(const <FocusStateEvent>[], now: now);
    expect(a.hasData, isFalse);
    expect(a.prescriptive, isEmpty);
    expect(a.diagnostic.contrast, isNull);
  });

  group('MIRI-DEFENSE-B2 content rules', () {
    ContentVerdict v(String title, String goal, YtSurface s) =>
        ContentFallback.classify(
          title: title,
          blockGoal: goal,
          titleHash: 1,
          latencyMs: 0,
          surface: s,
        );

    test('long-form lecture on a watch page counts as study', () {
      final r = v(
        'Introduction to Algebra lesson',
        'Math',
        YtSurface.watchExpanded,
      );
      expect(r.related, isTrue);
      expect(r.isActionable, isTrue);
    });

    test('same title on Shorts without the block goal = entertainment', () {
      final r = v('Introduction to Algebra lesson', 'Math', YtSurface.shorts);
      expect(r.related, isFalse);
      expect(r.category, 'entertainment');
      expect(r.isActionable, isTrue);
    });

    test('Shorts that match the student\'s own block goal = study', () {
      final r = v('Calculus derivative trick', 'Calculus review', YtSurface.shorts);
      expect(r.related, isTrue);
    });

    test('browser game host in Chrome = entertainment', () {
      final r = v('slither.io', 'Calculus review', YtSurface.unknown);
      expect(r.category, 'entertainment');
      expect(r.related, isFalse);
    });

    test('Cisco NetAcad in Chrome = study (device test Nov 28)', () {
      final r = v('netacad.com', 'Study block 2', YtSurface.unknown);
      expect(r.related, isTrue);
      expect(r.isActionable, isTrue);
    });

    test('any school domain (.edu.ph) = study', () {
      final r = v('lms.uc-bcf.edu.ph', 'Study block 2', YtSurface.unknown);
      expect(r.related, isTrue);
    });

    test('gameplay video on a watch page = entertainment', () {
      final r = v('MLBB ranked gameplay highlights', 'Thesis', YtSurface.watchExpanded);
      expect(r.related, isFalse);
    });
  });

  for (final scale in <double>[1.0, 1.3]) {
    testWidgets('FourAnalyticsCard renders all 4 layers at 320 dp x$scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final a = FocusAnalytics.compute(log(), now: now);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            focusAnalyticsProvider.overrideWith((ref) => Stream.value(a)),
          ],
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(320, 1800),
                textScaler: TextScaler.linear(scale),
              ),
              child: const Scaffold(
                body: SingleChildScrollView(child: FourAnalyticsCard()),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('DESCRIPTIVE'), findsOneWidget);
      expect(find.text('DIAGNOSTIC'), findsOneWidget);
      expect(find.text('PREDICTIVE'), findsOneWidget);
      expect(find.text('PRESCRIPTIVE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

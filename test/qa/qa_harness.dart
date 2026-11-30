// test/qa/qa_harness.dart
//
// MIRI-QA-01 - shared harness for the automated QA suite.
//
//   * real fonts (assets/fonts Inter + Lexend, Flutter's Material Icons)
//   * a seeded student in a fake Firestore: profile + audit, today's
//     schedule with a STUDY block running right now, 7 days of history
//   * every MIRI platform channel mocked (no phone needed)
//   * every framework error collected and classified per screen

import 'dart:io';
import 'dart:ui' as ui;

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/core/theme/app_theme.dart';
import 'package:ecm/models/alignment_record.dart';
import 'package:ecm/models/schedule_model.dart';
import 'package:ecm/models/user_model.dart';
import 'package:ecm/providers/providers.dart';
import 'package:ecm/providers/session_timer_providers.dart';
import 'package:ecm/repositories/user_repository.dart';

const qaUid = 'qa-student';

bool _fontsLoaded = false;

Future<void> _load(String family, List<String> files) async {
  final loader = FontLoader(family);
  var any = false;
  for (final f in files) {
    final file = File(f);
    if (!file.existsSync() || file.lengthSync() < 1000) continue;
    loader.addFont(
      Future.value(ByteData.view(Uint8List.fromList(file.readAsBytesSync()).buffer)),
    );
    any = true;
  }
  if (any) await loader.load();
}

/// Real fonts, so overflow checks match the phone (test fonts are wider).
Future<void> qaLoadFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  await _load('Inter', [
    'assets/fonts/Inter-VariableFont_opsz,wght.ttf',
  ]);
  await _load('Lexend', ['assets/fonts/Lexend-VariableFont_wght.ttf']);
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final mf = '$root/bin/cache/artifacts/material_fonts';
  await _load('Roboto', [
    '$mf/Roboto-Regular.ttf',
    '$mf/Roboto-Medium.ttf',
    '$mf/Roboto-Bold.ttf',
  ]);
  await _load('MaterialIcons', ['$mf/MaterialIcons-Regular.otf']);
}

/// Every channel MIRI talks to, answered with harmless values.
void qaMockChannels() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in [
    'com.example.ecm/app_events',
    'com.example.ecm/content_events',
  ]) {
    m.setMockStreamHandler(
      EventChannel(name),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  }
  m.setMockMethodCallHandler(
    const MethodChannel('com.example.ecm/accessibility'),
    (call) async => switch (call.method) {
      'getAmbientContext' => <String, Object?>{
        'packageName': 'cn.wps.moffice_eng',
        'idleMs': 0,
        'capturedAt': DateTime.now().millisecondsSinceEpoch,
      },
      _ => null,
    },
  );
  for (final name in [
    'com.example.ecm/foreground',
    'com.example.ecm/overlay',
    'ph.edu.uc.miri/permissions',
    'app_usage.methodChannel',
    'flutter_blue_plus/methods',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
    'dexterous.com/flutter/local_notifications',
    'be.tramckrijte.workmanager/foreground_channel_work_manager',
    'flutter.baseflow.com/permissions/methods',
  ]) {
    m.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }
}

/// Seeds one realistic student. Returns the overrides to inject.
Future<List<Override>> qaSeed({bool studyBlockNow = true}) async {
  SharedPreferences.setMockInitialValues({});
  final db = FakeFirebaseFirestore();
  final auth = MockFirebaseAuth(
    signedIn: true,
    mockUser: MockUser(uid: qaUid, email: 'qa@miri.test', displayName: 'Edrian'),
  );
  final repo = UserRepository(firestore: db);
  final now = DateTime.now();

  await repo.saveUser(
    UserModel(
      uid: qaUid,
      displayName: 'Edrian',
      email: 'qa@miri.test',
      createdAt: now.subtract(const Duration(days: 14)),
      onboardingCompleted: true,
      auditResults: AuditResults(
        q1MorningPreference: 4,
        q2EveningAlertness: 2,
        q3DeepWorkCapacity: 3,
        q4DistractionResilience: 3,
        q5PhoneCheckFrequency: 3,
        q6RecoveryQuality: 3,
        q7PhysicalConsistency: 3,
        q8PrimaryFocus: PrimaryFocus.learning,
        q9SocialMediaIntentionality: 3,
        q10GoalClarity: 4,
        completedAt: now.subtract(const Duration(days: 13)),
      ),
    ),
  );

  TimeOfDay tod(DateTime d) => TimeOfDay(hour: d.hour, minute: d.minute);
  // A study block around "now", clamped inside today.
  final startD = now.subtract(const Duration(minutes: 30));
  final endD = now.add(const Duration(minutes: 60));
  final dayStart = DateTime(now.year, now.month, now.day, 0, 1);
  final dayEnd = DateTime(now.year, now.month, now.day, 23, 58);
  final s = startD.isBefore(dayStart) ? dayStart : startD;
  final e = endD.isAfter(dayEnd) ? dayEnd : endD;
  final blocks = <ScheduleBlock>[
    if (studyBlockNow)
      ScheduleBlock(
        id: 'qa-now',
        type: ScheduleBlockType.study,
        startTime: tod(s),
        endTime: tod(e),
        label: 'Philippine History Review',
      ),
    const ScheduleBlock(
      id: 'qa-am',
      type: ScheduleBlockType.deepWork,
      startTime: TimeOfDay(hour: 0, minute: 0),
      endTime: TimeOfDay(hour: 0, minute: 1),
      label: 'Thesis writing',
    ),
  ];
  await repo.saveSchedule(
    qaUid,
    ScheduleModel(
      id: 'qa-schedule',
      userId: qaUid,
      name: 'Exhibit day',
      blocks: blocks,
      createdAt: now,
      activeWeekdays: const [1, 2, 3, 4, 5, 6, 7],
    ),
    now,
  );

  const statuses = [
    AlignmentStatus.aligned,
    AlignmentStatus.partiallyAligned,
    AlignmentStatus.misaligned,
    AlignmentStatus.distracted,
    AlignmentStatus.aligned,
  ];
  var i = 0;
  for (var d = 0; d < 7; d++) {
    for (final h in [9, 11, 14, 16, 20]) {
      final at = DateTime(now.year, now.month, now.day - d, h);
      if (at.isAfter(now)) continue;
      await repo.saveAlignmentRecord(
        AlignmentRecord(
          id: 'qa-$d-$h',
          userId: qaUid,
          recordedAt: at,
          hour: h,
          status: statuses[i++ % statuses.length],
          intendedBlockId: 'qa-now',
          intendedBlockType: ScheduleBlockType.study,
          actualUsage: UsageStats(
            timestamp: at,
            totalScreenMinutes: 20 + (i * 7) % 40,
            topApps: const [],
            category: UsageCategory.productive,
          ),
        ),
      );
    }
  }

  return [
    firestoreProvider.overrideWithValue(db),
    firebaseAuthProvider.overrideWithValue(auth),
    // Riverpod does not cancel Stream.periodic tickers inside flutter_test's
    // fake clock (reproduced with a bare ProviderScope), so the two app
    // tickers are pinned. On a phone they run for the app's whole life.
    minuteTickProvider.overrideWith((ref) => Stream.value(0)),
    pomodoroPhaseProvider.overrideWithValue(null),
  ];
}

/// One screen, one size, one text scale. Returns every problem found.
class QaResult {
  QaResult(this.name);
  final String name;
  final overflows = <String>[];
  final errors = <String>[];
  bool get clean => overflows.isEmpty && errors.isEmpty;
}

Future<QaResult> qaPump(
  WidgetTester tester, {
  required String name,
  required Widget child,
  required List<Override> overrides,
  double width = 360,
  double height = 800,
  double textScale = 1.0,
  Future<void> Function(WidgetTester t)? interact,
  String? screenshot,
}) async {
  final r = QaResult(name);
  final old = FlutterError.onError;
  FlutterError.onError = (d) {
    final msg = d.exceptionAsString().split('\n').first;
    if (msg.contains('MissingPluginException')) return; // no phone here
    if (msg.contains('overflowed')) {
      final where = d.toString().split('\n').firstWhere(
        (l) => l.contains('lib/') && l.contains('.dart:'),
        orElse: () => '',
      );
      r.overflows.add('$msg ${where.trim()}');
    } else {
      r.errors.add(msg);
    }
  };
  await tester.binding.setSurfaceSize(Size(width, height));
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MediaQuery(
        data: MediaQueryData(
          size: Size(width, height),
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark,
          builder: (context, w) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: w!,
          ),
          home: RepaintBoundary(
            key: const Key('qa-shot'),
            child: Scaffold(body: child),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (interact != null) {
    try {
      await interact(tester);
    } catch (e) {
      r.errors.add('interaction: ${e.toString().split('\n').first}');
    }
  }
  final ex = tester.takeException();
  if (ex != null && !ex.toString().contains('MissingPluginException')) {
    r.errors.add('exception: ${ex.toString().split('\n').first}');
  }
  if (screenshot != null) {
    await qaShot(tester, screenshot);
  }
  FlutterError.onError = old;
  await tester.pumpWidget(const SizedBox());
  // Let one-shot timers (debounces, delayed re-sends) run out.
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(seconds: 30));
  }
  return r;
}

Future<void> qaShot(WidgetTester tester, String path) async {
  final f = find.byKey(const Key('qa-shot'));
  if (f.evaluate().isEmpty) return;
  final rb = tester.renderObject<RenderRepaintBoundary>(f);
  final img = await tester.runAsync(() => rb.toImage(pixelRatio: 1.0));
  final bytes = await tester.runAsync(
    () => img!.toByteData(format: ui.ImageByteFormat.png),
  );
  if (bytes == null) return;
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes.buffer.asUint8List());
}

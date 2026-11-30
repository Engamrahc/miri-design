// test/usage_event_window_test.dart
//
// TC-U20..U25 — UsageService.fetchEventWindow (COR-03 pairing logic).
//
// The seven-feature vector's [0], [1], [2], [3], and [4] all derive from
// this one function. These tests drive it with synthetic UsageEvents through
// a mocked platform channel and freeze:
//   • fg/bg pairing → per-package foreground seconds
//   • in-window switch counting (clamped pre-window transitions excluded)
//   • self/system package exclusion (the "MIRI observing itself" fix)
//   • open-interval closure at `now`
//   • graceful degradation on channel error

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/services/usage_service.dart';

const _channel = MethodChannel('com.example.ecm/usage_stats');

Map<String, Object> _ev(String pkg, int type, int ts) => {
  'packageName': pkg,
  'eventType': type, // 1 = MOVE_TO_FOREGROUND, 2 = MOVE_TO_BACKGROUND
  'timeStamp': ts,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = UsageService();

  /// Installs a handler whose event list is built RELATIVE to the window the
  /// service actually requests (beginTime = windowStart − 10 min lookback).
  void mockEvents(
    List<Map<String, Object>> Function(int startMs, int endMs) build, {
    Duration window = const Duration(minutes: 5),
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'checkPermission':
          return true;
        case 'getUsageEvents':
          final args = call.arguments as Map;
          final endMs = args['endTime'] as int;
          // beginTime = start − 10-min lookback padding ⇒ recover start:
          final startMs = endMs - window.inMilliseconds;
          return build(startMs, endMs);
        default:
          return null;
      }
    });
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  test('TC-U20 — single fg/bg pair yields exact foreground seconds, 0 switches',
      () async {
    mockEvents((start, end) => [
      _ev('com.notion.id', 1, start + 10_000),
      _ev('com.notion.id', 2, start + 70_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.notion.id'], 60);
    expect(w.switchCount, 0);
    expect(w.totalForegroundSeconds, 60);
    expect(w.distinctApps, {'com.notion.id'});
  });

  test('TC-U21 — an in-window app change counts exactly one switch', () async {
    mockEvents((start, end) => [
      _ev('com.notion.id', 1, start + 10_000),
      _ev('com.instagram.android', 1, start + 100_000), // implicit close of A
      _ev('com.instagram.android', 2, start + 160_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.notion.id'], 90);
    expect(w.foregroundSecondsByPackage['com.instagram.android'], 60);
    expect(w.switchCount, 1);
  });

  test(
      'TC-U22 — COR-03: transitions collapsed onto the window edge '
      '(pre-window history) never inflate the switch rate', () async {
    mockEvents((start, end) => [
      // Both events pre-date the window → both clamp to startMs. The A→B
      // transition happened BEFORE the window; feature [4] must not count it.
      _ev('com.notion.id', 1, start - 300_000),
      _ev('com.adobe.reader', 1, start - 200_000),
      // B backgrounds inside the window → its clamped-to-edge session still
      // accrues foreground time from the window start.
      _ev('com.adobe.reader', 2, start + 45_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.switchCount, 0,
        reason: 'clamped pre-window transition must not count (COR-03)');
    expect(w.foregroundSecondsByPackage['com.adobe.reader'], 45);
  });

  test(
      'TC-U23 — pre-window app → NEW in-window app is a real switch '
      '(continuity seed works)', () async {
    mockEvents((start, end) => [
      _ev('com.notion.id', 1, start - 60_000), // clamps to edge, seeds lastFg
      _ev('com.instagram.android', 1, start + 30_000), // genuine in-window switch
      _ev('com.instagram.android', 2, start + 90_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.switchCount, 1);
  });

  test('TC-U24 — MIRI itself and system surfaces are excluded from the window',
      () async {
    mockEvents((start, end) => [
      _ev('ph.edu.uc.miri', 1, start + 5_000),
      _ev('ph.edu.uc.miri', 2, start + 200_000),
      _ev('com.android.systemui', 1, start + 200_000),
      _ev('com.android.systemui', 2, start + 210_000),
      _ev('com.notion.id', 1, start + 210_000),
      _ev('com.notion.id', 2, start + 240_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage.containsKey('ph.edu.uc.miri'), isFalse,
        reason: 'observing the observer must not fill the window');
    expect(
      w.foregroundSecondsByPackage.containsKey('com.android.systemui'),
      isFalse,
    );
    expect(w.foregroundSecondsByPackage['com.notion.id'], 30);
    // Excluded packages also can't contribute switches.
    expect(w.switchCount, 0);
  });

  test('TC-U25 — still-foreground app is closed at `now` (open interval)',
      () async {
    mockEvents((start, end) => [
      _ev('com.notion.id', 1, end - 120_000), // no bg event — still in use
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    // close(nowMs) credits time up to the query end; allow ±2 s for the
    // service's own DateTime.now() vs the handler's endTime.
    expect(w.foregroundSecondsByPackage['com.notion.id'],
        inInclusiveRange(118, 122));
  });

  test('TC-U26 — channel error degrades to WindowUsage.empty (never throws)',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'checkPermission') return true;
      throw PlatformException(code: 'SECURITY_EXCEPTION');
    });
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.totalForegroundSeconds, 0);
    expect(w.switchCount, 0);
  });

  // MIRI-DEFENSE-T4 - on-device demo run, Nov 30.
  Map<String, Object> evc(String pkg, int type, int ts, String cls) => {
    ..._ev(pkg, type, ts),
    'className': cls,
  };

  test('T4 - old app PAUSED in the same ms as the new app RESUMED does not '
      'erase the new app', () async {
    mockEvents((start, end) => [
      _ev('com.facebook.katana', 1, start + 10_000),
      _ev('com.google.android.youtube', 1, start + 60_000),
      _ev('com.facebook.katana', 2, start + 60_000),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.facebook.katana'], 50);
    expect(w.foregroundSecondsByPackage['com.google.android.youtube'],
        inInclusiveRange(238, 242));
  });

  test('T4 - old app PAUSED logged after the new app RESUMED', () async {
    mockEvents((start, end) => [
      _ev('com.facebook.katana', 1, start + 10_000),
      _ev('com.android.chrome', 1, start + 60_000),
      _ev('com.facebook.katana', 2, start + 60_300),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.android.chrome'],
        inInclusiveRange(238, 242));
  });

  test('T4 - one screen of an app pausing keeps the app counted', () async {
    mockEvents((start, end) => [
      evc('com.google.android.youtube', 1, start + 10_000, 'Home'),
      evc('com.google.android.youtube', 1, start + 40_000, 'Watch'),
      evc('com.google.android.youtube', 2, start + 40_000, 'Home'),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.google.android.youtube'],
        inInclusiveRange(288, 292));
  });

  test('T4 - the last screen pausing (going home) still closes the app',
      () async {
    mockEvents((start, end) => [
      evc('com.google.android.youtube', 1, start + 10_000, 'Home'),
      evc('com.google.android.youtube', 1, start + 40_000, 'Watch'),
      evc('com.google.android.youtube', 2, start + 40_000, 'Home'),
      evc('com.google.android.youtube', 2, start + 100_000, 'Watch'),
    ]);
    final w = await service.fetchEventWindow(const Duration(minutes: 5));
    expect(w.foregroundSecondsByPackage['com.google.android.youtube'], 90);
  });
}

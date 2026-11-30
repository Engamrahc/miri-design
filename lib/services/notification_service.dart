// lib/services/notification_service.dart
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../models/alignment_record.dart';

/// NotificationService - Smart Nudges
///
/// Wraps flutter_local_notifications with MIRI's voice:
/// sophisticated, supportive, never nagging.
///
/// V2 additions:
///   * [showNudge] - generic title/body nudge used by [AlignmentService]
///     and [BackgroundWorker] when they need direct control over copy.
///
/// V3 fix:
///   * [initialize] now accepts [isBackground]. When true, all calls that
///     require an Activity context (permission dialogs, system service
///     lookups) are skipped. This prevents the NullPointerException that
///     occurred when Workmanager called initialize() in its isolated
///     background entrypoint where no Activity exists.
///
/// V4 additions:
///   * Wellness reminders - scheduled, daily-repeating self-care nudges
///     (water, meals, movement, next-day prep). See [scheduleWellnessReminders].
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  // --- Channel constants -----------------------------------------------------

  static const String _channelId = 'miri_nudges';
  static const String _channelName = 'MIRI Alignment Nudges';
  static const String _channelDesc =
      'Gentle reminders to realign with your intentions.';

  static const int _nudgeNotificationId = 1001;
  static const int _alignedNotificationId = 1002;
  static const int _insightNotificationId = 1003;
  static const int _genericNudgeNotificationId = 1004;
  static const int _buddyLinkNotificationId = 1005; // PILOT-CONN-02

  // --- Initialization --------------------------------------------------------

  /// Call once before any nudges are sent.
  ///
  /// [isBackground] must be `true` when called from a Workmanager isolate
  /// or any context where there is no attached Activity/FlutterEngine.
  /// Setting it skips `requestNotificationsPermission()` and any other
  /// call that invokes `getSystemService` via an Activity reference -
  /// which is the root cause of the NullPointerException crash.
  ///
  /// Notification *delivery* (via [_plugin.show]) is unaffected because it
  /// goes through the NotificationManager system service, not the Activity.
  Future<void> initialize({bool isBackground = false}) async {
    if (_initialized) return;

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );

    const darwinSettings = DarwinInitializationSettings(
      // In background isolates there is no UI surface to present a dialog,
      // so request flags are intentionally left at their defaults (true)
      // here - but the permission call below is gated on !isBackground.
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: false,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
    );

    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );

    // -- Permission request ------------------------------------------------
    // Skipped in background mode: the Android permission dialog requires an
    // Activity context obtained via getSystemService(). In a Workmanager
    // isolate that context is null, causing:
    //   java.lang.NullPointerException: Attempt to invoke virtual method
    //   'getSystemService' on a null object reference
    //
    // The permission must have been granted during a foreground session
    // before the background task runs - which is guaranteed because MIRI
    // requests it on first launch.
    if (!isBackground && Platform.isAndroid) {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    }

    _initialized = true;
    debugPrint(
      '[NotificationService] Initialized '
      '(isBackground: $isBackground).',
    );
  }

  // --- Public API ------------------------------------------------------------

  /// Generic nudge - safe to call from both foreground and background.
  ///
  /// Uses [_plugin.show] which routes through NotificationManager, not
  /// through an Activity, so it works correctly in Workmanager isolates.
  Future<void> showNudge({required String title, required String body}) async {
    _assertInitialized();
    await _show(
      id: _genericNudgeNotificationId,
      title: title,
      body: body,
      importance: Importance.high,
    );
    debugPrint('[NotificationService] showNudge fired \u2192 "$title"');
  }

  /// PILOT-CONN-02 - the buddy's Bluetooth link dropped on its own.
  Future<void> showBuddyDisconnected() async {
    _assertInitialized();
    await _show(
      id: _buddyLinkNotificationId,
      title: 'MIRI Buddy disconnected',
      body: 'Check its power, then re-pair in the Buddy tab.',
      importance: Importance.high,
    );
  }

  /// Sends a context-aware nudge based on the user's current [AlignmentStatus].
  Future<void> sendSmartNudge(AlignmentStatus status) async {
    _assertInitialized();

    final payload = _buildNudgePayload(status);
    if (payload == null) return;

    await _show(
      id: _nudgeNotificationId,
      title: payload.title,
      body: payload.body,
      importance: _importanceForStatus(status),
    );

    debugPrint(
      '[NotificationService] Smart nudge \u2192 status=${status.name}',
    );
  }

  /// Celebrates when the user completes an aligned block.
  Future<void> sendAlignedCelebration(String blockLabel) async {
    _assertInitialized();
    await _show(
      id: _alignedNotificationId,
      title: 'Locked in. \u2726',
      body: '$blockLabel block completed with full alignment. MIRI sees you.',
      importance: Importance.defaultImportance,
    );
  }

  /// Delivers a prescriptive insight from the InsightEngine.
  Future<void> sendInsightNudge(String insight) async {
    _assertInitialized();
    await _show(
      id: _insightNotificationId,
      title: 'MIRI Insight',
      body: insight,
      importance: Importance.low,
    );
  }

  // --- Notification copy -----------------------------------------------------

  _NudgePayload? _buildNudgePayload(AlignmentStatus status) {
    switch (status) {
      case AlignmentStatus.distracted:
        return const _NudgePayload(
          title: 'Drift detected. \u25C8',
          body:
              'MIRI noticed a distraction. Ready to realign with your current intention?',
        );
      case AlignmentStatus.misaligned:
        return const _NudgePayload(
          title: 'Gentle check-in',
          body:
              "Your current activity doesn't match your schedule. One conscious breath, then back to the plan.",
        );
      case AlignmentStatus.partiallyAligned:
        return const _NudgePayload(
          title: 'Focus wavering',
          body:
              'You are close to your goal. A small nudge to keep you on track.',
        );
      default:
        return null;
    }
  }

  Importance _importanceForStatus(AlignmentStatus status) {
    switch (status) {
      case AlignmentStatus.distracted:
        return Importance.high;
      case AlignmentStatus.misaligned:
        return Importance.defaultImportance;
      default:
        return Importance.low;
    }
  }

  // --- Core show -------------------------------------------------------------

  Future<void> _show({
    required int id,
    required String title,
    required String body,
    Importance importance = Importance.defaultImportance,
  }) async {
    final androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDesc,
      importance: importance,
      priority: importance == Importance.high
          ? Priority.high
          : Priority.defaultPriority,
      color: const Color(0xFF3B7A07),
      enableLights: true,
      ledColor: const Color(0xFFA3E635),
      ledOnMs: 500,
      ledOffMs: 1000,
      styleInformation: BigTextStyleInformation(body),
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: false,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
    );

    await _plugin.show(id, title, body, details);
  }

  // --- Tap handler -----------------------------------------------------------

  void _onNotificationTapped(NotificationResponse response) {
    debugPrint('[NotificationService] Tapped: ${response.payload}');
  }

  // --- Helpers ---------------------------------------------------------------

  void _assertInitialized() {
    assert(
      _initialized,
      'NotificationService.initialize() must be called before sending nudges.',
    );
  }

  // --- Cancel helpers --------------------------------------------------------

  Future<void> cancelAll() => _plugin.cancelAll();
  Future<void> cancelNudge() => _plugin.cancel(_nudgeNotificationId);
  Future<void> cancelGenericNudge() =>
      _plugin.cancel(_genericNudgeNotificationId);

  // ===========================================================================
  // Wellness reminders - scheduled, daily-repeating self-care nudges
  // ===========================================================================
  // Water, meals, movement, and next-day prep. Unlike alignment nudges (which
  // fire reactively via show()), these are scheduled with zonedSchedule and
  // repeat daily at a wall-clock time. Gentle (default importance), and gated by
  // the CALLER on UserModel.preferenceNotificationsEnabled.
  //
  // Timezone: flutter_timezone is not a dependency and UserModel.timezone is
  // usually unset, so tz.local is derived from the device's UTC offset via an
  // Etc/GMT zone (exact for no-DST locales such as the pilot's). A valid IANA
  // [timezoneName] takes precedence when provided.

  static const String _wellnessChannelId = 'miri_wellness';
  static const String _wellnessChannelName = 'MIRI Wellness Reminders';
  static const String _wellnessChannelDesc =
      'Gentle reminders to drink water, eat, move, and prepare for tomorrow.';

  bool _tzReady = false;

  static const Map<String, int> _wellnessIds = <String, int>{
    'water_morning': 2001,
    'water_afternoon': 2002,
    'water_evening': 2003,
    'meal_breakfast': 2010,
    'meal_lunch': 2011,
    'meal_dinner': 2012,
    'exercise': 2020,
    'prep': 2030,
  };

  void _ensureTimezone({String? timezoneName}) {
    if (_tzReady) return;
    tzdata.initializeTimeZones();
    tz.Location? loc;
    if (timezoneName != null && timezoneName.isNotEmpty) {
      try {
        loc = tz.getLocation(timezoneName);
      } catch (_) {
        /* fall through to offset-based */
      }
    }
    if (loc == null) {
      // Etc/GMT signs are inverted: UTC+8 -> 'Etc/GMT-8'.
      final hours = DateTime.now().timeZoneOffset.inHours;
      final name = 'Etc/GMT${hours <= 0 ? '+' : '-'}${hours.abs()}';
      try {
        loc = tz.getLocation(name);
      } catch (_) {
        loc = tz.UTC;
      }
    }
    tz.setLocalLocation(loc);
    _tzReady = true;
  }

  tz.TZDateTime _nextInstanceOf(int hour, int minute) {
    final now = tz.TZDateTime.now(tz.local);
    var scheduled = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      hour,
      minute,
    );
    if (!scheduled.isAfter(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  Future<void> _scheduleDaily({
    required int id,
    required int hour,
    required int minute,
    required String title,
    required String body,
  }) async {
    final androidDetails = AndroidNotificationDetails(
      _wellnessChannelId,
      _wellnessChannelName,
      channelDescription: _wellnessChannelDesc,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      color: const Color(0xFF3B7A07),
      styleInformation: BigTextStyleInformation(body),
    );
    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: false,
    );
    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
    );

    await _plugin.zonedSchedule(
      id,
      title,
      body,
      _nextInstanceOf(hour, minute),
      details,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  /// (Re)schedules the enabled wellness reminders. Idempotent - cancels existing
  /// wellness reminders first. Gate the call on preferenceNotificationsEnabled.
  Future<void> scheduleWellnessReminders({
    bool water = true,
    bool meals = true,
    bool exercise = true,
    bool prep = true,
    String? timezoneName,
  }) async {
    _assertInitialized();
    _ensureTimezone(timezoneName: timezoneName);
    await cancelWellnessReminders();

    if (water) {
      await _scheduleDaily(
        id: _wellnessIds['water_morning']!,
        hour: 10,
        minute: 0,
        title: 'Hydration check',
        body: 'A glass of water now keeps your focus sharp.',
      );
      await _scheduleDaily(
        id: _wellnessIds['water_afternoon']!,
        hour: 14,
        minute: 0,
        title: 'Time for water',
        body: 'Midday refill \u2014 your brain is mostly water.',
      );
      await _scheduleDaily(
        id: _wellnessIds['water_evening']!,
        hour: 17,
        minute: 30,
        title: 'One more glass',
        body: 'Stay hydrated through the evening stretch.',
      );
    }

    if (meals) {
      await _scheduleDaily(
        id: _wellnessIds['meal_breakfast']!,
        hour: 8,
        minute: 0,
        title: 'Breakfast',
        body: 'Fuel up before the day starts.',
      );
      await _scheduleDaily(
        id: _wellnessIds['meal_lunch']!,
        hour: 12,
        minute: 0,
        title: 'Lunch break',
        body: 'Step away and eat \u2014 you will come back sharper.',
      );
      await _scheduleDaily(
        id: _wellnessIds['meal_dinner']!,
        hour: 18,
        minute: 30,
        title: 'Dinner',
        body: 'Wind down the workday with a proper meal.',
      );
    }

    if (exercise) {
      await _scheduleDaily(
        id: _wellnessIds['exercise']!,
        hour: 16,
        minute: 30,
        title: 'Move a little',
        body: 'A short walk or stretch resets your attention.',
      );
    }

    if (prep) {
      await _scheduleDaily(
        id: _wellnessIds['prep']!,
        hour: 20,
        minute: 30,
        title: 'Prep for tomorrow',
        body: 'Pack your bag and glance at tomorrow\u2019s schedule.',
      );
    }

    debugPrint(
      '[NotificationService] Wellness reminders scheduled '
      '(water:$water meals:$meals exercise:$exercise prep:$prep).',
    );
  }

  /// Cancels all wellness reminders. Leaves alignment nudges untouched.
  Future<void> cancelWellnessReminders() async {
    for (final id in _wellnessIds.values) {
      await _plugin.cancel(id);
    }
  }
}

// --- Internal DTO -------------------------------------------------------------

class _NudgePayload {
  const _NudgePayload({required this.title, required this.body});
  final String title;
  final String body;
}

// lib/services/usage_service.dart
import 'dart:async';
import 'package:app_usage/app_usage.dart' as au;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/alignment_record.dart';

const _kChannel = 'com.example.ecm/usage_stats';
const _kGetUsage = 'getUsageStats';
const _kCheckPermission = 'checkPermission';
const _kOpenSettings = 'openUsageSettings';
const _kGetUsageEvents = 'getUsageEvents';

const _kNativeCallTimeout = Duration(seconds: 8);

// Packages excluded from the behavioural window: MIRI itself (observing the
// app is not a behaviour to classify) and transient system surfaces that
// never represent a student studying. Without this, the 5-min window while
// the user is looking at MIRI fills 100% with MIRI time -> whitelisted=0 ->
// model always reads Distracted, regardless of what just happened.
const Set<String> _kExcludedFromWindow = {
  'ph.edu.uc.miri',
  'com.android.systemui',
  // PILOT-02 - home screens. Time on the launcher is navigation, not
  // behaviour; left in, it counts as a non-whitelisted app, adds a distinct
  // app, and turns every Home press into two "switches". Add ONLY packages
  // confirmed on a pilot phone with:
  //   adb shell cmd package resolve-activity --brief \
  //     -a android.intent.action.MAIN -c android.intent.category.HOME
  'com.oppo.launcher', // OPPO ColorOS (CPH2037 - confirm with the command above)
  'com.sec.android.app.launcher', // Samsung One UI Home (SM-A1560)
  'com.android.launcher',
  'com.google.android.googlequicksearchbox',
};

// -----------------------------------------------------------------------------
// INV-04 - packages the STUDENT asked MIRI not to count
// -----------------------------------------------------------------------------
//
// WHY THIS EXISTS
// The inventory offers Study / Hobby / Entertainment, and every app has to be
// one of them. A period tracker and a sleep app are none of them: filing them
// under "where I lose track of time" is both wrong and a thing no student
// should be asked to do. Worse, their minutes landed in
// non_whitelisted_app_duration, so opening a health app pushed the window
// toward At-Risk.
//
// A category override cannot fix that. non_whitelisted is computed as
// (total - whitelisted), so an app only stops counting as distraction when it
// stops being in the window at all. Hence a second exclusion set, alongside
// the const one above, that AppInventoryService fills from the student's
// MiriAppClass.private picks.
//
// NOT PERSISTED HERE. The source of truth is the assignments JSON in
// SharedPreferences; AppInventoryService.hydrateRegistry() re-registers this
// set at every launch, exactly as it already does for category overrides. One
// store, one migration path.
final Set<String> _userExcludedPackages = <String>{};

/// Replaces the student's private set. Called by AppInventoryService on save
/// and at startup. Passing an empty set clears it.
void registerExcludedPackages(Set<String> packages) {
  _userExcludedPackages
    ..clear()
    ..addAll(packages);
  debugPrint(
    '[UsageService] private packages excluded from the window: '
    '${packages.length}',
  );
}

/// True when the student marked this app Private.
bool isUserExcludedPackage(String packageName) =>
    _userExcludedPackages.contains(packageName);

/// The single predicate the window builders consult. MIRI's own surfaces plus
/// whatever the student marked Private.
bool isExcludedFromWindow(String packageName) =>
    _kExcludedFromWindow.contains(packageName) ||
    _userExcludedPackages.contains(packageName);

// -----------------------------------------------------------------------------
// User-facing app filter (INV-01)
// -----------------------------------------------------------------------------
//
// One predicate consulted by BOTH the categorization inventory and the Reflect
// usage chart, so the two surfaces can never disagree about which apps exist.
// Previously the inventory dropped only UsageCategory.utilities, which let
// theme packs, input methods, wallpaper services and OEM background surfaces
// through - they all resolve to `unknown`, and none of them is a behaviour a
// student chooses.
//
// Order matters: the curated allowlist wins first, so com.android.chrome and
// com.google.android.keep survive the system prefixes below.
//
// DISPLAY ONLY. Feature extraction still sees whatever the platform reports,
// so whitelisted_app_duration and the 7-feature vector are unchanged - there is
// no train/serve skew introduced here.

const Set<String> _kNoiseKeywords = {
  'theme',
  'wallpaper',
  'launcher',
  'inputmethod',
  'keyboard',
  'systemui',
  'overlay',
  'provider',
  'packageinstaller',
  'setupwizard',
  'telecom',
  'telephony',
  'bluetooth',
  'storagemanager',
  'permissioncontroller',
  'carrier',
  'incallui',
  'emergency',
  'daemon',
  'framework',
  'securitycenter',
  'safetycenter',
  'appmanager', // MIRI-UX-12: OEM "Appmanager" showed in the Reflect donut
};

const List<String> _kSystemPrefixes = [
  'android',
  'com.android.',
  'com.google.android.gms',
  'com.google.android.gsf',
  'com.google.android.ext',
  'com.google.android.packageinstaller',
  'com.samsung.android.',
  'com.sec.android.',
  'com.oppo.',
  'com.coloros.',
  'com.heytap.',
  'com.realme.',
  'com.oplus.',
  'com.miui.',
  'com.xiaomi.',
  'com.vivo.',
  'com.bbk.',
  'com.transsion.',
  'com.mediatek.',
  'com.qualcomm.',
  'com.huawei.',
  'com.hihonor.',
];

/// True when [packageName] is an app a student would recognise and choose to
/// open. Used by AppInventoryService.loadCandidates() and the Reflect chart.
bool isUserFacingApp(String packageName, {String? appName}) {
  final pkg = packageName.toLowerCase();
  if (pkg.isEmpty) return false;

  // 1. MIRI itself, known transient surfaces, and anything the student marked
  //    Private (INV-04). This predicate feeds the Reflect chart and the
  //    analytics tab, so a private app disappears from those too - which is
  //    the point. AppInventoryService.loadCandidates() deliberately overrides
  //    this one case so the app stays listed and the choice stays reversible.
  if (isExcludedFromWindow(packageName)) return false;

  // 2. Curated allowlist wins - real apps that sit under a system prefix
  //    (Chrome, Keep, Gmail, YouTube, Docs...).
  if (_AppCategoryRegistry.knownUserApps.contains(packageName)) return true;
  if (pkg.startsWith('com.google.android.apps.')) return true;

  // 3. Obvious noise by name.
  for (final kw in _kNoiseKeywords) {
    if (pkg.contains(kw)) return false;
  }

  // 4. System / OEM namespaces.
  for (final prefix in _kSystemPrefixes) {
    if (pkg == prefix || pkg.startsWith(prefix)) return false;
  }

  // 5. No human-readable label is a strong background-service signal.
  if (appName != null) {
    final n = appName.trim();
    if (n.isEmpty || n == packageName || n.contains('.')) return false;
  }

  return true;
}

// -----------------------------------------------------------------------------
// User category overrides - public registration hook (C4)
// -----------------------------------------------------------------------------

void registerUserCategoryOverrides(Map<String, UsageCategory> overrides) {
  _AppCategoryRegistry._userOverrides
    ..clear()
    ..addAll(overrides);
  debugPrint(
    '[UsageService] user category overrides active: ${overrides.length}',
  );
}

// -----------------------------------------------------------------------------
// App Category Registry
// -----------------------------------------------------------------------------

abstract class _AppCategoryRegistry {
  static final Map<String, UsageCategory> _userOverrides =
      <String, UsageCategory>{};

  static const Map<String, UsageCategory> _exactPackageMap = {
    // -- Social ---------------------------------------------------------------
    'com.instagram.android': UsageCategory.social,
    'com.zhiliaoapp.musically': UsageCategory.social,
    'com.ss.android.ugc.trill': UsageCategory.social,
    'com.snapchat.android': UsageCategory.social,
    'com.twitter.android': UsageCategory.social,
    'com.X.android': UsageCategory.social,
    'com.facebook.katana': UsageCategory.social,
    'com.facebook.lite': UsageCategory.social,
    'com.reddit.frontpage': UsageCategory.social,
    'com.pinterest': UsageCategory.social,
    'com.tumblr': UsageCategory.social,
    'com.linkedin.android': UsageCategory.social,
    'com.BeReal.android': UsageCategory.social,
    'com.vkontakte.android': UsageCategory.social,

    // -- Entertainment --------------------------------------------------------
    'com.google.android.youtube': UsageCategory.entertainment,
    'com.netflix.mediaclient': UsageCategory.entertainment,
    'com.amazon.avod.thirdpartyclient': UsageCategory.entertainment,
    'com.disney.disneyplus': UsageCategory.entertainment,
    'com.hbo.hbonow': UsageCategory.entertainment,
    'com.spotify.music': UsageCategory.entertainment,
    'com.apple.android.music': UsageCategory.entertainment,
    'com.soundcloud.android': UsageCategory.entertainment,
    'com.twitch.android.app': UsageCategory.entertainment,
    'com.valve.android.steam': UsageCategory.entertainment,

    // -- Productive -----------------------------------------------------------
    'com.notion.id': UsageCategory.productive,
    'com.microsoft.office.word': UsageCategory.productive,
    'com.microsoft.office.excel': UsageCategory.productive,
    'com.microsoft.office.powerpoint': UsageCategory.productive,
    'com.microsoft.todos': UsageCategory.productive,
    'com.google.android.apps.docs': UsageCategory.productive,
    'com.google.android.apps.docs.editors.docs': UsageCategory.productive,
    'com.google.android.apps.docs.editors.sheets': UsageCategory.productive,
    'com.google.android.apps.docs.editors.slides': UsageCategory.productive,
    'com.google.android.apps.classroom': UsageCategory.productive,
    'com.google.android.apps.sheets': UsageCategory.productive,
    'com.google.android.apps.slides': UsageCategory.productive,
    'com.google.android.keep': UsageCategory.productive,
    'com.todoist.android.Todoist': UsageCategory.productive,
    'com.ticktick.task': UsageCategory.productive,
    'com.obsidian.md': UsageCategory.productive,
    'com.logseq.app': UsageCategory.productive,
    'com.evernote': UsageCategory.productive,
    'com.adobe.reader': UsageCategory.productive,
    'com.termux': UsageCategory.productive,
    'com.android.chrome': UsageCategory.productive,
    'com.coloros.browser': UsageCategory.productive,
    'com.oppo.browser': UsageCategory.productive,

    // -- Communicative --------------------------------------------------------
    'com.google.android.gm': UsageCategory.communicative,
    'com.google.android.apps.meetings': UsageCategory.communicative,
    'com.microsoft.office.outlook': UsageCategory.communicative,
    'org.telegram.messenger': UsageCategory.communicative,
    'com.whatsapp': UsageCategory.communicative,
    'com.discord': UsageCategory.communicative,
    'com.slack': UsageCategory.communicative,
    'com.microsoft.teams': UsageCategory.communicative,
    'us.zoom.videomeetings': UsageCategory.communicative,

    // -- Utilities ------------------------------------------------------------
    'com.google.android.apps.maps': UsageCategory.utilities,
    'com.google.android.calendar': UsageCategory.utilities,
    'com.android.settings': UsageCategory.utilities,
    'com.google.android.dialer': UsageCategory.utilities,
    'com.oppo.launcher': UsageCategory.utilities,
    'com.android.systemui': UsageCategory.utilities,
    'com.google.android.googlequicksearchbox': UsageCategory.utilities,
  };

  /// Packages explicitly curated as real, student-facing apps. Utilities are
  /// excluded - Settings and the dialer are mapped, but nobody categorises them.
  static Set<String> get knownUserApps => _exactPackageMap.entries
      .where((e) => e.value != UsageCategory.utilities)
      .map((e) => e.key)
      .toSet();

  static const List<(String, UsageCategory)> _prefixRules = [
    ('com.android', UsageCategory.utilities),
    ('com.samsung.android', UsageCategory.utilities),
    ('com.microsoft', UsageCategory.productive),
    ('com.adobe', UsageCategory.productive),
    ('com.oppo', UsageCategory.utilities),
    ('com.coloros', UsageCategory.utilities),
    ('com.heytap', UsageCategory.utilities),
    ('com.realme', UsageCategory.utilities),
  ];

  static UsageCategory? _fromAndroidCategory(int c) => switch (c) {
    0 => UsageCategory.entertainment,
    1 => UsageCategory.entertainment,
    2 => UsageCategory.entertainment,
    3 => UsageCategory.entertainment,
    4 => UsageCategory.social,
    5 => UsageCategory.social,
    6 => UsageCategory.utilities,
    7 => UsageCategory.productive,
    8 => UsageCategory.utilities,
    _ => null,
  };

  static UsageCategory resolve(String packageName, [int androidCategory = -1]) {
    final userChoice = _userOverrides[packageName];
    if (userChoice != null) return userChoice;

    final exact = _exactPackageMap[packageName];
    if (exact != null) return exact;

    final os = _fromAndroidCategory(androidCategory);
    if (os != null) return os;

    for (final (prefix, category) in _prefixRules) {
      if (packageName.startsWith(prefix)) return category;
    }

    final lower = packageName.toLowerCase();

    if (_containsAny(lower, ['coloros', 'oppo', 'heytap'])) {
      return UsageCategory.utilities;
    }
    if (_containsAny(lower, [
      'instagram',
      'tiktok',
      'twitter',
      'facebook',
      'snapchat',
      'reddit',
    ])) {
      return UsageCategory.social;
    }
    if (_containsAny(lower, [
      'youtube',
      'netflix',
      'spotify',
      'twitch',
      'game',
      'stream',
    ])) {
      return UsageCategory.entertainment;
    }
    if (_containsAny(lower, [
      'mail',
      'chat',
      'message',
      'meet',
      'zoom',
      'slack',
      'whatsapp',
    ])) {
      return UsageCategory.communicative;
    }
    if (_containsAny(lower, [
      'note',
      'todo',
      'task',
      'doc',
      'sheet',
      'notion',
      'work',
      'office',
    ])) {
      return UsageCategory.productive;
    }

    return UsageCategory.unknown;
  }

  static bool _containsAny(String source, List<String> keywords) =>
      keywords.any(source.contains);
}

// -----------------------------------------------------------------------------
// RawAppUsage
// -----------------------------------------------------------------------------

class RawAppUsage {
  const RawAppUsage({
    required this.packageName,
    required this.appName,
    required this.durationSeconds,
    required this.lastUsed,
    this.androidCategory = -1,
    this.isLaunchable = true,
  });

  final String packageName;
  final String appName;
  final int durationSeconds;
  final DateTime lastUsed;
  final int androidCategory;

  /// MIRI-INV-03 — the package has a launcher icon, i.e. the student can open
  /// it deliberately. Defaults true: only the native channel knows the answer,
  /// and an unknown must never hide a real app.
  final bool isLaunchable;

  int get durationMinutes => (durationSeconds / 60).round();

  UsageCategory get category =>
      _AppCategoryRegistry.resolve(packageName, androidCategory);

  AppUsageStat toAppUsageStat() => AppUsageStat(
    packageName: packageName,
    appName: appName,
    minutesUsed: durationMinutes,
    category: category,
  );
}

// -----------------------------------------------------------------------------
// WindowUsage
// -----------------------------------------------------------------------------

@immutable
class WindowUsage {
  const WindowUsage({
    required this.foregroundSecondsByPackage,
    required this.switchCount,
    required this.windowSeconds,
  });

  final Map<String, int> foregroundSecondsByPackage;
  final int switchCount;
  final int windowSeconds;

  int get totalForegroundSeconds =>
      foregroundSecondsByPackage.values.fold(0, (s, v) => s + v);

  Set<String> get distinctApps => foregroundSecondsByPackage.keys
      .where((k) => (foregroundSecondsByPackage[k] ?? 0) > 0)
      .toSet();

  static const WindowUsage empty = WindowUsage(
    foregroundSecondsByPackage: {},
    switchCount: 0,
    windowSeconds: 0,
  );
}

// -----------------------------------------------------------------------------
// UsageWindow
// -----------------------------------------------------------------------------

enum UsageWindow { lastFifteenMinutes, lastHour, today, last7Days }

/// Local midnight for the current calendar day.
DateTime _startOfToday() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

extension UsageWindowExtension on UsageWindow {
  Duration get duration {
    switch (this) {
      case UsageWindow.lastFifteenMinutes:
        return const Duration(minutes: 15);
      case UsageWindow.lastHour:
        return const Duration(hours: 1);
      case UsageWindow.today:
        // Was Duration(hours: now.hour + 1), which at 22:55 reached back to
        // 23:55 YESTERDAY and dragged last night's usage into today.
        return DateTime.now().difference(_startOfToday());
      case UsageWindow.last7Days:
        return const Duration(days: 7);
    }
  }

  int get maxMinutes {
    switch (this) {
      case UsageWindow.lastFifteenMinutes:
        return 15;
      case UsageWindow.lastHour:
        return 60;
      case UsageWindow.today:
        return DateTime.now()
            .difference(_startOfToday())
            .inMinutes
            .clamp(1, 24 * 60);
      case UsageWindow.last7Days:
        return 7 * 24 * 60;
    }
  }
}

// -----------------------------------------------------------------------------
// Permission
// -----------------------------------------------------------------------------

enum UsagePermissionStatus { granted, denied, unknown }

Future<bool> _isChannelAvailable() async {
  if (kIsWeb) return false;
  try {
    await UsageService._channel
        .invokeMethod<bool>(_kCheckPermission)
        .timeout(const Duration(seconds: 2));
    return true;
  } on MissingPluginException {
    return false;
  } catch (_) {
    return true;
  }
}

// -----------------------------------------------------------------------------
// UsageService
// -----------------------------------------------------------------------------

class UsageService {
  UsageService();
  static const _channel = MethodChannel(_kChannel);

  /// ISO-03 - how the most recent [fetchRawEventWindow] call was satisfied.
  /// Read by AlignmentService immediately after the await, so no other call
  /// can interleave. Defaults to events; only the background fallback sets
  /// plugin.
  UsageSource lastWindowSource = UsageSource.events;

  // -- Permission ------------------------------------------------------------

  Future<UsagePermissionStatus> checkPermission() async {
    if (kIsWeb) return UsagePermissionStatus.unknown;
    try {
      final granted = await _channel
          .invokeMethod<bool>(_kCheckPermission)
          .timeout(_kNativeCallTimeout);
      return (granted ?? false)
          ? UsagePermissionStatus.granted
          : UsagePermissionStatus.denied;
    } catch (_) {
      return UsagePermissionStatus.unknown;
    }
  }

  Future<void> openPermissionSettings() async {
    if (kIsWeb) return;
    try {
      await _channel
          .invokeMethod<void>(_kOpenSettings)
          .timeout(_kNativeCallTimeout);
    } catch (_) {}
  }

  // -- Primary: fetchRaw -----------------------------------------------------

  Future<List<RawAppUsage>> fetchRaw(UsageWindow window) async {
    if (kIsWeb) return const <RawAppUsage>[];

    final now = DateTime.now();
    final from = now.subtract(window.duration);

    final channelReady = await _isChannelAvailable();
    if (!channelReady) return _fetchViaPlugin(from, now);

    try {
      final rawList = await _channel
          .invokeMethod<List<dynamic>>(_kGetUsage, {
            'beginTime': from.millisecondsSinceEpoch,
            'endTime': now.millisecondsSinceEpoch,
          })
          .timeout(_kNativeCallTimeout);

      if (rawList != null && rawList.isNotEmpty) {
        final results =
            rawList
                .cast<Map<dynamic, dynamic>>()
                .map((item) {
                  final pkg = item['packageName'] as String? ?? '';
                  final totalMs = item['totalTimeInForeground'] as int? ?? 0;
                  if (totalMs < 100) return null;
                  return RawAppUsage(
                    packageName: pkg,
                    appName: _resolveAppName(
                      pkg,
                      item['appName'] as String? ?? '',
                    ),
                    durationSeconds: totalMs ~/ 1000,
                    lastUsed: DateTime.now(),
                    androidCategory: item['category'] as int? ?? -1,
                    isLaunchable: item['launchable'] as bool? ?? true,
                  );
                })
                .whereType<RawAppUsage>()
                .toList()
              ..sort((a, b) => b.durationSeconds.compareTo(a.durationSeconds));

        if (results.isNotEmpty) return results;
      }
    } catch (e) {
      debugPrint('[UsageService] fetchRaw via channel failed: $e');
    }

    return _fetchViaPlugin(from, now);
  }

  Future<List<RawAppUsage>> _fetchViaPlugin(DateTime from, DateTime now) async {
    try {
      final rawList = await au.AppUsage().getAppUsage(from, now);
      if (rawList.isEmpty) return const <RawAppUsage>[];

      final results =
          rawList
              .where((item) => item.packageName.isNotEmpty)
              .map((item) {
                final dynamic usageValue = item.usage;
                final totalMs = () {
                  if (usageValue is Duration) return usageValue.inMilliseconds;
                  if (usageValue is num) return usageValue.round();
                  return int.tryParse(usageValue?.toString() ?? '') ?? 0;
                }();
                if (totalMs < 100) return null;
                return RawAppUsage(
                  packageName: item.packageName,
                  appName: _resolveAppName(item.packageName, item.appName),
                  durationSeconds: totalMs ~/ 1000,
                  lastUsed: DateTime.now(),
                );
              })
              .whereType<RawAppUsage>()
              .toList()
            ..sort((a, b) => b.durationSeconds.compareTo(a.durationSeconds));

      return results;
    } catch (e) {
      debugPrint('[UsageService] _fetchViaPlugin error: $e');
      return const <RawAppUsage>[];
    }
  }

  // -- getUsageStatsForHour --------------------------------------------------

  Future<UsageStats?> getUsageStatsForHour(int hour) async {
    if (kIsWeb) return null;

    final channelReady = await _isChannelAvailable();
    if (!channelReady) return null;

    final now = DateTime.now();
    final hourStart = DateTime(now.year, now.month, now.day, hour);
    final hourEnd = hour == now.hour
        ? now
        : DateTime(now.year, now.month, now.day, hour, 59, 59);
    final windowMinutes = hourEnd.difference(hourStart).inMinutes.clamp(1, 60);

    try {
      final rawList = await _channel
          .invokeMethod<List<dynamic>>(_kGetUsage, {
            'beginTime': hourStart.millisecondsSinceEpoch,
            'endTime': hourEnd.millisecondsSinceEpoch,
          })
          .timeout(_kNativeCallTimeout);

      if (rawList == null || rawList.isEmpty) return null;

      final raw =
          rawList
              .cast<Map<dynamic, dynamic>>()
              .map((item) {
                final pkg = item['packageName'] as String? ?? '';
                final totalMs = item['totalTimeInForeground'] as int? ?? 0;
                if (totalMs < 100) return null;
                return RawAppUsage(
                  packageName: pkg,
                  appName: _resolveAppName(
                    pkg,
                    item['appName'] as String? ?? '',
                  ),
                  durationSeconds: totalMs ~/ 1000,
                  lastUsed: DateTime.now(),
                  androidCategory: item['category'] as int? ?? -1,
                );
              })
              .whereType<RawAppUsage>()
              .toList()
            ..sort((a, b) => b.durationSeconds.compareTo(a.durationSeconds));

      if (raw.isEmpty) return null;
      return _buildSnapshot(raw, hourStart, windowCapMinutes: windowMinutes);
    } catch (e) {
      debugPrint('[UsageService] getUsageStatsForHour error: $e');
      return null;
    }
  }

  // -- REMOVED (COR-06): getLiveSnapshot / getDominantCategory ---------------
  //
  // Both methods summed CUMULATIVE queryUsageStats totals (via fetchRaw)
  // against a 15/60-minute window - the exact train/serve-skew defect that
  // was fixed on the audit path by fetchRawEventWindow (V9) and on the live
  // ML path by fetchEventWindow. They had no remaining callers; leaving them
  // in place was an invitation for a future caller (or a code-walkthrough
  // panelist) to reintroduce the skew. Window-scoped consumers must use
  // fetchEventWindow / fetchRawEventWindow.

  // -- getCategoryBreakdown --------------------------------------------------

  Future<Map<UsageCategory, int>> getCategoryBreakdown(
    UsageWindow window,
  ) async {
    final raw = await fetchRaw(window);
    final breakdown = <UsageCategory, int>{};
    for (final app in raw) {
      breakdown[app.category] =
          (breakdown[app.category] ?? 0) + app.durationMinutes;
    }
    return breakdown;
  }

  /// Window-scoped usage for the REPORTING path (AlignmentService audits).
  ///
  /// BG-01 - the UsageEvents API lives on the MethodChannel registered in
  /// MainActivity.configureFlutterEngine(). The WorkManager background isolate
  /// never creates a MainActivity, so that channel does not exist there:
  /// _isChannelAvailable() returned false, fetchEventWindow() returned
  /// WindowUsage.empty, and _fetchUsageSafe() could not tell "device was idle"
  /// apart from "could not read", so every scheduled audit wrote the
  /// No-Activity sentinel and skipped the Firestore write.
  ///
  /// The app_usage plugin IS registered in that isolate (it is listed in
  /// GeneratedPluginRegistrant, same as flutter_blue_plus), so it serves as the
  /// background fallback.
  ///
  /// REPORTING ONLY. MLService calls fetchEventWindow() directly and still
  /// receives WindowUsage.empty when the channel is missing, so no
  /// plugin-derived cumulative total ever reaches the 7-feature vector -
  /// train/serve parity is untouched. Plugin totals are also clamped to the
  /// window length, since queryUsageStats buckets can overhang the interval.
  Future<List<RawAppUsage>> fetchRawEventWindow(UsageWindow window) async {
    final w = await fetchEventWindow(window.duration);

    if (w.foregroundSecondsByPackage.isNotEmpty) {
      lastWindowSource = UsageSource.events;
      final now = DateTime.now();
      final entries = w.foregroundSecondsByPackage.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      return entries
          .where((e) => e.value > 0)
          .map(
            (e) => RawAppUsage(
              packageName: e.key,
              appName: _resolveAppName(e.key, null),
              durationSeconds: e.value,
              lastUsed: now,
            ),
          )
          .toList();
    }

    // Empty AND the channel answered => the device genuinely was idle.
    if (await _isChannelAvailable()) {
      lastWindowSource = UsageSource.events;
      return const <RawAppUsage>[];
    }

    lastWindowSource = UsageSource.plugin;

    final now = DateTime.now();
    final from = now.subtract(window.duration);
    final windowSeconds = window.duration.inSeconds;

    final fallback = <RawAppUsage>[];
    for (final r in await _fetchViaPlugin(from, now)) {
      if (isExcludedFromWindow(r.packageName)) continue;   // INV-04
      final secs = r.durationSeconds.clamp(0, windowSeconds);
      if (secs <= 0) continue;
      fallback.add(
        RawAppUsage(
          packageName: r.packageName,
          appName: r.appName,
          durationSeconds: secs,
          lastUsed: r.lastUsed,
          androidCategory: r.androidCategory,
        ),
      );
    }
    fallback.sort((a, b) => b.durationSeconds.compareTo(a.durationSeconds));

    debugPrint(
      '[UsageService] fetchRawEventWindow: channel unavailable '
      '(background isolate) - app_usage fallback returned '
      '${fallback.length} entries over ${window.duration.inMinutes} min',
    );
    return fallback;
  }

  // -- Snapshot builders -----------------------------------------------------

  UsageStats _buildSnapshot(
    List<RawAppUsage> raw,
    DateTime timestamp, {
    int? windowCapMinutes,
  }) {
    if (raw.isEmpty) return _emptySnapshot(timestamp: timestamp);

    final totalSeconds = raw.fold<int>(0, (s, a) => s + a.durationSeconds);
    final rawMinutes = (totalSeconds / 60).round();
    final totalMinutes = windowCapMinutes != null
        ? rawMinutes.clamp(0, windowCapMinutes)
        : rawMinutes.clamp(0, 60);

    final categoryTime = <UsageCategory, int>{};
    for (final app in raw) {
      categoryTime[app.category] =
          (categoryTime[app.category] ?? 0) + app.durationSeconds;
    }
    final dominantEntry = categoryTime.entries.reduce(
      (a, b) => a.value > b.value ? a : b,
    );

    debugPrint(
      '[UsageService] Snapshot \u2014 Dominant: ${dominantEntry.key} '
      '(${dominantEntry.value}s) | Total: ${totalMinutes}m',
    );

    return UsageStats(
      timestamp: timestamp,
      totalScreenMinutes: totalMinutes,
      topApps: raw.take(5).map((r) => r.toAppUsageStat()).toList(),
      category: dominantEntry.key,
    );
  }

  UsageStats _emptySnapshot({DateTime? timestamp}) => UsageStats(
    timestamp: timestamp ?? DateTime.now(),
    totalScreenMinutes: 0,
    topApps: const [],
    category: UsageCategory.unknown,
  );

  // -- Helpers ---------------------------------------------------------------

  /// INV-02 — packages whose id tells the student nothing. Every entry here is
  /// an app whose PackageManager label is commonly unreachable on Android 11+
  /// AND whose tail segment is a codename. Cheap, offline, no permission.
  static const Map<String, String> _kKnownAppNames = <String, String>{
    'com.facebook.katana': 'Facebook',
    'com.facebook.lite': 'Facebook Lite',
    'com.facebook.orca': 'Messenger',
    'com.facebook.mlite': 'Messenger Lite',
    'com.instagram.android': 'Instagram',
    'com.instagram.lite': 'Instagram Lite',
    'com.zhiliaoapp.musically': 'TikTok',
    'com.ss.android.ugc.trill': 'TikTok',
    'com.google.android.youtube': 'YouTube',
    'com.google.android.apps.youtube.music': 'YouTube Music',
    'com.google.android.googlequicksearchbox': 'Google',
    'com.android.chrome': 'Chrome',
    'com.google.android.gm': 'Gmail',
    'com.google.android.apps.docs': 'Google Drive',
    'com.google.android.apps.docs.editors.docs': 'Google Docs',
    'com.google.android.apps.docs.editors.sheets': 'Google Sheets',
    'com.google.android.apps.docs.editors.slides': 'Google Slides',
    'com.google.android.apps.classroom': 'Google Classroom',
    'com.google.android.calendar': 'Google Calendar',
    'com.google.android.keep': 'Google Keep',
    'com.google.android.apps.tachyon': 'Google Meet',
    'com.microsoft.office.word': 'Word',
    'com.microsoft.office.excel': 'Excel',
    'com.microsoft.office.powerpoint': 'PowerPoint',
    'com.microsoft.office.onenote': 'OneNote',
    'com.microsoft.office.outlook': 'Outlook',
    'com.microsoft.teams': 'Microsoft Teams',
    'cn.wps.moffice_eng': 'WPS Office',
    'com.adobe.reader': 'Adobe Acrobat',
    'com.canva.editor': 'Canva',
    'com.notion.id': 'Notion',
    'com.quizlet.quizletandroid': 'Quizlet',
    'com.duolingo': 'Duolingo',
    'com.whatsapp': 'WhatsApp',
    'com.viber.voip': 'Viber',
    'org.telegram.messenger': 'Telegram',
    'com.discord': 'Discord',
    'com.snapchat.android': 'Snapchat',
    'com.twitter.android': 'X',
    'com.reddit.frontpage': 'Reddit',
    'com.pinterest': 'Pinterest',
    'com.linkedin.android': 'LinkedIn',
    'com.spotify.music': 'Spotify',
    'com.netflix.mediaclient': 'Netflix',
    'com.shopee.ph': 'Shopee',
    'com.lazada.android': 'Lazada',
    'com.mobile.legends': 'Mobile Legends',
    'com.roblox.client': 'Roblox',
    'org.mozilla.firefox': 'Firefox',
    'com.brave.browser': 'Brave',
    'com.opera.mini.native': 'Opera Mini',
  };

  /// Resolution order: real platform label -> curated map -> humanised id.
  ///
  /// The old implementation capitalised the last dotted segment, which turned
  /// com.facebook.katana into "Katana" and shipped that straight into the
  /// inventory screen. A label is only trusted when it is non-empty, differs
  /// from the package id, and does not itself look like a package id.
  String _resolveAppName(String packageName, String? rawName) {
    final pkg = packageName.trim();
    if (pkg.isEmpty) return pkg;

    final raw = rawName?.trim() ?? '';
    if (raw.isNotEmpty && raw != pkg && !raw.contains('.')) return raw;

    final known = _kKnownAppNames[pkg];
    if (known != null) return known;

    return _humanisePackageId(pkg);
  }

  /// Last resort. Picks the most meaningful segment (skipping generic tails
  /// like `.android` / `.app` / `.client`), splits camelCase, title-cases it.
  String _humanisePackageId(String pkg) {
    const generic = <String>{
      'android', 'app', 'apps', 'mobile', 'client', 'main', 'ui', 'pro',
      'free', 'lite', 'beta', 'release', 'prod', 'activity', 'core',
    };

    final parts = pkg.split('.').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return pkg;

    var segment = parts.last;
    if (parts.length >= 2 && generic.contains(segment.toLowerCase())) {
      segment = parts[parts.length - 2];
    }
    if (parts.length >= 3 && segment.length <= 2) segment = parts[1];

    final spaced = segment
        .replaceAll('_', ' ')
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (m) => '${m[1]} ${m[2]}',
        )
        .trim();
    if (spaced.isEmpty) return pkg;

    return spaced
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + w.substring(1))
        .join(' ');
  }

  // -- Event-window API (window-accurate, for the ML feature vector) -----------

  UsageCategory categoryFor(String packageName) =>
      _AppCategoryRegistry.resolve(packageName);

  /// Reconstructs window-accurate foreground usage for the last [window] using
  /// the UsageEvents stream. Pairs MOVE_TO_FOREGROUND (1) / MOVE_TO_BACKGROUND
  /// (2) events to compute true per-app foreground seconds and the real number
  /// of app switches *inside* the window.
  ///
  /// Degrades gracefully: returns [WindowUsage.empty] on web, when the channel
  /// is unavailable, or on any error - callers then observe "no recent
  /// activity" exactly as they would on an idle device.
  Future<WindowUsage> fetchEventWindow(Duration window) async {
    if (kIsWeb) return WindowUsage.empty;

    final channelReady = await _isChannelAvailable();
    if (!channelReady) return WindowUsage.empty;

    final now = DateTime.now();
    final start = now.subtract(window);

    const lookbackPadding = Duration(minutes: 10);
    final queryStart = start.subtract(lookbackPadding);

    final startMs = start.millisecondsSinceEpoch;
    final queryStartMs = queryStart.millisecondsSinceEpoch;
    final nowMs = now.millisecondsSinceEpoch;

    List<dynamic>? rawEvents;
    try {
      rawEvents = await _channel
          .invokeMethod<List<dynamic>>(_kGetUsageEvents, {
            'beginTime': queryStartMs,
            'endTime': nowMs,
          })
          .timeout(_kNativeCallTimeout);
    } catch (e) {
      debugPrint('[UsageService] fetchEventWindow channel error: $e');
      return WindowUsage.empty;
    }

    if (rawEvents == null || rawEvents.isEmpty) {
      return WindowUsage(
        foregroundSecondsByPackage: const {},
        switchCount: 0,
        windowSeconds: window.inSeconds,
      );
    }

    // Normalise + sort ascending by timestamp.
    //
    // COR-03 FIX (ordering) - Dart's List.sort is NOT stable, and every
    // pre-window event is clamped to the identical startMs, so a bare
    // ts-only comparator could reorder a clamped bg event ahead of its fg
    // event nondeterministically. Tiebreaker: at equal timestamps, order by
    // eventType ascending - fg (1) before bg (2) - which matches the only
    // physically possible sequence for events collapsed onto the window edge
    // (the foreground entry necessarily preceded the background exit).
    final events =
        rawEvents
            .cast<Map<dynamic, dynamic>>()
            .map((m) {
              return (
                pkg: m['packageName'] as String? ?? '',
                type: m['eventType'] as int? ?? 0,
                ts: (m['timeStamp'] as int? ?? 0).clamp(startMs, nowMs),
                // MIRI-DEFENSE-T4 - which screen of the app (activity).
                // Empty on builds whose native side does not send it.
                cls: m['className'] as String? ?? '',
              );
            })
            .where(
              // INV-04 - private apps never enter the feature vector.
              (e) => e.pkg.isNotEmpty && !isExcludedFromWindow(e.pkg),
            )
            .toList()
          ..sort((a, b) {
            final t = a.ts.compareTo(b.ts);
            return t != 0 ? t : a.type.compareTo(b.type);
          });

    const fg = 1; // MOVE_TO_FOREGROUND / ACTIVITY_RESUMED
    const bg = 2; // MOVE_TO_BACKGROUND / ACTIVITY_PAUSED

    final foreground = <String, int>{};
    var switches = 0;
    String? curPkg;
    int? curStartMs;
    String? lastFgPkg;
    // MIRI-DEFENSE-T4 - screens (activities) of curPkg that are resumed.
    final resumed = <String>{};

    void close(int endMs) {
      if (curPkg != null && curStartMs != null) {
        final secs = ((endMs - curStartMs!) / 1000).round();
        if (secs > 0) {
          foreground[curPkg!] = (foreground[curPkg!] ?? 0) + secs;
        }
      }
      curPkg = null;
      curStartMs = null;
    }

    for (final e in events) {
      if (e.type == fg) {
        // FOREGROUND-TIME FIX - a repeat resume of the SAME package (Chrome
        // fires ACTIVITY_RESUMED per tab/activity, and many apps re-resume on
        // dialogs or config changes) previously reset curStartMs WITHOUT
        // closing the open interval, silently discarding every second already
        // accumulated since the last resume. Symptom: window occupancy drifted
        // down (278s -> 248s -> 238s of 300s) while the user sat in a single
        // app the whole time, which under-reported whitelisted_app_duration
        // (model feature [1]) and biased inference away from Deep/Shallow Work.
        //
        // Only re-anchor curStartMs when the foreground package ACTUALLY
        // changes; a same-package resume is a no-op for accounting.
        if (curPkg != e.pkg) {
          if (curPkg != null) close(e.ts);
          curPkg = e.pkg;
          curStartMs = e.ts;
          resumed.clear();
        }
        resumed.add(e.cls);
        // Count a switch only when the foregrounded app differs from the
        // previously foregrounded one, AND the transition actually happened
        // inside the window (COR-03 FIX: events clamped onto startMs are
        // pre-window history from the lookback padding - they seed lastFgPkg
        // for continuity but must not inflate the window's switch rate,
        // which is model feature [4]).
        if (lastFgPkg != null && lastFgPkg != e.pkg && e.ts > startMs) {
          switches++;
        }
        lastFgPkg = e.pkg;
      } else if (e.type == bg) {
        // MIRI-DEFENSE-T4 - on-device demo run, Nov 30. After switching
        // Facebook -> YouTube (or Facebook -> Chrome) MIRI showed the grey
        // "no reading" face for 2-4 minutes while the student sat in the
        // study app. Two pairing mistakes made the study app vanish from the
        // window until its NEXT resume:
        //   1. Android often logs the old app's PAUSED in the same
        //      millisecond as (or just after) the new app's RESUMED. That
        //      late background event of the OLD app closed the NEW app's
        //      interval. An app that is not the current one has already been
        //      closed when the current one came forward, so its background
        //      event is now ignored.
        //   2. Inside one app, one screen pausing (a video page handing over
        //      to the player, a Chrome tab) closed the whole app although
        //      another screen of it was still resumed. The interval now
        //      closes only when the app has no resumed screen left.
        if (curPkg == e.pkg) {
          // A screen we saw resume is pausing: keep the app open only while
          // another of its screens is still resumed. A pause we cannot match
          // to a resume closes the app, exactly as before (never over-count).
          if (resumed.remove(e.cls) && resumed.isNotEmpty) continue;
          close(e.ts);
        } else if (curPkg == null) {
          final secs = ((e.ts - startMs) / 1000).round();
          if (secs > 0) {
            foreground[e.pkg] = (foreground[e.pkg] ?? 0) + secs;
          }
          lastFgPkg ??= e.pkg;
        }
        // else: a late background event of an app that already lost the
        // foreground - nothing to close.
      }
    }
    close(nowMs);

    return WindowUsage(
      foregroundSecondsByPackage: foreground,
      switchCount: switches,
      windowSeconds: window.inSeconds,
    );
  }

  UsageStats windowToUsageStats(WindowUsage w) {
    if (w.foregroundSecondsByPackage.isEmpty) {
      return UsageStats(
        timestamp: DateTime.now(),
        totalScreenMinutes: 0,
        topApps: const [],
        category: UsageCategory.unknown,
      );
    }

    final categoryTime = <UsageCategory, int>{};
    final entries = w.foregroundSecondsByPackage.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    for (final e in entries) {
      final cat = _AppCategoryRegistry.resolve(e.key);
      categoryTime[cat] = (categoryTime[cat] ?? 0) + e.value;
    }
    final dominant = categoryTime.entries
        .reduce((a, b) => a.value > b.value ? a : b)
        .key;

    final topApps = entries.take(5).map((e) {
      return AppUsageStat(
        packageName: e.key,
        appName: _resolveAppName(e.key, null),
        minutesUsed: (e.value / 60).round(),
        category: _AppCategoryRegistry.resolve(e.key),
      );
    }).toList();

    return UsageStats(
      timestamp: DateTime.now(),
      totalScreenMinutes: (w.totalForegroundSeconds / 60).round().clamp(0, 60),
      topApps: topApps,
      category: dominant,
    );
  }
}


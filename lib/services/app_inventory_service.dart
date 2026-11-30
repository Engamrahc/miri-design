// lib/services/app_inventory_service.dart
//
// MIRI - Usage-Derived App Inventory & Categorization
// -----------------------------------------------------------------------------
// PURPOSE
//   Lets the student classify the apps they ACTUALLY use into three intent
//   buckets - Study / Hobby / Entertainment - during calibration (and later
//   from Settings). The classification has two downstream effects:
//
//     1. It writes a *user override map* (packageName -> UsageCategory) that
//        `_AppCategoryRegistry.resolve()` consults BEFORE its built-in
//        heuristics (see the surgical patch to usage_service.dart). Every
//        feature that flows through `resolve()` - `whitelisted_app_duration`,
//        the analytics category breakdown, the live focus classifier - then
//        inherits the student's own ground truth instead of a keyword guess.
//
//     2. It promotes the "Study" set to the default session whitelist
//        (the `whitelisted_apps` SharedPreferences key that SessionStartScreen
//        reads). A calibrated student can therefore start a focus session in a
//        few taps with a sensible whitelist already populated.
//
// PRIVACY POSTURE (defensible at the defense)
//   We never enumerate the full installed-app list, and therefore never request
//   the QUERY_ALL_PACKAGES permission. The candidate list is derived purely
//   from apps the student has *opened* in the last 7 days, read through the
//   usage-access grant the app already holds (`UsageService.fetchRaw`). Apps the
//   student never opens never surface - and, being absent from the feature
//   window, are irrelevant to the model regardless.
//
// TRAIN/SERVE PARITY
//   This file changes INPUT QUALITY only. The 7-feature vector, its canonical
//   order, the RobustScaler parameters, and the trained TFLite artifact are all
//   untouched. We are sharpening `whitelisted_app_duration`, not altering the
//   model contract.
// -----------------------------------------------------------------------------

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/alignment_record.dart';
import 'dual_purpose_apps.dart'; // MIRI-DEFENSE-B1
import 'system_bridge.dart'; // MIRI-UX-15
import 'system_bridge_content.dart'; // MIRI-UX-15
import 'usage_service.dart';

/// C4 FIX - Forwarder to the registry's real override hook.
///
/// The previous implementation stored overrides in a library-private map in
/// THIS file, which `_AppCategoryRegistry.resolve()` (a different library)
/// could never see - Dart `_` symbols do not cross file boundaries, so the
/// documented "resolver consults the override map" behaviour never existed.
/// The map now lives inside the registry (usage_service.dart) behind
/// [registerUserCategoryOverrides]; this shim keeps the existing call sites
/// in saveAssignments()/hydrateRegistry() unchanged.
void registerAppCategoryOverrides(Map<String, UsageCategory> overrides) {
  registerUserCategoryOverrides(overrides);
}

// -----------------------------------------------------------------------------
// MiriAppClass - the student-facing intent bucket
//
// Three buckets only. This is deliberately coarser than the internal
// `UsageCategory` enum because the student is answering a behavioural question
// ("why do you open this?"), not a taxonomic one. The mapping to UsageCategory
// is defined in [MiriAppClassX.toUsageCategory].
// -----------------------------------------------------------------------------

// INV-04 - `private` appended LAST so no previously persisted ordinal shifts.
// Serialisation is by name regardless (see storageKey), so an existing
// assignments JSON written before this change still parses unchanged.
// GRAY-01 - `flexible` appended LAST, after `private`, for the same reason
// INV-04 appended private last: MiriAppClass.storageKey is `name` and
// fromStorageKey() loops values, so ordinals never reach disk - but the
// onboarding screen renders one button per MiriAppClass.values, in order, so
// appending keeps the three original buttons where the student expects them.
enum MiriAppClass { study, hobby, entertainment, private, flexible }

extension MiriAppClassX on MiriAppClass {
  /// Short label shown on the choice buttons.
  String get label => switch (this) {
    MiriAppClass.study => 'Study',
    MiriAppClass.hobby => 'Hobby',
    MiriAppClass.entertainment => 'Entertainment',
    MiriAppClass.private => 'Private',
    // GRAY-02 - inherits the wording of the old B18 button, because that is
    // the phrase students actually recognise for a dual-use app. The
    // difference is that this one is wired to something.
    MiriAppClass.flexible => 'It depends',
  };

  String get emoji => switch (this) {
    MiriAppClass.study => '\u{1F4DA}',
    MiriAppClass.hobby => '\u{1F3AE}',
    MiriAppClass.entertainment => '\u{1F37F}',
    MiriAppClass.private => '\u{1F512}',
    MiriAppClass.flexible => '\u{1F937}',
  };

  /// One-line rationale shown under the label so the student understands the
  /// behavioural consequence of each choice.
  String get description => switch (this) {
    MiriAppClass.study => 'Helps me get work done',
    MiriAppClass.hobby => 'A break I choose on purpose',
    MiriAppClass.entertainment => 'Where I lose track of time',
    // Deliberately says nothing about what the app is for. The student does
    // not owe MIRI a reason, and the copy must not imply one is expected.
    MiriAppClass.private => 'Don\u2019t count this at all',
    // MIRI-UX-15 - the one line of consent for title reading.
    MiriAppClass.flexible =>
      'Sometimes study, sometimes not. MIRI reads the page or video title '
          'to tell, never what you type',
  };

  /// True only for Study. Study apps form the default focus-session whitelist
  /// and are the only bucket that contributes to `whitelisted_app_duration`.
  ///
  /// INV-04: private is not whitelisted either - but unlike Hobby and
  /// Entertainment it does not count as non-whitelisted time, because the
  /// package never reaches the window at all. See [isPrivate].
  bool get isWhitelisted => this == MiriAppClass.study;

  /// INV-04 - the student asked MIRI not to count this app. Its foreground
  /// time is dropped before the 7-feature vector is built, so it can neither
  /// raise nor lower a focus verdict, and it is hidden from the Reflect chart.
  bool get isPrivate => this == MiriAppClass.private;

  /// GRAY-01 - the student uses this app for both study and leisure, so its
  /// package name carries no information about intent. Its foreground seconds
  /// are attributed to whitelisted_app_duration or
  /// non_whitelisted_app_duration per window, from the live ContentVerdict,
  /// in MLService._buildRawFeatures. Note it is deliberately NOT whitelisted:
  /// [isWhitelisted] stays Study-only, so a flexible app never reaches the
  /// standing whitelist and can never be counted as study without a content
  /// verdict saying so.
  bool get isFlexible => this == MiriAppClass.flexible;

  /// Projection onto the internal taxonomy used by `_AppCategoryRegistry`.
  ///
  /// Hobby and Entertainment both project to `entertainment` because the model
  /// only distinguishes whitelisted (productive) from non-whitelisted screen
  /// time; the Study/Hobby/Entertainment distinction is retained separately in
  /// the override store purely for the analytics surfaces and UX.
  UsageCategory toUsageCategory() => switch (this) {
    MiriAppClass.study => UsageCategory.productive,
    MiriAppClass.hobby => UsageCategory.entertainment,
    MiriAppClass.entertainment => UsageCategory.entertainment,
    // INV-04 - never actually registered as an override (see
    // _toCategoryOverrides, which drops private). This branch exists only to
    // keep the switch exhaustive. `unknown` is the honest value: MIRI is not
    // classifying this app, it is ignoring it.
    MiriAppClass.private => UsageCategory.unknown,
    // GRAY-01 - like private, never actually registered as an override (see
    // _toCategoryOverrides). `unknown` is the honest value: the whole point
    // of this class is that the package does NOT determine the category.
    MiriAppClass.flexible => UsageCategory.unknown,
  };

  /// Stable string used for JSON persistence (never localise this).
  String get storageKey => name;

  static MiriAppClass? fromStorageKey(String? key) {
    if (key == null) return null;
    for (final c in MiriAppClass.values) {
      if (c.name == key) return c;
    }
    return null;
  }
}

// -----------------------------------------------------------------------------
// AppInventoryEntry - one row in the categorization UI
//
// Immutable. The screen tracks the student's selections in a separate
// Map<packageName, MiriAppClass>; this object only describes the candidate.
// -----------------------------------------------------------------------------

@immutable
class AppInventoryEntry {
  const AppInventoryEntry({
    required this.packageName,
    required this.appName,
    required this.minutesUsed7d,
    required this.suggested,
  });

  final String packageName;
  final String appName;

  /// Total foreground minutes over the trailing 7-day window. Drives ordering
  /// (most-used first) and the "you spent ~Nh here this week" hint.
  final int minutesUsed7d;

  /// A pre-selected best guess so the student usually only has to *confirm*.
  /// Derived from the heuristic registry category, or from a previously saved
  /// assignment when re-running the inventory from Settings.
  final MiriAppClass? suggested;

  /// Human-friendly weekly time, e.g. "3h 20m" or "45m".
  String get weeklyUsageLabel {
    final h = minutesUsed7d ~/ 60;
    final m = minutesUsed7d % 60;
    if (h <= 0) return '${m}m this week';
    if (m == 0) return '${h}h this week';
    return '${h}h ${m}m this week';
  }
}

// -----------------------------------------------------------------------------
// AppInventoryService
// -----------------------------------------------------------------------------

class AppInventoryService {
  AppInventoryService();

  /// JSON map { packageName: MiriAppClass.name }. Versioned so a future schema
  /// change can migrate cleanly instead of silently mis-parsing.
  static const String _kOverridesKey = 'miri_app_overrides_v1';

  /// Must match the literal SessionStartScreen writes/reads. Kept as a literal
  /// here (not an import) precisely because that screen also hardcodes it.
  static const String _kWhitelistedAppsKey = 'whitelisted_apps';

  /// GRAY-01 - read by MLService._SessionContext.load(). A separate list
  /// rather than a flag inside the overrides blob, so the ML path needs one
  /// getStringList and no JSON decode on every window.
  static const String _kFlexibleAppsKey = 'flexible_apps';

  /// Apps below this 7-day total are dropped from the categorization list. Two
  /// minutes over a week filters out incidental/system launches without hiding
  /// anything the student meaningfully uses.
  static const int _kMinMinutesToShow = 5;

  // -- Read: build the candidate list -----------------------------------------

  /// Returns the apps worth categorizing, most-used first.
  ///
  /// Pipeline: 7-day usage -> drop empty/utility/system noise -> aggregate by
  /// package -> drop sub-threshold -> sort desc -> attach a [MiriAppClass.suggested]
  /// best guess (saved assignment first, heuristic category second) -> cap at top 20.
  Future<List<AppInventoryEntry>> loadCandidates(UsageService usage) async {
    if (kIsWeb) return const <AppInventoryEntry>[];

    final List<RawAppUsage> raw;
    try {
      raw = await usage.fetchRaw(UsageWindow.last7Days);
    } catch (e) {
      debugPrint('[AppInventoryService] fetchRaw(last7Days) failed: $e');
      return const <AppInventoryEntry>[];
    }

    final saved = await loadAssignments();

    // Aggregate by package: fetchRaw is usually one row per package for a
    // window, but we sum defensively in case the platform splits sessions.
    final Map<String, _Agg> byPackage = <String, _Agg>{};
    for (final app in raw) {
      final pkg = app.packageName;
      if (pkg.isEmpty) continue;

      // Drop pure system/utility surfaces (settings, dialer, launcher, etc.).
      // These are never a focus signal and only add friction to the flow.
      // `app.category` runs the heuristic resolver, which already maps them.
      // INV-01 - shared user-facing filter. Keeps this list identical to the
      // set the Reflect usage chart renders.
      // INV-04 - isUserFacingApp() now returns false for private apps, which
      // is what hides them from the Reflect chart. The inventory is the one
      // surface that must still show them, or the choice would be one-way:
      // mark Flo private, and you could never find it again to change your
      // mind. Same reason it survives the utilities filter below.
      final isPrivate = isUserExcludedPackage(pkg);
      if (!isPrivate && !isUserFacingApp(pkg, appName: app.appName)) continue;
      if (!isPrivate && app.category == UsageCategory.utilities) continue;
      // MIRI-INV-03: no launcher icon means the student never chose to open
      // it. Catches the OEM preinstalls that carry plausible labels.
      if (!app.isLaunchable) continue;

      final agg = byPackage.putIfAbsent(
        pkg,
        () => _Agg(appName: app.appName, seconds: 0, category: app.category),
      );
      agg.seconds += app.durationSeconds;
      // Prefer a non-empty, non-package-looking display name if we see one.
      if (agg.appName.isEmpty || agg.appName.contains('.')) {
        if (app.appName.isNotEmpty && !app.appName.contains('.')) {
          agg.appName = app.appName;
        }
      }
    }

    final entries = <AppInventoryEntry>[];
    byPackage.forEach((pkg, agg) {
      final minutes = (agg.seconds / 60).round();
      if (minutes < _kMinMinutesToShow) return;
      entries.add(
        AppInventoryEntry(
          packageName: pkg,
          appName: agg.appName.isEmpty ? pkg : agg.appName,
          minutesUsed7d: minutes,
          // MIRI-DEFENSE-B1 - dual-purpose apps pre-select "It depends".
          suggested:
              saved[pkg] ??
              (kDualPurposePackages.contains(pkg)
                  ? MiriAppClass.flexible
                  : _suggestFromCategory(agg.category)),
        ),
      );
    });

    entries.sort((a, b) => b.minutesUsed7d.compareTo(a.minutesUsed7d));
    for (final e in entries) {
      debugPrint(
        '[AppInventory] ${e.packageName} -> "${e.appName}" '
        '(${e.minutesUsed7d}m)',
      );
    }
    // Fix 3a - Cap to the 20 highest-usage apps: below that, weekly minutes are
    // incidental and the flow starts feeling like an exam. Anything cut off
    // here falls back to the heuristic registry, exactly as a Skip would.
    return entries.take(20).toList();
  }

  /// Maps the heuristic [UsageCategory] to a sensible pre-selection so the
  /// student usually confirms rather than decides. Communicative/unknown are
  /// intentionally left unselected - they are genuinely ambiguous and the
  /// student should make a deliberate choice.
  MiriAppClass? _suggestFromCategory(UsageCategory category) =>
      switch (category) {
        UsageCategory.productive => MiriAppClass.study,
        UsageCategory.entertainment => MiriAppClass.entertainment,
        UsageCategory.social => MiriAppClass.entertainment,
        UsageCategory.communicative => null,
        UsageCategory.utilities => null,
        UsageCategory.unknown => null,
      };

  // -- Read: persisted assignments --------------------------------------------

  Future<Map<String, MiriAppClass>> loadAssignments() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getString(_kOverridesKey);
      if (encoded == null || encoded.isEmpty) return <String, MiriAppClass>{};

      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return <String, MiriAppClass>{};

      final result = <String, MiriAppClass>{};
      decoded.forEach((key, value) {
        final cls = MiriAppClassX.fromStorageKey(value as String?);
        if (cls != null) result[key as String] = cls;
      });
      return result;
    } catch (e) {
      debugPrint('[AppInventoryService] loadAssignments failed: $e');
      return <String, MiriAppClass>{};
    }
  }

  // -- Write: persist + propagate ---------------------------------------------

  /// Persists [assignments], promotes the Study set to the session whitelist,
  /// and registers the overrides with the live category resolver so the change
  /// takes effect immediately (no app restart required).
  Future<void> saveAssignments(Map<String, MiriAppClass> assignments) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // 1. Persist the full Study/Hobby/Entertainment map.
      final encoded = <String, String>{
        for (final e in assignments.entries) e.key: e.value.storageKey,
      };
      await prefs.setString(_kOverridesKey, jsonEncode(encoded));

      // 2. Promote Study apps to the default whitelist SessionStartScreen reads.
      final studyPackages = assignments.entries
          .where((e) => e.value.isWhitelisted)
          .map((e) => e.key)
          .toList(growable: false);
      await prefs.setStringList(_kWhitelistedAppsKey, studyPackages);

      // 3. Make the new categories live for resolve() this session.
      registerAppCategoryOverrides(_toCategoryOverrides(assignments));

      // 4. INV-04 - and the private set, which is an exclusion, not a
      //    category. Derived from the same map, so there is no second store
      //    to keep in sync and nothing extra to migrate.
      final privatePackages = _privateSetOf(assignments);
      registerExcludedPackages(privatePackages);

      // 5. GRAY-01 - and the flexible set, which is neither a category nor an
      //    exclusion but a deferral: the bucket is decided per window from
      //    the content verdict. Persisted as its own list because the ML path
      //    reads it on the hot path and must not parse the overrides JSON.
      final flexiblePackages = assignments.entries
          .where((e) => e.value.isFlexible)
          .map((e) => e.key)
          .toList(growable: false);
      await prefs.setStringList(_kFlexibleAppsKey, flexiblePackages);

      // 6. MIRI-UX-15 - "It depends" means "judge it by what is on screen",
      //    so choosing it is the student's consent to title reading for that
      //    app. The choice button says so in one line. Flexible apps join the
      //    readable set and reading switches on; apps moved to Study, Hobby,
      //    Entertainment or Private leave it, so MIRI never reads an app it
      //    has no reason to read.
      await syncTitleReading(assignments, enableReading: true);

      debugPrint(
        '[AppInventoryService] saved ${assignments.length} assignments '
        '(${studyPackages.length} whitelisted as Study, '
        '${privatePackages.length} private, '
        '${flexiblePackages.length} flexible)',
      );
    } catch (e) {
      debugPrint('[AppInventoryService] saveAssignments failed: $e');
    }
  }

  /// MIRI-UX-15 - keep the native readable-app set equal to what the
  /// student's "It depends" choices need. With [enableReading], also turn
  /// title reading on when at least one app is "It depends" (used when the
  /// student makes the choice; at start-up only the app set is synced, so a
  /// student who later switched reading off in Profile stays off).
  Future<void> syncTitleReading(
    Map<String, MiriAppClass> assignments, {
    bool enableReading = false,
  }) async {
    try {
      final current = await SystemBridge.instance.getContentPackages();
      final flexible = assignments.entries
          .where((e) => e.value.isFlexible)
          .map((e) => e.key)
          .toSet();
      final other = assignments.entries
          .where((e) => !e.value.isFlexible)
          .map((e) => e.key)
          .toSet();
      final next = {...current.difference(other), ...flexible};
      final changed =
          next.length != current.length || !next.containsAll(current);
      if (changed) await SystemBridge.instance.setContentPackages(next);
      final turnOn = enableReading && flexible.isNotEmpty;
      if (turnOn) {
        await SystemBridge.instance.setContentAwarenessEnabled(true);
      }
      debugPrint(
        '[CTX] title reading synced: ${next.length} app(s)'
        '${turnOn ? ', reading on' : ''}',
      );
    } catch (e) {
      debugPrint('[CTX] title reading sync failed: $e');
    }
  }

  /// Loads any saved assignments and pushes them into the resolver. Call once at
  /// app startup so the very first `resolve()` of the session already reflects
  /// the student's choices. Safe to call when nothing is saved (no-op).
  Future<void> hydrateRegistry() async {
    final assignments = await loadAssignments();
    if (assignments.isEmpty) return;
    registerAppCategoryOverrides(_toCategoryOverrides(assignments));
    // INV-04 - MUST run at every launch. registerExcludedPackages holds a
    // plain in-memory set; without this line a private app would quietly
    // start counting as distraction again after the first restart.
    final privatePackages = _privateSetOf(assignments);
    registerExcludedPackages(privatePackages);
    debugPrint(
      '[AppInventoryService] hydrated resolver with '
      '${assignments.length} user overrides '
      '(${privatePackages.length} private)',
    );
  }

  // INV-04 - private apps get NO category override. Registering one would
  // overwrite whatever the heuristic registry knows about the package with a
  // meaningless `unknown`, for no gain: the package is excluded from the
  // window anyway, so its category is never consulted on the ML path.
  Map<String, UsageCategory> _toCategoryOverrides(
    Map<String, MiriAppClass> assignments,
  ) => <String, UsageCategory>{
    for (final e in assignments.entries)
      // GRAY-01 - flexible is excluded here for the same reason private is:
      // registering `unknown` would overwrite what the heuristic registry
      // knows about the package, and for a flexible app the category is not
      // consulted on the ML path anyway (isStudyApp short-circuits first).
      if (!e.value.isPrivate && !e.value.isFlexible)
        e.key: e.value.toUsageCategory(),
  };

  Set<String> _privateSetOf(Map<String, MiriAppClass> assignments) => {
    for (final e in assignments.entries)
      if (e.value.isPrivate) e.key,
  };
}

/// Mutable aggregation accumulator used only inside [loadCandidates].
class _Agg {
  _Agg({required this.appName, required this.seconds, required this.category});
  String appName;
  int seconds;
  final UsageCategory category;
}


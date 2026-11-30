// lib/services/miri_nudge.dart
//
// MIRI-NUDGE-09 - independent cooldown buckets.
//
// WHY THIS FILE CHANGED
// Two independent producers reach show():
//   1. AlignmentService._maybeNudge()  - every 3-minute audit
//   2. MiriNudge.onFaceTick()          - every synthesis tick
// Both shared ONE _lastShownAt clock, and sustainedCooldown (3 min) was equal
// to the audit period (3 min). The audit consumed the slot on every cycle, so
// the tick path was permanently suppressed - the sawtooth in the logcat:
// 151s -> 121s -> 91s -> 61s -> 31s -> 1s -> audit fires -> 151s.
//
// A genuine face CHANGE was swallowed by the same clock. That is the bug that
// mattered: divergence is news, repetition is not, and they must not share a
// rate limiter.
//
// THE RULES NOW
//   * hardFloor (45 s) applies to everything. This is the anti-spam guarantee.
//   * beyond that, each reason has its own clock:
//       'change'    -> changeCooldown    (90 s)
//       'sustained' -> sustainedCooldown (3 min)
//       'audit'     -> auditCooldown     (3 min)
//   * a CHANGE obeys only hardFloor. If the student was Deep Work and is now
//     Distracted, MIRI says so, even if an audit spoke 40 seconds ago.
//   * the bubble never shows while MIRI is the foreground app, and never
//     without the overlay grant. Both unchanged.
//
// THE DOUBLE-FIRE FIX (MIRI-NUDGE-06) IS PRESERVED
//   [_showing] is a synchronous re-entry latch set before the first await, and
//   the clocks are stamped BEFORE the async gap. A nudge that then fails on
//   permission has still used its slot - better a missed nudge than a double.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/miri_face.dart';
import '../core/session_timer.dart'; // PILOT-TMR-02
import 'miri_time_scale.dart'; // MIRI-DEFENSE-D1

class MiriNudge {
  MiriNudge._();

  static const MethodChannel _channel = MethodChannel(
    'com.example.ecm/overlay',
  );

  /// Applies to every nudge regardless of reason. The only true anti-spam gate.
  /// MIRI-DEFENSE-D1: both divided by the Accelerated Demo time scale, so
  /// the Distracted bubble is not swallowed 12 s after the At-Risk one.
  static Duration get hardFloor =>
      MiriTimeScale.scale(const Duration(seconds: 45));

  /// The face just changed - MIRI has something new to say.
  static Duration get changeCooldown =>
      MiriTimeScale.scale(const Duration(seconds: 90));

  /// The face has NOT changed and MIRI is repeating itself.
  static const Duration sustainedCooldown = Duration(minutes: 3);

  /// The 3-minute AlignmentService audit. Its own bucket so it cannot starve
  /// the tick path - that starvation was the whole bug.
  static const Duration auditCooldown = Duration(minutes: 3);

  /// PILOT-FIX-04: timer tolerance for the per-reason cooldowns.
  static const Duration _tickJitter = Duration(seconds: 2);

  static const String reasonChange = 'change';
  static const String reasonSustained = 'sustained';
  static const String reasonAudit = 'audit';

  static const int defaultDurationMs = 6000;

  /// Global clock - hardFloor only.
  static DateTime? _lastAnyAt;

  /// Per-reason clocks.
  static final Map<String, DateTime> _lastByReason = <String, DateTime>{};

  static MiriFace? _lastFace;

  /// PILOT-FACE-10: when [_lastFace] started. Sustained Distracted past
  /// [cryAfter] makes the bubble face cry (same threshold as the app).
  static DateTime? _faceSince;
  static const Duration cryAfter = kPilotFastTest
      ? Duration(seconds: 10)
      : Duration(minutes: 10);

  /// Re-entry latch. See the double-fire note in the header.
  static bool _showing = false;

  /// Set from didChangeAppLifecycleState in main.dart. Without that wiring this
  /// stays true and every nudge is suppressed.
  static bool appInForeground = true;

  // -- PILOT-06: nudge provenance counters -----------------------------------
  //
  // Answers the thesis question "how many nudges did the ANN cause vs the
  // rules?" from the pilot itself instead of from a code trace.
  //
  // [provenance] is set by the synthesis caller (main.dart) immediately before
  // onFaceTick(): 'model' when the class is the ANN's, otherwise the
  // HeuristicOverride name ('idleInProductiveApp', 'idleProlongedInProductiveApp',
  // 'contentAware'). Audit nudges are always counted as 'rules'.
  //
  // Stored on-device only (SharedPreferences, one JSON map), keyed
  // 'YYYY-MM-DD|reason/provenance'. Never synced. Read on screen from
  // Buddy tab -> "What MIRI is reading" -> AI decision trail.
  static String provenance = 'model';

  static const String _kStatsKey = 'miri_nudge_stats_v1';
  static final Map<String, int> stats = <String, int>{};

  /// Load persisted counters into [stats]. Call once from main() before
  /// runApp(). Safe to call again; failures leave [stats] empty.
  static Future<void> loadStats() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getString(_kStatsKey);
      if (encoded == null || encoded.isEmpty) return;
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return;
      stats
        ..clear()
        ..addAll({
          for (final e in decoded.entries)
            if (e.value is num) e.key.toString(): (e.value as num).toInt(),
        });
    } catch (e) {
      debugPrint('[NudgeStats] load failed: $e');
    }
  }

  static Future<void> _recordShown(String reason) async {
    final now = DateTime.now();
    final day =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final source = reason == reasonAudit ? 'rules' : provenance;
    final key = '$day|$reason/$source';
    stats[key] = (stats[key] ?? 0) + 1;
    debugPrint('[NudgeStats] $key=${stats[key]}');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kStatsKey, jsonEncode(stats));
    } catch (e) {
      debugPrint('[NudgeStats] save failed: $e');
    }
  }

  /// Rows for the diagnostics panel: totals per 'reason/provenance' across
  /// all days, then today's line. Pure read of [stats]; no I/O.
  static List<List<String>> statsRows() {
    if (stats.isEmpty) return const [['Nudges', 'none yet']];
    final totals = <String, int>{};
    stats.forEach((k, v) {
      final bucket = k.split('|').last;
      totals[bucket] = (totals[bucket] ?? 0) + v;
    });
    final keys = totals.keys.toList()..sort();
    return [
      for (final k in keys) ['Nudges $k', '${totals[k]}'],
    ];
  }

  static Duration _cooldownFor(String reason) {
    switch (reason) {
      case reasonChange:
        return changeCooldown;
      case reasonSustained:
        return sustainedCooldown;
      default:
        return auditCooldown;
    }
  }

  /// Returns null when the nudge may proceed, otherwise the human-readable
  /// reason it was blocked (this string goes straight into the logcat line).
  static String? blockedReason(
    Duration cooldown, [
    String reason = reasonAudit,
  ]) {
    if (appInForeground) return 'MIRI is open';

    final now = DateTime.now();

    final any = _lastAnyAt;
    if (any != null && now.difference(any) < hardFloor) {
      final left = hardFloor - now.difference(any);
      return 'hard floor (${left.inSeconds}s left)';
    }

    // A face CHANGE is news. It clears its own bucket only - it is never held
    // back by a bucket some other producer filled.
    // PILOT-FIX-04: the 30 s ticker lands a few ms early, so a 3 min cooldown
    // checked every 30 s was refused at "0s left" and the next nudge slipped
    // to 3.5 min (seen 29 Sept: 15:59:10 -> refused 16:02:10). Allow 2 s.
    final last = _lastByReason[reason];
    if (last != null && now.difference(last) < cooldown - _tickJitter) {
      final left = cooldown - now.difference(last);
      return 'cooling down [$reason] (${left.inSeconds}s left)';
    }

    return null;
  }

  static Future<bool> show({
    required String message,
    String emotion = 'distracted',
    int? durationMs,
    Duration? cooldown,
    bool force = false,
    String reason = reasonAudit,
  }) async {
    if (message.trim().isEmpty) return false;

    if (!force) {
      final blocked = blockedReason(cooldown ?? _cooldownFor(reason), reason);
      if (blocked != null) {
        debugPrint('[Nudge] suppressed - $blocked');
        return false;
      }
    }

    // PILOT-TMR-02: never nudge during a Pomodoro break. Checked here so the
    // 3-minute audit (no Riverpod) obeys it too.
    if (!force && await isPomodoroBreakNow()) {
      debugPrint('[Nudge] suppressed - Pomodoro break');
      return false;
    }

    // -- the latch ---------------------------------------------------------
    // Everything from here to the finally must stay synchronous until _showing
    // and both clocks are set, or a second caller slips through the await.
    if (_showing) {
      debugPrint('[Nudge] suppressed - already showing');
      return false;
    }
    _showing = true;
    final now = DateTime.now();
    _lastAnyAt = now;
    _lastByReason[reason] = now;

    try {
      final granted =
          await _channel.invokeMethod<bool>('checkPermission') ?? false;
      if (!granted) {
        debugPrint('[Nudge] suppressed - no overlay permission');
        return false;
      }

      await _channel.invokeMethod('showNudge', {
        'message': message,
        'emotion': emotion,
        'durationMs': durationMs ?? defaultDurationMs,
      });

      debugPrint('[Nudge] shown [$reason] ($emotion): $message');
      await _recordShown(reason); // PILOT-06
      return true;
    } catch (e) {
      debugPrint('[Nudge] failed: $e');
      return false;
    } finally {
      _showing = false;
    }
  }

  static Future<void> dismiss() async {
    try {
      await _channel.invokeMethod('dismissNudge');
    } catch (_) {}
  }

  /// Debug/demo - bypasses every rule so the bubble can be shown on command.
  static Future<void> demo([MiriFace face = MiriFace.distracted]) =>
      show(message: face.nudgeMessage(null), emotion: face.id, force: true);

  /// THE AUTOMATIC ENTRY POINT.
  ///
  /// Call this on EVERY synthesis tick - not only when the emotion changes. It
  /// does the change detection itself, because the caller's early-return on
  /// "emotion unchanged" is exactly what hid sustained drift.
  static Future<void> onFaceTick({
    required String? rawEmotion,
    String? headline,
    String? blockTitle,
  }) async {
    if (MiriFace.isSilent(rawEmotion)) {
      // MIRI-DEFENSE-C5 - forget the old face. Without this, Distracted ->
      // Neutral -> Distracted counted as ONE unbroken Distracted spell, so
      // the bubble cried at once while the app face (whose clock restarts on
      // every change) did not: the mismatch seen on device, Nov 28.
      _lastFace = null;
      _faceSince = null;
      debugPrint('[Nudge] tick: idle - nothing to say');
      return;
    }

    final face = MiriFace.fromLabel(rawEmotion);
    final changed = face != _lastFace;
    _lastFace = face;
    if (changed || _faceSince == null) _faceSince = DateTime.now();

    // MIRI-NUDGE-08: the bubble exists to catch DRIFT. Deep Work and Shallow
    // Work never earn an interruption - not when sustained, and not on the
    // transition into them either. Only distracted/atRisk set
    // repeatsWhileUnchanged, so that flag is the whole test.
    // MIRI-NUDGE-10: the old guard was `!changed && !repeatsWhileUnchanged`,
    // so a TRANSITION into a positive state still nudged - contradicting the
    // comment above it and producing a green "you are doing fine" bubble over
    // a student who was in fact doing fine and did not need telling.
    // repeatsWhileUnchanged is true only for distracted/atRisk, so it is the
    // whole test on its own.
    if (!face.repeatsWhileUnchanged) {
      debugPrint('[Nudge] tick: ${face.id} - positive state, staying quiet');
      return;
    }

    final reason = changed ? reasonChange : reasonSustained;
    debugPrint('[Nudge] tick: ${face.id} ${changed ? "CHANGED" : "sustained"}');

    await show(
      message: (headline != null && headline.trim().isNotEmpty)
          ? headline
          : face.nudgeMessage(blockTitle),
      // PILOT-FACE-10: MiriFaceView reads 'distracted_crying' as
      // DISTRACTED plus tears.
      emotion:
          face == MiriFace.distracted &&
              DateTime.now().difference(_faceSince!) >= cryAfter
          ? 'distracted_crying'
          : face.id,
      reason: reason,
    );
  }

  /// Clears the in-memory rate limiters. For the debug screen only.
  static void resetCooldown() {
    _lastAnyAt = null;
    _lastByReason.clear();
    _lastFace = null;
    _showing = false;
  }
}

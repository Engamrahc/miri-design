// lib/providers/active_session_provider.dart
//
// MIRI - Active Focus Session (single source of truth for the UI)
// -----------------------------------------------------------------------------
// A focus session in MIRI *is* the set of SharedPreferences keys that
// SessionStartScreen / AdHocSessionSheet write (see the contract documented
// in adhoc_session_sheet.dart). MLService already reads those keys through
// its private _SessionContext - but nothing user-facing did, which is why
// the app had no active-session UI and no way to end a session.
//
// This notifier is the UI-side twin of _SessionContext:
//   * reload()      - re-reads the prefs keys; called after any wizard/sheet
//                     starts a session, and on app resume.
//   * endSession()  - writes a FocusSessionSummary to Firestore (best-effort),
//                     clears the session keys, forces an immediate
//                     re-classification, and nulls the state.
//
// EXPIRY PARITY - the grace window here (planned + 5 min, or 60 min when no
// duration was stored) mirrors MLService._SessionContext.load() EXACTLY, so
// the card the student sees and the whitelist the classifier uses always
// agree about whether a session is live. If you change one, change both.
//
// The 1-second countdown ticker lives in the CARD widget, not here - this
// notifier's state only changes on lifecycle events (start/end/expiry), so
// unrelated listeners don't rebuild every second. A slow internal timer
// (30 s) exists solely to enforce expiry when no card is on screen.
// -----------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/session_timer.dart'; // PILOT-TMR-01
import '../models/focus_session_summary.dart';
import '../screens/session/adhoc_session_sheet.dart' show kPrefSessionTask;
import '../ui/session_start_screen.dart'
    show
        kPrefSessionActivity,
        kPrefSessionWhitelistedApps,
        kPrefSessionStartTime,
        kPrefSessionDurationMin;
import 'focus_synthesis_providers.dart';
import 'miri_reaction_provider.dart'; // PILOT-FX-01
import 'providers.dart';

// -----------------------------------------------------------------------------
// ActiveSession - immutable view of the running session
// -----------------------------------------------------------------------------

@immutable
class ActiveSession {
  const ActiveSession({
    required this.activityId,
    required this.taskLabel,
    required this.startTime,
    required this.plannedDurationMinutes,
    this.timerMode = SessionTimerMode.countdown,
  });

  /// PILOT-TMR-01 - how the clock is shown. Never read by the classifier.
  final SessionTimerMode timerMode;

  final String activityId;
  final String taskLabel;
  final DateTime startTime;
  final int plannedDurationMinutes;

  DateTime get plannedEnd =>
      startTime.add(Duration(minutes: plannedDurationMinutes));

  /// Hard expiry - MUST mirror MLService._SessionContext.load().
  DateTime get expiry => startTime.add(
    Duration(
      minutes: plannedDurationMinutes == 0 ? 60 : plannedDurationMinutes + 5,
    ),
  );

  Duration elapsed(DateTime now) => now.difference(startTime);

  /// Time left on the planned clock; Duration.zero once in overtime.
  Duration remaining(DateTime now) {
    final r = plannedEnd.difference(now);
    return r.isNegative ? Duration.zero : r;
  }

  /// True once the planned duration has fully elapsed.
  bool isOvertime(DateTime now) => !now.isBefore(plannedEnd);

  /// Planned-clock progress in [0, 1].
  double progress(DateTime now) {
    if (plannedDurationMinutes <= 0) return 0;
    return (elapsed(now).inSeconds / (plannedDurationMinutes * 60)).clamp(
      0.0,
      1.0,
    );
  }
}

/// Display labels for SessionStartScreen activity ids. Kept here (not
/// imported from the private _kActivities list) so this provider has no
/// dependency on wizard internals.
const Map<String, String> kActivityLabels = <String, String>{
  'studying': 'Studying',
  'coding': 'Coding',
  'writing': 'Writing',
  'creative': 'Creative work',
  'reading': 'Reading',
};

// -----------------------------------------------------------------------------
// Notifier
// -----------------------------------------------------------------------------

final activeSessionProvider =
    StateNotifierProvider<ActiveSessionNotifier, ActiveSession?>((ref) {
      final notifier = ActiveSessionNotifier(ref);
      notifier.reload();
      return notifier;
    });

class ActiveSessionNotifier extends StateNotifier<ActiveSession?> {
  ActiveSessionNotifier(this._ref) : super(null) {
    // Expiry enforcement when no card widget is mounted (e.g. the student
    // starts a session and immediately backgrounds the app).
    _expiryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      final s = state;
      if (s != null && DateTime.now().isAfter(s.expiry)) {
        // Session lapsed unattended -> record it as completed (it ran its
        // full planned length) and clean up, same path as tapping Finish.
        endSession();
      }
    });
  }

  final Ref _ref;
  Timer? _expiryTimer;
  bool _ending = false;

  /// Re-reads the session prefs keys. Call after SessionStartScreen or
  /// AdHocSessionSheet pops with `true`, and on app resume.
  Future<void> reload() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final startMs = prefs.getInt(kPrefSessionStartTime);
      if (startMs == null) {
        if (mounted) state = null;
        return;
      }

      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      final durationMin = prefs.getInt(kPrefSessionDurationMin) ?? 0;
      final activityId = prefs.getString(kPrefSessionActivity) ?? 'studying';
      final task = prefs.getString(kPrefSessionTask)?.trim();

      final session = ActiveSession(
        activityId: activityId,
        taskLabel: (task != null && task.isNotEmpty)
            ? task
            : (kActivityLabels[activityId] ?? 'Focus session'),
        startTime: start,
        plannedDurationMinutes: durationMin,
        timerMode: SessionTimerMode.fromPref(
          prefs.getString(kPrefSessionTimerMode),
        ),
      );

      if (DateTime.now().isAfter(session.expiry)) {
        // Stale keys from a previous run - treat as an unattended completion
        // so the session still shows up in the student's history.
        if (mounted) state = session;
        await endSession();
        return;
      }

      if (mounted) state = session;
    } catch (e) {
      debugPrint('[ActiveSession] reload error: $e');
    }
  }

  /// Ends the current session: persists a FocusSessionSummary (best-effort -
  /// a Firestore failure must never leave the student stuck "in session"),
  /// clears the prefs contract, nulls the state, and forces the classifier
  /// to re-evaluate immediately so the Buddy reacts without waiting for the
  /// next 45 s poll.
  Future<void> endSession() async {
    final session = state;
    if (session == null || _ending) return;
    _ending = true;
    try {
      final now = DateTime.now();
      // Clamp actual to the planned window: an unattended expiry should
      // read as "ran the planned length", not planned + grace.
      final cappedEnd = now.isAfter(session.plannedEnd)
          ? session.plannedEnd
          : now;
      final actualMin = cappedEnd.difference(session.startTime).inMinutes;
      // PILOT-TMR-01: a stopwatch has no target; stopping it after the
      // minimum counts as completing it.
      final completed = session.timerMode == SessionTimerMode.countUp
          ? actualMin >= kMinSessionMinutes
          : session.isOvertime(now);

      // 1) Best-effort summary write.
      try {
        final uid = _ref.read(firebaseAuthProvider).currentUser?.uid ?? '';
        if (uid.isNotEmpty) {
          final summary = FocusSessionSummary(
            id: const Uuid().v4(),
            userId: uid,
            taskLabel: session.taskLabel,
            activityId: session.activityId,
            startedAt: session.startTime,
            endedAt: cappedEnd,
            plannedDurationMinutes: session.plannedDurationMinutes,
            actualDurationMinutes: actualMin,
            completed: completed,
          );
          // OFFLINE-END-01: never await the server acknowledgement here.
          // Firestore applies the write to its local cache at once and syncs
          // it when the phone is back online, but the returned Future only
          // completes on the server ack. Offline that never happens, so the
          // old `await` left End spinning forever and `_ending` stayed true,
          // which silently swallowed every retry. Same pattern as the
          // Schedule tab's PERF-01 save.
          unawaited(
            _ref
                .read(userRepositoryProvider)
                .saveFocusSession(summary)
                .catchError(
                  (Object e) => debugPrint(
                    '[ActiveSession] summary queued, sync failed: $e',
                  ),
                ),
          );
        }
      } catch (e) {
        debugPrint('[ActiveSession] summary write failed (non-fatal): $e');
      }

      // 2) Clear the session contract. NEVER touches kPrefWhitelistedApps -
      // that key is owned by the App Inventory (C4).
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kPrefSessionStartTime);
      await prefs.remove(kPrefSessionDurationMin);
      await prefs.remove(kPrefSessionWhitelistedApps);
      await prefs.remove(kPrefSessionTask);
      await prefs.remove(kPrefSessionActivity);
      await prefs.remove(kPrefSessionTimerMode); // PILOT-TMR-01

      if (mounted) state = null;

      // PILOT-FX-01: MIRI reacts to the session ending.
      _ref
          .read(miriReactionProvider.notifier)
          .fire(
            completed
                ? MiriReaction.sessionCompleted
                : MiriReaction.sessionEndedEarly,
          );

      // 3) Immediate re-classification (ambient mode, session whitelist gone).
      // ML-02 - resetStability: the session->ambient transition is a context
      // change; carrying the in-session EMA/committed class across it makes
      // the buddy lag the mode switch by >= the 90 s dwell. This wires the
      // contract documented in focus_synthesis_providers.dart.
      unawaited(
        _ref
            .read(liveFocusSnapshotProvider.notifier)
            .refresh(resetStability: true),
      );
    } finally {
      _ending = false;
    }
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }
}

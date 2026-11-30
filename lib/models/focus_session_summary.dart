// lib/models/focus_session_summary.dart
//
// MIRI - Focus Session Summary
// -----------------------------------------------------------------------------
// One document per COMPLETED (or manually ended) focus session, written to
// users/{uid}/focusSessions when ActiveSessionNotifier.endSession() runs.
//
// This closes the loop the SharedPreferences-based session contract left
// open: the four session prefs keys describe a session while it is RUNNING,
// but nothing recorded that it ever happened. Without this, the Reflect tab
// can only reason about ambient 10-minute audit buckets - it cannot answer
// "how many sessions did I plan vs. finish this week?", which is the
// intention-action gap stated in the thesis title.
//
// PRIVACY - deliberately stores NO app usage, package names, or focus-state
// labels: only the student's own declared intent (task, planned length) and
// what happened to it (actual length, finished vs. ended early). The
// ML/audit pipeline remains the sole writer of behavioural data.
// -----------------------------------------------------------------------------

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

@immutable
class FocusSessionSummary {
  const FocusSessionSummary({
    required this.id,
    required this.userId,
    required this.taskLabel,
    required this.activityId,
    required this.startedAt,
    required this.endedAt,
    required this.plannedDurationMinutes,
    required this.actualDurationMinutes,
    required this.completed,
  });

  final String id;
  final String userId;

  /// Student-facing label: the ad-hoc task name when one was given
  /// (kPrefSessionTask), otherwise the activity display label ("Studying").
  final String taskLabel;

  /// SessionStartScreen activity id ('studying', 'coding', ...) - kept so the
  /// Reflect tab can later break sessions down by activity.
  final String activityId;

  final DateTime startedAt;
  final DateTime endedAt;

  final int plannedDurationMinutes;
  final int actualDurationMinutes;

  /// True when the session ran its full planned length (the student tapped
  /// Finish at/after the timer, or let it complete). False = ended early.
  final bool completed;

  /// Follow-through ratio in [0, 1] - the per-session intention-action
  /// metric. 1.0 = did exactly what was planned (capped: overtime is not
  /// "more than intended", it is intention fulfilled).
  double get followThrough => plannedDurationMinutes <= 0
      ? 1.0
      : (actualDurationMinutes / plannedDurationMinutes).clamp(0.0, 1.0);

  Map<String, dynamic> toMap() => {
    'id': id,
    'userId': userId,
    'taskLabel': taskLabel,
    'activityId': activityId,
    'startedAt': Timestamp.fromDate(startedAt),
    'endedAt': Timestamp.fromDate(endedAt),
    'plannedDurationMinutes': plannedDurationMinutes,
    'actualDurationMinutes': actualDurationMinutes,
    'completed': completed,
  };

  factory FocusSessionSummary.fromMap(Map<String, dynamic> map) =>
      FocusSessionSummary(
        id: map['id'] as String? ?? '',
        userId: map['userId'] as String? ?? '',
        taskLabel: map['taskLabel'] as String? ?? 'Focus session',
        activityId: map['activityId'] as String? ?? 'studying',
        startedAt: (map['startedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        endedAt: (map['endedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        plannedDurationMinutes:
            (map['plannedDurationMinutes'] as num?)?.toInt() ?? 0,
        actualDurationMinutes:
            (map['actualDurationMinutes'] as num?)?.toInt() ?? 0,
        completed: map['completed'] as bool? ?? false,
      );

  factory FocusSessionSummary.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return FocusSessionSummary.fromMap({...data, 'id': data['id'] ?? doc.id});
  }
}

// lib/providers/patterns_providers.dart

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/alignment_record.dart';
import 'providers.dart'; // recentRecordsProvider, goldHourProvider

/// Aggregated outcome for a single hour-of-day (0-23).
class HourPattern {
  const HourPattern({
    required this.hour,
    required this.scoredCount,
    required this.positiveCount,
    required this.distractedCount,
  });

  final int hour;

  /// Records in this hour that carried a real verdict. Free Time (unscheduled)
  /// and Skipped are excluded - they hold no productivity signal and would
  /// dilute the pattern.
  final int scoredCount;
  final int positiveCount; // aligned + partiallyAligned
  final int distractedCount; // distracted ("Off Track")

  bool get hasData => scoredCount > 0;

  double get positiveRatio =>
      scoredCount == 0 ? 0 : positiveCount / scoredCount;
  double get distractedRatio =>
      scoredCount == 0 ? 0 : distractedCount / scoredCount;

  HourPattern _add(AlignmentStatus status) => HourPattern(
    hour: hour,
    scoredCount: scoredCount + 1,
    positiveCount: positiveCount + (status.isPositive ? 1 : 0),
    distractedCount:
        distractedCount + (status == AlignmentStatus.distracted ? 1 : 0),
  );
}

/// Whole-day descriptive summary plus the chronotype prior for cold-start.
class PatternsSummary {
  const PatternsSummary({
    required this.hours,
    required this.goldHour,
    required this.totalScored,
  });

  /// Exactly 24 entries; index == hour-of-day.
  final List<HourPattern> hours;

  /// Chronotype gold-hour window (start, end) in 24h, or null before
  /// calibration. This is the day-one prior shown until real data accrues.
  final (int, int)? goldHour;

  final int totalScored;

  /// Below this we make no descriptive claims and lean on the prior instead.
  static const int minScoredForPattern = 8;

  // -- Edit 1a: Added minRecordsPerHour --------------------------------------

  /// Minimum records in a SINGLE hour before that hour may be named.
  ///
  /// [minScoredForPattern] gates the card as a whole; this gates the specific
  /// claim inside it. Without it, 12 records spread across 12 hours let MIRI
  /// name an hour on the strength of one record while the footer cites twelve.
  static const int minRecordsPerHour = 2;

  bool get hasEnoughData => totalScored >= minScoredForPattern;

  // -- Edit 1b: Updated strongestHour & weakestHour --------------------------

  /// Hour with the highest positive ratio, or null when no hour clears the
  /// evidence bar. Requires [minRecordsPerHour] records AND a positive ratio
  /// above zero: an hour the student was never on plan during is not their
  /// best focus time, it is simply the only hour with data.
  HourPattern? get strongestHour {
    HourPattern? best;
    for (final h in hours) {
      if (h.scoredCount < minRecordsPerHour) continue;
      if (h.positiveRatio <= 0.0) continue;
      if (best == null || h.positiveRatio > best.positiveRatio) best = h;
    }
    return best;
  }

  /// Hour with the highest distracted ratio, or null.
  ///
  /// Never returns the same hour as [strongestHour]. Previously a single hour
  /// holding the only scored records could satisfy both getters, and the card
  /// rendered "Best focus time: around 3 PM" directly above "Easy to drift:
  /// around 3 PM". When the peak and the drift hour collide, the drift claim
  /// is dropped rather than shown as a contradiction.
  HourPattern? get weakestHour {
    final peak = strongestHour;
    HourPattern? worst;
    for (final h in hours) {
      if (h.scoredCount < minRecordsPerHour) continue;
      if (h.distractedRatio <= 0.0) continue;
      if (peak != null && h.hour == peak.hour) continue;
      if (worst == null || h.distractedRatio > worst.distractedRatio) {
        worst = h;
      }
    }
    return worst;
  }

  // -- Edit 1c: Wrapping-safe isGoldHour -------------------------------------

  bool isGoldHour(int hour) {
    final g = goldHour;
    if (g == null) return false;
    final (start, end) = g;
    // Wrapping window (e.g. a night owl's 22:00-02:00) — the previous
    // `start <= hour < end` form returned false for every hour of the day.
    if (start <= end) return hour >= start && hour < end;
    return hour >= start || hour < end;
  }
}

/// Reactive, descriptive hour-of-day patterns over the rolling record window.
final hourlyPatternsProvider = Provider<PatternsSummary>((ref) {
  final records =
      ref.watch(recentRecordsProvider).value ?? const <AlignmentRecord>[];
  final goldHour = ref.watch(goldHourProvider);

  final buckets = List<HourPattern>.generate(
    24,
    (h) => HourPattern(
      hour: h,
      scoredCount: 0,
      positiveCount: 0,
      distractedCount: 0,
    ),
  );

  var totalScored = 0;
  for (final r in records) {
    if (r.status == AlignmentStatus.unscheduled ||
        r.status == AlignmentStatus.skipped ||
        r.status == AlignmentStatus.lowSignal) {
      continue; // no productivity verdict to aggregate
    }
    if (r.hour < 0 || r.hour > 23) continue; // defensive
    buckets[r.hour] = buckets[r.hour]._add(r.status);
    totalScored++;
  }

  return PatternsSummary(
    hours: buckets,
    goldHour: goldHour,
    totalScored: totalScored,
  );
});

// lib/services/insight_service.dart

import 'package:flutter/foundation.dart';

import '../models/alignment_record.dart';
import '../models/schedule_model.dart';
import '../models/user_model.dart';
import '../providers/providers.dart';

enum AnalysisWindow {
  threeDays(3, 'Recent'),
  sevenDays(7, 'Weekly'),
  fourteenDays(14, 'Trends');

  const AnalysisWindow(this.days, this.label);
  final int days;
  final String label;

  /// Grammatical form for "this ___" interpolation. `label` is a UI chip
  /// label ("Weekly") and reads as broken English inside a sentence.
  String get phraseForm => switch (this) {
    AnalysisWindow.threeDays => 'past few days',
    AnalysisWindow.sevenDays => 'week',
    AnalysisWindow.fourteenDays => 'fortnight',
  };

  String get dateRangeLabel {
    final now = DateTime.now();
    final from = now.subtract(Duration(days: days - 1));
    return '${_fmtDate(from)} \u2013 ${_fmtDate(now)}';
  }

  static String _fmtDate(DateTime dt) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[dt.month - 1]} ${dt.day}';
  }
}

class Recommendation {
  const Recommendation({
    required this.id,
    required this.title,
    required this.body,
    required this.priority,
    required this.generatedAt,
    this.category,
  });

  final String id;
  final String title;
  final String body;
  final int priority;
  final DateTime generatedAt;
  final String? category;

  @override
  String toString() => 'Recommendation($id, priority: $priority)';
}

class InsightService {
  InsightService({
    required AlignmentRecordsNotifier alignmentNotifier,
    required List<AlignmentRecord> recentRecords,
    required AnalysisWindow analysisWindow,
    ScheduleModel? activeSchedule,
    UserModel? user,
  }) : _notifier = alignmentNotifier,
       _records = recentRecords,
       _window = analysisWindow,
       _schedule = activeSchedule,
       _user = user;

  // ignore: unused_field
  final AlignmentRecordsNotifier _notifier;
  final List<AlignmentRecord> _records;
  final AnalysisWindow _window;
  final ScheduleModel? _schedule;
  final UserModel? _user;

  static final Map<String, DateTime> _recommendationMemory =
      <String, DateTime>{};
  // ignore: unused_field
  static const _memoryTtl = Duration(hours: 48);

  // -- Threshold constants & scored records getter -------------------

  /// Minimum scored windows before ANY interpretation is offered.
  static const int minScoredForInsight = 3;

  /// Minimum scored windows before a PATTERN claim ("you focus best on X")
  /// is allowed. Deliberately equal to PatternsSummary.minScoredForPattern so
  /// the hero insight and the Best Times card on the same screen never
  /// disagree about whether there is enough evidence.
  static const int minScoredForPattern = 8;

  List<AlignmentRecord> get windowRecords {
    final cutoff = DateTime.now().subtract(Duration(days: _window.days));
    return _records.where((r) => r.recordedAt.isAfter(cutoff)).toList();
  }

  /// Windows actually evaluated against an intention.
  ///
  /// BUGFIX: unscheduled and skipped windows carry scoreWeight 0.0 and were
  /// previously in every denominator, dragging scores toward zero and letting
  /// free-time hours win peakAlignmentHour. Free time is not a failure and is
  /// not evidence, so it is excluded from all scoring and pattern maths.
  List<AlignmentRecord> get scoredWindowRecords => windowRecords
      .where(
        (r) =>
            r.status != AlignmentStatus.unscheduled &&
            r.status != AlignmentStatus.skipped &&
            r.status != AlignmentStatus.lowSignal,
      )
      .toList();

  double get averageAlignmentScore {
    final records = scoredWindowRecords;
    if (records.isEmpty) return 0.0;
    final sum = records.fold<double>(
      0.0,
      (acc, r) => acc + r.status.scoreWeight,
    );
    return (sum / records.length).clamp(0.0, 1.0);
  }

  List<DailyAlignmentSummary> get dailySummaries {
    final today = DateTime.now();
    return List<DailyAlignmentSummary>.generate(_window.days, (i) {
      final day = DateTime(
        today.year,
        today.month,
        today.day,
      ).subtract(Duration(days: _window.days - 1 - i));
      final dayRecords = windowRecords.where((r) {
        return r.recordedAt.year == day.year &&
            r.recordedAt.month == day.month &&
            r.recordedAt.day == day.day;
      }).toList();
      return DailyAlignmentSummary(date: day, records: dayRecords);
    });
  }

  double get alignmentTrend {
    final summaries = dailySummaries;
    if (summaries.length < 2) return 0.0;

    final half = summaries.length ~/ 2;
    final olderHalf = summaries.take(half).toList();
    final newerHalf = summaries.skip(half).toList();

    double avgScore(List<DailyAlignmentSummary> days) {
      final activeDays = days.where((d) => d.records.isNotEmpty).toList();
      if (activeDays.isEmpty) return 0.0;
      return activeDays.fold<double>(0.0, (s, d) => s + d.alignmentScore) /
          activeDays.length;
    }

    return avgScore(newerHalf) - avgScore(olderHalf);
  }

  double? get forecastAlignmentPercentNullable {
    final todayRecords = _todayScoredRecords();

    if (todayRecords.isNotEmpty) {
      final v7Records = todayRecords
          .where((r) => r.actualUsage.alignmentScore != null)
          .toList();

      if (v7Records.isNotEmpty) {
        final scoreSum = v7Records.fold<double>(
          0.0,
          (s, r) => s + r.actualUsage.alignmentScore!,
        );
        return (scoreSum / v7Records.length * 100).clamp(0.0, 100.0);
      }

      final weightSum = todayRecords.fold<double>(
        0.0,
        (s, r) => s + r.status.scoreWeight,
      );
      return (weightSum / todayRecords.length * 100).clamp(0.0, 100.0);
    }

    final base = averageAlignmentScore;
    if (base == 0.0) return null;
    final projected = (base + alignmentTrend.clamp(-0.2, 0.2)).clamp(0.0, 1.0);
    return (projected * 100).roundToDouble();
  }

  double get forecastAlignmentPercent =>
      forecastAlignmentPercentNullable ?? 0.0;

  bool get hasTodaySignal {
    final today = _todayRecords();
    if (today.isEmpty) return false;
    return today.any(
      (r) =>
          r.status != AlignmentStatus.unscheduled ||
          r.actualUsage.totalScreenMinutes > 0,
    );
  }

  /// Hour-of-day -> mean scoreWeight, scored windows only.
  /// Value is the pair (mean, sampleCount) so callers can require evidence.
  Map<int, ({double mean, int count})> get hourlyAlignmentMap {
    final buckets = <int, List<double>>{};
    for (final r in scoredWindowRecords) {
      buckets.putIfAbsent(r.hour, () => <double>[]).add(r.status.scoreWeight);
    }
    return buckets.map(
      (h, scores) => MapEntry(h, (
        mean: scores.reduce((a, b) => a + b) / scores.length,
        count: scores.length,
      )),
    );
  }

  /// Null unless some hour has at least 2 scored windows AND a positive mean.
  /// Returning an hour with a zero or negative mean would let MIRI name a
  /// "best focus hour" that the student was never actually focused during.
  int? get peakAlignmentHour {
    final map = hourlyAlignmentMap;
    if (map.isEmpty) return null;
    final eligible = map.entries
        .where((e) => e.value.count >= 2 && e.value.mean > 0.0)
        .toList();
    if (eligible.isEmpty) return null;
    return eligible.reduce((a, b) => a.value.mean >= b.value.mean ? a : b).key;
  }

  UsageCategory get dominantDistractionCategory {
    final counts = <UsageCategory, int>{};
    for (final r in scoredWindowRecords) {
      if (r.wasDistracted) {
        counts[r.actualUsage.category] =
            (counts[r.actualUsage.category] ?? 0) +
            r.actualUsage.totalScreenMinutes;
      }
    }
    if (counts.isEmpty) return UsageCategory.unknown;
    return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  /// The single largest string on the Reflect tab after the UX pass.
  String get naturalLanguageInsight {
    final scored = scoredWindowRecords;

    // -- Cold start ----------------------------------------------------------
    if (scored.length < minScoredForInsight) {
      final today = _todayRecords();
      final noAppActivity =
          today.isNotEmpty &&
          today.every((r) => r.actualUsage.totalScreenMinutes == 0);
      if (noAppActivity) {
        return 'Nothing to look at yet today \u2014 MIRI starts once you '
            'use your phone.';
      }
      return 'MIRI is still learning your day. Plan a focus block and '
          'check back.';
    }

    // -- Some data, not enough for a pattern claim ---------------------------
    if (scored.length < minScoredForPattern) {
      final remaining = minScoredForPattern - scored.length;
      return '${scored.length} check-ins in. About $remaining more and MIRI '
          'can spot your pattern.';
    }

    // -- Enough evidence: lead with the drift pattern if there is one --------
    final distracted = scored.where((r) => r.wasDistracted).length;
    final distractedRatio = distracted / scored.length;

    if (distractedRatio >= 0.25) {
      final cat = _categoryLabel(dominantDistractionCategory).toLowerCase();
      return 'Your plan slips most often to $cat \u2014 try putting your '
          'hardest work before you open it.';
    }

    // -- Otherwise the strongest time-of-day pattern -------------------------
    final peak = peakAlignmentHour;
    final weekday = _bestWeekday(scored);

    if (peak != null && weekday != null) {
      return 'You focus best on ${_weekdayName(weekday)} '
          '${_timeOfDayLabel(peak)} \u2014 put your hardest work there.';
    }
    if (peak != null) {
      return 'You focus best in the ${_timeOfDayLabel(peak)} \u2014 put your '
          'hardest work there.';
    }

    // -- Evidence exists but no clear shape ----------------------------------
    if (averageAlignmentScore >= 0.7) {
      return 'Steady week. Keep the blocks you already have.';
    }
    return 'No clear pattern yet \u2014 a few more planned blocks will '
        'sharpen this.';
  }

  /// Weekday with the highest mean scoreWeight, or null when no weekday has
  /// at least 2 scored windows and a positive mean.
  int? _bestWeekday(List<AlignmentRecord> scored) {
    final buckets = <int, List<double>>{};
    for (final r in scored) {
      buckets
          .putIfAbsent(r.recordedAt.weekday, () => <double>[])
          .add(r.status.scoreWeight);
    }
    int? best;
    var bestMean = 0.0;
    buckets.forEach((wd, scores) {
      if (scores.length < 2) return;
      final mean = scores.reduce((a, b) => a + b) / scores.length;
      if (mean > bestMean) {
        bestMean = mean;
        best = wd;
      }
    });
    return best;
  }

  List<Recommendation> generatePrescriptiveInsights() {
    final candidates = <Recommendation>[];
    final records = windowRecords;

    if (records.isEmpty) {
      candidates.add(_buildFirstDataRecommendation());
    } else {
      _maybeAddSystemNoiseRecommendation(candidates, records);
      _maybeAddDistractionRecommendation(candidates, records);
      _maybeAddGoldHourRecommendation(candidates, records);
      _maybeAddAlignmentStreakRecommendation(candidates, records);
      _maybeAddScheduleGapRecommendation(candidates);
    }

    final filtered = List<Recommendation>.from(candidates);
    filtered.sort((a, b) => a.priority.compareTo(b.priority));

    debugPrint(
      '[InsightService] Generated ${filtered.length} recommendations '
      'over ${_window.phraseForm} window',
    );

    return filtered;
  }

  void _maybeAddSystemNoiseRecommendation(
    List<Recommendation> out,
    List<AlignmentRecord> records,
  ) {
    final todayRecords = _todayRecords();
    if (todayRecords.isEmpty) return;

    final allNoise = todayRecords.every(
      (r) =>
          r.status == AlignmentStatus.unscheduled &&
          r.actualUsage.totalScreenMinutes == 0,
    );
    if (!allNoise) return;

    out.add(
      Recommendation(
        id: 'system_noise_observation',
        title: 'No app activity to look at yet',
        body:
            'MIRI has only seen your phone idling so far, and idle time '
            "isn't counted for or against you. Open the apps you normally "
            'use and MIRI will start picking up your pattern.',
        priority: 1,
        generatedAt: DateTime.now(),
        category: 'system_noise',
      ),
    );
  }

  void _maybeAddDistractionRecommendation(
    List<Recommendation> out,
    List<AlignmentRecord> records,
  ) {
    final scored = scoredWindowRecords;
    final distractedCount = scored.where((r) => r.wasDistracted).length;
    final distractedPercent = scored.isEmpty
        ? 0.0
        : distractedCount / scored.length;

    if (distractedPercent >= 0.25) {
      final worstCategory = dominantDistractionCategory;
      out.add(
        Recommendation(
          id: 'distraction_${worstCategory.name}',
          title: 'Where your plan slips',
          body:
              '${(distractedPercent * 100).round()}% of your check-ins '
              'landed on ${_categoryLabel(worstCategory).toLowerCase()} '
              'during time you had planned for something else. Try putting '
              'your hardest block earlier, before you open it.',
          priority: 1,
          generatedAt: DateTime.now(),
          category: 'distraction',
        ),
      );
    }
  }

  void _maybeAddGoldHourRecommendation(
    List<Recommendation> out,
    List<AlignmentRecord> records,
  ) {
    final goldHour = _user?.goldHourWindow;
    if (goldHour == null) return;

    final (start, end) = goldHour;

    // -- Edit 2: Wrapping-window safe filter ---------------------------------
    bool inGold(int h) =>
        start <= end ? (h >= start && h < end) : (h >= start || h < end);

    final goldHourRecords = scoredWindowRecords
        .where((r) => inGold(r.hour))
        .toList();
    if (goldHourRecords.isEmpty) return;

    final goldScore =
        goldHourRecords.fold<double>(0.0, (s, r) => s + r.status.scoreWeight) /
        goldHourRecords.length;

    if (goldScore < 1.0) {
      out.add(
        Recommendation(
          id: 'gold_hour_underuse',
          title: 'Protect your Gold Hour',
          body:
              'Your Gold Hour is $start:00\u2013$end:00 \u2014 the stretch '
              'your setup answers say you should be sharpest. Right now only '
              '${(goldScore * 100).round()}% of your check-ins in that window '
              'are on plan. Try moving one hard block into it.',
          priority: 1,
          generatedAt: DateTime.now(),
          category: 'gold_hour',
        ),
      );
    }
  }

  void _maybeAddAlignmentStreakRecommendation(
    List<Recommendation> out,
    List<AlignmentRecord> records,
  ) {
    final trend = alignmentTrend;
    if (trend > 0.15) {
      out.add(
        Recommendation(
          id: 'alignment_improving',
          title: 'Great momentum! \u{1F3AF}',
          body:
              'Your on-task score is trending up '
              '${(trend * 100).abs().round()}% compared to earlier in '
              'the ${_window.phraseForm} window. '
              'Keep your current routine.',
          priority: 3,
          generatedAt: DateTime.now(),
          category: 'alignment',
        ),
      );
    } else if (trend < -0.15) {
      out.add(
        Recommendation(
          id: 'alignment_declining',
          title: 'Score dipping \u2014 check your schedule',
          body:
              'Your on-task score dropped ~${(trend.abs() * 100).round()}% '
              'in the second half of the ${_window.phraseForm} '
              'window. Review your schedule blocks \u2014 they may need adjustment.',
          priority: 2,
          generatedAt: DateTime.now(),
          category: 'alignment',
        ),
      );
    }
  }

  void _maybeAddScheduleGapRecommendation(List<Recommendation> out) {
    if (_schedule == null) {
      out.add(
        Recommendation(
          id: 'no_schedule',
          title: 'MIRI needs a plan to compare against',
          body:
              "Without a schedule there's nothing to measure your phone use "
              'against. Open Schedule and set up a week \u2014 it takes about '
              'a minute.',
          priority: 1,
          generatedAt: DateTime.now(),
          category: 'alignment',
        ),
      );
      return;
    }
    final workBlocks = _schedule.blocks
        .where((b) => b.startTime.hour >= 9 && b.startTime.hour < 17)
        .toList();
    if (workBlocks.isEmpty) {
      out.add(
        Recommendation(
          id: 'schedule_no_daytime_blocks',
          title: 'Add daytime blocks to your schedule',
          body:
              'Your current schedule has no blocks between 9:00 and 17:00. '
              'Adding deep-work or study blocks will help MIRI give you '
              'more accurate on-task feedback.',
          priority: 2,
          generatedAt: DateTime.now(),
          category: 'alignment',
        ),
      );
    }
  }

  Recommendation _buildFirstDataRecommendation() => Recommendation(
    id: 'no_data_yet',
    title: 'Collecting your baseline\u2026',
    body:
        'MIRI is still building your ${_window.phraseForm} data picture. '
        'Keep using your phone as normal \u2014 insights will appear once '
        'enough records are collected.',
    priority: 3,
    generatedAt: DateTime.now(),
    category: 'alignment',
  );

  List<AlignmentRecord> _todayRecords() {
    final now = DateTime.now();
    return windowRecords.where((r) {
      return r.recordedAt.year == now.year &&
          r.recordedAt.month == now.month &&
          r.recordedAt.day == now.day;
    }).toList();
  }

  List<AlignmentRecord> _todayScoredRecords() {
    final now = DateTime.now();
    return scoredWindowRecords.where((r) {
      return r.recordedAt.year == now.year &&
          r.recordedAt.month == now.month &&
          r.recordedAt.day == now.day;
    }).toList();
  }

  String _categoryLabel(UsageCategory cat) {
    switch (cat) {
      case UsageCategory.social:
        return 'Social Media';
      case UsageCategory.entertainment:
        return 'Entertainment';
      case UsageCategory.productive:
        return 'Productive';
      case UsageCategory.communicative:
        return 'Messaging';
      case UsageCategory.utilities:
        return 'Utilities';
      case UsageCategory.unknown:
        return 'General';
    }
  }

  String _weekdayName(int weekday) {
    const names = <String>[
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    return names[(weekday - 1).clamp(0, 6)];
  }

  String _timeOfDayLabel(int hour) {
    if (hour < 12) return 'mornings';
    if (hour < 17) return 'afternoons';
    return 'evenings';
  }

  static void clearMemory() => _recommendationMemory.clear();
}

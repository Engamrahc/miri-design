// lib/models/alignment_record.dart

import 'package:cloud_firestore/cloud_firestore.dart';

import 'schedule_model.dart';

// -----------------------------------------------------------------------------
// UsageCategory
// -----------------------------------------------------------------------------

enum UsageCategory {
  productive, // Coding, writing, documents
  communicative, // Email, messaging (neutral)
  social, // Social media feeds
  entertainment, // Video, games, streaming
  utilities, // Settings, system apps
  unknown, // No activity sentinel / unclassified
}

// -----------------------------------------------------------------------------
// UsageStats - Snapshot of device usage at a given audit interval
// -----------------------------------------------------------------------------

/// A single usage snapshot covering one 10-minute audit window.
class UsageStats {
  const UsageStats({
    required this.timestamp,
    required this.totalScreenMinutes,
    required this.topApps,
    required this.category,
    this.unlockCount = 0,
    this.notificationCount = 0,
    this.alignmentScore,
    this.categoryBreakdownSeconds = const {},
  });

  final DateTime timestamp;
  final int totalScreenMinutes; // 0-60
  final List<AppUsageStat> topApps;
  final UsageCategory category;
  final int unlockCount;
  final int notificationCount;

  /// Optional pre-computed "Smart Alignment Math" score for this window.
  final double? alignmentScore;

  /// Seconds spent in each [UsageCategory] during this window.
  final Map<UsageCategory, int> categoryBreakdownSeconds;

  // -- Derived getters ---------------------------------------------------------

  int get hour => timestamp.hour;

  /// True when this is a "No Activity" sentinel emitted by [AlignmentService].
  bool get isNoActivity =>
      totalScreenMinutes == 0 &&
      topApps.isEmpty &&
      category == UsageCategory.unknown;

  /// True when usage constitutes a meaningful distraction.
  bool get isDistracted =>
      totalScreenMinutes > 20 &&
      (category == UsageCategory.social ||
          category == UsageCategory.entertainment);

  /// PILOT-01 - fraction of ALL measured screen time in this window that was
  /// spent in apps categorised as productive (the registry + the student's own
  /// categorisation from onboarding). Computed from [categoryBreakdownSeconds],
  /// which AlignmentService fills for every audited window. Returns 0.0 when
  /// no breakdown exists, so a window with no category evidence is never
  /// treated as productive.
  double get productiveShare {
    final total = categoryBreakdownSeconds.values.fold<int>(0, (a, b) => a + b);
    if (total <= 0) return 0.0;
    final productive = categoryBreakdownSeconds[UsageCategory.productive] ?? 0;
    return (productive / total).clamp(0.0, 1.0);
  }

  /// Fraction of screen time attributable to social/entertainment apps.
  double get socialAppFraction {
    if (totalScreenMinutes == 0) return 0.0;
    final socialMinutes = topApps
        .where(
          (a) =>
              a.category == UsageCategory.social ||
              a.category == UsageCategory.entertainment,
        )
        .fold<int>(0, (acc, a) => acc + a.minutesUsed);
    return (socialMinutes / totalScreenMinutes).clamp(0.0, 1.0);
  }

  /// Proxy for app-switch rate: distinct apps / total screen minutes.
  double get appSwitchRate {
    if (totalScreenMinutes == 0) return 0.0;
    final distinctApps = topApps.length;
    return (distinctApps / totalScreenMinutes).clamp(0.0, 1.0);
  }

  // -- copyWith ----------------------------------------------------------------

  UsageStats copyWith({
    DateTime? timestamp,
    int? totalScreenMinutes,
    List<AppUsageStat>? topApps,
    UsageCategory? category,
    int? unlockCount,
    int? notificationCount,
    double? alignmentScore,
    Map<UsageCategory, int>? categoryBreakdownSeconds,
  }) => UsageStats(
    timestamp: timestamp ?? this.timestamp,
    totalScreenMinutes: totalScreenMinutes ?? this.totalScreenMinutes,
    topApps: topApps ?? this.topApps,
    category: category ?? this.category,
    unlockCount: unlockCount ?? this.unlockCount,
    notificationCount: notificationCount ?? this.notificationCount,
    alignmentScore: alignmentScore ?? this.alignmentScore,
    categoryBreakdownSeconds:
        categoryBreakdownSeconds ?? this.categoryBreakdownSeconds,
  );

  // -- Serialisation -----------------------------------------------------------

  Map<String, dynamic> toMap() => {
    'timestamp': Timestamp.fromDate(timestamp),
    'totalScreenMinutes': totalScreenMinutes,
    'topApps': topApps.map((a) => a.toMap()).toList(),
    'category': category.name,
    'unlockCount': unlockCount,
    'notificationCount': notificationCount,
    if (alignmentScore != null) 'alignmentScore': alignmentScore,
    'categoryBreakdownSeconds': categoryBreakdownSeconds.map(
      (k, v) => MapEntry(k.name, v),
    ),
  };

  factory UsageStats.fromMap(Map<String, dynamic> map) => UsageStats(
    timestamp: (map['timestamp'] as Timestamp).toDate(),
    totalScreenMinutes: (map['totalScreenMinutes'] as num).toInt(),
    topApps: (map['topApps'] as List? ?? [])
        .map((a) => AppUsageStat.fromMap(Map<String, dynamic>.from(a)))
        .toList(),
    category: UsageCategory.values.firstWhere(
      (e) => e.name == (map['category'] as String? ?? 'unknown'),
      orElse: () => UsageCategory.unknown,
    ),
    unlockCount: (map['unlockCount'] as num?)?.toInt() ?? 0,
    notificationCount: (map['notificationCount'] as num?)?.toInt() ?? 0,
    alignmentScore: (map['alignmentScore'] as num?)?.toDouble(),
    categoryBreakdownSeconds: _decodeCategoryBreakdown(
      map['categoryBreakdownSeconds'],
    ),
  );

  static Map<UsageCategory, int> _decodeCategoryBreakdown(dynamic raw) {
    if (raw == null) return const {};
    final map = Map<String, dynamic>.from(raw as Map);
    final result = <UsageCategory, int>{};
    for (final entry in map.entries) {
      final cat = UsageCategory.values.cast<UsageCategory?>().firstWhere(
        (e) => e?.name == entry.key,
        orElse: () => null,
      );
      if (cat != null) {
        result[cat] = (entry.value as num).toInt();
      }
    }
    return result;
  }
}

// -----------------------------------------------------------------------------
// AppUsageStat - Per-app breakdown within a UsageStats entry
// -----------------------------------------------------------------------------

class AppUsageStat {
  const AppUsageStat({
    required this.packageName,
    required this.appName,
    required this.minutesUsed,
    required this.category,
  });

  final String packageName;
  final String appName;
  final int minutesUsed;
  final UsageCategory category;

  Map<String, dynamic> toMap() => {
    'packageName': packageName,
    'appName': appName,
    'minutesUsed': minutesUsed,
    'category': category.name,
  };

  factory AppUsageStat.fromMap(Map<String, dynamic> map) => AppUsageStat(
    packageName: map['packageName'] as String? ?? '',
    appName: map['appName'] as String? ?? 'Unknown App',
    minutesUsed: (map['minutesUsed'] as num?)?.toInt() ?? 0,
    category: UsageCategory.values.firstWhere(
      (e) => e.name == (map['category'] as String? ?? 'unknown'),
      orElse: () => UsageCategory.unknown,
    ),
  );
}

// -----------------------------------------------------------------------------
// AlignmentStatus - The verdict for a given audit window
// -----------------------------------------------------------------------------

// -----------------------------------------------------------------------------
// UsageSource - HOW a window was measured (ISO-03)
// -----------------------------------------------------------------------------
//
// The two paths do not agree. `events` pairs MOVE_TO_FOREGROUND /
// MOVE_TO_BACKGROUND from the UsageEvents stream and is window-accurate.
// `plugin` sums cumulative queryUsageStats totals via the app_usage package
// and runs high - one observed 60-minute window read 18 min / social via the
// plugin against 13 min / entertainment via events.
//
// The plugin path exists only because the MethodChannel is unavailable in the
// WorkManager background isolate (BG-01). Recording which path produced a row
// lets the analysis state the split instead of averaging over it, and lets
// AlignmentService give the accurate path precedence.
enum UsageSource { events, plugin }

enum AlignmentStatus {
  aligned,
  partiallyAligned,
  misaligned,
  distracted,
  skipped,
  unscheduled,

  /// ISO-02 - the window carried too little screen time to be scored either
  /// way. Distinct from `skipped` (block logged, no usage data at all) and
  /// from `unscheduled` (no intention to score against). Appended LAST so no
  /// previously persisted ordinal shifts; serialisation is by name regardless.
  lowSignal,
}

extension AlignmentStatusExtension on AlignmentStatus {
  // -- Edit 2a: Updated humanLabel getter -----------------------------------

  /// Short label shown in charts, badges, and tooltips.
  String get humanLabel {
    switch (this) {
      case AlignmentStatus.aligned:
        return 'On plan';
      case AlignmentStatus.partiallyAligned:
        return 'Mostly on plan';
      case AlignmentStatus.misaligned:
        return 'Off plan';
      case AlignmentStatus.distracted:
        return 'Took a break';
      case AlignmentStatus.skipped:
        return 'Not logged';
      case AlignmentStatus.unscheduled:
        return 'Free time';
      case AlignmentStatus.lowSignal:
        return 'Not enough to judge';
    }
  }

  /// Legacy [label] getter preserved for compatibility.
  String get label => humanLabel;

  /// One-sentence plain-English definition shown in tooltips and onboarding.
  String get tenWordDefinition {
    switch (this) {
      case AlignmentStatus.aligned:
        return 'Your phone use matched your intentions this block.';
      case AlignmentStatus.partiallyAligned:
        return 'Mostly on plan, but pulled toward distraction somewhat.';
      case AlignmentStatus.misaligned:
        return 'Phone use drifted well outside what you planned today.';
      case AlignmentStatus.distracted:
        return 'Phone pulled you away from what you planned to do.';
      case AlignmentStatus.skipped:
        return 'Block was logged but no usage data was recorded.';
      case AlignmentStatus.unscheduled:
        return 'No block scheduled \u2014 phone use is not being scored.';
      case AlignmentStatus.lowSignal:
        return 'Too little phone use this window to judge either way.';
    }
  }

  bool get isPositive =>
      this == AlignmentStatus.aligned ||
      this == AlignmentStatus.partiallyAligned;

  /// Weighted score used for trend and forecast calculations.
  double get scoreWeight {
    switch (this) {
      case AlignmentStatus.aligned:
        return 1.0;
      case AlignmentStatus.partiallyAligned:
        return 0.5;
      case AlignmentStatus.misaligned:
        return 0.0;
      case AlignmentStatus.distracted:
        return -0.2;
      case AlignmentStatus.skipped:
        return 0.0;
      case AlignmentStatus.unscheduled:
        return 0.0;
      case AlignmentStatus.lowSignal:
        return 0.0;
    }
  }
}

// -----------------------------------------------------------------------------
// AlignmentRecord - Maps intention (ScheduleBlock) vs. actual (UsageStats)
// -----------------------------------------------------------------------------

class AlignmentRecord {
  const AlignmentRecord({
    required this.id,
    required this.userId,
    required this.recordedAt,
    required this.hour,
    required this.status,
    required this.actualUsage,
    this.intendedBlockId,
    this.intendedBlockType,
    this.scheduleId,
    this.reflectionNote,
    this.manualOverride = false,
    this.usageSource = UsageSource.events,
  });

  final String id;
  final String userId;
  final DateTime recordedAt;

  /// Hour-of-day (0-23) that this record covers.
  final int hour;

  final AlignmentStatus status;
  final UsageStats actualUsage;

  // -- Intention context (null when no block covered this window) -------------
  final String? intendedBlockId;
  final ScheduleBlockType? intendedBlockType;
  final String? scheduleId;

  // -- Optional user reflection -----------------------------------------------
  final String? reflectionNote;
  final bool manualOverride;

  // -- Measurement provenance (ISO-03) ----------------------------------------
  /// Which usage-reading path produced [actualUsage]. Defaults to
  /// [UsageSource.events]; rows written before this field existed deserialise
  /// to the same value, since only the background fallback was ever the other
  /// path and it did not persist anything until BG-01 was fixed.
  final UsageSource usageSource;

  bool get wasDistracted => status == AlignmentStatus.distracted;
  bool get wasAligned => status.isPositive;

  // --------------------------------------------------------------------------
  // deriveStatus - Intent vs. Reality classifier
  // --------------------------------------------------------------------------

  /// Screen-time floor, in minutes, below which a WORK block carries too
  /// little evidence to be scored. Recovery and physical blocks are exempt -
  /// see deriveStatus().
  static const int lowSignalMinutes = 10;

  /// PILOT-01 - productive-share cut-offs for heavy-use windows (see
  /// [_heavyUseStatus]). At or above [productiveShareAligned] the heavy use IS
  /// the studying (e.g. 35 min in Google Docs during a study block). Above
  /// [productiveShareMostly] most of it was productive, so it is scored as
  /// partially aligned rather than off plan. Neither result triggers an audit
  /// nudge; only `misaligned` and `distracted` do (AlignmentService._maybeNudge).
  static const double productiveShareAligned = 0.8;
  static const double productiveShareMostly = 0.5;

  /// PILOT-01 - status for a window whose screen time crossed a heavy-use
  /// threshold. Before PILOT-01 every such window returned `misaligned`
  /// regardless of WHICH apps filled it.
  static AlignmentStatus _heavyUseStatus(UsageStats usage) {
    final share = usage.productiveShare;
    if (share >= productiveShareAligned) return AlignmentStatus.aligned;
    if (share > productiveShareMostly) return AlignmentStatus.partiallyAligned;
    return AlignmentStatus.misaligned;
  }

  static AlignmentStatus deriveStatus({
    required UsageStats usage,
    ScheduleBlock? scheduledBlock,
  }) {
    if (scheduledBlock == null) return AlignmentStatus.unscheduled;

    // No Activity sentinel - cannot confirm alignment.
    if (usage.isNoActivity) return AlignmentStatus.unscheduled;

    final isHighCog = scheduledBlock.type.isHighCognitive;
    final isDistracted = usage.isDistracted;
    final screenMins = usage.totalScreenMinutes;

    if (isHighCog && isDistracted) return AlignmentStatus.distracted;
    // PILOT-01 - was `return AlignmentStatus.misaligned;` unconditionally.
    if (isHighCog && screenMins > 30) return _heavyUseStatus(usage);

    // ISO-03 - a scheduled Leisure or Social block cannot be "misaligned" by
    // screen time. The student planned to be on their phone; doing it is
    // following the plan, and MIRI nagging them for it is the app arguing
    // with its own schedule. Sits above the ladder for the same reason the
    // recovery guard does: below it, the ladder asks the wrong question.
    if (scheduledBlock.type.isDiscretionary) {
      return AlignmentStatus.aligned;
    }

    if (scheduledBlock.type.isRecovery && screenMins < 10) {
      return AlignmentStatus.aligned;
    }

    if (scheduledBlock.type.isPhysical) {
      if (screenMins < 15) return AlignmentStatus.aligned;
      return AlignmentStatus.partiallyAligned;
    }

    // ISO-02 - low-signal guard.
    //
    // Previously ANY window under 10 minutes returned `aligned`, so a
    // deep-work hour containing 5 minutes of Facebook (dominant category
    // entertainment, alignmentScore 0.00) was persisted as "On plan" and
    // counted at scoreWeight 1.0. That records the ABSENCE of evidence as
    // evidence of success, and those rows then seed the drift forecast.
    //
    // Recovery and physical blocks are handled ABOVE this guard on purpose:
    // for those, not touching the phone IS the intended behaviour, so low
    // screen time is genuine positive evidence.
    //
    // For work blocks the reading depends on WHAT the little usage was. A few
    // minutes of documents or a browser is consistent with working; a few
    // minutes of social or entertainment is consistent with drifting but is
    // not enough to call it distraction either. The ambiguous case is
    // reported as lowSignal rather than guessed.
    if (screenMins < lowSignalMinutes) {
      return usage.socialAppFraction > 0.5
          ? AlignmentStatus.lowSignal
          : AlignmentStatus.aligned;
    }

    if (screenMins < 25) return AlignmentStatus.partiallyAligned;
    // PILOT-01 - was `return AlignmentStatus.misaligned;` unconditionally.
    // This rung is reached by high-cognitive blocks at 25-30 min AND by every
    // other work-type block (shallowWork, meeting, custom, routine, meal,
    // commute, buffer, transition) at 25+ min.
    return _heavyUseStatus(usage);
  }

  // --------------------------------------------------------------------------
  // Serialisation
  // --------------------------------------------------------------------------

  Map<String, dynamic> toMap() => {
    'id': id,
    'userId': userId,
    'recordedAt': Timestamp.fromDate(recordedAt),
    'hour': hour,
    'status': status.name,
    'actualUsage': actualUsage.toMap(),
    'intendedBlockId': intendedBlockId,
    'intendedBlockType': intendedBlockType?.name,
    'scheduleId': scheduleId,
    'reflectionNote': reflectionNote,
    'manualOverride': manualOverride,
    'usageSource': usageSource.name,
  };

  factory AlignmentRecord.fromMap(Map<String, dynamic> map) => AlignmentRecord(
    id: map['id'] as String,
    userId: map['userId'] as String,
    recordedAt: (map['recordedAt'] as Timestamp).toDate(),
    hour:
        (map['hour'] as num?)?.toInt() ??
        (map['recordedAt'] as Timestamp).toDate().hour,
    status: AlignmentStatus.values.firstWhere(
      (e) => e.name == (map['status'] as String? ?? 'unscheduled'),
      orElse: () => AlignmentStatus.unscheduled,
    ),
    actualUsage: UsageStats.fromMap(
      Map<String, dynamic>.from(map['actualUsage'] as Map),
    ),
    intendedBlockId: map['intendedBlockId'] as String?,
    intendedBlockType: map['intendedBlockType'] != null
        ? ScheduleBlockType.values.firstWhere(
            (e) => e.name == map['intendedBlockType'],
            orElse: () => ScheduleBlockType.custom,
          )
        : null,
    scheduleId: map['scheduleId'] as String?,
    reflectionNote: map['reflectionNote'] as String?,
    manualOverride: map['manualOverride'] as bool? ?? false,
    usageSource: UsageSource.values.firstWhere(
      (e) => e.name == (map['usageSource'] as String? ?? 'events'),
      orElse: () => UsageSource.events,
    ),
  );

  factory AlignmentRecord.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return AlignmentRecord.fromMap({...data, 'id': data['id'] ?? doc.id});
  }

  AlignmentRecord copyWith({
    AlignmentStatus? status,
    String? reflectionNote,
    bool? manualOverride,
  }) => AlignmentRecord(
    id: id,
    userId: userId,
    recordedAt: recordedAt,
    hour: hour,
    status: status ?? this.status,
    actualUsage: actualUsage,
    intendedBlockId: intendedBlockId,
    intendedBlockType: intendedBlockType,
    scheduleId: scheduleId,
    reflectionNote: reflectionNote ?? this.reflectionNote,
    manualOverride: manualOverride ?? this.manualOverride,
    usageSource: usageSource,
  );
}

// -----------------------------------------------------------------------------
// DailyAlignmentSummary - Aggregate for a single calendar day
// -----------------------------------------------------------------------------

// -- Edit 2b: Updated DailyAlignmentSummary class ---------------------------

class DailyAlignmentSummary {
  const DailyAlignmentSummary({required this.date, required this.records});

  final DateTime date;
  final List<AlignmentRecord> records;

  /// Minimum scored windows before a numeric score is honest enough to show.
  /// Below this, a percentage is noise rendered as a grade.
  static const int minScoredForScore = 3;

  int get totalBlocks => records.length;

  /// Windows that were actually evaluated against an intention.
  ///
  /// BUGFIX: `unscheduled` and `skipped` were previously counted in the
  /// alignmentScore denominator. Both carry scoreWeight 0.0, so free time with
  /// no schedule block dragged the day's score toward 0% — a student who
  /// planned nothing and used their phone lightly scored a red 0. Free time is
  /// not a failure, so it is excluded from scoring entirely.
  List<AlignmentRecord> get scoredRecords => records
      .where(
        (r) =>
            r.status != AlignmentStatus.unscheduled &&
            r.status != AlignmentStatus.skipped &&
            r.status != AlignmentStatus.lowSignal,
      )
      .toList();

  int get scoredCount => scoredRecords.length;

  int get alignedCount =>
      records.where((r) => r.status == AlignmentStatus.aligned).length;

  /// Windows the student was on plan for, fully or mostly.
  /// This is the count surfaced in the Reflect tab — a student can verify it
  /// against their own memory of the day, unlike a weighted percentage.
  int get goodSessionCount => scoredRecords.where((r) => r.wasAligned).length;

  int get distractedCount => records.where((r) => r.wasDistracted).length;

  /// True once there is enough evidence to render a numeric score.
  bool get hasEnoughDataForScore => scoredCount >= minScoredForScore;

  /// Normalised alignment score for this day, in the range [0.0, 1.0].
  ///
  /// Sums raw scoreWeights (negative for distracted windows), divides by the
  /// count of SCORED windows only, then clamps — preserving the -0.2
  /// distraction penalty in the average before the floor is applied.
  double get alignmentScore {
    final scored = scoredRecords;
    if (scored.isEmpty) return 0.0;
    final weightedSum = scored.fold<double>(
      0.0,
      (acc, r) => acc + r.status.scoreWeight,
    );
    return (weightedSum / scored.length).clamp(0.0, 1.0);
  }

  /// Null until [hasEnoughDataForScore]. UI should render a learning state
  /// rather than a number whenever this is null.
  double? get alignmentScoreOrNull =>
      hasEnoughDataForScore ? alignmentScore : null;

  Map<int, AlignmentRecord> get byHour => {for (final r in records) r.hour: r};
}

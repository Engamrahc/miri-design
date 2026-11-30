import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

// -----------------------------------------------------------------------------
// Block Types
// -----------------------------------------------------------------------------

enum ScheduleBlockType {
  deepWork,
  shallowWork,
  meeting,
  study,
  creative,
  gym,
  cardio,
  yoga,
  walk,
  nap,
  meditation,
  breathwork,
  meal,
  commute,
  social,
  leisure,
  routine,
  buffer,
  transition,
  custom,
}

extension ScheduleBlockTypeExtension on ScheduleBlockType {
  String get label {
    switch (this) {
      // UX-SCHED-01: the enum values stay (Firestore stores `type.name`, and
      // isHighCognitive / deriveStatus / tests key off them); only the words
      // students see change. "Deep Work" and "Shallow Work" are also the
      // names of two ANN classes, so a block called "Deep Work" invited the
      // reading "MIRI thinks I'm in Deep Work". Existing deepWork blocks now
      // read "Study" (same high-cognitive behaviour as `study`); shallowWork
      // reads "Light tasks" and is NOT high-cognitive (unchanged).
      case ScheduleBlockType.deepWork:
        return 'Study';
      case ScheduleBlockType.shallowWork:
        return 'Light tasks';
      case ScheduleBlockType.meeting:
        return 'Meeting';
      case ScheduleBlockType.study:
        return 'Study';
      case ScheduleBlockType.creative:
        return 'Creative';
      case ScheduleBlockType.gym:
        return 'Gym';
      case ScheduleBlockType.cardio:
        return 'Cardio';
      case ScheduleBlockType.yoga:
        return 'Yoga';
      case ScheduleBlockType.walk:
        return 'Walk';
      case ScheduleBlockType.nap:
        return 'Nap';
      case ScheduleBlockType.meditation:
        return 'Meditation';
      case ScheduleBlockType.breathwork:
        return 'Breathwork';
      case ScheduleBlockType.meal:
        return 'Meal';
      case ScheduleBlockType.commute:
        return 'Commute';
      case ScheduleBlockType.social:
        return 'Social';
      case ScheduleBlockType.leisure:
        return 'Leisure';
      case ScheduleBlockType.routine:
        return 'Routine';
      case ScheduleBlockType.buffer:
        return 'Buffer';
      case ScheduleBlockType.transition:
        return 'Transition';
      case ScheduleBlockType.custom:
        return 'Custom';
    }
  }

  /// UX-SCHED-01 - offered in the Add Block picker. deepWork is hidden
  /// because it is a duplicate of `study` for students (both high-cognitive,
  /// both labelled "Study"); it is never deleted, so stored blocks and
  /// records still parse. See [kPickableBlockTypes] for the order shown.
  bool get isPickable => this != ScheduleBlockType.deepWork;

  bool get isHighCognitive => const {
    ScheduleBlockType.deepWork,
    ScheduleBlockType.study,
    ScheduleBlockType.creative,
  }.contains(this);

  bool get isRecovery => const {
    ScheduleBlockType.nap,
    ScheduleBlockType.meditation,
    ScheduleBlockType.breathwork,
  }.contains(this);

  bool get isPhysical => const {
    ScheduleBlockType.gym,
    ScheduleBlockType.cardio,
    ScheduleBlockType.yoga,
    ScheduleBlockType.walk,
  }.contains(this);

  /// ISO-03 - blocks where using the phone IS the intention.
  ///
  /// The mirror image of [isRecovery]: there, low screen time is the positive
  /// evidence; here, screen time is. Without this, leisure and social fell
  /// through deriveStatus() to the work-block ladder and 25+ minutes of
  /// scrolling during a block the student deliberately scheduled for
  /// scrolling came back as `misaligned`.
  bool get isDiscretionary => const {
    ScheduleBlockType.leisure,
    ScheduleBlockType.social,
  }.contains(this);

  Color get color {
    switch (this) {
      case ScheduleBlockType.deepWork:
      case ScheduleBlockType.study:
      case ScheduleBlockType.creative:
        return const Color(0xFF3B7A07); // deep lime
      case ScheduleBlockType.gym:
      case ScheduleBlockType.cardio:
      case ScheduleBlockType.yoga:
      case ScheduleBlockType.walk:
        return const Color(0xFF1D4ED8); // blue-700
      case ScheduleBlockType.nap:
      case ScheduleBlockType.meditation:
      case ScheduleBlockType.breathwork:
        return const Color(0xFF7E22CE); // purple-700
      case ScheduleBlockType.meeting:
      case ScheduleBlockType.social:
        return const Color(0xFFB45309); // amber-700
      case ScheduleBlockType.shallowWork:
      case ScheduleBlockType.routine:
        return const Color(0xFF475569); // slate-600
      case ScheduleBlockType.meal:
        return const Color(0xFFC2410C); // orange-700
      default:
        return const Color(0xFF64748B); // slate-500
    }
  }

  String get iconName {
    switch (this) {
      case ScheduleBlockType.deepWork:
        return 'brain';
      case ScheduleBlockType.gym:
        return 'dumbbell';
      case ScheduleBlockType.study:
        return 'book_open';
      case ScheduleBlockType.nap:
        return 'moon';
      case ScheduleBlockType.meeting:
        return 'users';
      case ScheduleBlockType.meal:
        return 'utensils';
      case ScheduleBlockType.meditation:
        return 'heart';
      case ScheduleBlockType.creative:
        return 'palette';
      default:
        return 'clock';
    }
  }
}

/// UX-SCHED-01 - the Add Block picker's list, in display order: "Study"
/// first (the default), then "Light tasks" (shallowWork: low-intensity, not
/// high-cognitive, so the buddy stays neutral), then every other pickable
/// type in enum order. deepWork is excluded (see isPickable).
final List<ScheduleBlockType> kPickableBlockTypes = <ScheduleBlockType>[
  ScheduleBlockType.study,
  ScheduleBlockType.shallowWork,
  ...ScheduleBlockType.values.where(
    (t) =>
        t.isPickable &&
        t != ScheduleBlockType.study &&
        t != ScheduleBlockType.shallowWork,
  ),
];

// -----------------------------------------------------------------------------
// MIRI-SCHED-02 - custom task look (icon + colour)
//
// Stored as plain values on the block ('iconKey', 'colorValue') so old
// documents without them still parse, and the block TYPE keeps deciding how
// MIRI behaves (isHighCognitive etc.). Look and behaviour are separate on
// purpose: a student can paint a study block pink without turning MIRI off.
// -----------------------------------------------------------------------------

const Map<String, IconData> kMiriTaskIcons = <String, IconData>{
  'book': Icons.menu_book_rounded,
  'brain': Icons.psychology_rounded,
  'code': Icons.code_rounded,
  'calc': Icons.calculate_rounded,
  'science': Icons.science_rounded,
  'write': Icons.edit_note_rounded,
  'art': Icons.palette_rounded,
  'music': Icons.music_note_rounded,
  'group': Icons.groups_rounded,
  'work': Icons.work_outline_rounded,
  'gym': Icons.fitness_center_rounded,
  'walk': Icons.directions_walk_rounded,
  'meal': Icons.restaurant_rounded,
  'coffee': Icons.local_cafe_rounded,
  'sleep': Icons.bedtime_rounded,
  'calm': Icons.self_improvement_rounded,
  'game': Icons.sports_esports_rounded,
  'chores': Icons.cleaning_services_rounded,
  'commute': Icons.directions_bus_rounded,
  'star': Icons.star_rounded,
};

const List<Color> kMiriTaskColors = <Color>[
  Color(0xFF3B7A07), // lime (MIRI accent)
  Color(0xFF0891B2), // cyan
  Color(0xFF2563EB), // blue
  Color(0xFF7C3AED), // violet
  Color(0xFFDB2777), // pink
  Color(0xFFDC2626), // red
  Color(0xFFEA580C), // orange
  Color(0xFFCA8A04), // gold
  Color(0xFF0D9488), // teal
  Color(0xFF475569), // slate
];

IconData defaultIconForType(ScheduleBlockType t) => switch (t) {
  ScheduleBlockType.deepWork || ScheduleBlockType.study => Icons.menu_book_rounded,
  ScheduleBlockType.creative => Icons.palette_rounded,
  ScheduleBlockType.shallowWork => Icons.checklist_rounded,
  ScheduleBlockType.meeting => Icons.groups_rounded,
  ScheduleBlockType.gym ||
  ScheduleBlockType.cardio ||
  ScheduleBlockType.yoga => Icons.fitness_center_rounded,
  ScheduleBlockType.walk => Icons.directions_walk_rounded,
  ScheduleBlockType.nap => Icons.bedtime_rounded,
  ScheduleBlockType.meditation ||
  ScheduleBlockType.breathwork => Icons.self_improvement_rounded,
  ScheduleBlockType.meal => Icons.restaurant_rounded,
  ScheduleBlockType.commute => Icons.directions_bus_rounded,
  ScheduleBlockType.social => Icons.forum_rounded,
  ScheduleBlockType.leisure => Icons.sports_esports_rounded,
  ScheduleBlockType.routine => Icons.repeat_rounded,
  _ => Icons.schedule_rounded,
};

// -----------------------------------------------------------------------------
// ScheduleBlock
// -----------------------------------------------------------------------------

class ScheduleBlock {
  const ScheduleBlock({
    required this.id,
    required this.type,
    required this.startTime,
    required this.endTime,
    this.label,
    this.notes,
    this.isFlexible = false,
    this.isRecurring = false,
    this.recurrenceDays = const [],
    this.targetDurationMinutes,
    this.colorValue,
    this.iconKey,
  });

  /// MIRI-SCHED-02 - optional custom look. Null = use the type's default.
  final int? colorValue;
  final String? iconKey;

  Color get displayColor =>
      colorValue != null ? Color(colorValue!) : type.color;

  IconData get displayIcon =>
      kMiriTaskIcons[iconKey] ?? defaultIconForType(type);

  final String id;
  final ScheduleBlockType type;
  final TimeOfDay startTime;
  final TimeOfDay endTime;
  final String? label;
  final String? notes;
  final bool isFlexible;
  final bool isRecurring;
  final List<int> recurrenceDays;
  final int? targetDurationMinutes;

  String get displayLabel => label ?? type.label;

  int get durationMinutes {
    final startMins = startTime.hour * 60 + startTime.minute;
    final endMins = endTime.hour * 60 + endTime.minute;
    return endMins - startMins;
  }

  int get startHour => startTime.hour;
  int get startTotalMinutes => startTime.hour * 60 + startTime.minute;

  /// Raw end offset from midnight, in minutes. May be <= [startTotalMinutes]
  /// for a block authored as overnight (22:00-02:00); use
  /// [effectiveEndMinutes] for any interval arithmetic.
  int get endTotalMinutes => endTime.hour * 60 + endTime.minute;

  /// End offset clamped to the authoring day.
  ///
  /// The editor cannot currently produce a block that wraps past midnight, but
  /// a hand-edited or legacy Firestore document can. Rather than silently
  /// inventing a second-day segment, such a block is treated as running to
  /// end-of-day. Conservative and, crucially, never negative - a negative span
  /// would make every overlap computation below return 0 and make the block
  /// invisible to the audit, which is the class of defect this section exists
  /// to remove.
  int get effectiveEndMinutes =>
      endTotalMinutes > startTotalMinutes ? endTotalMinutes : 24 * 60;

  /// True when [minutesSinceMidnight] falls inside this block, half-open
  /// [start, end) so back-to-back blocks never both match at the boundary.
  bool containsMinute(int minutesSinceMidnight) =>
      minutesSinceMidnight >= startTotalMinutes &&
      minutesSinceMidnight < effectiveEndMinutes;

  /// Minutes of overlap between this block and the half-open minute range
  /// [rangeStart, rangeEnd). Zero when they do not intersect.
  int overlapMinutes(int rangeStart, int rangeEnd) {
    final lo = startTotalMinutes > rangeStart ? startTotalMinutes : rangeStart;
    final hi = effectiveEndMinutes < rangeEnd ? effectiveEndMinutes : rangeEnd;
    final span = hi - lo;
    return span > 0 ? span : 0;
  }

  bool occursOn(int weekday) {
    if (!isRecurring || recurrenceDays.isEmpty) return true;
    return recurrenceDays.contains(weekday);
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'type': type.name,
    'startHour': startTime.hour,
    'startMinute': startTime.minute,
    'endHour': endTime.hour,
    'endMinute': endTime.minute,
    'label': label,
    'notes': notes,
    'isFlexible': isFlexible,
    'isRecurring': isRecurring,
    'recurrenceDays': recurrenceDays,
    'targetDurationMinutes': targetDurationMinutes,
    if (colorValue != null) 'colorValue': colorValue,
    if (iconKey != null) 'iconKey': iconKey,
  };

  Map<String, dynamic> toJson() => toMap();

  factory ScheduleBlock.fromMap(Map<String, dynamic> map) => ScheduleBlock(
    id: map['id'] as String,
    type: ScheduleBlockType.values.firstWhere(
      (e) => e.name == map['type'],
      orElse: () => ScheduleBlockType.custom,
    ),
    startTime: TimeOfDay(
      hour: (map['startHour'] as num).toInt(),
      minute: (map['startMinute'] as num).toInt(),
    ),
    endTime: TimeOfDay(
      hour: (map['endHour'] as num).toInt(),
      minute: (map['endMinute'] as num).toInt(),
    ),
    label: map['label'] as String?,
    notes: map['notes'] as String?,
    isFlexible: map['isFlexible'] as bool? ?? false,
    isRecurring: map['isRecurring'] as bool? ?? false,
    recurrenceDays: List<int>.from(map['recurrenceDays'] ?? []),
    targetDurationMinutes: (map['targetDurationMinutes'] as num?)?.toInt(),
    colorValue: (map['colorValue'] as num?)?.toInt(),
    iconKey: map['iconKey'] as String?,
  );

  ScheduleBlock copyWith({
    ScheduleBlockType? type,
    TimeOfDay? startTime,
    TimeOfDay? endTime,
    String? label,
    String? notes,
    bool? isFlexible,
    bool? isRecurring,
    List<int>? recurrenceDays,
    int? targetDurationMinutes,
    int? colorValue,
    String? iconKey,
  }) => ScheduleBlock(
    id: id,
    type: type ?? this.type,
    startTime: startTime ?? this.startTime,
    endTime: endTime ?? this.endTime,
    label: label ?? this.label,
    notes: notes ?? this.notes,
    isFlexible: isFlexible ?? this.isFlexible,
    isRecurring: isRecurring ?? this.isRecurring,
    recurrenceDays: recurrenceDays ?? this.recurrenceDays,
    targetDurationMinutes: targetDurationMinutes ?? this.targetDurationMinutes,
    colorValue: colorValue ?? this.colorValue,
    iconKey: iconKey ?? this.iconKey,
  );
}

// -----------------------------------------------------------------------------
// WeeklySchedule
// -----------------------------------------------------------------------------

class WeeklySchedule {
  const WeeklySchedule({Map<int, List<ScheduleBlock>>? days})
    : _days = days ?? const {};

  final Map<int, List<ScheduleBlock>> _days;

  List<ScheduleBlock> get allBlocks {
    final seen = <String>{};
    final result = <ScheduleBlock>[];
    for (final blocks in _days.values) {
      for (final b in blocks) {
        if (seen.add(b.id)) result.add(b);
      }
    }
    return result;
  }

  List<ScheduleBlock> blocksForDay(int weekday) {
    final list = List<ScheduleBlock>.from(_days[weekday] ?? []);
    list.sort((a, b) => a.startTotalMinutes.compareTo(b.startTotalMinutes));
    return list;
  }

  WeeklySchedule withBlockOnDay(int weekday, ScheduleBlock block) {
    final updated = Map<int, List<ScheduleBlock>>.from(_days);
    final existing = List<ScheduleBlock>.from(updated[weekday] ?? []);
    // COR-01 FIX - replace only an exact match: same id (editing an existing
    // block) or an identical start slot to the MINUTE (re-assigning a slot).
    // The previous hour-only match deleted any co-hour block (9:00 vs 9:30).
    var idx = existing.indexWhere((b) => b.id == block.id);
    if (idx < 0) {
      idx = existing.indexWhere(
        (b) =>
            b.startTime.hour == block.startTime.hour &&
            b.startTime.minute == block.startTime.minute,
      );
    }
    if (idx >= 0) {
      existing[idx] = block;
    } else {
      existing.add(block);
    }
    updated[weekday] = existing;
    return WeeklySchedule(days: updated);
  }

  WeeklySchedule copyDayToWeekdays(int sourceDay, List<int> targetDays) {
    final sourceBlocks = blocksForDay(sourceDay);
    final updated = Map<int, List<ScheduleBlock>>.from(_days);
    for (final day in targetDays) {
      if (day == sourceDay) continue;
      updated[day] = sourceBlocks
          .map(
            (b) => ScheduleBlock(
              id: '${b.id}_day$day',
              type: b.type,
              startTime: b.startTime,
              endTime: b.endTime,
              label: b.label,
              notes: b.notes,
              isFlexible: b.isFlexible,
              isRecurring: true,
              recurrenceDays: [day],
              targetDurationMinutes: b.targetDurationMinutes,
            ),
          )
          .toList();
    }
    return WeeklySchedule(days: updated);
  }

  WeeklySchedule removeBlockFromDay(int weekday, String blockId) {
    final updated = Map<int, List<ScheduleBlock>>.from(_days);
    updated[weekday] = (updated[weekday] ?? [])
        .where((b) => b.id != blockId)
        .toList();
    return WeeklySchedule(days: updated);
  }

  List<Map<String, dynamic>> toMapList() {
    final result = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final entry in _days.entries) {
      for (final block in entry.value) {
        if (seen.add('${block.id}_${entry.key}')) {
          result.add({...block.toMap(), '_weekday': entry.key});
        }
      }
    }
    return result;
  }

  Map<String, dynamic> toJson() => {'weeklyBlocks': toMapList()};

  factory WeeklySchedule.fromMapList(List<dynamic> list) {
    final days = <int, List<ScheduleBlock>>{};
    for (final item in list) {
      final map = Map<String, dynamic>.from(item as Map);
      final weekday = (map['_weekday'] as num?)?.toInt() ?? 1;
      days
          .putIfAbsent(weekday, () => [])
          .add(ScheduleBlock.fromMap(map..remove('_weekday')));
    }
    return WeeklySchedule(days: days);
  }

  bool get isEmpty => _days.isEmpty || _days.values.every((l) => l.isEmpty);
}

// -----------------------------------------------------------------------------
// ScheduleModel
// -----------------------------------------------------------------------------

class ScheduleModel {
  const ScheduleModel({
    required this.id,
    required this.userId,
    required this.name,
    required this.blocks,
    required this.createdAt,
    this.description,
    this.isDefault = false,
    this.isTemplate = false,
    this.activeWeekdays = const [1, 2, 3, 4, 5],
    this.updatedAt,
    this.archivedAt,
    WeeklySchedule? weeklySchedule,
  }) : _weeklySchedule = weeklySchedule;

  final String id;
  final String userId;
  final String name;
  final String? description;
  final List<ScheduleBlock> blocks;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final DateTime? archivedAt;
  final bool isDefault;
  final bool isTemplate;
  final List<int> activeWeekdays;

  final WeeklySchedule? _weeklySchedule;
  WeeklySchedule? get weeklySchedule => _weeklySchedule;

  bool get isArchived => archivedAt != null;
  bool get isActive => archivedAt == null;
  bool get hasWeeklySchedule =>
      _weeklySchedule != null && !_weeklySchedule.isEmpty;

  List<ScheduleBlock> blocksForWeekday(int weekday) {
    if (hasWeeklySchedule) return _weeklySchedule!.blocksForDay(weekday);
    return sortedBlocks.where((b) => b.occursOn(weekday)).toList();
  }

  List<ScheduleBlock> get sortedBlocks {
    final sorted = List<ScheduleBlock>.from(blocks);
    sorted.sort((a, b) => a.startTotalMinutes.compareTo(b.startTotalMinutes));
    return sorted;
  }

  // SPLIT-BRAIN FIX - block lookups previously read ONLY the legacy flat
  // `blocks` list, while the Schedule tab renders from the day-keyed
  // weeklySchedule. A block created in the weekly editor was therefore
  // visible in the UI but invisible to the alignment audit (Step 3 ->
  // "block: none"). All lookups now route through blocksForWeekday, which
  // prefers the weekly schedule and falls back to the legacy list - both
  // storage formats keep working.
  //
  // RESOLUTION FIX - the previous predicate was hour-granular:
  //
  //     b.startTime.hour <= hour && b.endTime.hour > hour
  //
  // which produced two distinct defects, both of which reached persisted
  // AlignmentRecords via AlignmentService:
  //
  //   * False positive. A 09:30-10:30 block matched hour 9, so an audit at
  //     09:05 - twenty-five minutes before the block began - recorded Deep
  //     Work as the intended activity and could raise an intention-gap nudge
  //     against a block the student had not reached yet.
  //
  //   * False negative. An 08:00-09:30 block failed the `endTime.hour > 9`
  //     test, so it went invisible from 09:00 onward. The final thirty
  //     minutes of every block that ends mid-hour were audited as
  //     "block: none" and contributed nothing to on-task scoring.
  //
  // Meanwhile currentScheduleBlockProvider (providers.dart) already resolves
  // the live block at minute precision, so the UI and the audit could
  // disagree about which block was active. The methods below restore a
  // single minute-precise definition for both.

  /// Blocks containing [minutesSinceMidnight] on [weekday] (default: today).
  /// Half-open [start, end), so 09:00-10:00 and 10:00-11:00 never both match.
  List<ScheduleBlock> blocksAtMinutes(
    int minutesSinceMidnight, {
    int? weekday,
  }) {
    final day = weekday ?? DateTime.now().weekday;
    return blocksForWeekday(
      day,
    ).where((b) => b.containsMinute(minutesSinceMidnight)).toList();
  }

  /// Blocks active at the instant [moment], resolved on that moment's weekday.
  List<ScheduleBlock> blocksAt(DateTime moment) => blocksAtMinutes(
    moment.hour * 60 + moment.minute,
    weekday: moment.weekday,
  );

  /// The block that occupied the largest share of the half-open window
  /// [start, end).
  ///
  /// This is the correct primitive for the alignment audit, which compares a
  /// *trailing 60-minute* usage window against "what was scheduled". Resolving
  /// at the single instant `now` mis-attributes a window that straddles a
  /// block boundary; resolving at the midpoint discards a block the student
  /// only just entered. Greatest-overlap does neither: a block that started
  /// five minutes ago still counts, and a block that ended forty minutes into
  /// the window still wins if it dominated that window.
  ///
  /// Ties break toward the *later-starting* block. An exact tie means the
  /// window split evenly across a boundary (e.g. a 09:00-10:00 window over
  /// Study 08:00-09:30 and Deep Work 09:30-10:30); the window trails `now`, and
  /// any nudge derived from the record is about what the student is in *now*,
  /// so naming the more recent block is the honest choice. Windows that cross
  /// midnight are evaluated as two per-weekday segments.
  ScheduleBlock? dominantBlockInWindow(DateTime start, DateTime end) {
    if (!end.isAfter(start)) return null;

    // (weekday, rangeStart, rangeEnd) segments, clipped to calendar days.
    final segments = <({int weekday, int from, int to})>[];
    final startMins = start.hour * 60 + start.minute;
    final endMins = end.hour * 60 + end.minute;

    final sameDay =
        start.year == end.year &&
        start.month == end.month &&
        start.day == end.day;

    if (sameDay) {
      segments.add((weekday: end.weekday, from: startMins, to: endMins));
    } else {
      segments.add((weekday: start.weekday, from: startMins, to: 24 * 60));
      segments.add((weekday: end.weekday, from: 0, to: endMins));
    }

    ScheduleBlock? best;
    var bestOverlap = 0;

    for (final seg in segments) {
      if (seg.to <= seg.from) continue;
      for (final block in blocksForWeekday(seg.weekday)) {
        final overlap = block.overlapMinutes(seg.from, seg.to);
        if (overlap <= 0) continue;
        if (overlap > bestOverlap ||
            (overlap == bestOverlap &&
                best != null &&
                block.startTotalMinutes > best.startTotalMinutes)) {
          bestOverlap = overlap;
          best = block;
        }
      }
    }

    return best;
  }

  /// Blocks overlapping the clock hour [hour], i.e. the window
  /// [hour:00, hour+1:00).
  ///
  /// Retained for callers that genuinely reason in whole hours (pattern
  /// aggregation). Note this is an *overlap* test, not the old containment
  /// test, so a block ending at 09:30 is correctly reported for hour 9.
  /// Anything needing to know what is active *right now* should use
  /// [blocksAt] or [dominantBlockInWindow] instead.
  List<ScheduleBlock> blocksAtHour(int hour, {int? weekday}) {
    final day = weekday ?? DateTime.now().weekday;
    final from = hour * 60;
    return blocksForWeekday(
      day,
    ).where((b) => b.overlapMinutes(from, from + 60) > 0).toList();
  }

  ScheduleBlockType? intendedActivityAt(int hour, {int? weekday}) =>
      blocksAtHour(hour, weekday: weekday).firstOrNull?.type;

  // Same split-brain defect: read from whichever store actually has blocks.
  List<ScheduleBlock> get highCognitiveBlocks {
    final source = hasWeeklySchedule ? _weeklySchedule!.allBlocks : blocks;
    return source.where((b) => b.type.isHighCognitive).toList();
  }

  Set<int> get highCognitiveHours =>
      highCognitiveBlocks.map((b) => b.startHour).toSet();

  Map<String, dynamic> toMap() => {
    'id': id,
    'userId': userId,
    'name': name,
    'description': description,
    'blocks': blocks.map((b) => b.toMap()).toList(),
    'weeklyBlocks': _weeklySchedule?.toMapList() ?? [],
    'createdAt': Timestamp.fromDate(createdAt),
    'updatedAt': updatedAt != null ? Timestamp.fromDate(updatedAt!) : null,
    'archivedAt': archivedAt != null ? Timestamp.fromDate(archivedAt!) : null,
    'isDefault': isDefault,
    'isTemplate': isTemplate,
    'activeWeekdays': activeWeekdays,
  };

  Map<String, dynamic> toJson() => toMap();

  factory ScheduleModel.fromMap(Map<String, dynamic> map) {
    final weeklyList = map['weeklyBlocks'] as List?;
    return ScheduleModel(
      id: map['id'] as String,
      userId: map['userId'] as String,
      name: map['name'] as String,
      description: map['description'] as String?,
      blocks: (map['blocks'] as List? ?? [])
          .map((b) => ScheduleBlock.fromMap(Map<String, dynamic>.from(b)))
          .toList(),
      createdAt: (map['createdAt'] as Timestamp).toDate(),
      updatedAt: map['updatedAt'] != null
          ? (map['updatedAt'] as Timestamp).toDate()
          : null,
      archivedAt: map['archivedAt'] != null
          ? (map['archivedAt'] as Timestamp).toDate()
          : null,
      isDefault: map['isDefault'] as bool? ?? false,
      isTemplate: map['isTemplate'] as bool? ?? false,
      activeWeekdays: List<int>.from(map['activeWeekdays'] ?? [1, 2, 3, 4, 5]),
      weeklySchedule: (weeklyList != null && weeklyList.isNotEmpty)
          ? WeeklySchedule.fromMapList(weeklyList)
          : null,
    );
  }

  factory ScheduleModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return ScheduleModel.fromMap({...data, 'id': doc.id});
  }

  ScheduleModel copyWith({
    String? name,
    String? description,
    List<ScheduleBlock>? blocks,
    DateTime? updatedAt,
    DateTime? archivedAt,
    bool? isDefault,
    bool? isTemplate,
    List<int>? activeWeekdays,
    WeeklySchedule? weeklySchedule,
  }) => ScheduleModel(
    id: id,
    userId: userId,
    name: name ?? this.name,
    description: description ?? this.description,
    blocks: blocks ?? this.blocks,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    // COR-02 FIX - preserves template and archived states across edits
    archivedAt: archivedAt ?? this.archivedAt,
    isDefault: isDefault ?? this.isDefault,
    isTemplate: isTemplate ?? this.isTemplate,
    activeWeekdays: activeWeekdays ?? this.activeWeekdays,
    weeklySchedule: weeklySchedule ?? _weeklySchedule,
  );
}

// -----------------------------------------------------------------------------
// [FIX - _copyDayTo] Single-write Firestore helper (COR-05)
// -----------------------------------------------------------------------------

class ScheduleModelBatchHelper {
  ScheduleModelBatchHelper._();

  /// Copies all blocks from [sourceWeekday] to each day in [targetWeekdays]
  /// and persists the merged schedule in a single document write.
  static Future<void> copyDayTo({
    required FirebaseFirestore firestore,
    required String userId,
    required ScheduleModel schedule,
    required int sourceWeekday,
    required List<int> targetWeekdays,
  }) async {
    if (targetWeekdays.isEmpty) return;

    WeeklySchedule updated = schedule.weeklySchedule ?? const WeeklySchedule();
    for (final day in targetWeekdays) {
      updated = updated.copyDayToWeekdays(sourceWeekday, [day]);
    }

    final updatedModel = schedule.copyWith(
      weeklySchedule: updated,
      updatedAt: DateTime.now(),
    );

    final docRef = firestore
        .collection('users')
        .doc(userId)
        .collection('schedules')
        .doc(schedule.id);

    await docRef.set(updatedModel.toJson(), SetOptions(merge: true));
  }
}

// lib/screens/tabs/schedule_tab.dart
//
// MIRI - Schedule tab.
//
// MIRI-SCHED-02 (Nov 2026) - visual refresh + custom tasks.
//   * Timeline layout: a time rail, a connector line with one node per block,
//     tinted cards with the task's own icon and colour, a live "Now" card with
//     a progress bar, dimmed past blocks and "free time" gaps between blocks.
//   * Day strip shows which days already have a plan.
//   * "Add task" opens a custom sheet: free-text title, icon, colour, start
//     time and duration, plus how MIRI should treat it (Focus / Light /
//     Break / Personal). Presets fill all of it in one tap, but nothing is
//     locked to a preset any more.
//
// Unchanged on purpose: the save path (PERF-01, local cache first, never
// awaits the server), the overlap rules (SCHED-FIX-01/02), templates with
// confirmation (QW10), undo on delete (QW10) and the session launch card.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/schedule_conflicts.dart'; // SCHED-FIX-01
import '../../core/theme/app_theme.dart';
import '../../core/widgets/active_session_card.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/miri_greeting_header.dart';
import '../../core/widgets/now_block_strip.dart';
import '../../core/widgets/overlap_dialog.dart'; // SCHED-FIX-02
import '../../models/schedule_model.dart';
import '../../providers/active_session_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/providers.dart';
import '../../ui/session_start_screen.dart';
import '../session/adhoc_session_sheet.dart';

final _selectedWeekdayProvider = StateProvider<int>(
  (ref) => DateTime.now().weekday,
);

const List<String> _kDayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _fmtTime(TimeOfDay t) {
  final period = t.hour < 12 ? 'AM' : 'PM';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} $period';
}

String _fmtDuration(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

TimeOfDay _addMinutes(TimeOfDay t, int minutes) {
  final total = (t.hour * 60 + t.minute + minutes).clamp(0, 24 * 60 - 1);
  return TimeOfDay(hour: total ~/ 60, minute: total % 60);
}

/// The values the custom sheet hands back.
typedef NewTask = ({
  ScheduleBlockType type,
  TimeOfDay start,
  TimeOfDay end,
  String? label,
  String? iconKey,
  int? colorValue,
  List<String> replaceIds,
});

class ScheduleTab extends ConsumerStatefulWidget {
  const ScheduleTab({super.key});

  @override
  ConsumerState<ScheduleTab> createState() => _ScheduleTabState();
}

class _ScheduleTabState extends ConsumerState<ScheduleTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  WeeklySchedule _weeklySchedule = const WeeklySchedule();
  bool _hydrated = false;
  bool _isSaving = false;

  // PERF-01 - the existing template, read once per screen visit.
  ScheduleModel? _cachedTemplate;

  void _hydrateFromModel(ScheduleModel? model) {
    if (_hydrated || model == null) return;
    _hydrated = true;
    if (model.hasWeeklySchedule) {
      setState(() => _weeklySchedule = model.weeklySchedule!);
    } else if (model.blocks.isNotEmpty) {
      var ws = const WeeklySchedule();
      for (final day in model.activeWeekdays) {
        for (final block in model.sortedBlocks) {
          ws = ws.withBlockOnDay(day, block);
        }
      }
      setState(() => _weeklySchedule = ws);
    }
  }

  // MIRI-CTX-09: the label is not decoration - it names the block in nudges
  // and on Home, so a blank title falls back to the type label.
  Future<void> _assignBlock(int weekday, NewTask task) async {
    final trimmed = task.label?.trim();
    final newBlock = ScheduleBlock(
      id: const Uuid().v4(),
      type: task.type,
      startTime: task.start,
      endTime: task.end,
      label: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      isRecurring: true,
      recurrenceDays: <int>[weekday],
      iconKey: task.iconKey,
      colorValue: task.colorValue,
    );
    // SCHED-FIX-01: never store an overlap. "Replace" removes them first.
    var ws = _weeklySchedule;
    for (final id in task.replaceIds) {
      ws = ws.removeBlockFromDay(weekday, id);
    }
    if (!isValidBlockRange(task.start, task.end) ||
        conflictsFor(
          ws.blocksForDay(weekday),
          task.start,
          task.end,
        ).isNotEmpty) {
      debugPrint('[Schedule] refused overlapping or empty block');
      return;
    }
    setState(() => _weeklySchedule = ws.withBlockOnDay(weekday, newBlock));
    await _persist();
  }

  Future<void> _removeBlock(int weekday, String blockId) async {
    setState(() {
      _weeklySchedule = _weeklySchedule.removeBlockFromDay(weekday, blockId);
    });
    await _persist();
  }

  Future<void> _applyTemplate(int weekday, String templateType) async {
    HapticFeedback.mediumImpact();
    var ws = _weeklySchedule;
    for (final existing in ws.blocksForDay(weekday)) {
      ws = ws.removeBlockFromDay(weekday, existing.id);
    }
    if (templateType == 'heavy_focus') {
      ws = ws
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.study, 9, 0, 12, 0),
          )
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.meal, 12, 0, 13, 0),
          )
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.study, 13, 0, 16, 0),
          )
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.leisure, 18, 0, 21, 0),
          );
    } else if (templateType == 'balanced') {
      ws = ws
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.study, 10, 0, 12, 0),
          )
          .withBlockOnDay(
            weekday,
            _createBlock(weekday, ScheduleBlockType.gym, 16, 0, 17, 30),
          );
    }
    setState(() => _weeklySchedule = ws);
    await _persist();
  }

  ScheduleBlock _createBlock(
    int day,
    ScheduleBlockType type,
    int sH,
    int sM,
    int eH,
    int eM,
  ) {
    return ScheduleBlock(
      id: const Uuid().v4(),
      type: type,
      startTime: TimeOfDay(hour: sH, minute: sM),
      endTime: TimeOfDay(hour: eH, minute: eM),
      isRecurring: true,
      recurrenceDays: <int>[day],
    );
  }

  // QW10: deleting a block can be undone.
  // MIRI-UX-SNACK-01: newer Flutter keeps a SnackBar with an action on screen
  // until it is dismissed, which is why "Study removed / Undo" followed the
  // student across every tab. Close it ourselves after 4 s.
  Future<void> _removeWithUndo(int weekday, ScheduleBlock block) async {
    final before = _weeklySchedule;
    await _removeBlock(weekday, block.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        content: Text('${block.displayLabel} removed'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            setState(() => _weeklySchedule = before);
            await _persist();
          },
        ),
      ),
    );
    Timer(const Duration(seconds: 4), () {
      try {
        controller.close();
      } catch (_) {
        // Already closed (Undo tapped or replaced) - nothing to do.
      }
    });
  }

  // QW10: a template only replaces a planned day after a yes.
  Future<void> _confirmTemplate(int weekday, String type, String name) async {
    final count = _weeklySchedule.blocksForDay(weekday).length;
    if (count > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Replace this day with $name?'),
          content: Text(
            'This removes the $count block${count == 1 ? '' : 's'} '
            'already planned.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep my day'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _applyTemplate(weekday, type);
  }

  Future<void> _persist() async {
    setState(() => _isSaving = true);
    try {
      final uid = ref.read(firebaseAuthProvider).currentUser?.uid ?? '';
      if (uid.isEmpty) return;
      final repo = ref.read(userRepositoryProvider);
      final now = DateTime.now();
      // PERF-01 - read the existing template ONCE, not on every edit.
      ScheduleModel? existing = _cachedTemplate;
      if (existing == null) {
        try {
          existing = await repo
              .getSchedule(uid, now)
              .timeout(const Duration(seconds: 4));
        } catch (e) {
          // OFFLINE-END-01 sibling: offline with a cold cache, getSchedule
          // can hang or throw. Saving a fresh template is the safe fallback.
          debugPrint('[Schedule] template read skipped: $e');
        }
      }

      final templateToSave = existing == null
          ? ScheduleModel(
              id: const Uuid().v4(),
              userId: uid,
              name: 'Weekly Schedule',
              blocks: const [],
              createdAt: now,
              updatedAt: now,
              isDefault: true,
              isTemplate: true,
              weeklySchedule: _weeklySchedule,
            )
          : ScheduleModel(
              id: existing.id,
              userId: existing.userId,
              name: existing.name,
              description: existing.description,
              blocks: existing.blocks,
              createdAt: existing.createdAt,
              updatedAt: now,
              archivedAt: existing.archivedAt,
              isDefault: true,
              isTemplate: true,
              activeWeekdays: existing.activeWeekdays,
              weeklySchedule: _weeklySchedule,
            );
      _cachedTemplate = templateToSave;

      // PERF-01 - do NOT await the write. Firestore applies it to the local
      // cache at once and syncs in the background.
      unawaited(
        repo
            .saveTemplateSchedule(uid, templateToSave)
            .catchError(
              (Object e) => debugPrint('[Schedule] sync deferred: $e'),
            ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _showAddTaskSheet(int weekday) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => AddTaskSheet(
        dayName: _kDayNames[weekday - 1],
        dayBlocks: _weeklySchedule.blocksForDay(weekday),
        onSave: (task) => _assignBlock(weekday, task),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    // Hydrate outside build (setState-during-build fix).
    ref.listen(todayScheduleProvider, (previous, next) {
      next.whenData(_hydrateFromModel);
    });
    final scheduleAsync = ref.watch(todayScheduleProvider);
    if (!_hydrated && scheduleAsync.hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hydrateFromModel(scheduleAsync.value);
      });
    }
    ref.watch(minuteTickProvider); // keeps "Now" and progress live

    final selectedWeekday = ref.watch(_selectedWeekdayProvider);
    final blocks = _weeklySchedule.blocksForDay(selectedWeekday);
    final hasActiveSession = ref.watch(activeSessionProvider) != null;
    final isToday = selectedWeekday == DateTime.now().weekday;
    final conflicts = overlappingIds(blocks);

    return Scaffold(
      backgroundColor: AppColors.background,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'schedule-add-task',
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add task'),
        onPressed: () => _showAddTaskSheet(selectedWeekday),
      ),
      body: Stack(
        children: [
          // Soft wash behind the header.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 320,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AppColors.accent.withValues(alpha: 0.07),
                      AppColors.background.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              const SliverToBoxAdapter(
                child: MiriGreetingHeader(
                  subtitle: 'Your week, block by block.',
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: NowBlockStrip(),
                ),
              ),
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: ActiveSessionCard(),
                ),
              ),
              if (!hasActiveSession)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: _SessionLaunchCard(),
                  ),
                ),
              SliverToBoxAdapter(
                child: _WeekdaySelector(
                  selectedDay: selectedWeekday,
                  weeklySchedule: _weeklySchedule,
                  onDaySelected: (d) =>
                      ref.read(_selectedWeekdayProvider.notifier).state = d,
                ),
              ),
              SliverToBoxAdapter(
                child: _DaySummary(
                  dayName: _kDayNames[selectedWeekday - 1],
                  blocks: blocks,
                  onTemplate: (type, name) =>
                      _confirmTemplate(selectedWeekday, type, name),
                ),
              ),
              if (blocks.isEmpty)
                SliverToBoxAdapter(
                  child: _EmptyDay(
                    dayName: _kDayNames[selectedWeekday - 1],
                    onAdd: () => _showAddTaskSheet(selectedWeekday),
                    onTemplate: () => _confirmTemplate(
                      selectedWeekday,
                      'balanced',
                      'Balanced',
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final block = blocks[index];
                      final next = index + 1 < blocks.length
                          ? blocks[index + 1]
                          : null;
                      final gap = next == null
                          ? 0
                          : next.startTotalMinutes - block.effectiveEndMinutes;
                      return _TimelineEntry(
                        block: block,
                        isToday: isToday,
                        isFirst: index == 0,
                        isLast: index == blocks.length - 1,
                        gapAfterMinutes: gap,
                        hasConflict: conflicts.contains(block.id),
                        onDelete: () => _removeWithUndo(selectedWeekday, block),
                      );
                    }, childCount: blocks.length),
                  ),
                ),
            ],
          ),
          if (_isSaving)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                minHeight: 2,
                color: AppColors.accent,
                backgroundColor: Colors.transparent,
              ),
            ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// _SessionLaunchCard (UX-01)
//
// Sensing is always on; a focus timer only scopes which apps count as
// "whitelisted" for the classifier (MLService feature index 1). So this card
// is labelled as a scoping timer, not an on switch.
// -----------------------------------------------------------------------------

class _SessionLaunchCard extends ConsumerWidget {
  const _SessionLaunchCard();

  Future<void> _afterStart(WidgetRef ref, bool? started) async {
    if (started != true) return;
    await ref.read(activeSessionProvider.notifier).reload();
    await ref.read(liveFocusSnapshotProvider.notifier).refresh();
  }

  Future<void> _openWizard(BuildContext context, WidgetRef ref) async {
    HapticFeedback.mediumImpact();
    final started = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const SessionStartScreen(),
      ),
    );
    await _afterStart(ref, started);
  }

  Future<void> _openAdHoc(BuildContext context, WidgetRef ref) async {
    HapticFeedback.mediumImpact();
    final started = await showAdHocSessionSheet(context);
    await _afterStart(ref, started);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GlassCard(
      variant: GlassCardVariant.accent,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.sensors_rounded,
                size: 14,
                color: AppColors.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'STUDYING RIGHT NOW?',
                  style: AppTypography.labelSmall.copyWith(
                    color: AppColors.accent,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            // MIRI-UX-09 - plan vs timer, in one sentence each.
            'Your plan below tells MIRI when you mean to study. A focus '
            'timer is for right now: pick your study apps and MIRI counts '
            'only those.',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          GestureDetector(
            onTap: () => _openWizard(context, ref),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.accent,
                borderRadius: AppRadius.lgBr,
                boxShadow: AppShadows.accentGlow,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.timer_outlined,
                    size: 20,
                    color: AppColors.background,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    'Start a focus timer',
                    style: AppTypography.labelLarge.copyWith(
                      color: AppColors.background,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Center(
            child: TextButton(
              onPressed: () => _openAdHoc(context, ref),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textSecondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xxs,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                'Unplanned task? Start it now',
                style: AppTypography.labelMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Day strip
// -----------------------------------------------------------------------------

class _WeekdaySelector extends StatelessWidget {
  const _WeekdaySelector({
    required this.selectedDay,
    required this.onDaySelected,
    required this.weeklySchedule,
  });
  final int selectedDay;
  final void Function(int) onDaySelected;
  final WeeklySchedule weeklySchedule;

  static const List<String> _letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now().weekday;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          for (var d = 1; d <= 7; d++)
            Expanded(
              child: _DayPill(
                letter: _letters[d - 1],
                selected: d == selectedDay,
                isToday: d == today,
                hasPlan: weeklySchedule.blocksForDay(d).isNotEmpty,
                onTap: () => onDaySelected(d),
              ),
            ),
        ],
      ),
    );
  }
}

class _DayPill extends StatelessWidget {
  const _DayPill({
    required this.letter,
    required this.selected,
    required this.isToday,
    required this.hasPlan,
    required this.onTap,
  });

  final String letter;
  final bool selected;
  final bool isToday;
  final bool hasPlan;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Colors.white : AppColors.textSecondary;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : AppColors.surface,
          borderRadius: AppRadius.lgBr,
          border: Border.all(
            color: selected
                ? AppColors.accent
                : (isToday
                      ? AppColors.accent.withValues(alpha: 0.5)
                      : AppColors.divider),
            width: isToday && !selected ? 1.5 : 1,
          ),
          boxShadow: selected ? AppShadows.accentGlow : null,
        ),
        child: Column(
          children: [
            Text(
              letter,
              style: AppTypography.labelLarge.copyWith(
                color: fg,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hasPlan
                    ? (selected ? Colors.white : AppColors.accent)
                    : Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Day summary + templates
// -----------------------------------------------------------------------------

class _DaySummary extends StatelessWidget {
  const _DaySummary({
    required this.dayName,
    required this.blocks,
    required this.onTemplate,
  });

  final String dayName;
  final List<ScheduleBlock> blocks;
  final void Function(String type, String name) onTemplate;

  @override
  Widget build(BuildContext context) {
    final planned = blocks.fold<int>(0, (a, b) => a + b.durationMinutes);
    final focus = blocks
        .where((b) => b.type.isHighCognitive)
        .fold<int>(0, (a, b) => a + b.durationMinutes);
    final summary = blocks.isEmpty
        ? 'Nothing planned yet'
        : '${blocks.length} task${blocks.length == 1 ? '' : 's'}'
              ' \u00B7 ${_fmtDuration(planned)} planned'
              '${focus > 0 ? ' \u00B7 ${_fmtDuration(focus)} focus' : ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(dayName, style: AppTypography.titleLarge),
          const SizedBox(height: 2),
          Text(
            summary,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Templates',
                style: AppTypography.labelSmall.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
              _TemplateChip(
                label: 'Heavy Focus',
                icon: Icons.bolt_rounded,
                color: AppColors.accent,
                onTap: () => onTemplate('heavy_focus', 'Heavy Focus'),
              ),
              _TemplateChip(
                label: 'Balanced',
                icon: Icons.balance_rounded,
                color: AppColors.info,
                onTap: () => onTemplate('balanced', 'Balanced'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TemplateChip extends StatelessWidget {
  const _TemplateChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withValues(alpha: 0.08),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: AppTypography.labelSmall.copyWith(color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Empty day
// -----------------------------------------------------------------------------

class _EmptyDay extends StatelessWidget {
  const _EmptyDay({
    required this.dayName,
    required this.onAdd,
    required this.onTemplate,
  });

  final String dayName;
  final VoidCallback onAdd;
  final VoidCallback onTemplate;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 110),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: AppRadius.xlBr,
          border: Border.all(color: AppColors.divider),
        ),
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.accent.withValues(alpha: 0.10),
              ),
              child: const Icon(
                Icons.event_available_rounded,
                color: AppColors.accent,
                size: 30,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Nothing planned for $dayName',
              textAlign: TextAlign.center,
              style: AppTypography.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Add a task and MIRI will know when to cheer you on '
              'and when to stay quiet.',
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add a task'),
                ),
                OutlinedButton(
                  onPressed: onTemplate,
                  child: const Text('Use a template'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Timeline entry: time rail + connector node + task card (+ free-time gap)
// -----------------------------------------------------------------------------

class _TimelineEntry extends StatelessWidget {
  const _TimelineEntry({
    required this.block,
    required this.isToday,
    required this.isFirst,
    required this.isLast,
    required this.gapAfterMinutes,
    required this.onDelete,
    this.hasConflict = false,
  });

  final ScheduleBlock block;
  final bool isToday;
  final bool isFirst;
  final bool isLast;
  final int gapAfterMinutes;
  final VoidCallback onDelete;
  final bool hasConflict;

  @override
  Widget build(BuildContext context) {
    final now = TimeOfDay.now();
    final nowMin = now.hour * 60 + now.minute;
    final live = isToday && block.containsMinute(nowMin);
    final past = isToday && !live && nowMin >= block.effectiveEndMinutes;
    final progress = live
        ? (nowMin - block.startTotalMinutes) /
              (block.effectiveEndMinutes - block.startTotalMinutes)
        : 0.0;
    final color = block.displayColor;

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Time rail
              SizedBox(
                width: 56,
                child: Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _fmtTime(block.startTime),
                          maxLines: 1,
                          style: AppTypography.labelMedium.copyWith(
                            color: past
                                ? AppColors.textTertiary
                                : AppColors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Connector + node
              SizedBox(
                width: 28,
                child: CustomPaint(
                  painter: _RailPainter(
                    color: color,
                    live: live,
                    past: past,
                    isFirst: isFirst,
                    isLast: isLast && gapAfterMinutes <= 0,
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Opacity(
                    opacity: past ? 0.55 : 1,
                    child: _TaskCard(
                      block: block,
                      live: live,
                      progress: progress.clamp(0.0, 1.0),
                      hasConflict: hasConflict,
                      onDelete: onDelete,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (gapAfterMinutes >= 15) _GapRow(minutes: gapAfterMinutes),
      ],
    );
  }
}

class _RailPainter extends CustomPainter {
  _RailPainter({
    required this.color,
    required this.live,
    required this.past,
    required this.isFirst,
    required this.isLast,
  });

  final Color color;
  final bool live;
  final bool past;
  final bool isFirst;
  final bool isLast;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    const nodeY = 22.0;
    final line = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 2;
    if (!isFirst) canvas.drawLine(Offset(x, 0), Offset(x, nodeY), line);
    if (!isLast) {
      canvas.drawLine(Offset(x, nodeY), Offset(x, size.height), line);
    }
    if (live) {
      canvas.drawCircle(
        Offset(x, nodeY),
        11,
        Paint()..color = color.withValues(alpha: 0.18),
      );
    }
    canvas.drawCircle(
      Offset(x, nodeY),
      6,
      Paint()..color = past ? AppColors.surfaceDim : color,
    );
    canvas.drawCircle(
      Offset(x, nodeY),
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant _RailPainter old) =>
      old.color != color ||
      old.live != live ||
      old.past != past ||
      old.isFirst != isFirst ||
      old.isLast != isLast;
}

class _GapRow extends StatelessWidget {
  const _GapRow({required this.minutes});
  final int minutes;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(width: 56),
        SizedBox(
          width: 28,
          height: 28,
          child: CustomPaint(painter: _DashPainter()),
        ),
        Expanded(
          child: Text(
            '${_fmtDuration(minutes)} free',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),
        ),
      ],
    );
  }
}

class _DashPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final p = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (double y = 0; y < size.height; y += 6) {
      canvas.drawLine(Offset(x, y), Offset(x, y + 2), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _TaskCard extends StatelessWidget {
  const _TaskCard({
    required this.block,
    required this.live,
    required this.progress,
    required this.hasConflict,
    required this.onDelete,
  });

  final ScheduleBlock block;
  final bool live;
  final double progress;
  final bool hasConflict;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final color = block.displayColor;
    final focus = block.type.isHighCognitive;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: live ? 0.16 : 0.09),
            color.withValues(alpha: live ? 0.05 : 0.02),
          ],
        ),
        color: AppColors.surface,
        borderRadius: AppRadius.lgBr,
        border: Border.all(
          color: hasConflict
              ? AppColors.error
              : color.withValues(alpha: live ? 0.55 : 0.18),
          width: live ? 1.5 : 1,
        ),
        boxShadow: live
            ? [
                BoxShadow(
                  color: color.withValues(alpha: 0.18),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: AppRadius.mdBr,
                ),
                child: Icon(block.displayIcon, color: color, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      block.displayLabel,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_fmtTime(block.startTime)} - '
                      '${_fmtTime(block.endTime)}',
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Remove task',
                icon: const Icon(Icons.close_rounded, size: 20),
                color: AppColors.textTertiary,
                constraints: const BoxConstraints.tightFor(
                  width: 40,
                  height: 40,
                ),
                padding: EdgeInsets.zero,
                onPressed: onDelete,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (live) _Tag(text: 'Now', color: color, filled: true),
              _Tag(
                text: _fmtDuration(block.durationMinutes),
                color: AppColors.textSecondary,
              ),
              if (focus)
                const _Tag(
                  text: 'MIRI guards this',
                  color: AppColors.accent,
                  icon: Icons.shield_rounded,
                ),
              if (hasConflict)
                const _Tag(text: 'Overlaps', color: AppColors.error),
            ],
          ),
          if (live) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 5,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.12),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.text,
    required this.color,
    this.filled = false,
    this.icon,
  });

  final String text;
  final Color color;
  final bool filled;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.08),
        borderRadius: AppRadius.pillBr,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: filled ? Colors.white : color),
            const SizedBox(width: 3),
          ],
          Text(
            text,
            style: AppTypography.labelSmall.copyWith(
              color: filled ? Colors.white : color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// AddTaskSheet - MIRI-SCHED-02 custom task input
// =============================================================================

/// How MIRI should treat the task. This is what decides behaviour (the block
/// type); icon and colour are only the look.
enum TaskMode {
  focus(
    'Focus',
    'MIRI guards it and speaks up if you drift',
    Icons.shield_rounded,
    ScheduleBlockType.study,
  ),
  light(
    'Light',
    'Steady small tasks. MIRI stays gentle',
    Icons.checklist_rounded,
    ScheduleBlockType.shallowWork,
  ),
  rest(
    'Break',
    'Free time. MIRI never nags',
    Icons.coffee_rounded,
    ScheduleBlockType.leisure,
  ),
  personal(
    'Personal',
    'Chores, meals, travel. MIRI stays quiet',
    Icons.person_rounded,
    ScheduleBlockType.custom,
  );

  const TaskMode(this.label, this.hint, this.icon, this.type);
  final String label;
  final String hint;
  final IconData icon;
  final ScheduleBlockType type;

  static TaskMode fromType(ScheduleBlockType t) {
    if (t.isHighCognitive) return TaskMode.focus;
    if (t == ScheduleBlockType.shallowWork) return TaskMode.light;
    if (t.isDiscretionary || t.isRecovery) return TaskMode.rest;
    return TaskMode.personal;
  }
}

class _Preset {
  const _Preset(this.title, this.type, this.iconKey, this.color, this.minutes);
  final String title;
  final ScheduleBlockType type;
  final String iconKey;
  final Color color;
  final int minutes;
}

const List<_Preset> _kPresets = [
  _Preset('Study', ScheduleBlockType.study, 'book', Color(0xFF3B7A07), 60),
  _Preset('Homework', ScheduleBlockType.study, 'write', Color(0xFF2563EB), 45),
  _Preset('Coding', ScheduleBlockType.study, 'code', Color(0xFF7C3AED), 90),
  _Preset(
    'Light tasks',
    ScheduleBlockType.shallowWork,
    'work',
    Color(0xFF475569),
    30,
  ),
  _Preset('Gym', ScheduleBlockType.gym, 'gym', Color(0xFF0891B2), 60),
  _Preset('Meal', ScheduleBlockType.meal, 'meal', Color(0xFFEA580C), 45),
  _Preset('Nap', ScheduleBlockType.nap, 'sleep', Color(0xFF7C3AED), 30),
  _Preset('Break', ScheduleBlockType.leisure, 'game', Color(0xFFDB2777), 30),
];

const List<int> _kDurations = [25, 45, 60, 90, 120]; // MIRI-UX-10

class AddTaskSheet extends StatefulWidget {
  const AddTaskSheet({
    super.key,
    required this.onSave,
    required this.dayName,
    this.dayBlocks = const [],
  });

  final void Function(NewTask task) onSave;
  final String dayName;

  /// Blocks already on this day, for the overlap check.
  final List<ScheduleBlock> dayBlocks;

  @override
  State<AddTaskSheet> createState() => _AddTaskSheetState();
}

class _AddTaskSheetState extends State<AddTaskSheet> {
  final TextEditingController _title = TextEditingController();
  TaskMode _mode = TaskMode.focus;
  ScheduleBlockType _type = ScheduleBlockType.study;
  String _iconKey = 'book';
  Color _color = kMiriTaskColors.first;
  late TimeOfDay _start = _suggestStart();
  int _minutes = 60;

  TimeOfDay get _end => _addMinutes(_start, _minutes);

  /// Next free half hour after the last block, or the next half hour now.
  TimeOfDay _suggestStart() {
    final now = TimeOfDay.now();
    var m = ((now.hour * 60 + now.minute) ~/ 30 + 1) * 30;
    for (final b in widget.dayBlocks) {
      if (b.effectiveEndMinutes > m) m = b.effectiveEndMinutes;
    }
    m = m.clamp(0, 23 * 60);
    return TimeOfDay(hour: m ~/ 60, minute: m % 60);
  }

  bool get _crossesMidnight =>
      _start.hour * 60 + _start.minute + _minutes >= 24 * 60;
  bool get _valid => !_crossesMidnight && isValidBlockRange(_start, _end);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _applyPreset(_Preset p) {
    HapticFeedback.selectionClick();
    setState(() {
      _title.text = p.title;
      _type = p.type;
      _mode = TaskMode.fromType(p.type);
      _iconKey = p.iconKey;
      _color = p.color;
      _minutes = p.minutes;
    });
  }

  Future<void> _pickStart() async {
    final picked = await showTimePicker(context: context, initialTime: _start);
    if (picked != null) setState(() => _start = picked);
  }

  Future<void> _pickCustomDuration() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _end,
      helpText: 'Ends at',
    );
    if (picked == null) return;
    final diff =
        (picked.hour * 60 + picked.minute) - (_start.hour * 60 + _start.minute);
    if (diff > 0) setState(() => _minutes = diff);
  }

  Future<void> _onAdd() async {
    if (!_valid) return;
    var start = _start, end = _end;
    var replaceIds = const <String>[];
    final conflicts = conflictsFor(widget.dayBlocks, start, end);
    if (conflicts.isNotEmpty) {
      final gap = largestFreeGap(conflicts, start, end);
      final choice = await showOverlapDialog(
        context,
        conflicts: conflicts,
        start: start,
        end: end,
        gap: gap,
      );
      if (!mounted) return;
      if (choice == null || choice == OverlapChoice.changeTime) return;
      if (choice == OverlapChoice.useFreeTime && gap != null) {
        start = gap.start;
        end = gap.end;
      }
      if (choice == OverlapChoice.replace) {
        replaceIds = [for (final b in conflicts) b.id];
      }
    }
    widget.onSave((
      type: _type,
      start: start,
      end: end,
      label: _title.text,
      iconKey: _iconKey,
      colorValue: _color.toARGB32(),
      replaceIds: replaceIds,
    ));
    if (mounted) Navigator.pop(context);
  }

  Widget _section(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(
      text,
      style: AppTypography.labelSmall.copyWith(
        color: AppColors.textSecondary,
        letterSpacing: 1.0,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final titleText = _title.text.trim().isEmpty
        ? _type.label
        : _title.text.trim();

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.92,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(bottom: bottom),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'New task for ${widget.dayName}',
                      style: AppTypography.titleLarge,
                    ),
                    const SizedBox(height: 12),

                    // -- live preview --------------------------------------
                    _PreviewCard(
                      title: titleText,
                      icon: kMiriTaskIcons[_iconKey] ?? Icons.star_rounded,
                      color: _color,
                      time: '${_fmtTime(_start)} - ${_fmtTime(_end)}',
                      duration: _fmtDuration(_minutes),
                      focus: _type.isHighCognitive,
                    ),

                    _section('TITLE'),
                    TextField(
                      key: const ValueKey('task-title'),
                      controller: _title,
                      textCapitalization: TextCapitalization.sentences,
                      maxLength: 40,
                      onChanged: (_) => setState(() {}),
                      style: AppTypography.bodyMedium,
                      decoration: const InputDecoration(
                        hintText: 'e.g. Calculus review, Chapter 3 draft',
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 34,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _kPresets.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 6),
                        itemBuilder: (_, i) {
                          final p = _kPresets[i];
                          return ActionChip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              kMiriTaskIcons[p.iconKey],
                              size: 16,
                              color: p.color,
                            ),
                            label: Text(p.title),
                            onPressed: () => _applyPreset(p),
                          );
                        },
                      ),
                    ),

                    _section('WHEN'),
                    // MIRI-UX-10 - two plain tiles: when it starts, when it
                    // ends. Tap either to change it; chips are shortcuts.
                    Row(
                      children: [
                        Expanded(
                          child: _TimeTile(
                            label: 'Starts',
                            value: _fmtTime(_start),
                            onTap: _pickStart,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _TimeTile(
                            label: 'Ends',
                            value: _fmtTime(_end),
                            onTap: _pickCustomDuration,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final d in _kDurations)
                          ChoiceChip(
                            label: Text(_fmtDuration(d)),
                            selected: _minutes == d,
                            onSelected: (_) => setState(() => _minutes = d),
                          ),
                      ],
                    ),
                    _section('HOW SHOULD MIRI TREAT IT?'),
                    LayoutBuilder(
                      builder: (context, c) {
                        final w = (c.maxWidth - 8) / 2;
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final m in TaskMode.values)
                              SizedBox(
                                width: w,
                                child: _ModeTile(
                                  mode: m,
                                  selected: _mode == m,
                                  onTap: () => setState(() {
                                    _mode = m;
                                    _type = m.type;
                                  }),
                                ),
                              ),
                          ],
                        );
                      },
                    ),

                    // MIRI-UX-10 - looks are optional, so they fold away.
                    Theme(
                      data: Theme.of(
                        context,
                      ).copyWith(dividerColor: Colors.transparent),
                      child: Material(
                        type: MaterialType.transparency,
                        child: ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          childrenPadding: const EdgeInsets.only(bottom: 8),
                          expandedCrossAxisAlignment: CrossAxisAlignment.start,
                          leading: Icon(
                            kMiriTaskIcons[_iconKey] ?? Icons.star_rounded,
                            color: _color,
                          ),
                          title: Text(
                            'Icon and colour (optional)',
                            style: AppTypography.bodyMedium,
                          ),
                          children: [
                            _section('ICON'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final e in kMiriTaskIcons.entries)
                                  _IconChoice(
                                    icon: e.value,
                                    color: _color,
                                    selected: _iconKey == e.key,
                                    onTap: () =>
                                        setState(() => _iconKey = e.key),
                                  ),
                              ],
                            ),

                            _section('COLOUR'),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                for (final c in kMiriTaskColors)
                                  _ColorChoice(
                                    color: c,
                                    selected: _color == c,
                                    onTap: () => setState(() => _color = c),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_crossesMidnight)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          'Tasks have to end before midnight.',
                          style: AppTypography.bodySmall.copyWith(
                            color: AppColors.error,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  key: const ValueKey('task-add'),
                  style: FilledButton.styleFrom(
                    backgroundColor: _color,
                    shape: RoundedRectangleBorder(borderRadius: AppRadius.lgBr),
                  ),
                  onPressed: _valid ? _onAdd : null,
                  child: Text('Add to ${widget.dayName}'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.title,
    required this.icon,
    required this.color,
    required this.time,
    required this.duration,
    required this.focus,
  });

  final String title;
  final IconData icon;
  final Color color;
  final String time;
  final String duration;
  final bool focus;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: 0.16),
            color.withValues(alpha: 0.04),
          ],
        ),
        borderRadius: AppRadius.lgBr,
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color,
              borderRadius: AppRadius.mdBr,
            ),
            child: Icon(icon, color: Colors.white, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium,
                ),
                Text(
                  '$time \u00B7 $duration',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (focus)
            const Icon(Icons.shield_rounded, size: 18, color: AppColors.accent),
        ],
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final TaskMode mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = selected ? AppColors.accent : AppColors.textSecondary;
    return Material(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.08)
          : AppColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.lgBr,
        side: BorderSide(
          color: selected ? AppColors.accent : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: InkWell(
        borderRadius: AppRadius.lgBr,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(mode.icon, size: 18, color: c),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      mode.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelLarge.copyWith(color: c),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                mode.hint,
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textTertiary,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IconChoice extends StatelessWidget {
  const _IconChoice({
    required this.icon,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: selected ? color : AppColors.surfaceElevated,
          borderRadius: AppRadius.mdBr,
        ),
        child: Icon(
          icon,
          size: 20,
          color: selected ? Colors.white : AppColors.textSecondary,
        ),
      ),
    );
  }
}

class _ColorChoice extends StatelessWidget {
  const _ColorChoice({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? AppColors.textPrimary : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: selected
            ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
            : null,
      ),
    );
  }
}

/// MIRI-UX-10 - one big, obvious time field.
class _TimeTile extends StatelessWidget {
  const _TimeTile({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceElevated,
      borderRadius: AppRadius.lgBr,
      child: InkWell(
        borderRadius: AppRadius.lgBr,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AppTypography.labelSmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, style: AppTypography.titleMedium),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

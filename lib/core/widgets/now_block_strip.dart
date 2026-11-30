// lib/core/widgets/now_block_strip.dart
//
// NowBlockStrip - compact "what am I supposed to be doing right now" indicator
// for the Schedule tab.
//
// Rationale
// ---------
// The Home tab already surfaces the live block via _NowLine, and
// currentScheduleBlockProvider (providers.dart) already resolves it at
// minute precision on a minute tick. The Schedule tab - the screen the
// student is actually looking at when they plan and start a session - had no
// such surface: it renders the *editable* week grid, so "9:00 AM DEEP WORK"
// looks identical whether it is 08:15 or 09:30.
//
// This widget closes that gap WITHOUT removing any manual affordance. It is
// purely informational: it sits above _SessionLaunchCard and states what the
// schedule says, what MIRI is doing about it, and how long is left. The
// START FOCUS SESSION / Quick Start / ad-hoc buttons remain exactly as they
// are - the strip tells the student *why* they might want to press one.
//
// Three render states:
//   * A block contains "now"      -> accent strip, live dot, time remaining.
//   * No block now, one is later  -> muted strip, "Next: ... in Xm".
//   * Nothing scheduled today     -> renders nothing (SizedBox.shrink()).
//
// Deliberately NOT done here:
//   * No auto-start of focus sessions. The scheduled block and the user's
//     explicit session whitelist are different objects; ml_service.dart
//     treats an active session as training-faithful (explicit whitelist only)
//     and ambient mode as whitelist ∪ productive-category. Auto-flipping
//     sessionActive from the schedule would silently change which of those
//     two feature-composition paths runs, and the four-state demo
//     choreography depends on controlling that by hand.
//   * No writes. This widget is read-only over existing providers.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/schedule_model.dart';
import '../../providers/providers.dart';
import '../theme/app_theme.dart';

class NowBlockStrip extends ConsumerWidget {
  const NowBlockStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuild once a minute so the countdown and the now/next transition are
    // live. minuteTickProvider is the same clock currentScheduleBlockProvider
    // watches, so the two can never disagree by more than a frame.
    ref.watch(minuteTickProvider);

    final current = ref.watch(currentScheduleBlockProvider);
    final blocks = ref.watch(todayBlocksListProvider);

    final now = DateTime.now();
    final nowMins = now.hour * 60 + now.minute;

    if (current != null) {
      final endMins = current.endTime.hour * 60 + current.endTime.minute;
      return _Strip(
        color: current.type.color,
        live: true,
        eyebrow: 'NOW',
        title: current.displayLabel,
        detail:
            '${_fmt(context, current.startTime)} \u2013 '
            '${_fmt(context, current.endTime)}'
            '  \u00B7  ${_remaining(endMins - nowMins)} left',
      );
    }

    final next = _nextBlockAfter(blocks, nowMins);
    if (next == null) return const SizedBox.shrink();

    final startMins = next.startTime.hour * 60 + next.startTime.minute;
    return _Strip(
      color: next.type.color,
      live: false,
      eyebrow: 'NEXT',
      title: next.displayLabel,
      detail:
          '${_fmt(context, next.startTime)}'
          '  \u00B7  in ${_remaining(startMins - nowMins)}',
    );
  }

  /// Earliest block on today's list that starts after [nowMins].
  /// todayBlocksListProvider is not order-guaranteed, so this scans rather
  /// than assuming blocks[0] is chronologically first.
  static ScheduleBlock? _nextBlockAfter(
    List<ScheduleBlock> blocks,
    int nowMins,
  ) {
    ScheduleBlock? best;
    int bestStart = 1 << 30;
    for (final b in blocks) {
      final start = b.startTime.hour * 60 + b.startTime.minute;
      if (start > nowMins && start < bestStart) {
        bestStart = start;
        best = b;
      }
    }
    return best;
  }

  static String _fmt(BuildContext context, TimeOfDay t) => t.format(context);

  static String _remaining(int minutes) {
    if (minutes < 1) return 'under a minute';
    if (minutes < 60) return '${minutes}m';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }
}

// -----------------------------------------------------------------------------
// Presentation
// -----------------------------------------------------------------------------

class _Strip extends StatelessWidget {
  const _Strip({
    required this.color,
    required this.live,
    required this.eyebrow,
    required this.title,
    required this.detail,
  });

  final Color color;
  final bool live;
  final String eyebrow;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final tint = live ? color : AppColors.textTertiary;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs + 2,
      ),
      decoration: BoxDecoration(
        color: live ? color.withValues(alpha: 0.10) : AppColors.glassFill,
        borderRadius: AppRadius.lgBr,
        border: Border.all(
          color: live ? color.withValues(alpha: 0.45) : AppColors.glassBorder,
        ),
      ),
      child: Row(
        children: [
          _Dot(color: tint, live: live),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      eyebrow,
                      style: AppTypography.labelSmall.copyWith(
                        color: tint,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelMedium.copyWith(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Pulsing dot while a block is live; static dot for the "next" state.
class _Dot extends StatefulWidget {
  const _Dot({required this.color, required this.live});
  final Color color;
  final bool live;

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void initState() {
    super.initState();
    if (widget.live) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _Dot old) {
    super.didUpdateWidget(old);
    if (widget.live && !_c.isAnimating) {
      _c.repeat(reverse: true);
    } else if (!widget.live && _c.isAnimating) {
      _c.stop();
      _c.value = 1.0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dot = Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
    );

    if (!widget.live) {
      return SizedBox(width: 14, child: Center(child: dot));
    }

    return SizedBox(
      width: 14,
      height: 14,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) => Stack(
          alignment: Alignment.center,
          children: [
            Opacity(
              opacity: (1.0 - _c.value) * 0.5,
              child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: widget.color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            child!,
          ],
        ),
        child: dot,
      ),
    );
  }
}

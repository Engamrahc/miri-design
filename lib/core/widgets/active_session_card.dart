// lib/core/widgets/active_session_card.dart
//
// MIRI - Active Session UI
// -----------------------------------------------------------------------------
// Two presentations of the SAME provider state (activeSessionProvider):
//
//   * ActiveSessionCard   - full card, top of the Schedule tab.
//   * ActiveSessionBanner - one-line strip for the Home tab.
//
// Both render SizedBox.shrink() when no session is active.
//
// PILOT-TMR-03 (pilot feedback, Sept 2026)
//   * Bigger timer: a 168 px ring with the time in the middle.
//   * Timer modes: countdown (tap the time to flip remaining/elapsed),
//     stopwatch (counts up), Pomodoro (focus/break phases, round dots).
//   * First 3 minutes: "MIRI is reading you". The classifier needs about
//     158 s of use before it will classify; this says so instead of letting
//     "Observing" look like a fault.
//   * Shorter copy throughout.
//
// The 1-second ticker lives HERE (per mounted widget), not in the provider.
// -----------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/active_session_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../session_timer.dart';
import '../theme/app_theme.dart';
import 'glass_card.dart';

// -----------------------------------------------------------------------------
// Shared 1 s ticker mixin
// -----------------------------------------------------------------------------

mixin _SecondTicker<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  Timer? _ticker;
  DateTime now = DateTime.now();

  void syncTicker(bool sessionActive) {
    if (sessionActive && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => now = DateTime.now());
      });
    } else if (!sessionActive && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

String _mmss(Duration d) {
  final h = d.inHours;
  final m = (d.inMinutes % 60).toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '${d.inMinutes.toString().padLeft(2, '0')}:$s';
}

/// Everything the card needs to draw the clock for any mode.
class _Clock {
  const _Clock({
    required this.label,
    required this.time,
    required this.progress,
    required this.done,
    this.pomodoro,
  });

  final String label;
  final String time;
  final double progress;
  final bool done;
  final PomodoroPhase? pomodoro;
}

_Clock _clockFor(ActiveSession s, DateTime now, {bool showElapsed = false}) {
  switch (s.timerMode) {
    case SessionTimerMode.countUp:
      return _Clock(
        label: 'Elapsed',
        time: _mmss(s.elapsed(now)),
        progress: (s.elapsed(now).inSeconds % 3600) / 3600,
        done: s.isOvertime(now),
      );
    case SessionTimerMode.pomodoro:
      final p = PomodoroPlan.standard.phaseAt(s.elapsed(now));
      return _Clock(
        label: p.isBreak
            ? 'Break'
            : 'Focus ${p.round} of ${PomodoroPlan.standard.rounds}',
        time: _mmss(p.remaining),
        progress: p.progress,
        done: s.isOvertime(now),
        pomodoro: p,
      );
    case SessionTimerMode.countdown:
      final done = s.isOvertime(now);
      return _Clock(
        label: done ? 'Time!' : (showElapsed ? 'Elapsed' : 'Left'),
        time: done
            ? _mmss(Duration(minutes: s.plannedDurationMinutes))
            : (showElapsed ? _mmss(s.elapsed(now)) : _mmss(s.remaining(now))),
        progress: s.progress(now),
        done: done,
      );
  }
}

// -----------------------------------------------------------------------------
// ActiveSessionCard - Schedule tab
// -----------------------------------------------------------------------------

class ActiveSessionCard extends ConsumerStatefulWidget {
  const ActiveSessionCard({super.key});

  @override
  ConsumerState<ActiveSessionCard> createState() => _ActiveSessionCardState();
}

class _ActiveSessionCardState extends ConsumerState<ActiveSessionCard>
    with _SecondTicker {
  bool _showElapsed = false;

  Future<void> _onEndPressed(ActiveSession session) async {
    HapticFeedback.mediumImpact();
    final at = DateTime.now();
    final finished =
        session.isOvertime(at) || session.timerMode == SessionTimerMode.countUp;

    if (!finished) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgBr),
          title: const Text('End early?', style: AppTypography.titleMedium),
          content: Text(
            'Saved as an early stop.',
            style: AppTypography.bodyMedium.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep going'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                'End',
                style: TextStyle(color: AppColors.error),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    await ref.read(activeSessionProvider.notifier).endSession();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppColors.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: AppRadius.mdBr),
          content: Text(
            finished ? 'Nice work. Saved.' : 'Session ended. Saved.',
            style: AppTypography.bodyMedium,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(activeSessionProvider);
    syncTicker(session != null);
    if (session == null) return const SizedBox.shrink();

    final clock = _clockFor(session, now, showElapsed: _showElapsed);
    final done = clock.done;
    final onBreak = clock.pomodoro?.isBreak ?? false;
    final ringColor = done
        ? AppColors.success
        : (onBreak ? AppColors.cyan : AppColors.accent);
    final synthesis = ref.watch(miriSynthesisProvider);
    final warmingUp =
        !done && session.elapsed(now).inMinutes < kModelWarmupMinutes;

    return GlassCard(
      variant: GlassCardVariant.accent,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // -- Status row ----------------------------------------------------
          Row(
            children: [
              _PulsingDot(color: ringColor),
              const SizedBox(width: AppSpacing.xs),
              Text(
                done ? 'COMPLETE' : 'FOCUSING',
                style: AppTypography.labelSmall.copyWith(
                  color: ringColor,
                  letterSpacing: 1.5,
                ),
              ),
              const Spacer(),
              _ModeChip(mode: session.timerMode),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            session.taskLabel,
            style: AppTypography.titleLarge,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: AppSpacing.md),

          // -- Big timer -----------------------------------------------------
          Center(
            child: GestureDetector(
              onTap: session.timerMode == SessionTimerMode.countdown
                  ? () => setState(() => _showElapsed = !_showElapsed)
                  : null,
              child: SizedBox(
                width: 168,
                height: 168,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: CircularProgressIndicator(
                        value: clock.progress,
                        strokeWidth: 8,
                        strokeCap: StrokeCap.round,
                        backgroundColor: AppColors.surfaceDim,
                        valueColor: AlwaysStoppedAnimation(ringColor),
                      ),
                    ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          clock.label.toUpperCase(),
                          style: AppTypography.labelSmall.copyWith(
                            color: AppColors.textSecondary,
                            letterSpacing: 1.3,
                          ),
                        ),
                        FittedBox(
                          child: Text(
                            clock.time,
                            style: AppTypography.displayLarge.copyWith(
                              color: done
                                  ? AppColors.success
                                  : AppColors.textPrimary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (session.timerMode == SessionTimerMode.countdown &&
                            !done)
                          Text(
                            'tap to flip',
                            style: AppTypography.labelSmall.copyWith(
                              color: AppColors.textTertiary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (clock.pomodoro != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _RoundDots(phase: clock.pomodoro!),
          ],

          // -- Live verdict / warm-up hint ----------------------------------
          if (!done) ...[
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Icon(
                  warmingUp
                      ? Icons.hourglass_top_rounded
                      : (onBreak
                            ? Icons.free_breakfast_rounded
                            : Icons.remove_red_eye_outlined),
                  size: 14,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    warmingUp
                        ? 'MIRI is reading you (about 3 min).'
                        : (onBreak
                              ? 'Break. Nudges are paused.'
                              : (synthesis?.headline ?? 'Observing.')),
                    style: AppTypography.bodySmall.copyWith(
                      color: AppColors.textSecondary,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
          if (done && session.timerMode == SessionTimerMode.pomodoro) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'All ${PomodoroPlan.standard.rounds} rounds done. Take '
              '${PomodoroPlan.standard.longBreakMinutes} min.',
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),

          // -- End / Finish --------------------------------------------------
          SizedBox(
            width: double.infinity,
            child: GestureDetector(
              onTap: () => _onEndPressed(session),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color: done ? AppColors.success : AppColors.glassFill,
                  borderRadius: AppRadius.lgBr,
                  border: Border.all(
                    color: done
                        ? AppColors.success
                        : AppColors.error.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      done
                          ? Icons.check_circle_rounded
                          : Icons.stop_circle_outlined,
                      size: 18,
                      color: done ? AppColors.textInverse : AppColors.error,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      done
                          ? 'FINISH'
                          : (session.timerMode == SessionTimerMode.countUp
                                ? 'STOP'
                                : 'END'),
                      style: AppTypography.labelMedium.copyWith(
                        color: done ? AppColors.textInverse : AppColors.error,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({required this.mode});
  final SessionTimerMode mode;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        mode.label,
        style: AppTypography.labelSmall.copyWith(
          color: AppColors.textSecondary,
        ),
      ),
    );
  }
}

class _RoundDots extends StatelessWidget {
  const _RoundDots({required this.phase});
  final PomodoroPhase phase;

  @override
  Widget build(BuildContext context) {
    final rounds = PomodoroPlan.standard.rounds;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var r = 1; r <= rounds; r++)
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: r < phase.round || (r == phase.round && phase.isBreak)
                  ? AppColors.accent
                  : (r == phase.round
                        ? AppColors.accent.withValues(alpha: 0.4)
                        : AppColors.surfaceDim),
            ),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// ActiveSessionBanner - Home tab
// -----------------------------------------------------------------------------

class ActiveSessionBanner extends ConsumerStatefulWidget {
  const ActiveSessionBanner({super.key});

  @override
  ConsumerState<ActiveSessionBanner> createState() =>
      _ActiveSessionBannerState();
}

class _ActiveSessionBannerState extends ConsumerState<ActiveSessionBanner>
    with _SecondTicker {
  @override
  Widget build(BuildContext context) {
    final session = ref.watch(activeSessionProvider);
    syncTicker(session != null);
    if (session == null) return const SizedBox.shrink();

    final clock = _clockFor(session, now);
    final done = clock.done;

    return GlassCard(
      variant: GlassCardVariant.accent,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          _PulsingDot(color: done ? AppColors.success : AppColors.accent),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              done
                  ? 'Time is up. Finish in Schedule.'
                  : (clock.pomodoro != null
                        ? '${clock.label} \u00B7 ${session.taskLabel}'
                        : session.taskLabel),
              style: AppTypography.bodyMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            done ? 'Done' : clock.time,
            style: AppTypography.titleLarge.copyWith(
              color: done ? AppColors.success : AppColors.accent,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// _PulsingDot - small "recording" affordance
// -----------------------------------------------------------------------------

class _PulsingDot extends StatefulWidget {
  const _PulsingDot({required this.color});
  final Color color;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween(
        begin: 0.35,
        end: 1.0,
      ).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}

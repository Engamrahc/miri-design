// lib/screens/tabs/predictive_windows_card.dart
//
// MIRI - Best Times (when you focus vs. when you drift)
// -----------------------------------------------------------------------------
// HONESTY CONTRACT (defense-safe, unchanged in substance)
//   This is descriptive aggregation, NOT a forecast. It only makes a
//   data-driven claim once PatternsSummary.hasEnoughData (>= 8 scored
//   sessions). Below that it shows the chronotype gold-hour prior, labelled to
//   the student as a first guess from their setup answers rather than as
//   learned behaviour - so the panel never hears an over-confident prediction
//   made on a handful of sessions.
//
// UX PASS
//   The contract is intact; only its wording changed. "Chronotype prior" and
//   "scored sessions" were accurate but unreadable to a 19-year-old. The
//   percentages were removed because two numbers in a card is one number too
//   many at a glance - the footer supplies the evidence instead. The drift row
//   uses a neutral colour and a neutral icon: a warning-yellow downward arrow
//   read as a reprimand for having a bad hour.
// -----------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../providers/patterns_providers.dart';

class PredictiveWindowsCard extends ConsumerWidget {
  const PredictiveWindowsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(hourlyPatternsProvider);

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.schedule_outlined, size: 18, color: AppColors.accent),
              SizedBox(width: AppSpacing.xs),
              Text('Your best times', style: AppTypography.titleMedium),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ..._buildBody(summary),
        ],
      ),
    );
  }

  List<Widget> _buildBody(PatternsSummary summary) {
    // -- Enough real data: describe observed hours ---------------------------
    if (summary.hasEnoughData && summary.strongestHour != null) {
      final peak = summary.strongestHour!;
      final risk = summary.weakestHour;
      return [
        _WindowRow(
          color: AppColors.success,
          icon: Icons.wb_sunny_outlined,
          label: 'Best focus time',
          detail: 'usually around ${_fmtHour(peak.hour)}',
        ),
        if (risk != null && risk.distractedRatio > 0) ...[
          const SizedBox(height: AppSpacing.sm),
          _WindowRow(
            color: AppColors.textSecondary,
            icon: Icons.wb_cloudy_outlined,
            label: 'Easy to drift',
            detail: 'usually around ${_fmtHour(risk.hour)}',
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          'Based on your last ${summary.totalScored} check-ins.',
          style: AppTypography.labelSmall.copyWith(
            color: AppColors.textTertiary,
          ),
        ),
      ];
    }

    // -- Cold start: gold-hour prior, labelled honestly in plain words -------
    final gold = summary.goldHour;
    if (gold != null) {
      final (start, end) = gold;
      return [
        _WindowRow(
          color: AppColors.accent,
          icon: Icons.wb_twilight_rounded,
          label: 'Probably your best time',
          detail: '${_fmtHour(start)} \u2013 ${_fmtHour(end)}',
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'This is a first guess from your setup answers \u2014 MIRI '
          "hasn't learned your real times yet. It maps them after about "
          '${PatternsSummary.minScoredForPattern} check-ins.',
          style: AppTypography.bodySmall.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
      ];
    }

    // -- No prior and no data ------------------------------------------------
    return [
      Text(
        'Not enough check-ins yet. Finish a few planned blocks and your '
        'best times will show up here.',
        style: AppTypography.bodyMedium.copyWith(
          color: AppColors.textSecondary,
        ),
      ),
    ];
  }

  /// 0-23 -> "9 AM" / "2 PM".
  static String _fmtHour(int h) {
    final period = h < 12 ? 'AM' : 'PM';
    final hour12 = h % 12 == 0 ? 12 : h % 12;
    return '$hour12 $period';
  }
}

class _WindowRow extends StatelessWidget {
  const _WindowRow({
    required this.color,
    required this.icon,
    required this.label,
    required this.detail,
  });

  final Color color;
  final IconData icon;
  final String label;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                detail,
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

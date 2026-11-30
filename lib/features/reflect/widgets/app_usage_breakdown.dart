// lib/features/reflect/widgets/app_usage_breakdown.dart
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';

class AppUsageBreakdown extends StatelessWidget {
  const AppUsageBreakdown({
    super.key,
    required this.usage, // packageName -> time spent
    required this.whitelist, // productive packages
    this.maxRows = 6,
  });

  final Map<String, Duration> usage;
  final Set<String> whitelist;
  final int maxRows;

  String _label(String pkg) => pkg.split('.').last;

  String _fmt(Duration d) =>
      d.inHours > 0 ? '${d.inHours}h ${d.inMinutes % 60}m' : '${d.inMinutes}m';

  @override
  Widget build(BuildContext context) {
    if (usage.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: Text(
          'No usage recorded yet today.',
          style: AppTypography.bodyMedium,
        ),
      );
    }

    final rows = usage.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = rows.take(maxRows).toList();
    final peak = top.first.value.inSeconds.clamp(1, 1 << 30);
    final total = usage.values.fold(Duration.zero, (a, b) => a + b);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Where your time went', style: AppTypography.titleMedium),
        const SizedBox(height: AppSpacing.xxs),
        Text('${_fmt(total)} tracked today', style: AppTypography.bodySmall),
        const SizedBox(height: AppSpacing.md),
        for (final e in top) ...[
          _Row(
            label: _label(e.key),
            value: _fmt(e.value),
            fraction: e.value.inSeconds / peak,
            color: whitelist.contains(e.key)
                ? AppColors.success
                : AppColors.warning,
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        const SizedBox(height: AppSpacing.xs),
        const Row(
          children: [
            _Dot(AppColors.success),
            SizedBox(width: 6),
            Text('Productive', style: AppTypography.labelSmall),
            SizedBox(width: AppSpacing.md),
            _Dot(AppColors.warning),
            SizedBox(width: 6),
            Text('Non-whitelisted', style: AppTypography.labelSmall),
          ],
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.value,
    required this.fraction,
    required this.color,
  });

  final String label;
  final String value;
  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
            Text(value, style: AppTypography.labelMedium),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: AppRadius.pillBr,
          child: LinearProgressIndicator(
            value: fraction.clamp(0.02, 1.0),
            minHeight: 8,
            backgroundColor: AppColors.surfaceDim,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

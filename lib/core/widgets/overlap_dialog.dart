// lib/core/widgets/overlap_dialog.dart
//
// SCHED-FIX-02 - "Heyy! This block overlaps."
//
// Team feedback (1 Oct): when a new block overlaps one already on the day,
// MIRI should say so in a clear pop-up BEFORE the block lands in the
// Schedule tab, and let the student choose what to do.

import 'package:flutter/material.dart';

import '../../models/schedule_model.dart';
import '../../services/miri_state_engine.dart';
import '../theme/app_theme.dart';
import 'miri_expressive_face.dart';

enum OverlapChoice { useFreeTime, replace, changeTime }

Future<OverlapChoice?> showOverlapDialog(
  BuildContext context, {
  required List<ScheduleBlock> conflicts,
  required TimeOfDay start,
  required TimeOfDay end,
  ({TimeOfDay start, TimeOfDay end})? gap,
}) {
  return showDialog<OverlapChoice>(
    context: context,
    builder: (ctx) {
      String t(TimeOfDay x) => x.format(ctx);
      return AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgBr),
        contentPadding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MiriExpressiveFace(
                emotion: BuddyEmotion.concerned,
                intensity: FaceIntensity.strong,
                size: 88,
              ),
              const SizedBox(height: 12),
              const Text(
                'Heyy! This block overlaps.',
                textAlign: TextAlign.center,
                style: AppTypography.titleLarge,
              ),
              const SizedBox(height: 6),
              Text(
                'Your new block (${t(start)} to ${t(end)}) runs into:',
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              for (final b in conflicts.take(3))
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.error.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    '${b.displayLabel}   ${t(b.startTime)} to ${t(b.endTime)}',
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.error,
                    ),
                  ),
                ),
              if (conflicts.length > 3)
                Text(
                  'and ${conflicts.length - 3} more',
                  style: AppTypography.bodySmall,
                ),
              const SizedBox(height: 6),
              Text(
                'Two blocks at the same time confuse MIRI. What should I do?',
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              if (gap != null)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.pop(ctx, OverlapChoice.useFreeTime),
                    child: Text('Use ${t(gap.start)} to ${t(gap.end)}'),
                  ),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.error,
                    side: const BorderSide(color: AppColors.error),
                  ),
                  onPressed: () => Navigator.pop(ctx, OverlapChoice.replace),
                  child: Text(
                    conflicts.length == 1
                        ? 'Replace ${conflicts.first.displayLabel}'
                        : 'Replace those ${conflicts.length} blocks',
                  ),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, OverlapChoice.changeTime),
                child: const Text('Change the time'),
              ),
            ],
          ),
        ),
      );
    },
  );
}

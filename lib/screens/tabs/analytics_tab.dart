// lib/screens/tabs/analytics_tab.dart
//
// Reflect tab.
//
// MIRI-UX-12 (Nov 29 2026) - one story. The tab used to show the AI's four
// analytics AND three more cards built from the rule-based check-ins (Your
// pattern / What's likely next / Try this / "20 of 26 check-ins on plan").
// The two sources could disagree about the same day (the AI read Chrome as a
// drift while the check-ins counted it as productive), which is confusing
// and impossible to defend. Now:
//
//   1. the four analytics from the on-device AI (FourAnalyticsCard), which
//      name the student's own apps;
//   2. app time today, clearly labelled as counted by app type.
//
// The check-ins still run in the background (they feed the Firestore
// alignment records the study uses); they are no longer a second narrative
// on screen.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/four_analytics_card.dart'; // MIRI-DEFENSE-C3
import '../../core/widgets/miri_greeting_header.dart'; // PILOT-FIX-05
import '../../core/widgets/miri_motion.dart'; // MIRI-UX-01
import '../../features/reflect/widgets/usage_donut_chart.dart';
import '../../models/alignment_record.dart' show UsageCategory;
import '../../providers/providers.dart';
import '../../providers/usage_summary_providers.dart';
import '../../services/usage_service.dart';

class UsageAppSummary {
  const UsageAppSummary({
    required this.appName,
    required this.packageName,
    required this.category,
    required this.durationSeconds,
  });

  final String appName;
  final String packageName;
  final UsageCategory category;
  final int durationSeconds;
}

class AnalyticsTab extends ConsumerWidget {
  const AnalyticsTab({super.key, this.onGoToSchedule});

  /// Kept for the tab shell's signature.
  final VoidCallback? onGoToSchedule;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.accent,
        onRefresh: () async {
          ref.invalidate(todayUsageProvider);
          ref.invalidate(recentRecordsProvider);
          ref.invalidate(focusAnalyticsProvider);
          await ref.read(todayUsageProvider.future);
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: const [
            SliverToBoxAdapter(
              child: MiriGreetingHeader(subtitle: 'Your patterns, this week.'),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  0,
                ),
                child: FourAnalyticsCard(),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  AppSpacing.xxl,
                ),
                child: MiriEntrance(index: 5, child: _UsageDonutCard()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// App time today
// -----------------------------------------------------------------------------

class _UsageDonutCard extends ConsumerWidget {
  const _UsageDonutCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // DAY WINDOW (UX-04): local midnight -> now, NOT the classifier's 300 s
    // observation window.
    final todayAsync = ref.watch(todayUsageProvider);

    return todayAsync.when(
      loading: () =>
          const _DonutPlaceholder(message: 'Reading usage for today\u2026'),
      error: (_, __) => const _DonutPlaceholder(
        message:
            'Usage stats unavailable. Check that MIRI still has usage access.',
      ),
      data: (apps) {
        final usage = <String, Duration>{};
        final whitelist = <String>{};

        for (final app in apps) {
          if (!isUserFacingApp(app.packageName, appName: app.appName)) continue;
          usage[app.packageName] =
              (usage[app.packageName] ?? Duration.zero) +
              Duration(seconds: app.durationSeconds);
          if (app.category == UsageCategory.productive) {
            whitelist.add(app.packageName);
          }
        }

        if (usage.isEmpty) {
          return const _DonutPlaceholder(
            message: 'No app usage recorded yet today.',
          );
        }

        return GlassCard.standard(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UsageDonutChart(
                usage: usage,
                whitelist: whitelist,
                periodLabel: 'APP TIME TODAY',
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Counted by app type: an app counts as productive when it is '
                'set as Study in Re-categorize your apps. The AI cards above '
                'also look at what you actually did inside Chrome and '
                'YouTube.',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textTertiary,
                  height: 1.35,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Never collapse the card to zero height - a disappearing surface reads as a
/// bug to the user (and to a panelist).
class _DonutPlaceholder extends StatelessWidget {
  const _DonutPlaceholder({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return GlassCard.standard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'APP TIME TODAY',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            message,
            style: AppTypography.bodyMedium.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

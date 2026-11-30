// lib/core/widgets/four_analytics_card.dart
//
// MIRI-DEFENSE-C3 - the four analytics layers, labelled as such, computed
// from the on-device AI's own decisions (FocusStateLog -> FocusAnalytics).
//
// MIRI-UX-12 (Nov 29 2026) - one story, four small cards:
//   * DESCRIPTIVE   What happened?
//   * DIAGNOSTIC    Why did it happen?
//   * PREDICTIVE    What is likely next?
//   * PRESCRIPTIVE  What should I try?
// Each card names the student's own apps where the log has them, animates in
// once, and says "needs more data" instead of guessing. The method notes that
// a reviewer wants (sample sizes, who decided, Markov counts) sit in one
// collapsed "How MIRI worked this out" row at the end, not in every card.
//
// The old Reflect cards built on rule-based check-ins (Your pattern, What's
// likely next, Try this) told a second, different story from the same week.
// They are gone; this is the only analytics surface now.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';
import '../../providers/providers.dart' show goldHourProvider;
import '../../providers/usage_summary_providers.dart' show todayUsageProvider;
import '../../services/focus_analytics.dart';
import '../../services/focus_state_log.dart';
import '../../services/miri_state_engine.dart' show BuddyEmotion;
import '../../services/ml_service.dart' show MiriFocusClass;
import 'glass_card.dart';
import 'miri_expressive_face.dart';
import 'miri_motion.dart';

/// Package -> the label Android shows, from today's usage read. Used only to
/// print app names; falls back to [defaultAppLabel].
final appLabelsProvider = Provider<Map<String, String>>((ref) {
  final apps = ref.watch(todayUsageProvider).valueOrNull ?? const [];
  return {
    for (final a in apps)
      if (a.appName.isNotEmpty && !a.appName.contains('.'))
        a.packageName: a.appName,
  };
});

/// Recomputes whenever the AI log grows, and every 30 s (so open runs and
/// "today" stay current). Pure computation, no I/O.
final focusAnalyticsProvider = StreamProvider<FocusAnalytics>((ref) {
  final labels = ref.watch(appLabelsProvider);
  final gold = ref.watch(goldHourProvider);
  final ctrl = StreamController<FocusAnalytics>();
  void emit() {
    if (!ctrl.isClosed) {
      ctrl.add(
        FocusAnalytics.compute(
          FocusStateLog.instance.events,
          appLabel: (p) => labels[p] ?? defaultAppLabel(p),
          goldHour: gold,
        ),
      );
    }
  }

  FocusStateLog.instance.load().then((_) => emit());
  final sub = FocusStateLog.instance.changes.listen((_) => emit());
  final t = Timer.periodic(const Duration(seconds: 30), (_) => emit());
  ref.onDispose(() {
    sub.cancel();
    t.cancel();
    ctrl.close();
  });
  return ctrl.stream;
});

const List<MiriFocusClass> _order = <MiriFocusClass>[
  MiriFocusClass.deepWork,
  MiriFocusClass.shallowWork,
  MiriFocusClass.atRisk,
  MiriFocusClass.distracted,
];

Color stateColor(MiriFocusClass c) => switch (c) {
  MiriFocusClass.deepWork => AppColors.success,
  MiriFocusClass.shallowWork => AppColors.cyan,
  MiriFocusClass.atRisk => AppColors.warning,
  MiriFocusClass.distracted => AppColors.error,
};

String _fmtMin(double m) {
  if (m < 1) return '${(m * 60).round()} s';
  if (m < 60) return '${m.toStringAsFixed(m < 10 ? 1 : 0)} min';
  final h = m ~/ 60;
  return '${h}h ${(m - h * 60).round()}m';
}

class FourAnalyticsCard extends ConsumerWidget {
  const FourAnalyticsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = ref.watch(focusAnalyticsProvider).valueOrNull;
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: AppSpacing.xs),
        child: Text(
          "WHAT MIRI'S AI NOTICED \u00B7 LAST 7 DAYS",
          style: AppTypography.labelSmall.copyWith(
            color: AppColors.textTertiary,
            letterSpacing: 1.5,
          ),
        ),
      ),
    ];

    if (a == null || !a.hasData) {
      children.add(
        MiriEntrance(
          child: GlassCard(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              children: [
                const MiriFloat(
                  child: MiriExpressiveFace(
                    emotion: BuddyEmotion.focused,
                    size: 72,
                    glow: false,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  a == null
                      ? 'Opening your focus log...'
                      : 'Nothing to show yet. Start a study block or a focus '
                            'timer and MIRI fills these four cards from what '
                            'its AI sees.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }

    children.addAll([
      MiriEntrance(
        index: 0,
        child: _InsightCard(
          tag: 'DESCRIPTIVE',
          icon: Icons.insights_rounded,
          question: 'What happened?',
          child: _Descriptive(a.descriptive),
        ),
      ),
      MiriEntrance(
        index: 1,
        child: _InsightCard(
          tag: 'DIAGNOSTIC',
          icon: Icons.search_rounded,
          question: 'Why did it happen?',
          child: _Diagnostic(a.diagnostic),
        ),
      ),
      MiriEntrance(
        index: 2,
        child: _InsightCard(
          tag: 'PREDICTIVE',
          icon: Icons.trending_up_rounded,
          question: 'What is likely next?',
          child: _Predictive(a.predictive, a.descriptive.driftApps),
        ),
      ),
      MiriEntrance(
        index: 3,
        child: _InsightCard(
          tag: 'PRESCRIPTIVE',
          icon: Icons.lightbulb_outline_rounded,
          question: 'What should I try?',
          highlight: true,
          child: _Prescriptive(a.prescriptive),
        ),
      ),
      MiriEntrance(index: 4, child: _HowItWorked(a)),
    ]);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

class _InsightCard extends StatelessWidget {
  const _InsightCard({
    required this.tag,
    required this.icon,
    required this.question,
    required this.child,
    this.highlight = false,
  });
  final String tag;
  final IconData icon;
  final String question;
  final Widget child;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: GlassCard(
        variant: highlight
            ? GlassCardVariant.accent
            : GlassCardVariant.standard,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: AppColors.accent),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(question, style: AppTypography.titleMedium),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accentGlow,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    tag,
                    style: AppTypography.labelSmall.copyWith(
                      color: AppColors.accent,
                      fontSize: 10,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            child,
          ],
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {this.muted = false, this.icon});
  final String text;
  final bool muted;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final t = Text(
      text,
      style: (muted ? AppTypography.bodySmall : AppTypography.bodyMedium)
          .copyWith(
            color: muted ? AppColors.textSecondary : AppColors.textPrimary,
            height: 1.35,
          ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: icon == null
          ? t
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(icon, size: 16, color: AppColors.accent),
                ),
                const SizedBox(width: 6),
                Expanded(child: t),
              ],
            ),
    );
  }
}

class _Descriptive extends StatelessWidget {
  const _Descriptive(this.d);
  final DescriptiveStats d;

  @override
  Widget build(BuildContext context) {
    final onPlan =
        d.share(MiriFocusClass.deepWork) + d.share(MiriFocusClass.shallowWork);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Line(
          '${(onPlan * 100).round()}% of your study-block time was on plan '
          '(${_fmtMin(d.trackedMinutes)} tracked).',
        ),
        const SizedBox(height: 2),
        // The bar grows in once: a calm way to show proportion.
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 800),
          curve: Curves.easeOutCubic,
          builder: (context, v, _) => ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 12,
              child: Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: v.clamp(0.02, 1.0),
                  child: Row(
                    children: [
                      for (final c in _order)
                        if ((d.minutesByState[c] ?? 0) > 0)
                          Expanded(
                            flex: ((d.minutesByState[c] ?? 0) * 100)
                                .round()
                                .clamp(1, 1 << 30),
                            child: Container(color: stateColor(c)),
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: 4,
          children: [
            for (final c in _order)
              Text.rich(
                TextSpan(
                  children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Container(
                        width: 8,
                        height: 8,
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          color: stateColor(c),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    TextSpan(text: '${c.label} ${(d.share(c) * 100).round()}%'),
                  ],
                ),
                style: AppTypography.bodySmall,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        _Line(
          'Longest Deep Work stretch: ${_fmtMin(d.longestDeepRunMin)}. '
          '${d.driftEpisodes} drift${d.driftEpisodes == 1 ? '' : 's'} in total.',
          muted: true,
        ),
        // MIRI-UX-19 - the student's own apps, by name.
        if (d.onPlanApps.isNotEmpty)
          _Line(
            'On plan in: ${_appList(d.onPlanApps)}.',
            icon: Icons.check_circle_outline_rounded,
          ),
        if (d.driftApps.isNotEmpty)
          _Line(
            'Drifting in: ${_appList(d.driftApps)}.',
            icon: Icons.warning_amber_rounded,
          ),
      ],
    );
  }
}

class _Diagnostic extends StatelessWidget {
  const _Diagnostic(this.g);
  final DiagnosticStats g;

  @override
  Widget build(BuildContext context) {
    final lines = <Widget>[];
    if (g.driftOnsetApps.isNotEmpty) {
      final first = g.driftOnsetApps.first;
      lines.add(
        _Line(
          g.driftOnsetApps.length == 1
              ? 'Every drift started in ${first.key} '
                    '(${first.value} of ${g.driftOnsets}).'
              : 'Drifts started in ${first.key} ${first.value} '
                    '${first.value == 1 ? 'time' : 'times'}, then '
                    '${g.driftOnsetApps.skip(1).map((e) => '${e.key} ${e.value}').join(', ')} '
                    '(${g.driftOnsets} in total).',
          icon: Icons.apps_rounded,
        ),
      );
    } else if (g.topDriftCategory != null) {
      lines.add(
        _Line(
          'Most drifts started in ${g.topDriftCategory} apps '
          '(${g.topDriftCategoryCount} of ${g.driftOnsets}).',
          icon: Icons.apps_rounded,
        ),
      );
    }
    final c = g.contrast;
    if (c != null && c.driftSwitchRate.isFinite && c.deepSwitchRate.isFinite) {
      final hop = c.deepSwitchRate > 0
          ? c.driftSwitchRate / c.deepSwitchRate
          : double.nan;
      lines.add(
        _Line(
          hop.isFinite && hop >= 1.5
              ? 'You hop between apps ${hop.toStringAsFixed(1)}x more when '
                    'drifting than in Deep Work.'
              : 'You switch apps about as often when drifting as in Deep '
                    'Work, so it is the app, not the hopping.',
          icon: Icons.swap_horiz_rounded,
        ),
      );
    }
    if (g.worstDaypart != null) {
      lines.add(
        _Line(
          'Your hardest time is ${g.worstDaypart!.label}: '
          '${(g.worstDaypartDriftShare * 100).round()}% of it went to drift.',
          icon: Icons.schedule_rounded,
        ),
      );
    }
    if (lines.isEmpty) {
      lines.add(
        const _Line(
          'MIRI needs a few more drifts and Deep Work stretches to compare.',
          muted: true,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: lines,
    );
  }
}

class _Predictive extends StatelessWidget {
  const _Predictive(this.p, this.driftApps);
  final PredictiveStats p;
  final List<MapEntry<String, double>> driftApps;

  @override
  Widget build(BuildContext context) {
    final lines = <Widget>[];
    final cur = p.currentState;
    if (cur != null && p.likelyNext != null) {
      lines.add(
        _Line(
          'Right now you are in ${cur.label}. Next, you usually move to '
          '${p.likelyNext!.label} (${(p.likelyNextP * 100).round()}% of the '
          'time).',
        ),
      );
    }
    if (p.deepEndsSoonP != null && p.currentDeepRunMin != null) {
      lines.add(
        _Line(
          'This Deep Work stretch is ${_fmtMin(p.currentDeepRunMin!)} in. '
          'There is a ${(p.deepEndsSoonP! * 100).round()}% chance it ends in '
          'the next 10 minutes.',
        ),
      );
    } else if (p.deepRunMedianMin != null) {
      lines.add(
        _Line(
          'Your Deep Work usually lasts about '
          '${_fmtMin(p.deepRunMedianMin!)} before you slip.',
        ),
      );
    }
    if (driftApps.isNotEmpty) {
      lines.add(
        _Line('When you slip, you usually end up in ${driftApps.first.key}.'),
      );
    }
    if (lines.isEmpty) {
      lines.add(
        const _Line(
          'Forecasts start after MIRI has seen a few changes in your focus.',
          muted: true,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: lines,
    );
  }
}

class _Prescriptive extends StatelessWidget {
  const _Prescriptive(this.rx);
  final List<Prescription> rx;

  @override
  Widget build(BuildContext context) {
    if (rx.isEmpty) {
      return const _Line(
        'Keep going. MIRI suggests a change once your log shows a pattern '
        'worth acting on.',
        muted: true,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in rx)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.check_circle_outline_rounded,
                    size: 18,
                    color: AppColors.accent,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.action,
                        style: AppTypography.titleMedium.copyWith(fontSize: 15),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        r.because,
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textSecondary,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The reviewer's footnote, folded away.
class _HowItWorked extends StatelessWidget {
  const _HowItWorked(this.a);
  final FocusAnalytics a;

  @override
  Widget build(BuildContext context) {
    final g = a.diagnostic;
    return GlassCard(
      variant: GlassCardVariant.subtle,
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
            leading: const Icon(
              Icons.memory_rounded,
              size: 18,
              color: AppColors.textSecondary,
            ),
            title: Text(
              'How MIRI worked this out',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Line(
                'Built from ${a.eventCount} decisions of the on-device AI in '
                'the last 7 days, stored on this phone only.',
                muted: true,
              ),
              if (g.decisions > 0)
                _Line(
                  'Who decided: the neural network '
                  '${(g.modelDecidedShare * 100).round()}% of the time; '
                  'safety rules (step ladder, idle, content) the rest.',
                  muted: true,
                ),
              const _Line(
                'What happened: minutes in each state. Why: what was on '
                'screen and how often you switched when a drift began. Next: '
                'counts of your own state changes (a Markov chain) and how '
                'long your Deep Work usually lasts. Try: rules that fire only '
                'when a pattern repeats at least twice.',
                muted: true,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Chrome 12 min, Docs 4 min"
String _appList(List<MapEntry<String, double>> apps) =>
    apps.map((e) => '${e.key} ${_fmtMin(e.value)}').join(', ');

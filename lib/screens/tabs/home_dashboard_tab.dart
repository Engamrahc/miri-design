// lib/screens/tabs/home_dashboard_tab.dart

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/active_session_card.dart';
import '../../core/widgets/four_analytics_card.dart'
    show focusAnalyticsProvider, stateColor; // MIRI-UX-02
import '../../core/widgets/miri_motion.dart'; // MIRI-UX-01
import '../../providers/active_session_provider.dart'
    show activeSessionProvider; // MIRI-UX-16
import '../../services/focus_analytics.dart'
    show minutesByStateBetween; // MIRI-UX-16
import '../../services/focus_state_log.dart'; // MIRI-UX-16
import '../../core/widgets/miri_expressive_face.dart'; // MIRI-TOUCH-01
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/miri_greeting_header.dart';
import '../../core/widgets/info_button.dart'; // PILOT-UI-02
import '../../models/alignment_record.dart'; // AlignmentRecord, humanLabel
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/providers.dart';
import '../../providers/miri_reaction_provider.dart'; // MIRI-TOUCH-01
import '../../services/demo_focus_engine.dart' show demoModeEnabledProvider;

import '../../services/miri_state_engine.dart'; // <--- FIX: Provides BuddyEmotion
import '../../services/ml_service.dart'; // MIRI-AI-02: FocusSnapshot, MiriFocusClass
import 'settings_tab.dart';

class HomeDashboardTab extends ConsumerStatefulWidget {
  const HomeDashboardTab({super.key, this.onGoToSchedule});

  /// Wire to the tab shell so tips and the empty agenda can hand the student
  /// straight to the action they name. Null renders them without buttons
  /// rather than showing dead controls.
  final VoidCallback? onGoToSchedule;

  @override
  ConsumerState<HomeDashboardTab> createState() => _HomeDashboardTabState();
}

class _HomeDashboardTabState extends ConsumerState<HomeDashboardTab> {
  /// MIRI-AI-02 - the "Why?" disclosure under the Now headline.
  ///
  /// COLLAPSED BY DEFAULT and it stays that way for the whole pilot unless the
  /// student taps. A student who never taps sees exactly the screen they saw
  /// before this patch, minus the always-on model card that moved to the Buddy
  /// tab. The link itself is one line of text, so the avatar does not move.
  bool _whyExpanded = false;

  void _openSettings() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const SettingsTab()));
  }

  @override
  Widget build(BuildContext context) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final emotion = synthesis?.buddyEmotion ?? BuddyEmotion.neutral;
    final reaction = ref.watch(miriReactionProvider)?.reaction;
    final demoOn = ref.watch(demoModeEnabledProvider);

    return RefreshIndicator(
      color: AppColors.accent,
      onRefresh: _refreshDashboard,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Top Bar (Greeting + Profile) - MIRI-UI-06: shared widget.
          SliverToBoxAdapter(
            child: MiriGreetingHeader(onSettings: _openSettings),
          ),

          // Live Active Session Banner (if running)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                0,
              ),
              child: ActiveSessionBanner(),
            ),
          ),

          // Avatar + Verdict + the "Why?" affordance (MIRI-AI-02)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: MiriEntrance(
                child: Center(
                  child: Column(
                    children: [
                      // MIRI-TOUCH-01 - Home is the daily check-in: tap MIRI
                      // to say hi. Same face, palette and reactions as the
                      // Buddy tab (petting lives there, on the big face).
                      Semantics(
                        button: true,
                        label: 'MIRI',
                        hint: 'Tap to say hi',
                        child: GestureDetector(
                          onTap: () => ref
                              .read(miriReactionProvider.notifier)
                              .fire(MiriReaction.appHello),
                          // MIRI-UX-17 - the reply pops up above MIRI's
                          // face as a centred speech bubble.
                          child: Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.topCenter,
                            children: [
                              MiriExpressiveFace(
                                emotion: emotion,
                                reaction: reaction,
                                size: 140,
                              ),
                              if (reaction != null)
                                Positioned(
                                  top: -30,
                                  child: MiriSpeechBubble(
                                    key: ValueKey(reaction),
                                    text: reaction.caption,
                                    color: reaction.eyeColor,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        reaction != null ? ' ' : 'Tap MIRI to say hi',
                        style: AppTypography.labelSmall.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      // MIRI-SYNC-02 - the plan, straight from the schedule.
                      _NowPill(demoOn: demoOn),
                      const SizedBox(height: AppSpacing.sm),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.lg,
                        ),
                        child: Text(
                          synthesis?.displayHeadline ??
                              'Getting to know your day\u2026',
                          textAlign: TextAlign.center,
                          style: AppTypography
                              .titleLarge, // QW12: the verdict leads
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      InkWell(
                        onTap: () =>
                            setState(() => _whyExpanded = !_whyExpanded),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _whyExpanded ? 'Hide' : 'Why?',
                                style: AppTypography.labelMedium.copyWith(
                                  color: AppColors.accent,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                _whyExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 16,
                                color: AppColors.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_whyExpanded)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            AppSpacing.xs,
                            AppSpacing.lg,
                            0,
                          ),
                          child: _WhyPanel(),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // MIRI-UX-02 - Home is one glance. Suggestions live in Reflect and
          // the day's plan lives in Schedule, so neither is repeated here.
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                0,
              ),
              child: MiriEntrance(index: 1, child: _TodayGlance()),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xxl)),
        ],
      ),
    );
  }

  /// Pull-to-refresh: forces one classification now rather than waiting out
  /// the 30 s poll, and re-seeds the schedule and tips streams. Hysteresis is
  /// NOT reset - a manual pull is a UI action, not a context change, so the
  /// 60 s minimum dwell still governs state transitions.
  Future<void> _refreshDashboard() async {
    ref.invalidate(todayScheduleProvider);
    await ref.read(liveFocusSnapshotProvider.notifier).refresh();
  }
}

// -----------------------------------------------------------------------------
// MIRI-AI-02 - "Why?" panel
//
// The buddy face is an interpretation. This is the arithmetic behind it, in
// the words a second-year student uses, in the order the pipeline actually
// runs:
//
//   what was measured  ->  what the network said  ->  who had the last word
//
// EVERY value is read from a provider that already existed before this patch:
//   liveFocusSnapshotProvider   featureVector, classProbabilities, confidence
//   heldFocusSnapshotProvider   the same, when the live window is below the guard
//   miriSynthesisProvider       modelFocusClass, heuristicOverride, overrideReason
//   ambientSignalProvider       idle, foreground package, whitelist membership
//   mlServiceProvider           info (name/version/shapes), lastInferenceMicros
//   todayRecordsProvider        the rule-based audit's own last record
//
// No new state, no new model calls, no analytics, nothing leaves the phone.
// -----------------------------------------------------------------------------

class _WhyPanel extends ConsumerWidget {
  const _WhyPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final live = ref.watch(liveFocusSnapshotProvider);
    final held = ref.watch(heldFocusSnapshotProvider);
    final ambient = ref.watch(ambientSignalProvider);
    final ml = ref.watch(mlServiceProvider);
    final info = ml.info;

    // When the live window is below the guard floor the synthesis is HELD, and
    // the reading on screen belongs to the held snapshot - not to the empty
    // live one. Showing the live snapshot here would print "no inference yet"
    // directly underneath a verdict, which is the contradiction this panel
    // exists to remove.
    final bool isHeld = synthesis?.isHeldVerdict ?? false;
    final FocusSnapshot? snap = isHeld ? held : (live ?? held);

    final probs = snap?.classProbabilities ?? const <MiriFocusClass, double>{};
    final modelClass = synthesis?.modelFocusClass ?? snap?.focusClass;

    return GlassCard(
      variant: GlassCardVariant.subtle,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label('WHAT MIRI MEASURED'),
          const SizedBox(height: AppSpacing.xxs),
          ..._measured(snap, ambient),

          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              _label('WHAT THE MODEL SAID'),
              const SizedBox(width: 2),
              // PILOT-UI-02: the long explanation lives behind (i).
              const InfoButton(
                title: 'How MIRI decides',
                size: 14,
                // PILOT-FIX-02: four short lines instead of three paragraphs.
                body:
                    '\u2022 A small AI model on this phone picks 1 of 4 states.\n'
                    '\u2022 It reads app names, time, and switches. Never content.\n'
                    '\u2022 It needs about 3 min of use before it decides.\n'
                    '\u2022 Rules can only make it more careful. Nothing is uploaded.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxs),
          if (modelClass == null || probs.isEmpty)
            _body(_noReadingLine(info.loaded, isHeld, synthesis))
          else ...[
            _body(
              '${modelClass.label} \u2014 '
              '${((probs[modelClass] ?? snap?.confidence ?? 0.0) * 100).toStringAsFixed(0)}% sure.',
              strong: true,
            ),
            _muted('On-device neural network, 4 classes.'),
          ],

          const SizedBox(height: AppSpacing.sm),
          _label('WHO HAD THE LAST WORD'),
          const SizedBox(height: AppSpacing.xxs),
          ..._layer(synthesis, isHeld),

          const SizedBox(height: AppSpacing.sm),
          _auditLine(ref),

          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              const Icon(
                Icons.phone_android_rounded,
                size: 13,
                color: AppColors.textTertiary,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  ml.lastInferenceMicros > 0
                      ? 'On-device \u00B7 '
                            '${(ml.lastInferenceMicros / 1000).toStringAsFixed(1)} ms '
                            '\u00B7 offline'
                      : 'On-device \u00B7 offline',
                  style: AppTypography.labelSmall.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // -- Section 1: the measured inputs, in plain words -------------------------
  //
  // featureVector order is the canonical scaler_params.json feature_columns:
  //   [0] session_duration (held at the training median - deliberately NOT
  //       shown, because it is not a measurement of this student)
  //   [1] whitelisted_app_duration   seconds
  //   [2] non_whitelisted_app_duration seconds
  //   [3] app_count                  distinct apps
  //   [4] app_switch_rate            switches per minute
  //   [5][6] tod_sin / tod_cos       clock position, not behaviour

  List<Widget> _measured(FocusSnapshot? snap, AmbientSignal? ambient) {
    final fv = snap?.featureVector ?? const <double>[];
    if (fv.length < 5) {
      return <Widget>[_muted('Not enough screen time yet.')];
    }

    String mins(double seconds) {
      final m = (seconds / 60).round();
      if (m <= 0) return 'under a minute';
      return m == 1 ? '1 minute' : '$m minutes';
    }

    final rows = <Widget>[
      _body('\u2022 ${mins(fv[1])} in your study apps'),
      _body('\u2022 ${mins(fv[2])} in everything else'),
      _body(
        '\u2022 ${fv[3].round()} '
        '${fv[3].round() == 1 ? 'app' : 'different apps'} opened',
      ),
      _body('\u2022 ${fv[4].toStringAsFixed(1)} app switches a minute'),
    ];

    // hasIdleEvidence, not just non-null: idleMs is negative when the
    // accessibility service has seen nothing, and AmbientSignal.idle clamps
    // that to zero. Printing "you tapped moments ago" off a clamped unknown
    // would be the one invented number on this panel.
    if (ambient != null && ambient.hasIdleEvidence) {
      final idleMin = ambient.idle.inMinutes;
      rows.add(
        _body(
          idleMin < 1
              ? '\u2022 you tapped the screen moments ago'
              : '\u2022 last screen tap $idleMin '
                    '${idleMin == 1 ? 'minute' : 'minutes'} ago',
        ),
      );
    }

    rows.add(_muted('App names and tap times only.'));
    return rows;
  }

  // -- Section 2 fallback: why there is no class ------------------------------
  //
  // FLAGGED, NOT FIXED: MLService returns a bare FocusSnapshot.empty() from
  // three different guard paths (model not loaded / window under the raw
  // minimum / RobustScaler z beyond the OOD bound) and carries no reason field,
  // so those three cannot be told apart from here. This says only what the
  // existing state can prove.

  String _noReadingLine(bool loaded, bool isHeld, MiriSynthesis? synthesis) {
    if (!loaded) {
      return 'Model not loaded yet.';
    }
    if (isHeld && synthesis?.focusClass != null) {
      return 'Holding last read (${synthesis!.heldAgeLabel}).';
    }
    return 'Under ~3 min of use. Not guessing.';
  }

  // -- Section 3: which layer decided -----------------------------------------

  List<Widget> _layer(MiriSynthesis? synthesis, bool isHeld) {
    if (synthesis == null) {
      return <Widget>[_muted('Nothing decided yet - still calibrating.')];
    }

    final out = <Widget>[];

    if (synthesis.isHeuristicOverride) {
      out.add(
        _body(
          'A rule outranked the model: ${synthesis.heuristicOverride.label}.',
          strong: true,
        ),
      );
      final model = synthesis.modelFocusClass;
      final acted = synthesis.focusClass;
      if (model != null && acted != null && model != acted) {
        out.add(
          _muted(
            'The model said ${model.label}; MIRI acted on ${acted.label}.',
          ),
        );
      }
      // QW3: never show the demo engine's debug string to a student.
      if (synthesis.heuristicOverride == HeuristicOverride.demoOverride) {
        out.add(
          _muted(
            'The booth script is driving the face. '
            'Turn Demo mode off to see the live model.',
          ),
        );
      } else if ((synthesis.overrideReason ?? '').isNotEmpty) {
        out.add(_muted(synthesis.overrideReason!));
      }
    } else {
      out.add(_body('The model\u2019s own answer stands.', strong: true));
    }

    if (isHeld) {
      out.add(_muted('Held from ${synthesis.heldAgeLabel}.'));
    }

    return out;
  }

  // -- The rule-based audit: a SEPARATE check, never the Now verdict ----------
  //
  // AlignmentService runs on its own ~3-minute timer and writes AlignmentRecords.
  // It does NOT feed miriSynthesisProvider, so it never produced the face above.
  // Showing it as one labelled line keeps that distinction honest instead of
  // implying a fourth decision layer.

  Widget _auditLine(WidgetRef ref) {
    final records =
        ref.watch(todayRecordsProvider).value ?? const <AlignmentRecord>[];
    if (records.isEmpty) return const SizedBox.shrink();

    // AlignmentRecord's own clock is `recordedAt`. The `timestamp` field on
    // this file's other model is UsageStats' - a different class, a different
    // window - and reading it here is what broke the 20:16 analyze run.
    final sorted = List<AlignmentRecord>.from(records)
      ..sort((a, b) => a.recordedAt.compareTo(b.recordedAt));
    final last = sorted.last;
    final t = last.recordedAt;
    final hh = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final mm = t.minute.toString().padLeft(2, '0');
    final ap = t.hour < 12 ? 'AM' : 'PM';

    return _muted('Rule check: ${last.status.humanLabel}, $hh:$mm $ap.');
  }

  // -- Text helpers -----------------------------------------------------------

  Widget _label(String text) => Text(
    text,
    style: AppTypography.labelSmall.copyWith(
      color: AppColors.textTertiary,
      letterSpacing: 1.3,
    ),
  );

  Widget _body(String text, {bool strong = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text(
      text,
      style: AppTypography.bodySmall.copyWith(
        color: strong ? AppColors.textPrimary : AppColors.textSecondary,
        fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
      ),
    ),
  );

  Widget _muted(String text) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text(
      text,
      style: AppTypography.labelSmall.copyWith(color: AppColors.textTertiary),
    ),
  );
}

// -----------------------------------------------------------------------------
// Sub-widgets
// -----------------------------------------------------------------------------

// -----------------------------------------------------------------------------
// MIRI-SYNC-02 - _NowPill
//
// Reads currentScheduleBlockProvider directly, the same provider the state
// engine uses, so Home can never name a block the Schedule tab does not have.
// No block -> "No active block planned". Booth Demo Mode gets its own badge so
// scripted states are never mistaken for the real plan.
// -----------------------------------------------------------------------------

class _NowPill extends ConsumerWidget {
  const _NowPill({required this.demoOn});
  final bool demoOn;

  static String _fmt(TimeOfDay t) {
    final period = t.hour < 12 ? 'AM' : 'PM';
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} $period';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final block = ref.watch(currentScheduleBlockProvider);
    final color = block?.displayColor ?? AppColors.textTertiary;
    final text = block == null
        ? 'No active block planned'
        : 'Now: ${block.displayLabel} until ${_fmt(block.endTime)}';
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: AppRadius.pillBr,
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                block == null ? Icons.event_busy_rounded : block.displayIcon,
                size: 14,
                color: color,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelMedium.copyWith(color: color),
                ),
              ),
            ],
          ),
        ),
        if (demoOn)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.12),
              borderRadius: AppRadius.pillBr,
            ),
            child: Text(
              'Demo mode',
              style: AppTypography.labelMedium.copyWith(
                color: AppColors.warning,
              ),
            ),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// MIRI-UX-02 - _TodayGlance
//
// One line about today, from the SAME source as Reflect (the on-device AI's
// own log), so Home and Reflect can never tell two different stories.
// -----------------------------------------------------------------------------

class _TodayGlance extends ConsumerWidget {
  const _TodayGlance();

  static String _fmt(double m) {
    if (m < 1) return '0 min';
    if (m < 60) return '${m.round()} min';
    final h = m ~/ 60;
    final r = (m - h * 60).round();
    return r == 0 ? '${h}h' : '${h}h ${r}m';
  }

  static String _clock(TimeOfDay t) {
    final h = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m ${t.period == DayPeriod.am ? 'AM' : 'PM'}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // MIRI-UX-16 - scoped to what is running NOW: the focus timer if one is
    // on, else the current study block, else the whole day. Rebuilds on
    // every AI decision (log change), on block edits and every minute.
    ref.watch(focusAnalyticsProvider);
    ref.watch(minuteTickProvider);
    final session = ref.watch(activeSessionProvider);
    final block = ref.watch(currentScheduleBlockProvider);
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day);
    late final DateTime from;
    late final String title;
    if (session != null && now.isBefore(session.expiry)) {
      from = session.startTime;
      title = 'THIS FOCUS TIMER';
    } else if (block != null) {
      from = midnight.add(
        Duration(hours: block.startTime.hour, minutes: block.startTime.minute),
      );
      title =
          'THIS BLOCK \u00B7 ${_clock(block.startTime)} TO ${_clock(block.endTime)}';
    } else {
      from = midnight;
      title = 'TODAY SO FAR';
    }
    final today = minutesByStateBetween(
      FocusStateLog.instance.events,
      from,
      now,
    );
    final onPlan =
        (today[MiriFocusClass.deepWork] ?? 0) +
        (today[MiriFocusClass.shallowWork] ?? 0);
    final drift =
        (today[MiriFocusClass.atRisk] ?? 0) +
        (today[MiriFocusClass.distracted] ?? 0);
    final total = onPlan + drift;

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (total < 1)
            Text(
              title == 'TODAY SO FAR'
                  ? 'MIRI starts counting once a study block or focus timer is on.'
                  : 'Counting now. The first minute shows up here shortly.',
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            )
          else ...[
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: _fmt(onPlan),
                    style: AppTypography.titleMedium.copyWith(
                      color: AppColors.success,
                    ),
                  ),
                  const TextSpan(text: ' on plan  \u00B7  '),
                  TextSpan(
                    text: _fmt(drift),
                    style: AppTypography.titleMedium.copyWith(
                      color: AppColors.warning,
                    ),
                  ),
                  const TextSpan(text: ' drifting'),
                ],
              ),
              style: AppTypography.bodyMedium,
            ),
            const SizedBox(height: AppSpacing.xs),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 8,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: onPlan / total),
                  duration: const Duration(milliseconds: 700),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, _) => Row(
                    children: [
                      Expanded(
                        flex: (v * 1000).round().clamp(1, 1000),
                        child: Container(
                          color: stateColor(MiriFocusClass.deepWork),
                        ),
                      ),
                      Expanded(
                        flex: ((1 - v) * 1000).round().clamp(1, 1000),
                        child: Container(
                          color: stateColor(
                            MiriFocusClass.atRisk,
                          ).withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

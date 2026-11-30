// lib/core/widgets/ai_inspector_strip.dart
//
// MIRI-DEFENSE-C4 - "where is the AI?" answered on screen, always visible.
//
// One compact card that shows, live, every second:
//   * that the TFLite interpreter is running: inference count, last latency,
//     age of the last reading, countdown to the next one
//   * the model's own softmax over the 4 classes (raw, before any rule)
//   * what MIRI is SHOWING and who decided it (model / ladder / idle rule /
//     content rule), with the ladder's countdown to the next rung
//   * the 4 key behavioural features of the window the model just read
//   * an "ACCELERATED 5x" badge when Accelerated Demo Mode is on
//
// Long-press the card to toggle Accelerated Demo Mode (presenter shortcut).
// Nothing here is computed for display: every number is read from the
// providers the live pipeline already publishes.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/providers.dart' show mlServiceProvider;
import '../../services/miri_state_engine.dart';
import '../../services/miri_time_scale.dart';
import '../../services/ml_service.dart';
import 'four_analytics_card.dart' show stateColor;
import 'glass_card.dart';

class AiInspectorStrip extends ConsumerStatefulWidget {
  const AiInspectorStrip({super.key});

  @override
  ConsumerState<AiInspectorStrip> createState() => _AiInspectorStripState();
}

class _AiInspectorStripState extends ConsumerState<AiInspectorStrip> {
  Timer? _tick;

  static const List<MiriFocusClass> _order = <MiriFocusClass>[
    MiriFocusClass.deepWork,
    MiriFocusClass.shallowWork,
    MiriFocusClass.atRisk,
    MiriFocusClass.distracted,
  ];

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _ago(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    if (s < 2) return 'just now';
    if (s < 60) return '${s}s ago';
    return '${s ~/ 60}m ${s % 60}s ago';
  }

  String _decider(MiriSynthesis? s) {
    if (s == null) return 'waiting for first reading';
    return switch (s.heuristicOverride) {
      HeuristicOverride.none => 'Neural network (TFLite)',
      HeuristicOverride.driftGrace => 'Escalation ladder',
      HeuristicOverride.recoveryRamp => 'Recovery ladder',
      HeuristicOverride.idleInProductiveApp ||
      HeuristicOverride.idleProlongedInProductiveApp => 'Idle rule',
      HeuristicOverride.contentAware ||
      HeuristicOverride.contentAwareDrift => 'Content rule',
      HeuristicOverride.buddyAck => 'Buddy touch',
      HeuristicOverride.demoOverride => 'Booth script (not the model)',
    };
  }

  Future<void> _toggleAccelerated() async {
    final on = !ref.read(acceleratedDemoProvider);
    await ref.read(acceleratedDemoProvider.notifier).set(on);
    ref.read(liveFocusSnapshotProvider.notifier).retime();
    ref.read(driftLadderProvider.notifier).reevaluate();
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(
          on
              ? 'Accelerated Demo Mode ON (5x clock, same model)'
              : 'Accelerated Demo Mode OFF (production timing)',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = ref.watch(liveFocusSnapshotProvider);
    final live = ref.read(liveFocusSnapshotProvider.notifier);
    final ladder = ref.read(driftLadderProvider.notifier);
    final synth = ref.watch(miriSynthesisProvider);
    final ml = ref.watch(mlServiceProvider);
    final accelerated = ref.watch(acceleratedDemoProvider);

    final probs = snap?.classProbabilities ?? const <MiriFocusClass, double>{};
    final modelCls = snap?.focusClass;
    final f = snap?.featureVector ?? const <double>[];
    final shown = synth?.focusClass;
    final latencyMs = ml.lastInferenceMicros / 1000.0;
    final step = ladder.nextStepIn;

    return GestureDetector(
      onLongPress: _toggleAccelerated,
      child: GlassCard(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _PulseDot(active: ml.isLoaded),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'ON-DEVICE AI  \u00B7  ${live.inferenceCount} inferences  '
                    '\u00B7  ${latencyMs.toStringAsFixed(2)} ms',
                    style: AppTypography.labelSmall.copyWith(
                      color: AppColors.accent,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                if (accelerated)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.warning,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text(
                      'ACCELERATED ${MiriTimeScale.factor.toStringAsFixed(0)}x',
                      style: AppTypography.labelSmall.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              modelCls == null
                  ? 'Model: observing (window still filling)'
                  : 'Model says: ${modelCls.label} '
                        '${((probs[modelCls] ?? 0) * 100).round()}%  '
                        '\u00B7  read ${_ago(snap!.timestamp)}',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            for (final c in _order)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    SizedBox(
                      width: 84,
                      child: Text(c.label, style: AppTypography.bodySmall),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: (probs[c] ?? 0).clamp(0.0, 1.0),
                          minHeight: 6,
                          backgroundColor: AppColors.surfaceDim,
                          valueColor: AlwaysStoppedAnimation(stateColor(c)),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 38,
                      child: Text(
                        '${((probs[c] ?? 0) * 100).round()}%',
                        textAlign: TextAlign.right,
                        style: AppTypography.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'MIRI shows: ${shown?.label ?? "Neutral"}  \u00B7  decided by '
              '${_decider(synth)}'
              '${step != null ? "  \u00B7  next rung in ${step.inSeconds}s" : ""}',
              style: AppTypography.bodySmall.copyWith(
                color: shown == null ? AppColors.textSecondary : stateColor(shown),
                fontWeight: FontWeight.w600,
              ),
            ),
            if (f.length >= 5) ...[
              const SizedBox(height: 4),
              Text(
                'Features (5-min-equivalent window): study ${f[1].round()} s '
                '\u00B7 other ${f[2].round()} s \u00B7 apps ${f[3].round()} '
                '\u00B7 switches ${f[4].toStringAsFixed(1)}/min',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot({required this.active});
  final bool active;
  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.35, end: 1).animate(_c),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: widget.active ? AppColors.success : AppColors.error,
        ),
      ),
    );
  }
}

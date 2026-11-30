// lib/core/widgets/live_model_card.dart
//
// MIRI-AI-01 - the on-device neural network, made visible.
//
// WHY THIS EXISTS
//   The classifier has always been running. Nothing on screen proved it: a
//   buddy face changing colour reads as a mood, not as a model. This card
//   renders the raw output of miri_model.tflite - the full four-class softmax
//   distribution, the winning class, the confidence, the measured inference
//   latency, and on demand the seven raw features with their RobustScaler
//   transforms.
//
//   Nothing here is computed for display. Every number comes from the
//   interpreter run that MLService.getCurrentFocusState() just performed.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/providers.dart';
import '../../services/ml_service.dart';
import '../../services/demo_focus_engine.dart'
    show demoModeEnabledProvider; // MIRI-LADDER-01
import 'glass_card.dart';
import 'info_button.dart'; // PILOT-UI-02

class LiveModelCard extends ConsumerStatefulWidget {
  const LiveModelCard({super.key});

  @override
  ConsumerState<LiveModelCard> createState() => _LiveModelCardState();
}

class _LiveModelCardState extends ConsumerState<LiveModelCard> {
  bool _expanded = false;
  Timer? _tick;

  /// Canonical order from assets/scaler_params.json feature_columns.
  static const List<String> _featureNamesV2 = <String>[
    'session_duration',
    'whitelisted_app_duration',
    'non_whitelisted_app_duration',
    'app_count',
    'app_switch_rate',
    'tod_sin',
    'tod_cos',
  ];

  /// Fixed presentation order. Deliberately NOT the model's output-index
  /// order (At-Risk is index 0) - a student reads best-to-worst.
  static const List<MiriFocusClass> _displayOrder = <MiriFocusClass>[
    MiriFocusClass.deepWork,
    MiriFocusClass.shallowWork,
    MiriFocusClass.distracted,
    MiriFocusClass.atRisk,
  ];

  @override
  void initState() {
    super.initState();
    // Only drives the "read Ns ago" label. One rebuild per second is cheap
    // and it is what proves to an observer that the card is live.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  static Color _colorFor(MiriFocusClass c) {
    switch (c) {
      case MiriFocusClass.deepWork:
        return AppColors.accent;
      case MiriFocusClass.shallowWork:
        return AppColors.info;
      case MiriFocusClass.distracted:
        return AppColors.warning;
      case MiriFocusClass.atRisk:
        return AppColors.error;
    }
  }

  /// After the v3 retrain drops session_duration the vector is six long; the
  /// remaining names are unchanged, so shift the list rather than mislabel.
  static List<String> _namesFor(int n) =>
      n == _featureNamesV2.length - 1 ? _featureNamesV2.sublist(1) : _featureNamesV2;

  static String _ageLabel(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    if (s < 2) return 'just now';
    if (s < 60) return '${s}s ago';
    return '${s ~/ 60}m ago';
  }

  @override
  Widget build(BuildContext context) {
    final snap = ref.watch(liveFocusSnapshotProvider);
    final ml = ref.watch(mlServiceProvider);
    final info = ml.info;

    final probs = snap?.classProbabilities ?? const <MiriFocusClass, double>{};
    final winner = snap?.focusClass;
    final hasReading = winner != null && probs.isNotEmpty;

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(info.loaded, hasReading),
          // MIRI-LADDER-01 - in Booth Demo Mode the face follows the booth
          // script, so say plainly that this card is the real model.
          if (ref.watch(demoModeEnabledProvider)) ...[
            const SizedBox(height: AppSpacing.xs),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.xs),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Booth Demo Mode is on: the Buddy face follows the booth '
                'script, not this reading. Turn Booth Demo off to let the '
                'neural network drive the face.',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.warning,
                ),
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          if (!hasReading) _observing() else ..._reading(snap!, winner, probs),
          const SizedBox(height: AppSpacing.sm),
          _footer(ml, info, hasReading),
          if (_expanded) ...[
            const SizedBox(height: AppSpacing.sm),
            _trail(ml, info, snap, probs),
          ],
        ],
      ),
    );
  }

  // -- Header -----------------------------------------------------------------

  Widget _header(bool loaded, bool hasReading) {
    final live = loaded && hasReading;
    final pillColor = !loaded
        ? AppColors.error
        : (hasReading ? AppColors.accent : AppColors.textTertiary);
    final pillText = !loaded
        ? 'NOT LOADED'
        : (hasReading ? 'LIVE' : 'WARMING UP');

    return Row(
      children: [
        Icon(
          Icons.memory_rounded,
          size: 16,
          color: live ? AppColors.accent : AppColors.textTertiary,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'ON-DEVICE NEURAL NETWORK',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
              letterSpacing: 1.4,
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: pillColor.withValues(alpha: 0.14),
            borderRadius: AppRadius.pillBr,
          ),
          child: Text(
            pillText,
            style: AppTypography.labelSmall.copyWith(
              color: pillColor,
              letterSpacing: 1.0,
            ),
          ),
        ),
      ],
    );
  }

  // -- No usable window -------------------------------------------------------

  Widget _observing() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Observing', style: AppTypography.displaySmall),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          'Needs ~3 min of use. Not guessing.',
          style: AppTypography.bodySmall.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  // -- Live verdict + the four bars -------------------------------------------

  List<Widget> _reading(
    FocusSnapshot snap,
    MiriFocusClass winner,
    Map<MiriFocusClass, double> probs,
  ) {
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Text(
              winner.label,
              style: AppTypography.displaySmall.copyWith(
                color: _colorFor(winner),
              ),
            ),
          ),
          Text(
            '${(snap.confidence * 100).toStringAsFixed(1)}%',
            style: AppTypography.titleMedium.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
      for (final c in _displayOrder)
        _bar(c, probs[c] ?? 0.0, c == winner),
    ];
  }

  Widget _bar(MiriFocusClass c, double p, bool isWinner) {
    final color = _colorFor(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              c.label,
              style: AppTypography.bodySmall.copyWith(
                color: isWinner
                    ? AppColors.textPrimary
                    : AppColors.textSecondary,
                fontWeight: isWinner ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, cons) => ClipRRect(
                borderRadius: AppRadius.pillBr,
                child: Container(
                  height: 10,
                  width: cons.maxWidth,
                  color: AppColors.surfaceDim,
                  alignment: Alignment.centerLeft,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: p.clamp(0.0, 1.0)),
                    duration: const Duration(milliseconds: 320),
                    curve: Curves.easeOutCubic,
                    builder: (context, v, _) => Container(
                      height: 10,
                      width: cons.maxWidth * v,
                      color: isWinner
                          ? color
                          : color.withValues(alpha: 0.32),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(
            width: 46,
            child: Text(
              '${(p * 100).toStringAsFixed(1)}%',
              textAlign: TextAlign.right,
              style: AppTypography.labelSmall.copyWith(
                color: isWinner
                    ? AppColors.textPrimary
                    : AppColors.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // -- Liveness proof ---------------------------------------------------------

  Widget _footer(MLService ml, MlModelInfo info, bool hasReading) {
    final ms = ml.lastInferenceMicros / 1000.0;
    final snap = ref.read(liveFocusSnapshotProvider);
    final parts = <String>[
      if (hasReading && snap != null) _ageLabel(snap.timestamp),
      if (ml.lastInferenceMicros > 0) '${ms.toStringAsFixed(1)} ms',
      'on this device',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.bolt_rounded,
              size: 13,
              color: AppColors.textTertiary,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                parts.join('  \u00B7  '),
                style: AppTypography.labelSmall.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xxs),
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Text(
                  _expanded ? 'Hide how MIRI decided' : 'How MIRI decided this',
                  style: AppTypography.labelMedium.copyWith(
                    color: AppColors.accent,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: AppColors.accent,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // -- The decision trail -----------------------------------------------------

  Widget _trail(
    MLService ml,
    MlModelInfo info,
    FocusSnapshot? snap,
    Map<MiriFocusClass, double> probs,
  ) {
    final raw = snap?.featureVector ?? const <double>[];
    final center = ml.scalerCenter;
    final scale = ml.scalerScale;
    final names = _namesFor(raw.length);

    double scaledAt(int i) {
      if (i >= raw.length || i >= center.length || i >= scale.length) return 0;
      final s = scale[i] == 0 ? 1.0 : scale[i];
      return (raw[i] - center[i]) / s;
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: AppRadius.mdBr,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'MODEL',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${info.version}   input ${info.inputShape}  \u2192  '
            'output ${info.outputShape}',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          if (info.cvAccuracy != null)
            Text(
              'Cross-validated accuracy '
              '${(info.cvAccuracy! * 100).toStringAsFixed(2)}%',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'FEATURES  \u00B7  raw  \u2192  RobustScaler',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 4),
          if (raw.isEmpty)
            Text(
              'No feature vector yet.',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textTertiary,
              ),
            )
          else
            for (var i = 0; i < raw.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        i < names.length ? names[i] : 'feature_$i',
                        style: AppTypography.labelSmall.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 72,
                      child: Text(
                        raw[i].toStringAsFixed(2),
                        textAlign: TextAlign.right,
                        style: AppTypography.labelSmall.copyWith(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 62,
                      child: Text(
                        scaledAt(i).toStringAsFixed(2),
                        textAlign: TextAlign.right,
                        style: AppTypography.labelSmall.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Text(
                'Scaled on this phone.',
                style: AppTypography.labelSmall.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
              const InfoButton(
                title: 'Scaling',
                size: 14,
                body:
                    'The scaler subtracts the training median and divides by '
                    'the interquartile range, so no feature dominates by unit '
                    'alone. Nothing on this screen left the handset.',
              ),
            ],
          ),
        ],
      ),
    );
  }
}
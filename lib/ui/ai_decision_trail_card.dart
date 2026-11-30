// lib/ui/ai_decision_trail_card.dart
//
// "Where is the AI?" - answered on screen.
//
// Every number here is already computed on every inference and was previously
// only visible in logcat. This card makes the pipeline legible to a panel:
//
//   raw 7-feature vector  ->  ANN softmax  ->  heuristic override  ->  verdict
//
// It reads existing providers only; no new state, no new model calls.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../core/widgets/a11y_status_line.dart'; // PILOT-FIX-03
import '../providers/providers.dart';
import '../providers/focus_synthesis_providers.dart';
import '../services/miri_state_engine.dart';
import '../services/ml_service.dart';

class AiDecisionTrailCard extends ConsumerWidget {
  const AiDecisionTrailCard({super.key});

  static const List<String> _featureNames = <String>[
    'session_duration',
    'whitelisted_app_duration',
    'non_whitelisted_app_duration',
    'app_count',
    'app_switch_rate',
    'tod_sin',
    'tod_cos',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final snapshot = ref.watch(liveFocusSnapshotProvider);
    final ambient = ref.watch(ambientSignalProvider);
    final ml = ref.watch(mlServiceProvider);
    final info = ml.info;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                info.loaded ? Icons.memory : Icons.memory_outlined,
                size: 18,
                color: info.loaded ? AppColors.accent : AppColors.textTertiary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  info.loaded ? 'ON-DEVICE AI - LIVE' : 'MODEL NOT LOADED',
                  style: AppTypography.labelLarge.copyWith(
                    color: AppColors.accent,
                    letterSpacing: 2,
                  ),
                ),
              ),
              Text(
                '${(ml.lastInferenceMicros / 1000).toStringAsFixed(2)} ms',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${info.version}  -  input ${info.inputShape}  ->  output '
            '${info.outputShape}'
            '${info.cvAccuracy == null ? '' : '  -  CV ${(info.cvAccuracy! * 100).toStringAsFixed(1)}%'}',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 1: what the sensors saw ---------------------------------
          _sectionLabel('1. INPUT  (7 features, this window)'),
          const SizedBox(height: AppSpacing.sm),
          if (snapshot == null || snapshot.featureVector.length < 7)
            _muted('Warming up - not enough foreground signal yet.')
          else
            ...List<Widget>.generate(7, (i) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _featureNames[i],
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Text(
                      snapshot.featureVector[i].toStringAsFixed(2),
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              );
            }),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 2: what the network said --------------------------------
          _sectionLabel('2. ANN SOFTMAX  (4 classes)'),
          const SizedBox(height: AppSpacing.sm),
          if (snapshot == null || snapshot.classProbabilities.isEmpty)
            _muted('No inference yet.')
          else
            ...MiriFocusClass.values.map((c) {
              final p = snapshot.classProbabilities[c] ?? 0.0;
              final isArgmax = c == synthesis?.modelFocusClass;
              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Text(
                        c.label,
                        style: AppTypography.bodySmall.copyWith(
                          color: isArgmax
                              ? AppColors.accent
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: p.clamp(0.0, 1.0),
                          minHeight: 6,
                          backgroundColor: AppColors.divider,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            isArgmax ? AppColors.accent : AppColors.textTertiary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(
                      width: 44,
                      child: Text(
                        p.toStringAsFixed(3),
                        textAlign: TextAlign.right,
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 3: the heuristic layer ----------------------------------
          _sectionLabel('3. CONTEXT CHECK  (what the model cannot see)'),
          const SizedBox(height: AppSpacing.sm),
          if (ambient == null)
            // PILOT-FIX-03: says whether the service is off or on-but-not-running.
            const A11yStatusLine(
              whenRunning: 'No interaction data yet. Use any app for a moment.',
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _kv('foreground app', ambient.foregroundPackage),
                _kv(
                  'counts as productive',
                  ambient.isWhitelistedApp ? 'yes' : 'no',
                ),
                _kv('idle for', '${ambient.idle.inMinutes} min '
                    '${ambient.idle.inSeconds % 60}s'),
              ],
            ),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 4: the verdict, and who made it -------------------------
          _sectionLabel('4. VERDICT'),
          const SizedBox(height: AppSpacing.sm),
          if (synthesis == null)
            _muted('Calibrating...')
          else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    synthesis.focusClass?.label ?? 'Observing',
                    style: AppTypography.titleLarge.copyWith(
                      color: AppColors.accent,
                    ),
                  ),
                ),
                Text(
                  synthesis.isHeuristicOverride
                      ? synthesis.heuristicOverride.label
                      : 'Model',
                  style: AppTypography.bodySmall.copyWith(
                    color: synthesis.isHeuristicOverride
                        ? AppColors.warning
                        : AppColors.textTertiary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              synthesis.headline,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            if (synthesis.isHeuristicOverride) ...[
              const SizedBox(height: AppSpacing.sm),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.surfaceDim,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.warning),
                ),
                child: Text(
                  synthesis.overrideReason ?? '',
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Text(
    text,
    style: AppTypography.labelLarge.copyWith(
      color: AppColors.textTertiary,
      letterSpacing: 1.5,
    ),
  );

  Widget _muted(String text) => Text(
    text,
    style: AppTypography.bodySmall.copyWith(color: AppColors.textTertiary),
  );

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            k,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ),
        Flexible(
          child: Text(
            v,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
        ),
      ],
    ),
  );
}
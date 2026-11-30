// lib/ui/archetype_sweep_screen.dart
//
// MIRI - Decision Boundary Sweep (diagnostic / panel artefact)
// -----------------------------------------------------------------------------
// Answers one question: which regions of the feature space does each of the
// four classes actually own?
//
// This exists because At-Risk was never observed as the argmax in any live or
// sample inference - it only ever appeared as a 0.145 secondary at the scaler
// centre. Rather than guessing an archetype vector, this screen enumerates the
// space and reports the ground truth.
//
// Method: hold session_duration at 300 s (a fully-saturated 5-minute window)
// and tod_sin/tod_cos at the training medians, then sweep the three features
// the user can actually control through behaviour:
//
//   [1]/[2] whitelist split  - what fraction of the window was study time
//   [3]     app_count        - how many distinct apps
//   [4]     app_switch_rate  - switches per minute
//
// Every cell calls MLService.classifyRaw(), the same guard-free entry point
// used by the boot self-test and the "Run on sample" demo. No mocking: these
// are real on-device TFLite inferences.
//
// NOTE: classifyRaw is intentionally guard-free, so some cells here are
// out-of-distribution and would be rejected by the live path's OOD gate. Cells
// that survive that gate are marked reachable; those are the only ones with a
// physically realisable demo recipe.
// -----------------------------------------------------------------------------

import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../services/ml_service.dart';

class ArchetypeSweepScreen extends StatefulWidget {
  const ArchetypeSweepScreen({super.key, required this.ml});

  final MLService ml;

  @override
  State<ArchetypeSweepScreen> createState() => _ArchetypeSweepScreenState();
}

class _SweepCell {
  const _SweepCell({
    required this.appCount,
    required this.switchRate,
    required this.whitelistFraction,
    required this.winner,
    required this.winnerProb,
    required this.atRiskProb,
    required this.inDistribution,
    required this.raw,
  });

  final double appCount;
  final double switchRate;
  final double whitelistFraction;
  final MiriFocusClass? winner;
  final double winnerProb;
  final double atRiskProb;
  final bool inDistribution;
  final List<double> raw;
}

class _ArchetypeSweepScreenState extends State<ArchetypeSweepScreen> {
  // Window held at a fully-saturated 5 minutes - the best case a live demo can
  // physically produce, and comfortably inside the OOD band on feature 0.
  static const double _kTotalSeconds = 300.0;

  // Sweep axes.
  static const List<double> _appCounts = [1, 2, 4, 6, 8, 10, 12, 14];
  static const List<double> _switchRates = [
    0,
    0.5,
    1.0,
    1.6,
    2.5,
    4.0,
    6.0,
    8.0,
  ];
  static const List<double> _whitelistFractions = [0.0, 0.25, 0.5, 0.75, 1.0];

  // Mirrors MLService._kOodBoundIqr - a cell beyond this is unreachable live.
  static const double _kOodBoundIqr = 4.0;

  int _fractionIndex = 2; // default 0.5 - the mixed / fragmenting case
  List<_SweepCell> _cells = const [];
  _SweepCell? _selected;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _runSweep());
  }

  Future<void> _runSweep() async {
    if (_running) return;
    setState(() => _running = true);

    final scaler = widget.ml.scalerCenter;
    final scale = widget.ml.scalerScale;
    final todSin = scaler.length > 5 ? scaler[5] : 0.04;
    final todCos = scaler.length > 6 ? scaler[6] : 0.72;

    final fraction = _whitelistFractions[_fractionIndex];
    final results = <_SweepCell>[];

    for (final count in _appCounts) {
      for (final rate in _switchRates) {
        final whitelisted = _kTotalSeconds * fraction;
        final raw = <double>[
          _kTotalSeconds,
          whitelisted,
          _kTotalSeconds - whitelisted,
          count,
          rate,
          todSin,
          todCos,
        ];

        final snap = widget.ml.classifyRaw(raw);

        // Replicate the live path's OOD test on the magnitude features so the
        // grid distinguishes "the model says X" from "you can actually reach X".
        var inDist = true;
        for (var i = 0; i <= 4 && i < raw.length; i++) {
          if (i >= scale.length || scale[i] == 0) continue;
          final scaled = (raw[i] - scaler[i]) / scale[i];
          if (scaled.abs() > _kOodBoundIqr) {
            inDist = false;
            break;
          }
        }

        results.add(
          _SweepCell(
            appCount: count,
            switchRate: rate,
            whitelistFraction: fraction,
            winner: snap.focusClass,
            winnerProb: snap.focusClass == null
                ? 0
                : (snap.classProbabilities[snap.focusClass!] ?? 0),
            atRiskProb: snap.classProbabilities[MiriFocusClass.atRisk] ?? 0,
            inDistribution: inDist,
            raw: raw,
          ),
        );
      }
      // Yield between rows so the UI can paint progress on slower devices.
      await Future<void>.delayed(Duration.zero);
    }

    if (!mounted) return;
    setState(() {
      _cells = results;
      _selected = null;
      _running = false;
    });

    final atRiskCells = results
        .where((c) => c.winner == MiriFocusClass.atRisk)
        .toList();
    debugPrint(
      '[Sweep] fraction=$fraction  At-Risk wins in '
      '${atRiskCells.length}/${results.length} cells',
    );
    for (final c in atRiskCells) {
      debugPrint(
        '[Sweep]   At-Risk @ count=${c.appCount} rate=${c.switchRate} '
        'p=${c.winnerProb.toStringAsFixed(3)} '
        'reachable=${c.inDistribution} raw=${c.raw}',
      );
    }
  }

  Color _classColor(MiriFocusClass? c) {
    switch (c) {
      case MiriFocusClass.deepWork:
        return AppColors.success;
      case MiriFocusClass.shallowWork:
        return AppColors.info;
      case MiriFocusClass.distracted:
        return AppColors.error;
      case MiriFocusClass.atRisk:
        return AppColors.warning;
      case null:
        return AppColors.textTertiary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final atRiskWins = _cells.where((c) => c.winner == MiriFocusClass.atRisk);
    final reachableAtRisk = atRiskWins.where((c) => c.inDistribution).toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Decision Boundary Sweep'),
        backgroundColor: AppColors.surface,
        actions: [
          IconButton(
            onPressed: _running ? null : _runSweep,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          Text(
            'session_duration held at 300 s. Each cell is a real on-device '
            'inference via classifyRaw().',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // -- whitelist fraction selector ------------------------------------
          Text(
            'Study-time fraction: '
            '${(_whitelistFractions[_fractionIndex] * 100).round()}%',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textSecondary,
              letterSpacing: 1.1,
            ),
          ),
          Slider(
            value: _fractionIndex.toDouble(),
            min: 0,
            max: (_whitelistFractions.length - 1).toDouble(),
            divisions: _whitelistFractions.length - 1,
            label: '${(_whitelistFractions[_fractionIndex] * 100).round()}%',
            onChanged: _running
                ? null
                : (v) => setState(() => _fractionIndex = v.round()),
            onChangeEnd: (_) => _runSweep(),
          ),
          const SizedBox(height: AppSpacing.sm),

          // -- verdict banner -------------------------------------------------
          _verdictBanner(atRiskWins.length, reachableAtRisk),
          const SizedBox(height: AppSpacing.md),

          if (_running)
            const Padding(
              padding: EdgeInsets.all(AppSpacing.xl),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            _grid(),

          const SizedBox(height: AppSpacing.md),
          _legend(),

          if (_selected != null) ...[
            const SizedBox(height: AppSpacing.md),
            _detail(_selected!),
          ],
        ],
      ),
    );
  }

  Widget _verdictBanner(int total, List<_SweepCell> reachable) {
    final found = reachable.isNotEmpty;
    final color = found ? AppColors.warning : AppColors.error;
    final best = found
        ? reachable.reduce((a, b) => a.winnerProb > b.winnerProb ? a : b)
        : null;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            found
                ? 'At-Risk IS reachable'
                : total > 0
                ? 'At-Risk wins, but only outside the OOD band'
                : 'At-Risk never wins at this fraction',
            style: AppTypography.titleMedium.copyWith(color: color),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            best != null
                ? 'Best cell: ${best.appCount.round()} apps, '
                      '${best.switchRate} switches/min '
                      '(p=${best.winnerProb.toStringAsFixed(2)}). '
                      'Live recipe: rotate ${best.appCount.round()} apps for '
                      '5 min, about one switch every '
                      '${best.switchRate == 0 ? "-" : (60 / best.switchRate).round()} s.'
                : 'Try other study-time fractions with the slider before '
                      'concluding the class is unreachable.',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _grid() {
    if (_cells.isEmpty) return const SizedBox.shrink();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // header row: switch rates
          Row(
            children: [
              const SizedBox(width: 46),
              ..._switchRates.map(
                (r) => SizedBox(
                  width: 42,
                  child: Text(
                    r.toStringAsFixed(r == r.roundToDouble() ? 0 : 1),
                    textAlign: TextAlign.center,
                    style: AppTypography.labelSmall.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxs),
          ..._appCounts.map((count) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                children: [
                  SizedBox(
                    width: 46,
                    child: Text(
                      '${count.round()} app',
                      style: AppTypography.labelSmall.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ),
                  ..._switchRates.map((rate) {
                    final cell = _cells.firstWhere(
                      (c) => c.appCount == count && c.switchRate == rate,
                    );
                    final color = _classColor(cell.winner);
                    final selected =
                        _selected?.appCount == count &&
                        _selected?.switchRate == rate;
                    return GestureDetector(
                      onTap: () => setState(() => _selected = cell),
                      child: Container(
                        width: 39,
                        height: 34,
                        margin: const EdgeInsets.only(right: 3),
                        decoration: BoxDecoration(
                          color: color.withValues(
                            alpha: cell.inDistribution ? 0.75 : 0.18,
                          ),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border: Border.all(
                            color: selected
                                ? AppColors.textPrimary
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            cell.winner == null
                                ? '-'
                                : cell.winnerProb
                                      .toStringAsFixed(2)
                                      .substring(1),
                            style: AppTypography.labelSmall.copyWith(
                              color: cell.inDistribution
                                  ? AppColors.textInverse
                                  : AppColors.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            );
          }),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            'columns = switches / minute',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _legend() {
    Widget chip(String label, Color c, {bool faded = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: c.withValues(alpha: faded ? 0.18 : 0.75),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: AppSpacing.xxs),
        Text(
          label,
          style: AppTypography.bodySmall.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );

    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      children: [
        chip('Deep Work', AppColors.success),
        chip('Shallow Work', AppColors.info),
        chip('Distracted', AppColors.error),
        chip('At-Risk', AppColors.warning),
        chip('faded = outside OOD band', AppColors.textSecondary, faded: true),
      ],
    );
  }

  Widget _detail(_SweepCell cell) {
    final probs = <MiriFocusClass, double>{
      for (final c in MiriFocusClass.values) c: 0.0,
    };
    // Re-run so the detail panel shows the full distribution for this cell.
    final snap = widget.ml.classifyRaw(cell.raw);
    probs.addAll(snap.classProbabilities);

    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${cell.appCount.round()} apps  \u00B7  '
            '${cell.switchRate} switches/min  \u00B7  '
            '${(cell.whitelistFraction * 100).round()}% study',
            style: AppTypography.titleMedium.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            cell.inDistribution
                ? 'Inside the OOD band - reachable by real behaviour.'
                : 'Outside the OOD band - the live path would return Observing.',
            style: AppTypography.bodySmall.copyWith(
              color: cell.inDistribution
                  ? AppColors.success
                  : AppColors.textTertiary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          ...MiriFocusClass.values.map((c) {
            final p = probs[c] ?? 0;
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 96,
                    child: Text(
                      c.label,
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: p.clamp(0.0, 1.0),
                        minHeight: 8,
                        backgroundColor: AppColors.surfaceDim,
                        valueColor: AlwaysStoppedAnimation(_classColor(c)),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${(p * 100).toStringAsFixed(1)}%',
                      textAlign: TextAlign.right,
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            'raw = [${cell.raw.map((v) => v.toStringAsFixed(2)).join(", ")}]',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

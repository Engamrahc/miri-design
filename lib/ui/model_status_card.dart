// lib/ui/model_status_card.dart
//
// Self-contained verification card for the on-device TFLite model.
// Hardened against horizontal overflow on constrained viewports.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../providers/focus_synthesis_providers.dart';
import '../providers/providers.dart';
import '../services/ml_service.dart';

class ModelStatusCard extends ConsumerStatefulWidget {
  const ModelStatusCard({super.key});

  @override
  ConsumerState<ModelStatusCard> createState() => _ModelStatusCardState();
}

class _ModelStatusCardState extends ConsumerState<ModelStatusCard> {
  bool _initialising = true;
  bool _running = false;
  MlModelInfo _info = MlModelInfo.unloaded;
  FocusSnapshot? _snapshot;
  int _latencyMicros = 0;
  String _source = 'sample';
  String? _hint;

  /// Best-known raw feature vector for each class, discovered at load time by
  /// [_findArchetypes]. Nothing is hard-coded: each entry is the candidate that
  /// the model itself scores highest for that class, so the demo buttons can
  /// never claim a state the model does not actually produce.
  // MIRI-PERF-01: process-scoped, not widget-scoped. The sweep below is
  // 246 synchronous inferences and the model does not change at runtime, so
  // re-running it on every mount bought nothing and cost a 2.3 s frame.
  static final Map<MiriFocusClass, List<double>> _archetypes = {};
  static final Map<MiriFocusClass, bool> _archetypeWins = {};

  static const List<MiriFocusClass> _displayOrder = [
    MiriFocusClass.deepWork,
    MiriFocusClass.shallowWork,
    MiriFocusClass.distracted,
    MiriFocusClass.atRisk,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    final ml = ref.read(mlServiceProvider);
    await ml.initialise();
    if (!mounted) return;
    setState(() {
      _info = ml.info;
      _initialising = false;
    });
    if (_info.loaded) {
      _findArchetypes();
      // MIRI-UI-08: was _runArchetype(deepWork) — a synthetic vector that
      // always scores ~0.996 Deep Work. On screen that read as a live
      // prediction contradicting the Buddy face. The card now opens on the
      // student's actual window; the archetype buttons stay for the demo.
      await _runLive();
    }
  }

  // ---------------------------------------------------------------------------
  // Archetype discovery
  // ---------------------------------------------------------------------------

  /// Enumerates a small grid of physically-plausible windows and records, for
  /// each class, the vector the model scores highest for it.
  ///
  /// session_duration is pinned to 300 s (a fully saturated 5-minute window,
  /// which is the most a live demo can produce) and time-of-day to the training
  /// median, so the only things varying are the three quantities a user can
  /// actually change through behaviour: how much of the window was study time,
  /// how many apps, and how fast they switched.
  ///
  /// [_archetypeWins] records whether the class actually came out as argmax for
  /// its own best vector. A false here is a real finding, not a bug: it means
  /// that class owns no region of the reachable feature space.
  void _findArchetypes() {
    // 5 fractions x 7 app counts x 7 switch rates + 1 = 246 classifyRaw calls,
    // all on the UI isolate, each logging four lines in debug. Once is enough.
    if (_archetypes.length == MiriFocusClass.values.length) return;

    final ml = ref.read(mlServiceProvider);
    final center = ml.scalerCenter;
    final todSin = center.length > 5 ? center[5] : 0.04;
    final todCos = center.length > 6 ? center[6] : 0.72;
    const total = 300.0;

    final best = <MiriFocusClass, double>{};

    void consider(List<double> v) {
      final snap = ml.classifyRaw(v);
      for (final c in MiriFocusClass.values) {
        final p = snap.classProbabilities[c] ?? 0.0;
        if (p > (best[c] ?? -1)) {
          best[c] = p;
          _archetypes[c] = v;
          _archetypeWins[c] = snap.focusClass == c;
        }
      }
    }

    // The training median itself - a known Shallow Work anchor.
    if (center.length >= 7) consider(List<double>.of(center));

    for (final fraction in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
      for (final count in const [1.0, 2.0, 4.0, 6.0, 8.0, 10.0, 12.0]) {
        for (final rate in const [0.0, 0.5, 1.6, 2.5, 4.0, 6.0, 8.0]) {
          final wl = total * fraction;
          consider([total, wl, total - wl, count, rate, todSin, todCos]);
        }
      }
    }

    for (final c in MiriFocusClass.values) {
      debugPrint(
        '[ModelStatusCard] archetype ${c.label}: '
        'p=${(best[c] ?? 0).toStringAsFixed(3)} '
        'wins=${_archetypeWins[c]} raw=${_archetypes[c]}',
      );
    }
  }

  Future<void> _runArchetype(MiriFocusClass target) async {
    final ml = ref.read(mlServiceProvider);
    final vector = _archetypes[target] ?? ml.sampleFeatureVector;
    setState(() => _running = true);
    final snap = ml.classifyRaw(vector);
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _latencyMicros = ml.lastInferenceMicros;
      _source = 'a SYNTHETIC ${target.label} vector (not your live state)';
      _hint = (_archetypeWins[target] == false)
          ? '${target.label} is not the winning class anywhere in the '
                'reachable feature space \u2014 this is its strongest vector.'
          : null;
      _running = false;
    });
  }

  Future<void> _runLive() async {
    final ml = ref.read(mlServiceProvider);
    setState(() => _running = true);
    final snap = await ml.getCurrentFocusState();
    if (!mounted) return;
    setState(() {
      _running = false;
      if (snap.focusClass == null) {
        _hint =
            'No live signal yet \u2014 start a focus session and let it run '
            '~30s, then tap again.';
      } else {
        _snapshot = snap;
        _latencyMicros = ml.lastInferenceMicros;
        _source = _kLiveSource;
        _hint = null;
      }
    });
  }

  Color _classColor(MiriFocusClass c) {
    switch (c) {
      case MiriFocusClass.deepWork:
        return AppColors.accent;
      case MiriFocusClass.shallowWork:
        return AppColors.info;
      case MiriFocusClass.distracted:
        return AppColors.error;
      case MiriFocusClass.atRisk:
        return AppColors.warning;
    }
  }

  /// The one place the live source string is written, so the listener below
  /// and _runLive() can never drift apart.
  static const String _kLiveSource = 'live usage';

  @override
  Widget build(BuildContext context) {
    // MIRI-UI-08: the same snapshot stream the Buddy face consumes. Without
    // this the card was a one-shot reading taken at mount and never refreshed.
    ref.listen<FocusSnapshot?>(liveFocusSnapshotProvider, (previous, next) {
      if (!mounted || next == null || next.focusClass == null) return;
      if (_source != _kLiveSource) return; // an archetype is pinned — leave it
      setState(() {
        _snapshot = next;
        _latencyMicros = ref.read(mlServiceProvider).lastInferenceMicros;
        _hint = null;
      });
    });

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(),
          const SizedBox(height: AppSpacing.md),
          _metadataRow(),
          const SizedBox(height: AppSpacing.lg),
          const Divider(color: AppColors.divider, height: 1),
          const SizedBox(height: AppSpacing.lg),
          _prediction(),
          const SizedBox(height: AppSpacing.lg),
          _actions(),
        ],
      ),
    );
  }

  Widget _header() {
    final loaded = _info.loaded;
    return Row(
      children: [
        Icon(
          loaded ? Icons.verified_rounded : Icons.error_outline_rounded,
          size: 18,
          color: loaded ? AppColors.accent : AppColors.error,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            'ON-DEVICE MODEL \u00B7 TFLITE', // QW12: it truncated
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textSecondary,
              letterSpacing: 1.1,
            ),
          ),
        ),
        if (_initialising) ...[
          const SizedBox(width: AppSpacing.xs),
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ],
      ],
    );
  }

  Widget _metadataRow() {
    final acc = _info.cvAccuracy;
    final inShape = _info.inputShape.isEmpty
        ? '\u2014'
        : _info.inputShape.join('\u00D7');
    final outShape = _info.outputShape.isEmpty
        ? '\u2014'
        : _info.outputShape.join('\u00D7');
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        _chip(
          _info.loaded ? 'Loaded \u2713' : 'Not loaded',
          _info.loaded ? AppColors.accent : AppColors.error,
        ),
        _chip('runs locally \u00B7 no cloud', AppColors.textSecondary),
        if (acc != null)
          _chip(
            'CV accuracy ${(acc * 100).toStringAsFixed(1)}%',
            AppColors.info,
          ),
        _chip('signature $inShape \u2192 $outShape', AppColors.textSecondary),
        _chip(_info.version, AppColors.textSecondary),
      ],
    );
  }

  Widget _prediction() {
    final snap = _snapshot;
    if (snap == null || snap.focusClass == null) {
      return Text(
        _hint ?? 'Run an inference to see the live reading.',
        style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
      );
    }
    final cls = snap.focusClass!;
    final color = _classColor(cls);
    final pct = (snap.confidence * 100).toStringAsFixed(0);
    final ms = (_latencyMicros / 1000).toStringAsFixed(
      _latencyMicros < 10000 ? 2 : 0,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'RIGHT NOW \u00B7 on $_source',
          style: AppTypography.labelSmall.copyWith(
            color: AppColors.textSecondary,
            letterSpacing: 1.1,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        // B23 FIX - Flexible text label avoids overflow on small viewports
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Container(
              width: 10,
              height: 10,
              margin: const EdgeInsets.only(right: AppSpacing.sm, bottom: 4),
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            Flexible(
              child: Text(
                cls.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.titleLarge.copyWith(
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '\u00B7 $pct%',
              style: AppTypography.titleMedium.copyWith(color: color),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        ..._displayOrder.map(
          (c) => _probBar(c, snap.classProbabilities[c] ?? 0),
        ),
        const SizedBox(height: AppSpacing.sm),
        // B23 FIX - FittedBox scales down signature/latency text if width shrinks
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            'inference: $ms ms \u00B7 on-device',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _probBar(MiriFocusClass c, double p) {
    final color = _classColor(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              c.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: LinearProgressIndicator(
                value: p.clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: AppColors.background,
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(
            width: 36,
            child: Text(
              '${(p * 100).toStringAsFixed(0)}%',
              textAlign: TextAlign.right,
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _actions() {
    Widget stateButton(MiriFocusClass c) {
      final unreachable = _archetypeWins[c] == false;
      final color = _classColor(c);
      return OutlinedButton(
        onPressed: (_running || !_info.loaded) ? null : () => _runArchetype(c),
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          side: BorderSide(
            color: color.withValues(alpha: unreachable ? 0.25 : 0.6),
          ),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        ),
        child: Text(
          unreachable ? '${c.label} *' : c.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: AppTypography.bodySmall.copyWith(color: color),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'VERIFY A STATE',
          style: AppTypography.labelSmall.copyWith(
            color: AppColors.textSecondary,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 2,
          mainAxisSpacing: AppSpacing.xs,
          crossAxisSpacing: AppSpacing.xs,
          childAspectRatio: 3.2,
          children: _displayOrder.map(stateButton).toList(),
        ),
        if (_archetypeWins.values.any((w) => w == false)) ...[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            '* model never selects this class in the reachable feature space',
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: (_running || !_info.loaded) ? null : _runLive,
          icon: const Icon(Icons.sensors_rounded, size: 18),
          label: const Text('Run on live usage'),
        ),
      ],
    );
  }

  Widget _chip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(text, style: AppTypography.labelSmall.copyWith(color: color)),
    );
  }
}

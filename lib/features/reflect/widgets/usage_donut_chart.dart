import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../../../services/usage_service.dart';

/// Digital-Wellbeing-style usage donut.
///
/// Renders the top N foreground apps for a period, remainder bucketed into
/// "Other". Colour encodes the whitelist split that Features [1] and [2] of the
/// classifier consume: green = whitelisted (productive), warm = non-whitelisted.
class UsageDonutChart extends StatelessWidget {
  const UsageDonutChart({
    super.key,
    required this.usage,
    required this.whitelist,
    this.topN = 5,
    this.periodLabel = 'TODAY',
    this.size = 240,
  });

  /// packageName -> foreground time.
  final Map<String, Duration> usage;

  /// Packages counted as productive.
  final Set<String> whitelist;

  final int topN;
  final String periodLabel;
  final double size;

  static const Map<String, String> _knownApps = {
    'com.zhiliaoapp.musically': 'TikTok',
    'com.ss.android.ugc.trill': 'TikTok',
    'com.facebook.katana': 'Facebook',
    'com.facebook.orca': 'Messenger',
    'com.instagram.android': 'Instagram',
    'com.google.android.youtube': 'YouTube',
    'com.android.chrome': 'Chrome',
    'com.google.android.gm': 'Gmail',
    'com.google.android.keep': 'Keep',
    'cn.wps.moffice_eng': 'WPS Office',
    'org.jw.jwlibrary.mobile': 'JW Library',
    'ph.edu.uc.miri': 'MIRI',
  };

  static const List<Color> _distractionPalette = [
    Color(0xFFDC2626), // red-600
    Color(0xFFEA580C), // orange-600
    Color(0xFFD97706), // amber-600
    Color(0xFF9333EA), // purple-600
    Color(0xFFDB2777), // pink-600
  ];

  static const List<Color> _productivePalette = [
    Color(0xFF15803D), // green-700
    Color(0xFF0D9488), // teal-600
    Color(0xFF3B7A07), // MIRI lime-deep
  ];

  String _label(String pkg) {
    final known = _knownApps[pkg];
    if (known != null) return known;
    final tail = pkg.split('.').last;
    if (tail.isEmpty) return pkg;
    return tail[0].toUpperCase() + tail.substring(1);
  }

  static String fmt(Duration d) {
    if (d.inHours > 0) return '${d.inHours} hr, ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min';
    return '${d.inSeconds} s';
  }

  static String fmtShort(Duration d) {
    if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m';
    return '${d.inSeconds}s';
  }

  @override
  Widget build(BuildContext context) {
    // INV-01 - same predicate the categorization inventory uses, so the two
    // surfaces always list the same apps.
    final filtered = Map<String, Duration>.fromEntries(
      usage.entries.where((e) => isUserFacingApp(e.key)),
    );
    if (filtered.isEmpty) {
      return SizedBox(
        height: size,
        child: const Center(
          child: Text(
            'No usage recorded yet.',
            style: AppTypography.bodyMedium,
          ),
        ),
      );
    }

    final sorted = filtered.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final total = filtered.values.fold(Duration.zero, (a, b) => a + b);
    final totalSecs = math.max(total.inSeconds, 1);

    final head = sorted.take(topN).toList();
    final tail = sorted.skip(topN).toList();

    var distractionIdx = 0;
    var productiveIdx = 0;
    final slices = <_Slice>[];

    for (final e in head) {
      final productive = whitelist.contains(e.key);
      final color = productive
          ? _productivePalette[productiveIdx++ % _productivePalette.length]
          : _distractionPalette[distractionIdx++ % _distractionPalette.length];
      slices.add(_Slice(
        label: _label(e.key),
        duration: e.value,
        fraction: e.value.inSeconds / totalSecs,
        color: color,
        productive: productive,
      ));
    }

    if (tail.isNotEmpty) {
      final other = tail.fold(Duration.zero, (a, b) => a + b.value);
      slices.add(_Slice(
        label: 'Other',
        duration: other,
        fraction: other.inSeconds / totalSecs,
        color: AppColors.textTertiary,
        productive: false,
      ));
    }

    final productiveTime = filtered.entries
        .where((e) => whitelist.contains(e.key))
        .fold(Duration.zero, (a, b) => a + b.value);
    final productivePct =
        ((productiveTime.inSeconds / totalSecs) * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: SizedBox(
            width: size,
            height: size,
            child: CustomPaint(
              painter: _DonutPainter(slices: slices),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      periodLabel,
                      style: AppTypography.labelSmall.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      fmt(total),
                      style: AppTypography.displaySmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      '$productivePct% productive',
                      style: AppTypography.bodySmall.copyWith(
                        color: productivePct >= 50
                            ? AppColors.success
                            : AppColors.warning,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        for (final s in slices) ...[
          _LegendRow(slice: s, totalSecs: totalSecs),
          const SizedBox(height: AppSpacing.sm),
        ],
      ],
    );
  }
}

class _Slice {
  const _Slice({
    required this.label,
    required this.duration,
    required this.fraction,
    required this.color,
    required this.productive,
  });

  final String label;
  final Duration duration;
  final double fraction;
  final Color color;
  final bool productive;
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter({required this.slices});

  final List<_Slice> slices;

  static const double _stroke = 20.0;
  static const double _gapRadians = 0.045;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = (math.min(size.width, size.height) - _stroke) / 2;
    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Track.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _stroke
        ..color = AppColors.surfaceDim,
    );

    var start = -math.pi / 2;
    for (final s in slices) {
      final sweep = s.fraction * 2 * math.pi - _gapRadians;
      if (sweep <= 0) {
        start += s.fraction * 2 * math.pi;
        continue;
      }
      canvas.drawArc(
        rect,
        start + _gapRadians / 2,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _stroke
          ..strokeCap = StrokeCap.round
          ..color = s.color,
      );
      start += s.fraction * 2 * math.pi;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.slices != slices;
}

class _LegendRow extends StatelessWidget {
  const _LegendRow({required this.slice, required this.totalSecs});

  final _Slice slice;
  final int totalSecs;

  @override
  Widget build(BuildContext context) {
    final pct = ((slice.duration.inSeconds / totalSecs) * 100).round();
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: slice.color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            slice.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyMedium.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
        ),
        Text('$pct%', style: AppTypography.labelSmall),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 56,
          child: Text(
            UsageDonutChart.fmtShort(slice.duration),
            textAlign: TextAlign.right,
            style: AppTypography.labelMedium,
          ),
        ),
      ],
    );
  }
}

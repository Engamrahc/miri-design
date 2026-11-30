// lib/core/widgets/miri_flow_diagram.dart
//
// MIRI-FLOW-01 - "How MIRI works", as a live picture instead of a debug log.
//
//   [ Your screen ] --> [ On-device AI privacy shield ] --> [ MIRI + Buddy ]
//
// Replaces the raw inference timing, TFLite signature, softmax bars and
// feature counts on the Buddy tab. Every badge is driven by the same
// providers the old cards read, so nothing here is decorative:
//   * Your screen   - accessibility service health (is MIRI allowed to see
//                     which KIND of app is open) + the dominant app type.
//   * Privacy shield- the on-device classifier: warming up / live / demo.
//   * MIRI + Buddy  - the state MIRI is showing (5 states) + BLE link.
//
// Data packets travel along the connectors so the flow reads left to right
// at a glance. Colour follows MIRI's current state.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/alignment_record.dart' show UsageCategory;
import '../../providers/ble_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../services/demo_focus_engine.dart' show demoModeEnabledProvider;
import '../../services/miri_state_engine.dart';
import '../../services/system_bridge_content.dart';
import '../theme/app_theme.dart';
import 'access_center.dart';
import 'glass_card.dart';
import 'miri_expressive_face.dart';

// -----------------------------------------------------------------------------
// Accessibility health, polled gently (the old cards polled per build).
// -----------------------------------------------------------------------------

enum ScreenAccess { checking, connected, needsAccess }

final screenAccessProvider = StreamProvider.autoDispose<ScreenAccess>((
  ref,
) async* {
  yield ScreenAccess.checking;
  while (true) {
    var ok = false;
    try {
      final health = await ContentChannel.serviceHealth();
      ok = health['connected'] == true;
    } catch (_) {
      ok = false;
    }
    yield ok ? ScreenAccess.connected : ScreenAccess.needsAccess;
    await Future<void>.delayed(const Duration(seconds: 10));
  }
});

// -----------------------------------------------------------------------------
// Widget
// -----------------------------------------------------------------------------

class MiriFlowDiagram extends ConsumerStatefulWidget {
  const MiriFlowDiagram({super.key});

  @override
  ConsumerState<MiriFlowDiagram> createState() => _MiriFlowDiagramState();
}

class _MiriFlowDiagramState extends ConsumerState<MiriFlowDiagram>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat();

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final snapshot = ref.watch(liveFocusSnapshotProvider);
    final demoOn = ref.watch(demoModeEnabledProvider);
    final ble = ref.watch(bleStateProvider);
    final access =
        ref.watch(screenAccessProvider).value ?? ScreenAccess.checking;

    final emotion = synthesis?.buddyEmotion ?? BuddyEmotion.neutral;
    final stateColor = MiriFacePalette.forEmotion(emotion);

    // -- Node 1: your screen ------------------------------------------------
    final (screenBadge, screenTone) = switch (access) {
      ScreenAccess.connected => ('Connected', _Tone.good),
      ScreenAccess.needsAccess => ('No access', _Tone.bad),
      ScreenAccess.checking => ('Checking', _Tone.idle),
    };
    final screenCaption = switch (snapshot?.dominantCategory) {
      UsageCategory.productive => 'Study apps',
      UsageCategory.social => 'Social apps',
      UsageCategory.entertainment => 'Video and games',
      UsageCategory.communicative => 'Messaging',
      UsageCategory.utilities => 'Phone tools',
      _ => 'App type only',
    };

    // -- Node 2: on-device AI ----------------------------------------------
    final hasReading = snapshot?.focusClass != null;
    final (aiBadge, aiTone) = demoOn
        ? ('Demo', _Tone.warn)
        : hasReading
        ? ('Live', _Tone.good)
        : ('Warming', _Tone.idle);

    // -- Node 3: MIRI + Buddy ----------------------------------------------
    final linked = ble is BleConnected;

    // Packets only flow when something is actually flowing.
    final flowing1 = access == ScreenAccess.connected || demoOn;
    final flowing2 = hasReading || demoOn;

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.auto_awesome_rounded,
                size: 18,
                color: AppColors.accent,
              ),
              const SizedBox(width: AppSpacing.xs),
              const Expanded(
                child: Text(
                  'How MIRI works',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium,
                ),
              ),
              _LivePill(color: stateColor, live: flowing2),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 128,
            child: AnimatedBuilder(
              animation: _flow,
              builder: (context, _) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _Node(
                        pulse: _flow.value,
                        icon: Icons.smartphone_rounded,
                        title: 'Your screen',
                        caption: screenCaption,
                        badge: screenBadge,
                        tone: screenTone,
                        onTap: access == ScreenAccess.needsAccess
                            ? AccessBridge.openAccessibility
                            : null,
                      ),
                    ),
                    _Connector(
                      t: _flow.value,
                      color: stateColor,
                      active: flowing1,
                    ),
                    Expanded(
                      child: _Node(
                        pulse: (_flow.value + 0.33) % 1.0,
                        icon: Icons.shield_rounded,
                        title: 'Privacy shield',
                        caption: 'On this phone',
                        badge: aiBadge,
                        tone: aiTone,
                      ),
                    ),
                    _Connector(
                      t: (_flow.value + 0.5) % 1.0,
                      color: stateColor,
                      active: flowing2,
                    ),
                    Expanded(
                      child: _Node(
                        pulse: (_flow.value + 0.66) % 1.0,
                        face: MiriExpressiveFace(
                          emotion: emotion,
                          size: 52,
                          glow: false,
                        ),
                        title: miriStateTitle(emotion),
                        caption: linked ? 'Phone + Buddy' : 'Phone only',
                        badge: linked ? 'Linked' : 'No Buddy',
                        tone: linked ? _Tone.good : _Tone.idle,
                        accent: stateColor,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            // MIRI-UX-13 - the honest version (matches what the code does).
            'MIRI sees which app is open and, in Chrome or YouTube if you '
            'allow it, the page or video title, so it can tell a lecture '
            'from a feed. It never sees what you type. The AI runs on this '
            'phone; only your schedule and app-type totals sync to your '
            'account.',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          if (access == ScreenAccess.needsAccess && !demoOn) ...[
            const SizedBox(height: AppSpacing.xs),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: AccessBridge.openAccessibility,
              icon: const Icon(Icons.lock_open_rounded, size: 16),
              label: const Text('Let MIRI see app types'),
            ),
          ],
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Pieces
// -----------------------------------------------------------------------------

enum _Tone { good, warn, bad, idle }

Color _toneColor(_Tone t) => switch (t) {
  _Tone.good => AppColors.success,
  _Tone.warn => AppColors.warning,
  _Tone.bad => AppColors.error,
  _Tone.idle => AppColors.textTertiary,
};

class _Node extends StatelessWidget {
  const _Node({
    required this.pulse,
    required this.title,
    required this.caption,
    required this.badge,
    required this.tone,
    this.icon,
    this.face,
    this.accent,
    this.onTap,
  });

  final double pulse;
  final IconData? icon;
  final Widget? face;
  final String title;
  final String caption;
  final String badge;
  final _Tone tone;
  final Color? accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final toneColor = _toneColor(tone);
    final ring = accent ?? toneColor;
    // Gentle breathing ring: 0 -> 1 -> 0 over one flow cycle.
    final breath = (pulse < 0.5 ? pulse : 1 - pulse) * 2;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 56 + 8 * breath,
                  height: 56 + 8 * breath,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ring.withValues(alpha: 0.08 + 0.06 * breath),
                  ),
                ),
                if (face != null)
                  face!
                else
                  Container(
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.surface,
                      border: Border.all(
                        color: ring.withValues(alpha: 0.5),
                        width: 1.5,
                      ),
                    ),
                    child: Icon(icon, color: ring, size: 24),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              textAlign: TextAlign.center,
              style: AppTypography.labelMedium,
            ),
          ),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textTertiary,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: toneColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              badge,
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: AppTypography.labelSmall.copyWith(
                color: toneColor,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Connector extends StatelessWidget {
  const _Connector({required this.t, required this.color, required this.active});
  final double t;
  final Color color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 20,
      height: 64,
      child: CustomPaint(
        painter: _ConnectorPainter(
          t: t,
          color: active ? color : AppColors.textTertiary,
          active: active,
        ),
      ),
    );
  }
}

class _ConnectorPainter extends CustomPainter {
  _ConnectorPainter({required this.t, required this.color, required this.active});
  final double t;
  final Color color;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final line = Paint()
      ..color = color.withValues(alpha: 0.25)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    // Dashed track.
    const dash = 3.0;
    for (double x = 0; x < size.width - 6; x += dash * 2) {
      canvas.drawLine(Offset(x, y), Offset(x + dash, y), line);
    }
    // Arrow head.
    final head = Path()
      ..moveTo(size.width - 6, y - 4)
      ..lineTo(size.width, y)
      ..lineTo(size.width - 6, y + 4);
    canvas.drawPath(
      head,
      Paint()
        ..color = color.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    if (!active) return;
    // Two travelling packets, half a cycle apart.
    for (final offset in const [0.0, 0.5]) {
      final p = (t + offset) % 1.0;
      final x = p * (size.width - 6);
      final fade = p < 0.15 ? p / 0.15 : (p > 0.85 ? (1 - p) / 0.15 : 1.0);
      canvas.drawCircle(
        Offset(x, y),
        3,
        Paint()..color = color.withValues(alpha: 0.9 * fade),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ConnectorPainter old) =>
      old.t != t || old.color != color || old.active != active;
}

class _LivePill extends StatefulWidget {
  const _LivePill({required this.color, required this.live});
  final Color color;
  final bool live;

  @override
  State<_LivePill> createState() => _LivePillState();
}

class _LivePillState extends State<_LivePill> {
  Timer? _blink;
  bool _on = true;

  @override
  void initState() {
    super.initState();
    _blink = Timer.periodic(const Duration(milliseconds: 900), (_) {
      if (mounted) setState(() => _on = !_on);
    });
  }

  @override
  void dispose() {
    _blink?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.live ? widget.color : AppColors.textTertiary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedOpacity(
          opacity: widget.live && !_on ? 0.25 : 1,
          duration: const Duration(milliseconds: 400),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          widget.live ? 'LIVE' : 'WAITING',
          style: AppTypography.labelSmall.copyWith(
            color: c,
            letterSpacing: 1.2,
          ),
        ),
      ],
    );
  }
}


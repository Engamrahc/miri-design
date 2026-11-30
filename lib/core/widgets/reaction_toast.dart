// lib/core/widgets/reaction_toast.dart
//
// PILOT-FX-03 / PILOT-FX-04 - reactions on every tab.
//
// Pilot feedback (30 Sept): the pill background looked heavy. MIRI's face now
// floats on its own with a small speech bubble, and it shows on every tab,
// the Buddy tab included. It never takes taps.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/focus_synthesis_providers.dart';
import '../../providers/miri_reaction_provider.dart';
import '../../providers/providers.dart' show selectedTabProvider; // QW5
import '../../services/miri_state_engine.dart';
import '../theme/app_theme.dart';
import 'miri_expressive_face.dart';

class ReactionToast extends ConsumerWidget {
  const ReactionToast({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // QW5: the Buddy tab's big face already plays the reaction.
    // MIRI-TOUCH-01: so does the Home face now (tap it to say hi).
    final tab = ref.watch(selectedTabProvider);
    if (tab == 0 || tab == 2) return const SizedBox.shrink();
    final event = ref.watch(miriReactionProvider);
    final emotion =
        ref.watch(miriSynthesisProvider)?.buddyEmotion ?? BuddyEmotion.neutral;

    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: Alignment.bottomCenter, // QW5: off the header
          child: Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween(begin: 0.6, end: 1.0).animate(
                    CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
                  ),
                  child: child,
                ),
              ),
              child: event == null
                  ? const SizedBox.shrink(key: ValueKey('none'))
                  : Row(
                      key: ValueKey(event.at),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MiriExpressiveFace(
                          emotion: emotion,
                          reaction: event.reaction,
                          size: 76,
                          glow: false,
                        ),
                        _SpeechBubble(
                          text: event.reaction.caption,
                          color: event.reaction.eyeColor,
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeechBubble extends StatelessWidget {
  const _SpeechBubble({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _BubblePainter(color),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 12, 8),
        child: Text(
          text,
          style: AppTypography.titleMedium.copyWith(color: color),
        ),
      ),
    );
  }
}

class _BubblePainter extends CustomPainter {
  _BubblePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const tail = 8.0;
    final r = RRect.fromRectAndRadius(
      Rect.fromLTWH(tail, 0, size.width - tail, size.height),
      const Radius.circular(14),
    );
    final path = Path()
      ..addRRect(r)
      ..moveTo(tail, size.height * 0.5 - 6)
      ..lineTo(0, size.height * 0.5)
      ..lineTo(tail, size.height * 0.5 + 6)
      ..close();
    canvas.drawShadow(path, Colors.black, 4, false);
    canvas.drawPath(path, Paint()..color = MiriFacePalette.body);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _BubblePainter old) => old.color != color;
}

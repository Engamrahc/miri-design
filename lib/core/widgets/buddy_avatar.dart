// lib/core/widgets/buddy_avatar.dart
//
// MIRI - Shared Animated Buddy Avatar
// -----------------------------------------------------------------------------
// A reusable, self-contained rendering of the BMO-style "Buddy" companion.

import 'dart:async';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// The expressions Buddy can wear.
enum BuddyMood {
  sleepy,
  neutral,
  thinking,
  focused,
  happy,
  concerned,
  surprised,
}

// UX-FACE-05 - grey now means exactly one thing: no reading.
//
// buddy_tab.dart already made neutral CYAN under MIRI-FACE-04, on the grounds
// that neutral IS a verdict (Shallow Work, or any drift class outside a
// cognitive block) and grey read as "no signal" beside it. That fix never
// reached this file, so Home painted neutral grey and idle grey - two
// different states, one colour, indistinguishable to the student.
//
// Home and the Buddy tab now agree. See also the idle mapping in
// home_dashboard_tab.dart, which moves to BuddyMood.sleepy so that grey and
// the closed-eye face belong to "no reading yet" alone.
Color buddyMoodColor(BuddyMood mood) => switch (mood) {
  BuddyMood.happy => AppColors.success,
  BuddyMood.focused => AppColors.cyan,
  BuddyMood.thinking => AppColors.accent,
  BuddyMood.neutral => AppColors.cyan,
  BuddyMood.concerned => AppColors.warning,
  BuddyMood.surprised => const Color(0xFFE5484D),
  BuddyMood.sleepy => AppColors.textTertiary,
};

class BuddyAvatar extends StatefulWidget {
  const BuddyAvatar({
    super.key,
    this.mood = BuddyMood.neutral,
    this.size = 220.0,
    this.greetOnAppear = false,
  });

  final BuddyMood mood;
  final double size;
  final bool greetOnAppear;

  @override
  State<BuddyAvatar> createState() => _BuddyAvatarState();
}

class _BuddyAvatarState extends State<BuddyAvatar>
    with TickerProviderStateMixin {
  late final AnimationController _breath;
  late final AnimationController _wave;
  late final Animation<double> _waveRotation;
  late final Animation<double> _waveBob;

  Timer? _blinkTimer;
  bool _blinking = false;

  @override
  void initState() {
    super.initState();

    _breath = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat(reverse: true);

    _wave = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );

    _waveRotation = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 0.16), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 0.16, end: -0.13), weight: 2),
      TweenSequenceItem(tween: Tween(begin: -0.13, end: 0.10), weight: 2),
      TweenSequenceItem(tween: Tween(begin: 0.10, end: 0.0), weight: 1),
    ]).animate(CurvedAnimation(parent: _wave, curve: Curves.easeInOut));

    _waveBob = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem(tween: Tween(begin: 0.0, end: -0.06), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -0.06, end: 0.0), weight: 1),
    ]).animate(CurvedAnimation(parent: _wave, curve: Curves.easeInOut));

    _blinkTimer = Timer.periodic(const Duration(milliseconds: 4200), (_) {
      if (!mounted || widget.mood == BuddyMood.sleepy) return;
      setState(() => _blinking = true);
      Future.delayed(const Duration(milliseconds: 140), () {
        if (mounted) setState(() => _blinking = false);
      });
    });

    if (widget.greetOnAppear) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future.delayed(const Duration(milliseconds: 350), _playWave);
      });
    }
  }

  void _playWave() {
    if (!mounted) return;
    _wave.forward(from: 0.0);
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _breath.dispose();
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = buddyMoodColor(widget.mood);
    final size = widget.size;

    return AnimatedBuilder(
      animation: Listenable.merge([_breath, _wave]),
      builder: (_, __) {
        final t = _breath.value;
        final scale = 1.0 + 0.025 * t;
        final rotation = _waveRotation.value;
        final bob = _waveBob.value * size;

        return Transform.translate(
          offset: Offset(0, bob),
          child: Transform.rotate(
            angle: rotation,
            child: Transform.scale(
              scale: scale,
              child: SizedBox(
                width: size,
                height: size,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(size * 0.18),
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.20 + 0.18 * t),
                        blurRadius: size * 0.22,
                        spreadRadius: size * 0.03,
                      ),
                    ],
                  ),
                  child: CustomPaint(
                    painter: _BuddyFacePainter(
                      mood: widget.mood,
                      color: color,
                      blinking: _blinking,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BuddyFacePainter extends CustomPainter {
  _BuddyFacePainter({
    required this.mood,
    required this.color,
    required this.blinking,
  });

  final BuddyMood mood;
  final Color color;
  final bool blinking;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;

    // Body Frame
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.08, h * 0.08, w * 0.84, h * 0.84),
      Radius.circular(w * 0.16),
    );
    canvas.drawRRect(body, Paint()..color = const Color(0xFF161B22));
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = color.withValues(alpha: 0.85),
    );

    // Screen Inset
    final face = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.18, h * 0.20, w * 0.64, h * 0.50),
      Radius.circular(w * 0.10),
    );
    canvas.drawRRect(face, Paint()..color = color.withValues(alpha: 0.12));

    final feature = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.022
      ..strokeCap = StrokeCap.round;

    final eyeY = h * 0.40;
    final eyeDx = w * 0.15;
    final eyeR = mood == BuddyMood.surprised ? w * 0.062 : w * 0.05;

    // Eyes
    final eyesClosed = mood == BuddyMood.sleepy || blinking;
    if (eyesClosed) {
      for (final dx in [-eyeDx, eyeDx]) {
        canvas.drawLine(
          Offset(cx + dx - eyeR, eyeY),
          Offset(cx + dx + eyeR, eyeY),
          stroke,
        );
      }
    } else if (mood == BuddyMood.happy) {
      for (final dx in [-eyeDx, eyeDx]) {
        final r = Rect.fromCircle(center: Offset(cx + dx, eyeY), radius: eyeR);
        canvas.drawArc(r, 3.4, 2.4, false, stroke);
      }
    } else {
      for (final dx in [-eyeDx, eyeDx]) {
        canvas.drawCircle(Offset(cx + dx, eyeY), eyeR, feature);
      }
    }

    // Mouth
    final mouthY = h * 0.56;
    final mouthHalf = w * 0.11;
    if (mood == BuddyMood.surprised) {
      canvas.drawCircle(Offset(cx, mouthY + h * 0.02), w * 0.045, stroke);
    } else {
      final curve =
          switch (mood) {
            BuddyMood.happy => 0.085,
            BuddyMood.focused => 0.035, // Soft smile for Cyan/Focused state
            BuddyMood.thinking => 0.02,
            BuddyMood.neutral => 0.0,
            BuddyMood.concerned => -0.045,
            BuddyMood.sleepy => 0.012,
            BuddyMood.surprised => 0.0,
          } *
          h;
      final path = Path()
        ..moveTo(cx - mouthHalf, mouthY)
        ..quadraticBezierTo(cx, mouthY + curve, cx + mouthHalf, mouthY);
      canvas.drawPath(path, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _BuddyFacePainter old) =>
      old.mood != mood || old.color != color || old.blinking != blinking;
}

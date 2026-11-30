// lib/core/widgets/miri_expressive_face.dart
//
// PILOT-FACE-10 - the Buddy face, pilot revision.
//
// Pilot feedback asked for more expressions (a sad/crying one by name),
// eye-colour feedback, idle animation, and reactions to what the student
// does. All of it stays inside the four-class design:
//
//   * The BASE face is still chosen by BuddyEmotion, which the state engine
//     derives from the ML class x cognitive-block matrix. Nothing here picks
//     a class.
//   * INTENSITY is how long that face has held (see kGrinAfter etc.):
//       Deep Work in a planned block (proud) >= 20 min -> grin + sparkles
//       At-Risk in a planned block (concerned) >= 5 min -> worried brows
//       Distracted in a planned block (alert)  >= 10 min -> crying
//   * A REACTION (miri_reaction_provider.dart) is a 2-4 s pulse for an
//     event, drawn over the base face, then gone.
//   * Idle life: breathing, random blinks, slow look-around, drifting "z"
//     while there is no reading yet.
//
// PILOT-FX-04 (30 Sept): yawn when MIRI falls asleep, a quick wake-up bounce,
// and a waving hand for "Welcome back!".
//
// Face colours are the firmware palette (MiriFacePalette), NOT AppColors
// text tokens. The text tokens were darkened for contrast in this patch; the
// face must keep matching MiriFace.color, MiriFaceView.kt and the ESP32.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/active_session_provider.dart';
import '../../providers/ble_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/miri_reaction_provider.dart';
import '../../providers/session_timer_providers.dart';
import '../../services/miri_state_engine.dart';
import '../session_timer.dart';
import '../theme/app_theme.dart';

// -----------------------------------------------------------------------------
// Palette + intensity rules
// -----------------------------------------------------------------------------

abstract class MiriFacePalette {
  static const Color green = Color(0xFF16A34A);
  static const Color cyan = Color(0xFF0891B2);
  static const Color amber = Color(0xFFD97706);
  static const Color red = Color(0xFFDC2626);
  static const Color gray = Color(0xFF94A3B8);

  /// MIRI-5STATE-01 - NEUTRAL is the gray sleeping state. [calm] is kept as
  /// an alias so older call sites still compile; [calmInk] is the readable
  /// text version of gray.
  static const Color calm = gray;
  static const Color calmInk = Color(0xFF64748B);
  static const Color tear = Color(0xFF60A5FA);
  static const Color body = Color(0xFF161B22);

  static Color forEmotion(BuddyEmotion e) => switch (e) {
    BuddyEmotion.proud => green,
    BuddyEmotion.focused => cyan,
    BuddyEmotion.concerned => amber,
    BuddyEmotion.alert => red,
    BuddyEmotion.neutral => gray,
  };
}

enum FaceIntensity { normal, strong }

// PILOT-TEST-01: seconds instead of minutes when kPilotFastTest is on.
const Duration kGrinAfter = kPilotFastTest
    ? Duration(seconds: 20)
    : Duration(minutes: 20);
const Duration kWorryAfter = kPilotFastTest
    ? Duration(seconds: 5)
    : Duration(minutes: 5);
const Duration kCryAfter = kPilotFastTest
    ? Duration(seconds: 10)
    : Duration(minutes: 10);

FaceIntensity faceIntensityFor(BuddyEmotion e, Duration held) {
  switch (e) {
    case BuddyEmotion.proud:
      return held >= kGrinAfter ? FaceIntensity.strong : FaceIntensity.normal;
    case BuddyEmotion.concerned:
      return held >= kWorryAfter ? FaceIntensity.strong : FaceIntensity.normal;
    case BuddyEmotion.alert:
      return held >= kCryAfter ? FaceIntensity.strong : FaceIntensity.normal;
    default:
      return FaceIntensity.normal;
  }
}

// -----------------------------------------------------------------------------
// The animated face
// -----------------------------------------------------------------------------

class MiriExpressiveFace extends StatefulWidget {
  const MiriExpressiveFace({
    super.key,
    required this.emotion,
    this.intensity = FaceIntensity.normal,
    this.reaction,
    this.size = 220,
    this.glow = true,
  });

  final BuddyEmotion emotion;
  final FaceIntensity intensity;
  final MiriReaction? reaction;
  final double size;

  /// Soft coloured halo around the face. Off for the floating reaction face,
  /// which should read as MIRI alone, with nothing behind it.
  final bool glow;

  @override
  State<MiriExpressiveFace> createState() => _MiriExpressiveFaceState();
}

class _MiriExpressiveFaceState extends State<MiriExpressiveFace>
    with TickerProviderStateMixin {
  late final AnimationController _breath;
  late final AnimationController _clock;
  final math.Random _rng = math.Random();
  Timer? _blinkTimer;
  bool _blinking = false;

  // PILOT-FX-04: short one-off animations between faces.
  FaceTransient? _transient;
  Timer? _transientTimer;

  @override
  void didUpdateWidget(covariant MiriExpressiveFace old) {
    super.didUpdateWidget(old);
    if (old.emotion == widget.emotion) return;
    if (widget.emotion == BuddyEmotion.neutral) {
      _startTransient(FaceTransient.yawn, const Duration(milliseconds: 2400));
    } else if (old.emotion == BuddyEmotion.neutral) {
      _startTransient(FaceTransient.wake, const Duration(milliseconds: 1200));
    }
  }

  void _startTransient(FaceTransient t, Duration d) {
    _transientTimer?.cancel();
    setState(() => _transient = t);
    _transientTimer = Timer(d, () {
      if (mounted) setState(() => _transient = null);
    });
  }

  @override
  void initState() {
    super.initState();
    _breath = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat(reverse: true);
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _scheduleBlink();
  }

  void _scheduleBlink() {
    _blinkTimer?.cancel();
    _blinkTimer = Timer(Duration(milliseconds: 2400 + _rng.nextInt(3200)), () {
      if (!mounted) return;
      setState(() => _blinking = true);
      _blinkTimer = Timer(const Duration(milliseconds: 140), () {
        if (!mounted) return;
        setState(() => _blinking = false);
        _scheduleBlink();
      });
    });
  }

  @override
  void dispose() {
    _transientTimer?.cancel();
    _blinkTimer?.cancel();
    _breath.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = MiriFacePalette.forEmotion(widget.emotion);
    final size = widget.size;
    return AnimatedBuilder(
      animation: Listenable.merge([_breath, _clock]),
      builder: (_, __) {
        final t = _breath.value;
        final ms = DateTime.now().millisecondsSinceEpoch / 1000.0;
        final lookX = math.sin(ms * 0.55) * 0.8;
        // PILOT-FX-04: a small hop on waking up.
        final bounce = _transient == FaceTransient.wake
            ? 0.06 * math.sin(_clock.value * 2 * math.pi).abs()
            : 0.0;
        return Transform.scale(
          scale: 1.0 + 0.025 * t + bounce,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * 0.18),
              boxShadow: [
                if (widget.glow)
                  BoxShadow(
                    color: (widget.reaction?.eyeColor ?? color).withValues(
                      alpha: 0.20 + 0.18 * t,
                    ),
                    blurRadius: 48,
                    spreadRadius: 6,
                  ),
              ],
            ),
            child: CustomPaint(
              painter: MiriFacePainter(
                emotion: widget.emotion,
                intensity: widget.intensity,
                reaction: widget.reaction,
                color: color,
                blinkOpen: _blinking ? 0.1 : 1.0,
                lookX: lookX,
                phase: _clock.value,
                transient: _transient,
              ),
            ),
          ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Painter
// -----------------------------------------------------------------------------

enum _Eye { happyArc, dot, wide, closed, sad }

enum FaceTransient { yawn, wake }

class _Look {
  const _Look({
    required this.eye,
    this.mouthCurve = 0.0,
    this.openMouth = false,
    this.grin = false,
    this.tears = false,
    this.sparkles = false,
    this.worriedBrows = false,
    this.sleepy = false,
    this.drift = false,
    this.wave = false,
    this.yawn = false,
  });

  final _Eye eye;
  final double mouthCurve; // fraction of height, + smile / - frown
  final bool openMouth;
  final bool grin;
  final bool tears;
  final bool sparkles;
  final bool worriedBrows;
  final bool sleepy;
  final bool drift;
  final bool wave; // PILOT-FX-04: waving hand
  final bool yawn; // PILOT-FX-04: big growing O mouth, eyes shut
}

_Look _lookForReaction(MiriReaction r) => switch (r) {
  MiriReaction.sessionStarted => const _Look(eye: _Eye.dot, mouthCurve: 0.05),
  MiriReaction.sessionCompleted => const _Look(
    eye: _Eye.happyArc,
    grin: true,
    sparkles: true,
  ),
  MiriReaction.sessionEndedEarly => const _Look(
    eye: _Eye.sad,
    mouthCurve: -0.05,
    worriedBrows: true,
    tears: true,
  ),
  MiriReaction.breakStarted => const _Look(
    eye: _Eye.happyArc,
    mouthCurve: 0.04,
  ),
  MiriReaction.focusResumed => const _Look(eye: _Eye.dot, mouthCurve: 0.05),
  MiriReaction.buddyConnected => const _Look(
    eye: _Eye.happyArc,
    mouthCurve: 0.07,
    sparkles: true,
  ),
  // MIRI-CUTE-01: a friendly "bye-bye" (matches the Buddy), not a scare.
  MiriReaction.buddyDisconnected => const _Look(
    eye: _Eye.happyArc,
    mouthCurve: 0.04,
    wave: true,
  ),
  MiriReaction.welcomeBack => const _Look(
    eye: _Eye.happyArc,
    mouthCurve: 0.07,
    wave: true,
  ),
  MiriReaction.petted => const _Look(
    eye: _Eye.happyArc,
    grin: true,
    sparkles: true,
  ),
  MiriReaction.buddyTouched => const _Look(
    eye: _Eye.happyArc,
    grin: true,
    sparkles: true,
  ),
  MiriReaction.appHello => const _Look(
    eye: _Eye.happyArc,
    mouthCurve: 0.07,
    wave: true,
  ),
};

/// MIRI-UX-STATES-01 - the one name per state, shared with the Buddy tab.
String miriStateTitle(BuddyEmotion e) => switch (e) {
  BuddyEmotion.proud => 'Deep Work',
  BuddyEmotion.focused => 'Shallow Work',
  BuddyEmotion.concerned => 'At-Risk',
  BuddyEmotion.alert => 'Distracted',
  BuddyEmotion.neutral => 'Neutral', // MIRI-5STATE-01: gray, sleeping
};

_Look _lookForTransient(FaceTransient t) => switch (t) {
  FaceTransient.yawn => const _Look(eye: _Eye.closed, yawn: true, sleepy: true),
  FaceTransient.wake => const _Look(eye: _Eye.wide, mouthCurve: 0.05),
};

_Look _lookForEmotion(BuddyEmotion e, FaceIntensity i) {
  final strong = i == FaceIntensity.strong;
  return switch (e) {
    BuddyEmotion.proud =>
      strong
          ? const _Look(eye: _Eye.happyArc, grin: true, sparkles: true)
          : const _Look(eye: _Eye.happyArc, mouthCurve: 0.085),
    BuddyEmotion.focused => const _Look(
      eye: _Eye.dot,
      mouthCurve: 0.035,
      drift: true,
    ),
    BuddyEmotion.concerned =>
      strong
          ? const _Look(eye: _Eye.dot, mouthCurve: -0.06, worriedBrows: true)
          : const _Look(eye: _Eye.dot, mouthCurve: -0.045),
    BuddyEmotion.alert =>
      strong
          ? const _Look(
              eye: _Eye.sad,
              mouthCurve: -0.07,
              worriedBrows: true,
              tears: true,
            )
          : const _Look(eye: _Eye.wide, openMouth: true),
    // MIRI-5STATE-01: one neutral face, the sleeping one.
    BuddyEmotion.neutral => const _Look(
      eye: _Eye.closed,
      mouthCurve: 0.012,
      sleepy: true,
    ),
  };
}

class MiriFacePainter extends CustomPainter {
  MiriFacePainter({
    required this.emotion,
    required this.intensity,
    required this.reaction,
    required this.color,
    required this.blinkOpen,
    required this.lookX,
    required this.phase,
    this.transient,
  });

  final BuddyEmotion emotion;
  final FaceIntensity intensity;
  final MiriReaction? reaction;
  final Color color;
  final double blinkOpen;
  final double lookX;
  final double phase;
  final FaceTransient? transient;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;
    final look = reaction != null
        ? _lookForReaction(reaction!)
        : (transient != null
              ? _lookForTransient(transient!)
              : _lookForEmotion(emotion, intensity));
    final eyeColor = reaction?.eyeColor ?? color;

    // -- body, border, face panel (unchanged geometry) ----------------------
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.08, h * 0.08, w * 0.84, h * 0.84),
      Radius.circular(w * 0.16),
    );
    canvas.drawRRect(body, Paint()..color = MiriFacePalette.body);
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = color.withValues(alpha: 0.85),
    );
    final panel = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.18, h * 0.20, w * 0.64, h * 0.50),
      Radius.circular(w * 0.10),
    );
    canvas.drawRRect(panel, Paint()..color = color.withValues(alpha: 0.12));

    final fill = Paint()
      ..color = eyeColor
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = eyeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.022
      ..strokeCap = StrokeCap.round;
    final mouthStroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.022
      ..strokeCap = StrokeCap.round;

    // -- eyes -----------------------------------------------------------------
    final eyeY = h * 0.40;
    final eyeDx = w * 0.15;
    final eyeR = look.eye == _Eye.wide ? w * 0.062 : w * 0.05;
    // MIRI-CUTE-01: eyes stay centred (the look-around read as the face
    // sliding to the left).
    const shift = 0.0;

    for (final side in [-1.0, 1.0]) {
      final ex = cx + side * eyeDx + shift;
      switch (look.eye) {
        case _Eye.closed:
          canvas.drawLine(
            Offset(ex - eyeR, eyeY),
            Offset(ex + eyeR, eyeY),
            stroke,
          );
        case _Eye.happyArc:
          canvas.drawArc(
            Rect.fromCircle(center: Offset(ex, eyeY), radius: eyeR),
            3.4,
            2.4,
            false,
            stroke,
          );
        case _Eye.dot:
        case _Eye.wide:
        case _Eye.sad:
          final open = look.eye == _Eye.sad ? 0.7 * blinkOpen : blinkOpen;
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(ex, eyeY),
              width: eyeR * 2,
              height: math.max(eyeR * 2 * open, w * 0.012),
            ),
            fill,
          );
          if (open > 0.5) {
            canvas.drawCircle(
              Offset(ex - eyeR * 0.35, eyeY - eyeR * 0.35),
              eyeR * 0.28,
              Paint()..color = Colors.white.withValues(alpha: 0.85),
            );
          }
      }

      if (look.worriedBrows) {
        // Inner end (toward the centre) raised: worried / sad.
        final outer = Offset(ex + side * eyeR * 1.2, eyeY - eyeR * 1.7);
        final inner = Offset(ex - side * eyeR * 1.0, eyeY - eyeR * 2.4);
        canvas.drawLine(outer, inner, stroke);
      }

      if (look.tears) {
        final tearPaint = Paint()..color = MiriFacePalette.tear;
        final streak = Paint()
          ..color = MiriFacePalette.tear.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * 0.014
          ..strokeCap = StrokeCap.round;
        final tx = ex + side * eyeR * 0.6;
        canvas.drawLine(
          Offset(tx, eyeY + eyeR),
          Offset(tx, eyeY + eyeR + h * 0.10),
          streak,
        );
        for (final offset in [0.0, 0.5]) {
          final p = (phase + offset) % 1.0;
          final y = eyeY + eyeR + p * h * 0.20;
          tearPaint.color = MiriFacePalette.tear.withValues(alpha: 1.0 - p);
          canvas.drawCircle(Offset(tx, y), w * 0.02, tearPaint);
        }
      }
    }

    // -- mouth ----------------------------------------------------------------
    final mouthY = h * 0.56;
    final half = w * 0.11;
    if (look.yawn) {
      // Opens wide, then closes: one yawn per clock cycle.
      final open = math.sin(phase * math.pi);
      final ry = h * (0.03 + 0.07 * open);
      final rx = w * (0.05 + 0.03 * open);
      final rect = Rect.fromCenter(
        center: Offset(cx, mouthY + h * 0.02),
        width: rx * 2,
        height: ry * 2,
      );
      canvas.drawOval(rect, Paint()..color = const Color(0xFF0B0F14));
      canvas.drawOval(rect, mouthStroke);
    } else if (look.openMouth) {
      canvas.drawCircle(Offset(cx, mouthY + h * 0.02), w * 0.045, mouthStroke);
    } else if (look.grin) {
      final grin = Path()
        ..moveTo(cx - half * 1.1, mouthY - h * 0.01)
        ..quadraticBezierTo(
          cx,
          mouthY + h * 0.13,
          cx + half * 1.1,
          mouthY - h * 0.01,
        )
        ..close();
      canvas.drawPath(grin, Paint()..color = color.withValues(alpha: 0.9));
      canvas.drawPath(grin, mouthStroke);
    } else {
      final curve = look.mouthCurve * h;
      final path = Path()
        ..moveTo(cx - half, mouthY)
        ..quadraticBezierTo(cx, mouthY + curve, cx + half, mouthY);
      canvas.drawPath(path, mouthStroke);
    }

    // -- extras ---------------------------------------------------------------
    if (look.sparkles) {
      final spots = <Offset>[
        Offset(w * 0.20, h * 0.16),
        Offset(w * 0.82, h * 0.22),
        Offset(w * 0.78, h * 0.80),
      ];
      for (var i = 0; i < spots.length; i++) {
        final s = 0.5 + 0.5 * math.sin((phase + i / 3) * 2 * math.pi);
        _star(
          canvas,
          spots[i],
          w * 0.035 * (0.4 + 0.6 * s),
          const Color(0xFFFACC15).withValues(alpha: 0.4 + 0.6 * s),
        );
      }
    }

    if (look.wave) {
      // MIRI-CUTE-01: no drawn hand (it looked odd and pulled the face off
      // centre). Hello / welcome / bye-bye get soft blush cheeks instead,
      // symmetric under the eyes; the physical Buddy waves its real arm.
      final pulse = 0.92 + 0.08 * math.sin(phase * 2 * math.pi);
      final blush = Paint()
        ..color = const Color(0xFFF472B6).withValues(alpha: pulse);
      for (final side in [-1.0, 1.0]) {
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(cx + side * eyeDx * 1.35, eyeY + h * 0.12),
            width: w * 0.12,
            height: h * 0.055,
          ),
          blush,
        );
      }
    }

    if (look.sleepy) {
      final p = phase;
      final tp = TextPainter(
        text: TextSpan(
          text: 'z',
          style: TextStyle(
            fontSize: w * 0.08,
            fontWeight: FontWeight.w700,
            color: color.withValues(alpha: (1.0 - p) * 0.9),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(w * 0.70 + p * w * 0.05, h * 0.24 - p * h * 0.10),
      );
    }
  }

  void _star(Canvas canvas, Offset c, double r, Color color) {
    final p = Path()
      ..moveTo(c.dx, c.dy - r)
      ..lineTo(c.dx + r * 0.3, c.dy - r * 0.3)
      ..lineTo(c.dx + r, c.dy)
      ..lineTo(c.dx + r * 0.3, c.dy + r * 0.3)
      ..lineTo(c.dx, c.dy + r)
      ..lineTo(c.dx - r * 0.3, c.dy + r * 0.3)
      ..lineTo(c.dx - r, c.dy)
      ..lineTo(c.dx - r * 0.3, c.dy - r * 0.3)
      ..close();
    canvas.drawPath(p, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant MiriFacePainter old) => true;
}

// -----------------------------------------------------------------------------
// PILOT-SCR-01 - the Buddy "screen": face / timer / status views.
//
// Pilot feedback: "alternate timer, status info, and facial reactions" and
// "maximize screen use". The hero area cycles every 8 s while a session is
// running (face -> timer -> status), and between face and status otherwise.
// Tap to advance. A reaction always snaps back to the face.
// -----------------------------------------------------------------------------

class MiriBuddyHero extends ConsumerStatefulWidget {
  const MiriBuddyHero({super.key, this.size = 220});
  final double size;

  @override
  ConsumerState<MiriBuddyHero> createState() => _MiriBuddyHeroState();
}

enum _HeroView { face, timer, status }

class _MiriBuddyHeroState extends ConsumerState<MiriBuddyHero> {
  static const Duration _rotateEvery = Duration(seconds: 8);
  Timer? _tick;
  int _index = 0;
  int _secondsOnView = 0;
  int _pop = 0; // MIRI-SYNC-01: bumps to replay the pop animation

  void _toFace() {
    _index = 0;
    _secondsOnView = 0;
    _pop++;
  }

  @override
  void initState() {
    super.initState();
    // MIRI-SYNC-01 - a state change always shows the FACE (never the status
    // page) and pops it, so a test reaction or a real change is visible.
    ref.listenManual<MiriSynthesis?>(miriSynthesisProvider, (prev, next) {
      if (!mounted) return;
      if (prev?.buddyEmotion != next?.buddyEmotion) setState(_toFace);
    });
    ref.listenManual<MiriReactionEvent?>(miriReactionProvider, (prev, next) {
      if (!mounted || next == null) return;
      setState(_toFace);
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _secondsOnView++;
        if (_secondsOnView >= _rotateEvery.inSeconds) {
          _secondsOnView = 0;
          _index++;
        }
      });
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final since = ref.watch(buddyEmotionSinceProvider);
    final reaction = ref.watch(miriReactionProvider)?.reaction;
    final session = ref.watch(activeSessionProvider);
    final phase = ref.watch(pomodoroPhaseProvider);
    final ble = ref.watch(bleStateProvider);

    final emotion = synthesis?.buddyEmotion ?? BuddyEmotion.neutral;
    final intensity = faceIntensityFor(
      emotion,
      DateTime.now().difference(since),
    );

    final views = <_HeroView>[
      _HeroView.face,
      if (session != null) _HeroView.timer,
      _HeroView.status,
    ];
    final view = reaction != null
        ? _HeroView.face
        : views[_index % views.length];

    final Widget child = switch (view) {
      _HeroView.face => MiriExpressiveFace(
        key: const ValueKey('face'),
        emotion: emotion,
        intensity: intensity,
        reaction: reaction,
        size: widget.size,
      ),
      _HeroView.timer => _ScreenPanel(
        key: const ValueKey('timer'),
        size: widget.size,
        accent: MiriFacePalette.forEmotion(emotion),
        child: _TimerView(session: session!, phase: phase),
      ),
      _HeroView.status => _ScreenPanel(
        key: const ValueKey('status'),
        size: widget.size,
        accent: MiriFacePalette.forEmotion(emotion),
        child: _StatusView(synthesis: synthesis, ble: ble),
      ),
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // MIRI-UX-17 - what MIRI says pops up ABOVE its face as a speech
        // bubble, centred, instead of a chip squeezed under it.
        Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.topCenter,
          children: [
            // MIRI-QA-01: screen readers announce what the face does.
            Semantics(
              button: true,
              label: 'MIRI',
              hint: 'Tap to pet MIRI. Long-press for the timer and status.',
              child: GestureDetector(
                // MIRI-SYNC-01: tap = pet MIRI (giggle, here and on the Buddy);
                // long-press = next page (face / timer / status).
                onTap: () {
                  ref
                      .read(miriReactionProvider.notifier)
                      .fire(MiriReaction.petted);
                },
                onLongPress: () => setState(() {
                  _index++;
                  _secondsOnView = 0;
                }),
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(_pop),
                  tween: Tween(begin: 0.86, end: 1.0),
                  duration: const Duration(milliseconds: 700),
                  curve: Curves.elasticOut,
                  builder: (context, s, c) =>
                      Transform.scale(scale: s, child: c),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 350),
                    child: child,
                  ),
                ),
              ),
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
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 26,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final v in views)
                Container(
                  width: v == view ? 16 : 6,
                  height: 6,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: v == view
                        ? AppColors.accent
                        : AppColors.textTertiary.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// MIRI-UX-17 - MIRI's speech bubble: pops in once, centred above the face,
/// with a small tail pointing down at MIRI.
class MiriSpeechBubble extends StatelessWidget {
  const MiriSpeechBubble({super.key, required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.6, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutBack,
      builder: (context, v, c) => Transform.scale(
        scale: v,
        alignment: Alignment.bottomCenter,
        child: Opacity(opacity: v.clamp(0.0, 1.0), child: c),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: MiriFacePalette.body,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: color, width: 1.5),
              boxShadow: [
                BoxShadow(color: color.withValues(alpha: 0.25), blurRadius: 10),
              ],
            ),
            child: Text(
              text,
              style: AppTypography.labelLarge.copyWith(
                color: color,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          CustomPaint(
            size: const Size(14, 7),
            painter: _BubbleTail(MiriFacePalette.body, color),
          ),
        ],
      ),
    );
  }
}

class _BubbleTail extends CustomPainter {
  _BubbleTail(this.fill, this.stroke);
  final Color fill;
  final Color stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, 0);
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(
      path,
      Paint()
        ..color = stroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_BubbleTail old) =>
      old.fill != fill || old.stroke != stroke;
}

/// Dark rounded screen, same footprint as the face, so the three views read
/// as one device screen changing pages.
class _ScreenPanel extends StatelessWidget {
  const _ScreenPanel({
    super.key,
    required this.size,
    required this.accent,
    required this.child,
  });

  final double size;
  final Color accent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.12),
      decoration: BoxDecoration(
        color: MiriFacePalette.body,
        borderRadius: BorderRadius.circular(size * 0.16),
        border: Border.all(color: accent.withValues(alpha: 0.85), width: 3),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.25),
            blurRadius: 48,
            spreadRadius: 6,
          ),
        ],
      ),
      child: child,
    );
  }
}

String _mmss(Duration d) {
  final m = d.inMinutes.toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

class _TimerView extends StatelessWidget {
  const _TimerView({required this.session, required this.phase});
  final ActiveSession session;
  final PomodoroPhase? phase;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final (
      String top,
      String time,
      double progress,
    ) = switch (session.timerMode) {
      SessionTimerMode.countUp => (
        'STOPWATCH',
        _mmss(session.elapsed(now)),
        (session.elapsed(now).inSeconds % 3600) / 3600,
      ),
      SessionTimerMode.pomodoro => () {
        final p = PomodoroPlan.standard.phaseAt(session.elapsed(now));
        return (
          p.isBreak
              ? 'BREAK'
              : 'FOCUS ${p.round}/${PomodoroPlan.standard.rounds}',
          _mmss(p.remaining),
          p.progress,
        );
      }(),
      SessionTimerMode.countdown => (
        'TIME LEFT',
        session.isOvertime(now) ? 'Done' : _mmss(session.remaining(now)),
        session.progress(now),
      ),
    };

    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: CircularProgressIndicator(
            value: progress,
            strokeWidth: 5,
            backgroundColor: Colors.white.withValues(alpha: 0.08),
            valueColor: const AlwaysStoppedAnimation(AppColors.limeBadge),
          ),
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              top,
              style: AppTypography.labelSmall.copyWith(
                color: Colors.white70,
                letterSpacing: 1.5,
              ),
            ),
            FittedBox(
              child: Text(
                time,
                style: AppTypography.displayLarge.copyWith(
                  color: Colors.white,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatusView extends StatelessWidget {
  const _StatusView({required this.synthesis, required this.ble});
  final MiriSynthesis? synthesis;
  final BleState ble;

  @override
  Widget build(BuildContext context) {
    final label = miriStateTitle(
      synthesis?.buddyEmotion ?? BuddyEmotion.neutral,
    );
    final (String link, Color linkColor) = switch (ble) {
      BleConnected(:final batteryPercent) => (
        batteryPercent == null ? 'Buddy on' : 'Buddy $batteryPercent%',
        MiriFacePalette.green,
      ),
      BleConnecting() || BleScanning() => ('Connecting', MiriFacePalette.amber),
      BleDisconnected() => ('Buddy off', MiriFacePalette.gray),
    };

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          'NOW',
          style: AppTypography.labelSmall.copyWith(
            color: Colors.white70,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: 6),
        FittedBox(
          child: Text(
            label,
            style: AppTypography.headlineMedium.copyWith(color: Colors.white),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.bluetooth_rounded, size: 14, color: linkColor),
            const SizedBox(width: 4),
            Text(
              link,
              style: AppTypography.labelMedium.copyWith(color: linkColor),
            ),
          ],
        ),
      ],
    );
  }
}

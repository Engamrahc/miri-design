import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/buddy_avatar.dart';
import '../auth/login_screen.dart';
import '../auth/register_screen.dart';

/// WelcomeScreen - MIRI Brand Intro
///
/// Staggered fade-in: Buddy -> wordmark -> tagline -> divider -> CTAs.
/// The "Get Started" button pulses with a Cyber Lime glow.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen>
    with TickerProviderStateMixin {
  late final AnimationController _staggerController;
  late final AnimationController _glowController;

  // Stagger children
  late final Animation<double> _logoFade;
  late final Animation<Offset> _logoSlide;
  late final Animation<double> _taglineFade;
  late final Animation<double> _dividerFade;
  late final Animation<double> _ctaFade;
  late final Animation<Offset> _ctaSlide;

  // CTA glow pulse
  late final Animation<double> _glowPulse;

  @override
  void initState() {
    super.initState();

    _staggerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );

    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    // -- Logo: fades in + rises ---------------------------------------
    _logoFade = CurvedAnimation(
      parent: _staggerController,
      curve: const Interval(0.0, 0.4, curve: Curves.easeOut),
    );
    _logoSlide = Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero)
        .animate(
          CurvedAnimation(
            parent: _staggerController,
            curve: const Interval(0.0, 0.45, curve: Curves.easeOut),
          ),
        );

    // -- Tagline ------------------------------------------------------
    _taglineFade = CurvedAnimation(
      parent: _staggerController,
      curve: const Interval(0.25, 0.6, curve: Curves.easeOut),
    );

    // -- Divider ------------------------------------------------------
    _dividerFade = CurvedAnimation(
      parent: _staggerController,
      curve: const Interval(0.45, 0.7, curve: Curves.easeOut),
    );

    // -- CTAs ---------------------------------------------------------
    _ctaFade = CurvedAnimation(
      parent: _staggerController,
      curve: const Interval(0.6, 0.9, curve: Curves.easeOut),
    );
    _ctaSlide = Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero)
        .animate(
          CurvedAnimation(
            parent: _staggerController,
            curve: const Interval(0.6, 0.95, curve: Curves.easeOut),
          ),
        );

    // -- Glow pulse ---------------------------------------------------
    _glowPulse = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _glowController, curve: Curves.easeInOut),
    );

    Future.delayed(
      const Duration(milliseconds: 300),
      () => _staggerController.forward(),
    );
  }

  @override
  void dispose() {
    _staggerController.dispose();
    _glowController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          Positioned.fill(child: _GridBackground()),

          // Radial glow - PERF: the 180px blur is painted once and only its
          // opacity pulses (FadeTransition), so the GPU never re-blurs per
          // frame. RepaintBoundary isolates it from the content above.
          Positioned(
            top: -size.height * 0.1,
            left: size.width * 0.1,
            right: size.width * 0.1,
            child: RepaintBoundary(
              child: FadeTransition(
                opacity: _glowPulse,
                child: Container(
                  height: size.height * 0.5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.accent.withValues(alpha: 0.055),
                        blurRadius: 180,
                        spreadRadius: 40,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                children: [
                  const Spacer(flex: 3),
                  FadeTransition(
                    opacity: _logoFade,
                    child: SlideTransition(
                      position: _logoSlide,
                      child: _buildLogo(),
                    ),
                  ),
                  const SizedBox(height: 28),
                  FadeTransition(opacity: _taglineFade, child: _buildTagline()),
                  const Spacer(flex: 2),
                  FadeTransition(opacity: _dividerFade, child: _buildDivider()),
                  const Spacer(flex: 1),
                  FadeTransition(
                    opacity: _ctaFade,
                    child: SlideTransition(
                      position: _ctaSlide,
                      child: _buildCtas(),
                    ),
                  ),
                  const SizedBox(height: 48),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogo() {
    return Column(
      children: [
        // BMO-style Buddy greets the student with a wave on first appearance.
        const BuddyAvatar(
          mood: BuddyMood.happy,
          size: 120,
          greetOnAppear: true,
        ),
        const SizedBox(height: 28),
        Text(
          'MIRI',
          textAlign: TextAlign.center,
          style: AppTypography.displayLarge.copyWith(
            fontSize: 52,
            letterSpacing: 14,
          ),
        ),
      ],
    );
  }

  Widget _buildTagline() {
    return Column(
      children: [
        Container(
          width: 1,
          height: 32,
          color: AppColors.accent.withValues(alpha: 0.6),
        ),
        const SizedBox(height: 16),
        Text(
          'Aligning Action\nwith Intention.',
          textAlign: TextAlign.center,
          style: AppTypography.bodyLarge.copyWith(
            height: 1.55,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 16),
        const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Pill(label: 'Focus'),
            SizedBox(width: 8),
            _Pill(label: 'Clarity'),
            SizedBox(width: 8),
            _Pill(label: 'Flow'),
          ],
        ),
      ],
    );
  }

  Widget _buildDivider() {
    return Row(
      children: [
        Expanded(child: Container(height: 0.5, color: AppColors.glassBorder)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '\u25C8',
            style: TextStyle(
              color: AppColors.accent.withValues(alpha: 0.7),
              fontSize: 14,
            ),
          ),
        ),
        Expanded(child: Container(height: 0.5, color: AppColors.glassBorder)),
      ],
    );
  }

  Widget _buildCtas() {
    return Column(
      children: [
        // PERF: the glow pulse is now a single opacity-animated layer behind a
        // static button, instead of an AnimatedBuilder re-blurring two large
        // shadows every frame. Effective alphas (0.25/0.12 x [0.4..1.0]) are
        // unchanged from the previous version.
        SizedBox(
          width: double.infinity,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: FadeTransition(
                    opacity: _glowPulse,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.lgBr,
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.accent.withValues(alpha: 0.25),
                            blurRadius: 30,
                            spreadRadius: 2,
                          ),
                          BoxShadow(
                            color: AppColors.accent.withValues(alpha: 0.12),
                            blurRadius: 60,
                            spreadRadius: 8,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _GlowButton(label: 'Get Started', onTap: _navigateToRegister),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GestureDetector(
          onTap: _navigateToLogin,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: RichText(
              text: TextSpan(
                children: [
                  const TextSpan(
                    text: 'Already aligned? ',
                    style: AppTypography.bodySmall,
                  ),
                  TextSpan(
                    text: 'Sign In',
                    style: AppTypography.bodySmall.copyWith(
                      color: AppColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _navigateToRegister() {
    HapticFeedback.lightImpact();
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, anim, __) => const RegisterScreen(),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: const Duration(milliseconds: 350),
      ),
    );
  }

  void _navigateToLogin() {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, anim, __) => const LoginScreen(),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: const Duration(milliseconds: 350),
      ),
    );
  }
}

// --- Sub-widgets -------------------------------------------------------------

class _Pill extends StatelessWidget {
  const _Pill({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.glassBorder),
        borderRadius: AppRadius.pillBr,
        color: AppColors.surface.withValues(alpha: 0.5),
      ),
      child: Text(
        label,
        style: AppTypography.labelSmall.copyWith(letterSpacing: 1.5),
      ),
    );
  }
}

/// Static accent button. The pulsing glow is rendered as a separate
/// opacity-animated layer behind it (see _buildCtas) so this widget never
/// repaints per frame.
class _GlowButton extends StatelessWidget {
  const _GlowButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 18),
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: AppRadius.lgBr,
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: AppTypography.labelLarge.copyWith(
            color: AppColors.background,
            letterSpacing: 2,
          ),
        ),
      ),
    );
  }
}

class _GridBackground extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DotGridPainter(),
      child: const SizedBox.expand(),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.textSecondary.withValues(alpha: 0.055)
      ..style = PaintingStyle.fill;

    const spacing = 28.0;
    const dotRadius = 1.0;

    for (double x = 0; x < size.width; x += spacing) {
      for (double y = 0; y < size.height; y += spacing) {
        canvas.drawCircle(Offset(x, y), dotRadius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_) => false;
}

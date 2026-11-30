import 'dart:ui';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

// -----------------------------------------------------------------------------
// GlassCard - Reusable surface container with 1px border
//
// LIGHT-THEME NOTE
// Under the dark theme this painted a translucent WHITE fill over a near-black
// background. On the light theme that fill is invisible against #F8FAFC, so the
// fill now resolves to a concrete surface token per variant (see [_fillColor]).
// [fillOpacity] is retained for API compatibility but no longer drives the fill;
// pass [borderColor] or [shadows] for per-instance overrides instead.
// -----------------------------------------------------------------------------

enum GlassCardVariant { standard, accent, subtle, elevated }

class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.variant = GlassCardVariant.standard,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 12.0,
    this.fillOpacity = 0.06,
    this.borderOpacity = 0.10,
    this.onTap,
    this.onLongPress,
    this.width,
    this.height,
    this.shadows,
    this.gradient,
    this.clipBehavior = Clip.antiAlias,
    this.borderColor,
  });

  const GlassCard.standard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 12.0,
    this.onTap,
    this.onLongPress,
    this.width,
    this.height,
    this.clipBehavior = Clip.antiAlias,
  }) : variant = GlassCardVariant.standard,
       fillOpacity = 0.06,
       borderOpacity = 0.10,
       shadows = null,
       gradient = null,
       borderColor = null;

  const GlassCard.accent({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 16.0,
    this.onTap,
    this.onLongPress,
    this.width,
    this.height,
    this.clipBehavior = Clip.antiAlias,
  }) : variant = GlassCardVariant.accent,
       fillOpacity = 0.06,
       borderOpacity = 0.30,
       shadows = null,
       gradient = null,
       borderColor = null;

  const GlassCard.subtle({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 8.0,
    this.onTap,
    this.onLongPress,
    this.width,
    this.height,
    this.clipBehavior = Clip.antiAlias,
  }) : variant = GlassCardVariant.subtle,
       fillOpacity = 0.03,
       borderOpacity = 0.06,
       shadows = null,
       gradient = null,
       borderColor = null;

  const GlassCard.elevated({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 24.0,
    this.onTap,
    this.onLongPress,
    this.width,
    this.height,
    this.clipBehavior = Clip.antiAlias,
  }) : variant = GlassCardVariant.elevated,
       fillOpacity = 0.10,
       borderOpacity = 0.14,
       shadows = null,
       gradient = null,
       borderColor = null;

  final Widget child;
  final GlassCardVariant variant;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final BorderRadiusGeometry? borderRadius;
  final double blur;
  final double fillOpacity;
  final double borderOpacity;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double? width;
  final double? height;
  final List<BoxShadow>? shadows;
  final Gradient? gradient;
  final Clip clipBehavior;
  final Color? borderColor;

  BorderRadius get _resolvedRadius =>
      (borderRadius as BorderRadius?) ?? AppRadius.xlBr;

  EdgeInsetsGeometry get _resolvedPadding =>
      padding ?? const EdgeInsets.all(AppSpacing.md);

  /// Opaque surface fill. Cards sit LIGHTER than the #F8FAFC scaffold and are
  /// separated from it by the border + shadow, matching cardTheme.
  Color get _fillColor {
    switch (variant) {
      case GlassCardVariant.subtle:
        return AppColors.surfaceElevated;
      case GlassCardVariant.standard:
      case GlassCardVariant.accent:
      case GlassCardVariant.elevated:
        return AppColors.surface;
    }
  }

  Color get _borderColor {
    if (borderColor != null) return borderColor!;
    switch (variant) {
      case GlassCardVariant.accent:
        return AppColors.accent.withValues(alpha: borderOpacity);
      case GlassCardVariant.elevated:
        return AppColors.glassHighlight;
      default:
        return AppColors.glassBorder;
    }
  }

  List<BoxShadow> get _resolvedShadows {
    if (shadows != null) return shadows!;
    switch (variant) {
      case GlassCardVariant.accent:
        return AppShadows.accentGlow;
      case GlassCardVariant.elevated:
        return AppShadows.elevation3;
      case GlassCardVariant.subtle:
        return const [];
      default:
        return AppShadows.elevation1;
    }
  }

  Gradient? get _resolvedGradient {
    if (gradient != null) return gradient;
    if (variant == GlassCardVariant.accent) {
      return LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [AppColors.accent.withValues(alpha: 0.06), _fillColor],
      );
    }
    return null;
  }

  /// The fill is opaque on light mode, so BackdropFilter has nothing to reveal.
  /// Skipped unless a caller explicitly asks for blur over a gradient/image.
  bool get _needsBlur => gradient != null && blur > 0;

  @override
  Widget build(BuildContext context) {
    Widget content = Container(
      width: width,
      height: height,
      padding: _resolvedPadding,
      decoration: BoxDecoration(
        color: _resolvedGradient == null ? _fillColor : null,
        borderRadius: _resolvedRadius,
        gradient: _resolvedGradient,
        border: Border.all(color: _borderColor, width: 1.0),
        // QW4: shadow moved OUTSIDE the clip (see `card` below).
      ),
      child: child,
    );

    if (_needsBlur) {
      content = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: content,
      );
    }

    // QW4: the ClipRRect used to clip the card's own shadow away.
    Widget card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: _resolvedRadius,
        boxShadow: _resolvedShadows,
      ),
      child: ClipRRect(
        borderRadius: _resolvedRadius,
        clipBehavior: clipBehavior,
        child: content,
      ),
    );

    if (onTap != null || onLongPress != null) {
      card = _InteractiveGlassCard(
        borderRadius: _resolvedRadius,
        onTap: onTap,
        onLongPress: onLongPress,
        child: card,
      );
    }

    if (margin != null) {
      return Padding(padding: margin!, child: card);
    }

    return card;
  }
}

// -----------------------------------------------------------------------------
// Interactive wrapper
// -----------------------------------------------------------------------------

class _InteractiveGlassCard extends StatefulWidget {
  const _InteractiveGlassCard({
    required this.child,
    required this.borderRadius,
    this.onTap,
    this.onLongPress,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<_InteractiveGlassCard> createState() => _InteractiveGlassCardState();
}

class _InteractiveGlassCardState extends State<_InteractiveGlassCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 100),
    reverseDuration: const Duration(milliseconds: 200),
    value: 1.0,
  );

  late final Animation<double> _scale = Tween<double>(
    begin: 0.975,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

  void _onTapDown(TapDownDetails _) => _controller.reverse();
  void _onTapUp(TapUpDetails _) => _controller.forward();
  void _onTapCancel() => _controller.forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: _onTapDown,
      onTapUp: _onTapUp,
      onTapCancel: _onTapCancel,
      child: ScaleTransition(scale: _scale, child: widget.child),
    );
  }
}

// -----------------------------------------------------------------------------
// GlassCardShimmer - Loading placeholder
// -----------------------------------------------------------------------------

class GlassCardShimmer extends StatefulWidget {
  const GlassCardShimmer({
    super.key,
    this.width,
    this.height = 120,
    this.borderRadius,
  });

  final double? width;
  final double height;
  final BorderRadius? borderRadius;

  @override
  State<GlassCardShimmer> createState() => _GlassCardShimmerState();
}

class _GlassCardShimmerState extends State<GlassCardShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius ?? AppRadius.xlBr;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return ClipRRect(
          borderRadius: radius,
          child: Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment(-1.5 + _controller.value * 3.0, 0),
                end: Alignment(-0.5 + _controller.value * 3.0, 0),
                colors: const [
                  AppColors.surfaceElevated,
                  AppColors.surfaceDim,
                  AppColors.surfaceElevated,
                ],
              ),
              border: Border.all(color: AppColors.glassBorder, width: 1),
            ),
          ),
        );
      },
    );
  }
}

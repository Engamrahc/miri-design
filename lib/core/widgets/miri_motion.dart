// lib/core/widgets/miri_motion.dart
//
// MIRI-UX-01 - one small motion vocabulary for the whole app.
//
// Rules (so motion stays calm and professional):
//   * entrances only: fade + 12 px rise, 320 ms, easeOutCubic;
//   * stagger 60 ms per item, capped so a long list never waits;
//   * plays once per widget, never loops;
//   * off when the phone asks for reduced motion
//     (Settings > Accessibility > Remove animations).
//
// Basis: Material motion guidance (short, purposeful transitions that show
// where content came from) and the reduced-motion accessibility rule.

import 'dart:async';

import 'package:flutter/material.dart';

class MiriEntrance extends StatefulWidget {
  const MiriEntrance({super.key, required this.child, this.index = 0});

  final Widget child;

  /// Position in a list, for the stagger.
  final int index;

  @override
  State<MiriEntrance> createState() => _MiriEntranceState();
}

class _MiriEntranceState extends State<MiriEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Curves.easeOutCubic,
  );

  Timer? _start;

  @override
  void initState() {
    super.initState();
    final i = widget.index.clamp(0, 6);
    if (i == 0) {
      _c.forward();
    } else {
      _start = Timer(Duration(milliseconds: 60 * i), () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _start?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _t,
      child: widget.child,
      builder: (context, child) => Opacity(
        opacity: _t.value,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - _t.value)),
          child: child,
        ),
      ),
    );
  }
}

/// A gentle up-and-down float, for MIRI's face on empty and waiting screens.
class MiriFloat extends StatefulWidget {
  const MiriFloat({super.key, required this.child, this.amplitude = 6});

  final Widget child;
  final double amplitude;

  @override
  State<MiriFloat> createState() => _MiriFloatState();
}

class _MiriFloatState extends State<MiriFloat>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.translate(
        offset: Offset(
          0,
          -widget.amplitude * Curves.easeInOut.transform(_c.value),
        ),
        child: child,
      ),
    );
  }
}

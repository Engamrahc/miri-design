// lib/core/widgets/miri_logo.dart
//
// PILOT-UI-05 - MIRI branding. Vector mark (the buddy face in a rounded
// square) plus the wordmark. Drawn in code so it needs no asset. To use a
// designed logo later, replace MiriLogoMark.build with an Image.asset and
// declare the file under flutter/assets in pubspec.yaml.

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class MiriLogoMark extends StatelessWidget {
  const MiriLogoMark({super.key, this.size = 32});
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MarkPainter()),
    );
  }
}

class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, w, h),
      Radius.circular(w * 0.28),
    );
    canvas.drawRRect(body, Paint()..color = const Color(0xFF161B22));
    canvas.drawRRect(
      body.deflate(w * 0.04),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 0.07
        ..color = AppColors.limeBadge,
    );
    final eye = Paint()..color = AppColors.limeBadge;
    canvas.drawCircle(Offset(w * 0.34, h * 0.42), w * 0.075, eye);
    canvas.drawCircle(Offset(w * 0.66, h * 0.42), w * 0.075, eye);
    final smile = Path()
      ..moveTo(w * 0.34, h * 0.63)
      ..quadraticBezierTo(w * 0.5, h * 0.76, w * 0.66, h * 0.63);
    canvas.drawPath(
      smile,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 0.07
        ..strokeCap = StrokeCap.round
        ..color = AppColors.limeBadge,
    );
  }

  @override
  bool shouldRepaint(covariant _MarkPainter oldDelegate) => false;
}

/// Mark + "MIRI" wordmark.
class MiriLogo extends StatelessWidget {
  const MiriLogo({super.key, this.size = 28, this.showWordmark = true});
  final double size;
  final bool showWordmark;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MiriLogoMark(size: size),
        if (showWordmark) ...[
          SizedBox(width: size * 0.3),
          Text(
            'MIRI',
            style: TextStyle(
              fontFamily: AppTypography.displayFamily,
              fontSize: size * 0.62,
              fontWeight: FontWeight.w700,
              letterSpacing: size * 0.08,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ],
    );
  }
}

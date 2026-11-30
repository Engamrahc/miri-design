// lib/core/widgets/info_button.dart
//
// PILOT-UI-02 - the (i) button. Pilot feedback: "some sections are too wordy"
// and "users may need more info without clutter". Long explanations move
// behind this button; the screen keeps a short line.

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class InfoButton extends StatelessWidget {
  const InfoButton({
    super.key,
    required this.title,
    required this.body,
    this.size = 16,
    this.color,
  });

  final String title;
  final String body;
  final double size;
  final Color? color;

  static Future<void> showSheet(
    BuildContext context, {
    required String title,
    required String body,
  }) {
    // PILOT-FIX-02: scrollable and height-capped. The old sheet was a plain
    // Column, so a long body overflowed the bottom on small screens.
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.7,
      ),
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    size: 20,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(title, style: AppTypography.titleMedium),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                body,
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'More info: $title',
      child: InkResponse(
        radius: size + 6,
        onTap: () => showSheet(context, title: title, body: body),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            Icons.info_outline_rounded,
            size: size,
            color: color ?? AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

// lib/core/widgets/miri_intro_sheet.dart
//
// PILOT-UI-06 - tap the MIRI logo: MIRI introduces itself.

import 'package:flutter/material.dart';

import '../../providers/miri_reaction_provider.dart';
import '../../services/miri_state_engine.dart';
import '../../services/miri_voice.dart';
import '../theme/app_theme.dart';
import 'miri_expressive_face.dart';

class MiriIntroSheet {
  MiriIntroSheet._();

  static const List<String> _lines = [
    'I notice which apps you use and for how long. Never what is inside them.',
    'A small AI on this phone reads your focus. Nothing is uploaded.',
    'If you drift during a Deep Work block, I nudge you here and on my robot.',
    'Start a session and I will keep time with you.',
  ];

  static Future<void> show(BuildContext context) {
    MiriVoice.play(MiriSound.hello, force: true, tap: true);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const MiriExpressiveFace(
                    emotion: BuddyEmotion.focused,
                    reaction: MiriReaction.welcomeBack,
                    size: 84,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Hi, I'm MIRI!",
                          style: AppTypography.headlineMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Your focus buddy.',
                          style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              for (final line in _lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Icon(
                          Icons.circle,
                          size: 6,
                          color: AppColors.accent,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          line,
                          style: AppTypography.bodyMedium.copyWith(
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(height: AppSpacing.lg),
              const _VoiceSwitch(),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceSwitch extends StatefulWidget {
  const _VoiceSwitch();

  @override
  State<_VoiceSwitch> createState() => _VoiceSwitchState();
}

class _VoiceSwitchState extends State<_VoiceSwitch> {
  bool _on = MiriVoice.enabled;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: _on,
      activeThumbColor: AppColors.accent,
      title: const Text("MIRI's voice", style: AppTypography.titleMedium),
      subtitle: Text(
        'Little sounds when MIRI reacts. Quiet in silent mode.',
        style: AppTypography.bodySmall.copyWith(
          color: AppColors.textSecondary,
        ),
      ),
      onChanged: (v) async {
        setState(() => _on = v);
        await MiriVoice.setEnabled(v);
        if (v) MiriVoice.play(MiriSound.hello, force: true, tap: true);
      },
    );
  }
}


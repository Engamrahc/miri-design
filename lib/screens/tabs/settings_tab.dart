import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/access_section.dart';
import '../../core/widgets/glass_card.dart';
import '../../providers/providers.dart';
import '../../models/user_model.dart';
import '../onboarding/audit_screen.dart';
import '../onboarding/app_inventory_screen.dart';
import '../../services/miri_voice.dart'; // MIRI-UX-07
import '../../services/focus_state_log.dart'; // MIRI-DEFENSE-C1
import '../../services/miri_time_scale.dart'; // MIRI-DEFENSE-D1
import '../../providers/focus_synthesis_providers.dart'
    show
        liveFocusSnapshotProvider, // MIRI-DEFENSE-D1
        driftLadderProvider; // MIRI-DEFENSE-D1

class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key});

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<SettingsTab> {
  bool _signingOut = false;

  /// Collapsed by default - the full ModelStatusCard (CV accuracy, tensor
  /// signature, softmax bars) is panel/adviser-facing detail; students see
  /// one plain-language row unless they expand it.

  // SIGN-OUT FIX - Settings can be reached after other screens have been
  // pushed on top of the root. AuthRouter only rebuilds the ROOT route when
  // authState flips; it can't pop routes stacked above it.
  Future<void> _handleSignOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    try {
      Navigator.of(context).popUntil((route) => route.isFirst);
      await ref.read(authServiceProvider).signOut();
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProvider);

    // YELLOW-LINES FIX - SettingsTab is pushed as its own route (Home ->
    // profile icon), so it needs its own Scaffold. Without one there is no
    // Material ancestor and every Text renders with Flutter's fallback
    // style: yellow double underline.
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        GestureDetector(
                          onTap: () => Navigator.of(context).pop(),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: AppColors.glassFill,
                              borderRadius: AppRadius.smBr,
                              border: Border.all(
                                color: AppColors.glassBorder,
                                width: 1,
                              ),
                            ),
                            child: const Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 16,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          'PROFILE',
                          style: AppTypography.labelSmall.copyWith(
                            color: AppColors.accent,
                            letterSpacing: 3,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    userAsync.when(
                      data: (user) => Text(
                        user?.displayName ?? '\u2014',
                        style: AppTypography.displaySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                      loading: () => const SizedBox(height: 28),
                      error: (_, __) => const SizedBox.shrink(),
                    ),
                    userAsync.when(
                      data: (user) => Text(
                        user?.email ?? '',
                        style: AppTypography.bodyMedium,
                        overflow: TextOverflow.ellipsis,
                      ),
                      loading: () => const SizedBox(height: 20),
                      error: (_, __) => const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),

            // Chronotype info
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: userAsync.when(
                  data: (user) {
                    final ct = user?.chronotype;
                    if (ct == null) return const SizedBox.shrink();
                    return GlassCard(
                      variant: GlassCardVariant.accent,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.schedule_rounded,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Your Chronotype',
                                  style: AppTypography.labelSmall.copyWith(
                                    color: AppColors.textSecondary,
                                    letterSpacing: 1,
                                  ),
                                ),
                                Text(
                                  ct.label,
                                  style: AppTypography.titleMedium.copyWith(
                                    color: AppColors.accent,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  'Gold Hours: ${ct.goldHourLabel}',
                                  style: AppTypography.bodySmall,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                // MIRI-UX-06 - what it is and what it does.
                                const SizedBox(height: AppSpacing.xs),
                                Text(
                                  'From 2 setup answers (natural wake time '
                                  'and evening alertness), adapted from the '
                                  'Morningness-Eveningness Questionnaire. '
                                  'MIRI uses it as a first guess for your '
                                  'best study hours until it has a few days '
                                  'of your own data. It never changes how '
                                  'the AI reads your focus.',
                                  style: AppTypography.bodySmall.copyWith(
                                    color: AppColors.textSecondary,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                  loading: () => const SizedBox.shrink(),
                  error: (_, __) => const SizedBox.shrink(),
                ),
              ),
            ),

            // -- Access (MIRI-PERM-06) ------------------------------------------

            // Deliberately above Re-calibrate and Re-categorize. Those two are

            // navigations the user chooses to make; this one reports whether MIRI

            // is functioning at all, and is the only row here that can turn red.

            const SliverToBoxAdapter(

              child: Padding(

                padding: EdgeInsets.symmetric(

                  horizontal: AppSpacing.lg,

                  vertical: AppSpacing.md,

                ),

                child: AccessSection(),

              ),

            ),

            // Re-take audit
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md,
                ),
                child: GlassCard(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const _ReAuditPage()),
                    );
                  },
                  child: const Row(
                    children: [
                      Icon(Icons.psychology_outlined, color: AppColors.info),
                      SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: _RowText(
                          'Re-calibrate your profile',
                          'Retake the 10 setup questions. Each one says '
                              'why it is asked.',
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Re-run app inventory (C4)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                child: GlassCard(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => AppInventoryScreen(
                          onComplete: () => Navigator.of(context).pop(),
                        ),
                      ),
                    );
                  },
                  child: const Row(
                    children: [
                      Icon(Icons.apps_rounded, color: AppColors.info),
                      SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: _RowText(
                          'Re-categorize your apps',
                          'Study, Hobby, or It depends. This is what the AI '
                              'counts as study time.',
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // -- MIRI-UX-07: MIRI's voice -----------------------------------------
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                child: _VoiceRow(),
              ),
            ),

            // -- MIRI-DEFENSE-D1: Accelerated Demo Mode (real model, 5x clock) --
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                child: Consumer(
                  builder: (context, ref, _) {
                    final on = ref.watch(acceleratedDemoProvider);
                    // MIRI-UX-05 - out of a student's way, one tap away for
                    // the defense demo.
                    return GlassCard(
                      padding: EdgeInsets.zero,
                      child: Theme(
                        data: Theme.of(
                          context,
                        ).copyWith(dividerColor: Colors.transparent),
                        child: Material(
                          type: MaterialType.transparency,
                          child: ExpansionTile(
                        initiallyExpanded: on,
                        leading: Icon(
                          Icons.speed,
                          color: on ? AppColors.warning : AppColors.info,
                        ),
                        title: const Text(
                          'For the defense',
                          style: AppTypography.bodyMedium,
                        ),
                        subtitle: Text(
                          on ? 'Accelerated Demo Mode is ON' : 'Demo speed and AI history',
                          style: AppTypography.bodySmall.copyWith(
                            color: on
                                ? AppColors.warning
                                : AppColors.textSecondary,
                          ),
                        ),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          0,
                          AppSpacing.md,
                          AppSpacing.sm,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Accelerated Demo Mode (5x clock)',
                                  style: AppTypography.bodyMedium,
                                ),
                              ),
                              Switch(
                                value: on,
                                onChanged: (v) {
                                  ref
                                      .read(acceleratedDemoProvider.notifier)
                                      .set(v);
                                  ref
                                      .read(liveFocusSnapshotProvider.notifier)
                                      .retime();
                                  ref
                                      .read(driftLadderProvider.notifier)
                                      .reevaluate();
                                },
                              ),
                            ],
                          ),
                          Text(
                            'Same on-device model and real app usage, on a '
                            'compressed clock: 60 s window, 4 s reads, '
                            '12 s escalation, 6 s per recovery step. '
                            'Every timer is divided by 5; nothing is '
                            'scripted. Turn off after the demo.',
                            style: AppTypography.bodySmall.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          TextButton(
                            onPressed: () async {
                              await FocusStateLog.instance.clear();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'AI history cleared from this phone.',
                                    ),
                                  ),
                                );
                              }
                            },
                            child: const Text('Clear on-device AI history'),
                          ),
                        ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            // -- On-device AI - plain-language row, technical card behind it --

            // QW12: room between the booth toggles and Sign Out.
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),
            // Sign out
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: OutlinedButton(
                  onPressed: _signingOut ? null : _handleSignOut,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.error,
                    side: const BorderSide(color: AppColors.error, width: 1),
                    minimumSize: const Size(double.infinity, 48),
                  ),
                  child: _signingOut
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.error,
                          ),
                        )
                      : const Text('Sign Out'),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xxl)),
          ],
        ),
      ),
    );
  }
}

class _ReAuditPage extends ConsumerWidget {
  const _ReAuditPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AuditScreen(
      onComplete: (results) async {
        final auth = ref.read(authServiceProvider);
        final repo = ref.read(userRepositoryProvider);
        final uid = auth.currentUser?.uid;
        if (uid == null) return;

        final existing = await repo.getUser(uid);
        if (existing == null) return;

        await repo.saveUser(
          existing.copyWith(auditResults: results, onboardingCompleted: true),
        );

        if (context.mounted) Navigator.of(context).pop();
      },
    );
  }
}


/// Title + one-line explanation for a settings row.
class _RowText extends StatelessWidget {
  const _RowText(this.title, this.subtitle);
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: AppTypography.bodyMedium),
      const SizedBox(height: 2),
      Text(
        subtitle,
        style: AppTypography.bodySmall.copyWith(
          color: AppColors.textSecondary,
        ),
      ),
    ],
  );
}

/// MIRI-UX-07 - MIRI's own sounds, on or off.
class _VoiceRow extends StatefulWidget {
  const _VoiceRow();

  @override
  State<_VoiceRow> createState() => _VoiceRowState();
}

class _VoiceRowState extends State<_VoiceRow> {
  bool _on = MiriVoice.enabled;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Row(
        children: [
          const Icon(Icons.graphic_eq_rounded, color: AppColors.info),
          const SizedBox(width: AppSpacing.sm),
          const Expanded(
            child: _RowText(
              "MIRI's voice",
              'Little chirps when you pet MIRI or your focus changes. Taps '
                  'play even on silent; automatic sounds follow silent mode.',
            ),
          ),
          Switch(
            value: _on,
            onChanged: (v) async {
              setState(() => _on = v);
              await MiriVoice.setEnabled(v);
              if (v) MiriVoice.play(MiriSound.hello, force: true, tap: true);
            },
          ),
        ],
      ),
    );
  }
}
